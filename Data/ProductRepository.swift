import Foundation
import SwiftData

/// 条码基础资料（脱离 SwiftData 模型的轻量结构，便于缓存与跨线程传递）
struct ProductInfo: Equatable {
    let barcode: String
    let name: String
    let size: String
    let category: String

    var displayName: String { name.isEmpty ? barcode : name }
}

/// 条码资料访问层。
///
/// 性能对比（百万级 products 表）：
/// - 原实现：每次扫码 `FetchDescriptor<Product>()` 无条件全表读取 → 100 万条对象实例化，主线程卡死数秒到数十秒；
/// - 现实现：`WHERE barcode = ? LIMIT 1` 走唯一索引 + 进程内 LRU 缓存，正常命中路径为微秒级。
@MainActor
final class ProductRepository {

    private let context: ModelContext

    // 扫码通常是「同一款连续扫很多次」，用小型 LRU 缓存进一步省掉数据库往返
    private var cache: [String: ProductInfo] = [:]
    private var cacheOrder: [String] = []
    private let cacheLimit = 500

    init(context: ModelContext) {
        self.context = context
    }

    /// 按条码取单条资料（索引查询）
    func product(barcode: String) -> ProductInfo? {
        if let hit = cache[barcode] { return hit }

        let code = barcode
        var descriptor = FetchDescriptor<Product>(
            predicate: #Predicate { $0.barcode == code }
        )
        descriptor.fetchLimit = 1

        guard let stored = try? context.fetch(descriptor).first else { return nil }

        let info = ProductInfo(
            barcode: stored.barcode,
            name: stored.name,
            size: stored.size,
            category: stored.category
        )
        remember(info)
        return info
    }

    func totalCount() -> Int {
        (try? context.fetchCount(FetchDescriptor<Product>())) ?? 0
    }

    /// 同步完成后必须调用，否则会命中旧条码
    func invalidateCache() {
        cache.removeAll(keepingCapacity: true)
        cacheOrder.removeAll(keepingCapacity: true)
    }

    /// 全量同步前清空条码表（只清 products，绝不动盘点明细）
    func deleteAll() throws {
        try context.delete(model: Product.self)
        try context.commit("清空条码库")
        invalidateCache()
    }

    private func remember(_ info: ProductInfo) {
        if cache[info.barcode] == nil {
            cacheOrder.append(info.barcode)
            if cacheOrder.count > cacheLimit {
                let evicted = cacheOrder.removeFirst()
                cache.removeValue(forKey: evicted)
            }
        }
        cache[info.barcode] = info
    }
}
