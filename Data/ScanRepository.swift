import Foundation
import SwiftData
import os

/// 库位 + 扫码明细访问层。
///
/// 这一层是性能改造的核心：原版 ViewModel 里到处是
/// `try modelContext.fetch(FetchDescriptor<ScanItem>())` 然后 `first(where:)`，
/// 每次扫码 / 每次校准都把所有明细读进内存（校准场景还是「行数 × 全表」的 N² 复杂度）。
/// 这里全部换成带谓词 + `fetchLimit` 的索引查询，并把多次写合并成一次 save。
@MainActor
final class ScanRepository {

    private static let logger = Logger(subsystem: "com.kave.stockmanager", category: "scan")

    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    // MARK: - 库位

    func locations(sheetNo: String) -> [InventoryLocation] {
        let descriptor = FetchDescriptor<InventoryLocation>(
            predicate: #Predicate { $0.sheetNo == sheetNo },
            sortBy: [SortDescriptor(\.lastScanTime, order: .reverse)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    func location(id: UUID) -> InventoryLocation? {
        let target = id
        var descriptor = FetchDescriptor<InventoryLocation>(
            predicate: #Predicate { $0.locationId == target }
        )
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    @discardableResult
    func addLocation(name: String, sheetNo: String) throws -> InventoryLocation {
        let location = InventoryLocation(name: name, sheetNo: sheetNo)
        context.insert(location)
        try context.commit("新增库位")
        return location
    }

    /// 删除库位：先删该库位下的明细，再删库位，一次提交
    func deleteLocation(id: UUID) throws {
        let target = id
        let scans = (try? context.fetch(
            FetchDescriptor<ScanItem>(predicate: #Predicate { $0.locationId == target })
        )) ?? []
        for scan in scans { context.delete(scan) }

        if let location = try location(id: id) {
            context.delete(location)
        }
        try context.commit("删除库位")
    }

    /// 统一更新库位状态；传 nil 的字段保持不变
    func updateLocation(id: UUID,
                        hasPending: Bool? = nil,
                        status: String? = nil,
                        isUploaded: Bool? = nil,
                        isError: Bool? = nil,
                        touch: Bool = false) throws {
        guard let location = try location(id: id) else { return }
        if let hasPending { location.hasPending = hasPending }
        if let status { location.status = status }
        if let isUploaded { location.isUploaded = isUploaded }
        if let isError { location.isError = isError }
        if touch { location.lastScanTime = Date().timeIntervalSince1970 }
        try context.commit("更新库位状态")
    }

    // MARK: - 扫码明细

    func items(locationId: UUID) -> [ScanItem] {
        let target = locationId
        let descriptor = FetchDescriptor<ScanItem>(
            predicate: #Predicate { $0.locationId == target },
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    /// 待上传明细：已扫过或本次有数量
    func pendingItems(locationId: UUID) -> [ScanItem] {
        let target = locationId
        let descriptor = FetchDescriptor<ScanItem>(
            predicate: #Predicate { $0.locationId == target && ($0.pendingQty > 0 || $0.scannedQty > 0) },
            sortBy: [SortDescriptor(\.createdAt, order: .forward)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    private func item(locationId: UUID, barcode: String) -> ScanItem? {
        let key = ScanItem.makeKey(locationId: locationId, barcode: barcode)
        var descriptor = FetchDescriptor<ScanItem>(
            predicate: #Predicate { $0.scanKey == key }
        )
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    /// 扫码入库（等价安卓 `ScanRepository.handleBarcodeDetected`）
    /// - Returns: 更新后的明细；条码不在资料库时返回 nil
    @discardableResult
    func handleScan(barcode: String, locationId: UUID, product: ProductInfo) throws -> ScanItem? {
        let now = Date().timeIntervalSince1970

        if let existing = item(locationId: locationId, barcode: barcode) {
            existing.pendingQty += 1
            existing.lastScanAt = now
            try context.commit("累加扫码数量")
            return existing
        }

        let scan = ScanItem(
            locationId: locationId,
            itemCode: product.displayName,
            barcode: barcode,
            size: product.size,
            scannedQty: 0,
            pendingQty: 1,
            burgeonID: -1,
            createdAt: now,
            lastScanAt: now
        )
        context.insert(scan)
        try context.commit("写入扫码记录")
        return scan
    }

    /// 提交：本次数量并入已扫数量，库位置为「待上传」
    func submit(locationId: UUID) throws {
        let target = locationId
        let descriptor = FetchDescriptor<ScanItem>(
            predicate: #Predicate { $0.locationId == target && $0.pendingQty > 0 }
        )
        let dirty = (try? context.fetch(descriptor)) ?? []
        guard !dirty.isEmpty else { throw StoreError.notFound("待提交记录") }

        for scan in dirty {
            scan.scannedQty += scan.pendingQty
            scan.pendingQty = 0
        }

        if let location = try self.location(id: locationId) {
            location.hasPending = false
            location.status = "2"
            location.isUploaded = false   // 与安卓一致：提交后必须回到「待上传」
            location.isError = false
            location.lastScanTime = Date().timeIntervalSince1970
        }
        try context.commit("提交盘点数量")
    }

    /// 清空本库位的待提交数量（只影响当前库位，不会波及其他货架）
    func resetPending(locationId: UUID) throws {
        let target = locationId
        let descriptor = FetchDescriptor<ScanItem>(
            predicate: #Predicate { $0.locationId == target && $0.pendingQty > 0 }
        )
        for scan in (try? context.fetch(descriptor)) ?? [] {
            scan.pendingQty = 0
        }
        try context.commit("清空待提交数量")
    }

    func updateQty(item: ScanItem, scannedQty: Int, pendingQty: Int) throws {
        item.scannedQty = max(0, scannedQty)
        item.pendingQty = max(0, pendingQty)
        item.lastScanAt = Date().timeIntervalSince1970
        try context.commit("修改数量")
    }

    func delete(item: ScanItem) throws {
        context.delete(item)
        try context.commit("删除扫码记录")
    }

    /// 上传结果回填（只改内存，由调用方统一 save，避免每条一次磁盘写）
    func setError(_ isError: Bool, for item: ScanItem) {
        item.isError = isError
    }

    /// 把内存中累积的修改一次性落库
    func flush(_ action: String) throws {
        try context.commit(action)
    }

    // MARK: - 服务器校准

    /// 把服务器上已有的盘点明细 ID 回填到本地。
    ///
    /// 原实现的问题：
    /// - 每处理一行都 `fetch(FetchDescriptor<ScanItem>())` 读全部明细 → 700 行 = 700 次全表查询；
    /// - `Dictionary(uniqueKeysWithValues:)` 遇到同名库位直接崩溃。
    /// 现在：一次查出本单所有库位、一次查出相关明细，内存里建索引后统一回填。
    func applyRemoteIDs(rows: [[AnyCodable]], sheetNo: String) throws {
        guard !rows.isEmpty else { return }

        let locations = self.locations(sheetNo: sheetNo)
        guard !locations.isEmpty else { return }

        // 库位名 → 库位 ID（同名时后者覆盖，不崩溃）
        var locationIdByName: [String: UUID] = [:]
        locationIdByName.reserveCapacity(locations.count)
        for location in locations {
            locationIdByName[location.name] = location.locationId
        }

        let sheetLocationIds = Set(locations.map(\.locationId))
        let allScans = (try? context.fetch(FetchDescriptor<ScanItem>())) ?? []

        var scanByKey: [String: ScanItem] = [:]
        scanByKey.reserveCapacity(allScans.count)
        for scan in allScans where sheetLocationIds.contains(scan.locationId) {
            scanByKey[scan.scanKey] = scan
        }

        var updated = 0
        for row in rows {
            guard row.count >= 3,
                  let locationId = locationIdByName[row[2].stringValue] else { continue }

            let serverId = row[0].int64Value
            let barcode = row[1].stringValue
            guard serverId > 0, !barcode.isEmpty else { continue }

            let key = ScanItem.makeKey(locationId: locationId, barcode: barcode)
            if let scan = scanByKey[key] {
                scan.burgeonID = serverId
                updated += 1
            }
        }

        if updated > 0 {
            try context.commit("回填服务器明细 ID")
        }
        Self.logger.log("校准完成：服务器 \(rows.count) 行，命中本地 \(updated) 条")
    }
}
