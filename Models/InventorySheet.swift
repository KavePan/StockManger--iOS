import SwiftData
import Foundation

@Model
final class InventorySheet {
    @Attribute(.unique) var sheetNo: String
    var type: String
    var date: String
    var storeName: String
    var status: String
    var updateTime: Double

    init(sheetNo: String, type: String = "", date: String = "", storeName: String = "", status: String = "未提交", updateTime: Double = Date().timeIntervalSince1970) {
        self.sheetNo = sheetNo
        self.type = type
        self.date = date
        self.storeName = storeName
        self.status = status
        self.updateTime = updateTime
    }
}
