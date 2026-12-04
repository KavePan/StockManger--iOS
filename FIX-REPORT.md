# StockManager-iOS 数据库与性能问题修复报告

对照安卓版（`StockManger-master`，Room + Repository + Flow）逐层审计 iOS 版，
定位到 **31 个问题**，其中 12 个属于"数据会错 / 会丢 / 会崩"级别。
下面按「问题 → 后果 → 修复」列清楚。

---

## 一、数据库层（性能与正确性的根因）

### 1. 主键恒为 0 —— 最严重的一个 Bug

```swift
// 修改前
@Model final class InventoryLocation { var id: Int }   // 默认 0
@Model final class ScanItem { var id: Int; var locationId: Int }
```

Room 的 `@PrimaryKey(autoGenerate = true)` 会自动分配主键，**SwiftData 的 Int 字段不会自增**。
所以每个库位的 `id` 都是 `0`，每条扫码明细的 `locationId` 也都是 `0`。

后果（连锁）：

- 所有库位的扫码记录挤在同一行数据上，A 货架扫的货出现在 B 货架；
- `deleteLocation` 按 `locationId == location.id` 删明细 → 删一个库位，**所有库位的明细全没了**；
- 上传回执 `tempMapping[tempId] = item.id` 每个 key 都映射到 0 → 错误标记永远打在第一条明细上；
- 列表排序 `sortBy: \.id` 全部相等 → 顺序不稳定。

**修复**：`InventoryLocation` 主键改为 `@Attribute(.unique) var locationId: UUID`，
`ScanItem.locationId` 改为 `UUID`；`ScanItem` 增加 `@Attribute(.unique) var scanKey = "locationId|barcode"`，
并加 `createdAt` 作为稳定排序字段。

### 2. 每次扫码都把百万条条码读进内存

```swift
// 修改前
let products = (try? modelContext.fetch(FetchDescriptor<Product>())) ?? []
let product = products.first(where: { $0.barcode == trimmedBarcode })
```

安卓：`SELECT * FROM products WHERE barcode = ? LIMIT 1`（唯一索引）。
iOS：把 `products` 全表实例化成对象再线性查找。按你注释里的 100 万条量级，
**每扫一件货就要在主线程构造 100 万个对象**，卡死是必然的。

**修复**：`ProductRepository.product(barcode:)` → `WHERE barcode = ? LIMIT 1`，
外加 500 条 LRU 缓存（连续扫同款直接命中内存）。

### 3. 明细查重也是全表扫描

`FetchDescriptor<ScanItem>()` 无条件读取，再 `first(where:)` 匹配条码+库位。
**修复**：改用唯一索引 `scanKey` 精确查询。

### 4. 服务器校准是 O(行数 × 全表)

```swift
for row in rows {                      // 服务器返回约 700 行
    let allScans = (try? modelContext.fetch(FetchDescriptor<ScanItem>())) ?? []
    ...
}
```

700 次全表读取。**修复**：一次查出本单据库位、一次查出相关明细，
建 `scanKey → ScanItem` 字典后内存回填，只落一次盘。

### 5. 同名库位直接崩溃

`Dictionary(uniqueKeysWithValues: allLocations.map { ($0.name, $0.id) })`
遇到两个同名货架会 `fatalError("Duplicate values")`。**修复**：改成逐条赋值覆盖。

### 6. 「全量同步」的裸 SQLite 删表既无效又危险

```swift
for file in files where file.pathExtension == "sqlite" {
    SwiftSQLite(file.path)?.execute("DELETE FROM Product")   // 还删了 ScanItem/Location/Sheet
}
```

SwiftData 的库文件叫 `default.store`，`pathExtension == "sqlite"` **匹配不到任何文件**，
所以全量同步其实什么都没清（这也是你能看到条码数越同步越多的原因）。
而万一匹配到了，绕过 SwiftData 直接删表会破坏 WAL、让上下文缓存与磁盘不一致。
更要命的是它连 `ScanItem / InventoryLocation / InventorySheet` 一起删 —— 全量同步会清空盘点数据。
安卓的全量同步根本不删表，只是从 20170101 重新拉取后 upsert。

**修复**：`context.delete(model: Product.self)` 批量删除，**只删条码表**，
并且在第一页请求成功之后才删（网络失败不会把本地条码清空）。

### 7. `try? modelContext.save()` 满屏吞异常

