import Foundation
import SwiftData

/// 盘点单据访问层。
///
/// 对齐安卓 `InventorySheetDao`：
/// - `markAllAsSubmitted()`：旧单据标记为「提交」，自动从列表隐身；
/// - `upsertAll()`：写入最新单据；
/// - 两步放在同一个 `save()` 里，等价于 Room 的 `@Transaction`；
/// - 定期清理 60 天前的已提交单据。
@MainActor
final class SheetRepository {

    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    func activeSheets() -> [InventorySheet] {
        let descriptor = FetchDescriptor<InventorySheet>(
            predicate: #Predicate { $0.status == "未提交" },
            sortBy: [SortDescriptor(\.date, order: .reverse), SortDescriptor(\.sheetNo, order: .reverse)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    /// 用服务器返回的 rows 覆盖本地单据：旧的标记提交、新的置为未提交。
    /// - Returns: 本次同步到的单据数量
    @discardableResult
    func syncSheets(rows: [[AnyCodable]]) throws -> Int {
        guard !rows.isEmpty else { return 0 }

        // 1. 一次读出全部单据（单据量很小，几十到几百条），建立 sheetNo → 对象索引
        let existing = (try? context.fetch(FetchDescriptor<InventorySheet>())) ?? []
        var index: [String: InventorySheet] = [:]
        index.reserveCapacity(existing.count)
        for sheet in existing {
            sheet.status = "提交"
            index[sheet.sheetNo] = sheet
        }

        // 2. 逐行写入。同一批里出现重复单号时复用同一对象，
        //    避免 @Attribute(.unique) 冲突导致整批 save 失败。
        var created: [String: InventorySheet] = [:]
        var createdOrder: [String] = []
        var syncedCount = Set<String>()

        for row in rows {
            let sheetNo = row.first?.stringValue ?? ""
            guard !sheetNo.isEmpty else { continue }
            syncedCount.insert(sheetNo)

            let rawDate = row.count > 1 ? row[1].value : nil
            let cleanDate = SheetRepository.parseRawDate(rawDate)
            let type = row.count > 2 ? row[2].stringValue : ""
            let storeName = row.count > 3 ? row[3].stringValue : ""
            let formattedDate = SheetRepository.formatBillDate(cleanDate)
            let now = Date().timeIntervalSince1970

            if let existing = index[sheetNo] {
                // 已存在：复用对象，只刷新字段（等价 Room 的 REPLACE upsert）
                existing.type = type
                existing.date = formattedDate
                existing.storeName = storeName
                existing.status = "未提交"
                existing.updateTime = now
                continue
            }

            if let pending = created[sheetNo] {
                pending.type = type
                pending.date = formattedDate
                pending.storeName = storeName
                pending.updateTime = now
                continue
            }

            let newSheet = InventorySheet(
                sheetNo: sheetNo,
                type: type,
                date: formattedDate,
                storeName: storeName,
                status: "未提交",
                updateTime: now
            )
            created[sheetNo] = newSheet
            createdOrder.append(sheetNo)
        }

        for sheetNo in createdOrder {
            guard let sheet = created[sheetNo] else { continue }
            context.insert(sheet)
        }

        try context.commit("保存盘点单据")
        return syncedCount.count
    }

    /// 清理 60 天前已提交的单据
    @discardableResult
    func cleanupExpired(days: Int = 60) throws -> Int {
        let deadline = Date().timeIntervalSince1970 - Double(days) * 86_400
        let descriptor = FetchDescriptor<InventorySheet>(
            predicate: #Predicate { $0.status == "提交" && $0.updateTime < deadline }
        )
        let expired = (try? context.fetch(descriptor)) ?? []
        guard !expired.isEmpty else { return 0 }

        for sheet in expired { context.delete(sheet) }

        // 单据删了，其下的库位与明细也要跟着删（SwiftData 没有 CASCADE，手动处理）
        for sheet in expired {
            let sheetNo = sheet.sheetNo
            let locations = (try? context.fetch(
                FetchDescriptor<InventoryLocation>(predicate: #Predicate { $0.sheetNo == sheetNo })
            )) ?? []
            for location in locations {
                let id = location.locationId
                let scans = (try? context.fetch(
                    FetchDescriptor<ScanItem>(predicate: #Predicate { $0.locationId == id })
                )) ?? []
                for scan in scans { context.delete(scan) }
                context.delete(location)
            }
        }

        try context.commit("清理过期单据")
        return expired.count
    }

    // MARK: - 日期解析（与安卓 parseRawDate / formatBillDate 一致）

    static func parseRawDate(_ raw: Any?) -> String {
        guard let raw else { return "" }
        if let number = raw as? NSNumber {
            return String(number.int64Value)
        }
        if let string = raw as? String {
            if string.uppercased().contains("E"), let double = Double(string) {
                return String(Int64(double))
            }
            return string
        }
        return String(describing: raw)
    }

    static func formatBillDate(_ rawDate: String) -> String {
        guard rawDate.count == 8 else { return rawDate }
        let year = rawDate.prefix(4)
        let month = rawDate.dropFirst(4).prefix(2)
        let day = rawDate.suffix(2)
        return "\(year)-\(month)-\(day)"
    }
}
