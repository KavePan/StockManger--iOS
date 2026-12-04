import SwiftData
import Foundation

/// 盘点库位（货架）。
///
/// 关键修复：原版用 `var id: Int = 0`，而 SwiftData 不像 Room 那样自动自增，
/// 所有库位的 id 都是 0 —— 扫码记录互相覆盖、删除一个库位会连带删掉全部明细。
/// 改用 UUID 主键（`locationId`），由 SwiftData 生成，天然唯一。
@Model
final class InventoryLocation {
    @Attribute(.unique) var locationId: UUID
    var name: String
    var sheetNo: String
    var isUploaded: Bool
    var lastScanTime: Double
    var hasPending: Bool
    /// "0" 未开始 / "1" 盘点中 / "2" 已提交待上传
    var status: String
    var isError: Bool

    init(locationId: UUID = UUID(),
         name: String,
         sheetNo: String,
         isUploaded: Bool = false,
         lastScanTime: Double = Date().timeIntervalSince1970,
         hasPending: Bool = false,
         status: String = "0",
         isError: Bool = false) {
        self.locationId = locationId
        self.name = name
        self.sheetNo = sheetNo
        self.isUploaded = isUploaded
        self.lastScanTime = lastScanTime
        self.hasPending = hasPending
        self.status = status
        self.isError = isError
    }
}