保存失败时界面照样提示"同步成功""提交成功"，重启后数据消失。
**修复**：统一 `commit(_:)`，失败回滚并抛出，界面显示真实原因。

### 8. 无事务保护

`syncDataFromNetwork` 先把所有单据标记为「提交」，再插入新单据，两次独立保存。
中间失败 → 旧单据已隐身、新单据没进来，列表直接空掉。
**修复**：一次 `save()` 完成「归档旧单 + 写入新单」，等价 Room 的 `@Transaction`。

### 9. 重活在主线程

所有 VM 都是 `@MainActor`，百万条 `fetch` 直接在 UI 线程执行。
**修复**：条码导入全部下放到后台 `ModelContext`，主线程只接收进度回调。

### 10. 后台同步用的是主线程上下文

`Task.detached` 里直接操作主线程的 `modelContext`，还写 `@Published` 属性（跨线程写）。
**修复**：每个同步任务内部新建独立上下文，`autosaveEnabled = false`，主线程只读进度。

### 11. 缺少索引 / 唯一约束

除 `Product.barcode` 外没有任何索引，`sheetNo`、`locationId` 全靠扫表；
明细没有唯一键，相机连帧或扫码枪重复发送会产生重复行，数量翻倍。
**修复**：`scanKey` 唯一索引 + 模型内全部改用谓词查询。

### 12. 模型变更没有迁移兜底

SwiftData 打不开旧库时 `ModelContainer(for:)` 抛错 → App 启动即崩。
**修复**：`AppDatabase.makeContainer()` 捕获后删除 store 重建（对齐安卓 `fallbackToDestructiveMigration`）。

---

## 二、网络层

### 13. 上传报文其实是 `[null, null, ...]`

```swift
transactions.append((transaction: AnyCodable(modifyTx), itemId: item.id))
```

`AnyCodable.encode(to:)` 只认 Int/Double/String/Bool/Array/Dictionary，
遇到自定义结构体落到 `default` 分支 → `encodeNil()`。
所以 `ObjectCreate/ObjectModify` 事务全部被编码成 `null`，服务端只能报错。

**修复**：新增 `EncodableBox`（类型擦除的正确做法），按原类型编码。

### 14. 嵌套查询条件也被编码成 `null`

`AnyCodable(["column": AnyCodable("ISACTIVE"), "condition": AnyCodable("Y")])`
里层的 `AnyCodable` 落在同一个 `default` 分支。结果 `expr1/expr2` 是 `null`，
`ISACTIVE='Y' AND STATUS='1'` 条件等于没发，盘点单据可能是"全部单据"。
**修复**：`AnyCodable.encode` 增加嵌套递归分支。

### 15. URL 编码不合规

`addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)` 不转义 `& + =`。
库位名里带 `A&1` 这类字符会把表单拆坏。**修复**：按 RFC 3986 只保留 unreserved 字符。

### 16. 错误提示是给开发者看的

`APIError` 没实现 `LocalizedError`，用户看到的是
`The operation couldn't be completed. (StockManager.APIError error 1.)`。
**修复**：`LocalizedError` + 中文状态码映射。

### 17. 临时事务 ID 用随机数

`"MOD_\(Int.random(in: Int.min...Int.max))"` 存在碰撞概率，一旦碰撞回执就错行。
**修复**：时间戳 + 自增序号。

### 18. 大数据量请求没有独立超时

1 万条一页的查询用默认 60s 容易超时。**修复**：同步/校准单独放宽到 120~180s。

---

## 三、界面与交互

