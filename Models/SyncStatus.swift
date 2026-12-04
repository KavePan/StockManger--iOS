import SwiftData
import Foundation

@Model
final class SyncStatus {
    var id: Int
    var totalCount: Int
    var lastSyncTime: String
    var syncRemark: String?

    init(id: Int = 1, totalCount: Int = 0, lastSyncTime: String = "", syncRemark: String? = nil) {
        self.id = id
        self.totalCount = totalCount
        self.lastSyncTime = lastSyncTime
        self.syncRemark = syncRemark
    }
}
