import SwiftData
import Foundation

/// 扫码明细。
///
/// 与安卓 `ScanItem` 的差异（关键修复）：
/// 1. 安卓用 Room 的 `autoGenerate = true` 生成主键，但 SwiftData 的 Int 字段**不会自增**，
///    原版 iOS 代码里所有 ScanItem / InventoryLocation 的 id 恒为 0，
///    导致不同库位的扫描记录全部混在一行、删一个库位会把所有明细删掉。
///    这里改用 UUID 作为库位主键，彻底消除 id 冲突。
/// 2. `scanKey` 是复合唯一键 `locationId|barcode`，带 `@Attribute(.unique)` 后会生成唯一索引，
///    查询走索引，不再需要把整张表读进内存。
@Model
final class ScanItem {
    /// 复合唯一键：`locationId|barcode`，同时作为查询索引。
    @Attribute(.unique) var scanKey: String
    /// 所属库位（InventoryLocation.locationId）
    var locationId: UUID
    var itemCode: String
    var barcode: String
    var size: String
    /// 已提交数量
    var scannedQty: Int
    /// 本次待提交数量
    var pendingQty: Int
    /// 伯俊服务器上的明细 ID，> 0 表示已存在，需要走 ObjectModify
    var burgeonID: Int64
    var isError: Bool
    /// 首次扫码时间，用于稳定排序（替代原来不可靠的 id）
    var createdAt: Double
    /// 最后一次扫码时间
    var lastScanAt: Double

    init(locationId: UUID,
         itemCode: String = "",
         barcode: String,
         size: String = "",
         scannedQty: Int = 0,
         pendingQty: Int = 1,
         burgeonID: Int64 = -1,
         isError: Bool = false,
         createdAt: Double = Date().timeIntervalSince1970,
         lastScanAt: Double = Date().timeIntervalSince1970) {
        self.scanKey = ScanItem.makeKey(locationId: locationId, barcode: barcode)
        self.locationId = locationId
        self.itemCode = itemCode
        self.barcode = barcode
        self.size = size
        self.scannedQty = scannedQty
        self.pendingQty = pendingQty
        self.burgeonID = burgeonID
        self.isError = isError
        self.createdAt = createdAt
        self.lastScanAt = lastScanAt
    }

    static func makeKey(locationId: UUID, barcode: String) -> String {
        "\(locationId.uuidString)|\(barcode)"
    }

    var totalQty: Int { scannedQty + pendingQty }
}