| # | 问题 | 后果 | 修复 |
|---|---|---|---|
| 19 | `setMetadataObjectsDelegate` 是 **weak** 引用，delegate 用完即释放 | 相机扫码回调永远不触发，相机功能完全不可用 | 由 `BarcodeScannerController` 自己当 delegate，SwiftUI 持有 |
| 20 | 识别到第一个码就 `stopCamera()` | 扫一件就得重新开相机 | 保持运行，同码 1.2s 内去重 |
| 21 | 没有请求相机权限 | 首次使用黑屏，无任何提示 | `AVCaptureDevice.requestAccess` + 提示文案 |
| 22 | `onChange` 一有字符就当完整条码提交 | 扫码枪逐字符输入 → 只提交了第一个字符，报"条码不存在" | 回车即提交，否则静默 130ms 后提交 |
| 23 | 修改数量：alert 与 overlay 同时绑一个状态，取消按钮空实现 | 弹窗关不掉，只能杀进程 | 改为 `.sheet`，取消正常关闭 |
| 24 | `submitEvent` 定义了但**从未在界面显示** | 「货架数据为空」「上传失败」「部分失败」用户全都看不到 | 统一 toast + 成功/失败音效与震动 |
| 25 | 保存后没把 `isUploaded` 置 false | 重新盘点并保存后仍显示「已上传」，数据不会上传 | 与安卓一致：提交后回到「待上传」 |
| 26 | 汇总行写在 `List` 内部 | 被当成一个列表行渲染，滚动时跟着跑 | 移到列表外固定显示 |
| 27 | `syncState` 从不进入 `.syncing` / `.success` | 进度条永远不出现，同步完成没有任何反馈 | 补齐状态机 + 实际进度百分比 |
| 28 | 全量同步按钮文案说"故障恢复"，实际会删盘点数据 | 误导且危险 | 只清条码，弹窗明确说明 |
| 29 | `NavigationLink(destination:)` 在 List 里 + 行内按钮 | destination 与 VM 被提前创建，行内按钮点击被吞 | 改用 `NavigationStack(path:)` + `onTapGesture` |
| 30 | 条码无效时无任何提示音 | 现场不知道扫失败了 | 复用安卓的 error 提示音 + 重震动 |
| 31 | `AppConfig`/登录态散落在 `onAppear` | 冷启动偶发未登录 | 收敛到 `RootView.restoreSession()` |

---

## 四、新增的架构

```
Data/
  AppDatabase.swift        容器创建、破坏性降级、后台上下文、统一 commit
  ProductRepository.swift  条码索引查询 + LRU 缓存
  SheetRepository.swift    单据同步（归档旧单→写入新单，单次提交）+ 过期清理
  ScanRepository.swift     库位/明细 CRUD、提交、校准回填、级联删除
  ProductSyncEngine.swift  后台分页导入（1k/批、3w 换上下文）
```

对应安卓的 `AppDatabase / *Dao / *Repository`，ViewModel 不再直接碰 `ModelContext`。

### 关键指标（按 100 万条条码估算）

| 操作 | 修改前 | 修改后 |
|---|---|---|
| 扫一件货 | 读 100 万条 Product + 全部 ScanItem，主线程数秒~数十秒 | 2 次索引查询（通常缓存命中），毫秒级 |
| 服务器校准 700 行 | 700 次全表查询 | 2 次查询 + 1 次提交 |
| 条码全量导入 | 主线程上下文，内存持续上涨 | 后台上下文，1k 一批，内存平稳 |
| 删除库位 | 删掉所有库位的明细 | 只删自己的明细（已实测验证） |

---

## 五、上线前必读

1. **升级后首次启动会重建数据库。**
   因为主键从 `Int` 改成 `UUID`，属于不兼容结构变更。旧库里 `id` 全是 0、数据本身已经错乱，
   无法可靠迁移。**建议先把手上没上传完的盘点单上传完再更新 App。**

2. **验证记录**（已在 iPhone 17 模拟器实测）：
   ```
   sheets=2          重复单号已去重
   hit=测试货号B      条码索引查询正常
   miss=true         不存在的条码正确返回空
   first=1 second=1  两个库位各自独立，不再互相串扰
   calibrated=9001   服务器明细 ID 回填到正确库位
   remain=1 orphan=0 删除一个库位后另一个库位明细完好、无孤儿数据
   ```

3. **本机 `xcodebuild` 的一个环境问题**：
   这台机器的 `swift-plugin-server` 被 `sandbox-exec` 拦住，命令行直接 `xcodebuild` 会报
   `external macro implementation type 'SwiftDataMacros.PersistentModelMacro' could not be found`。
   Xcode 图形界面构建不受影响；命令行构建需附加：
   ```
   OTHER_SWIFT_FLAGS="-plugin-path /Applications/Xcode.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/usr/lib/swift/host/plugins"
   ```

4. **后续可选优化**（本次未做，避免改动面过大）：
   - 条码超过 50 万时，`products` 可以单独走一条纯 SQLite 表（只在扫码时按 barcode 查一条），
     首次全量导入还能再快 2~3 倍；
   - `applyRemoteIDs` 目前一次读出全部明细再按单据过滤，若单个单据明细超过 5 万条，
     可改为按库位分批查询；
   - 建议补一个 XCTest target，把「库位隔离」「重复扫码」「上传回执错行」三条固化下来。
