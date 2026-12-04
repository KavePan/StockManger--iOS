import Foundation
import SwiftData
import os

/// 库位列表 + 单/批量上传。
@MainActor
final class LocationViewModel: ObservableObject {

    private static let logger = Logger(subsystem: "com.kave.stockmanager", category: "upload")

    @Published private(set) var locations: [InventoryLocation] = []
    @Published private(set) var toast: String = ""
    @Published private(set) var isProcessing: Bool = false
    /// 上传进度文案（单独放，避免整表 reload 冲掉提示）
    @Published private(set) var progressText: String = ""

    private var repository: ScanRepository?
    private var sheetNo: String = ""

    // MARK: - 绑定

    func bind(context: ModelContext, sheetNo: String) {
        guard repository == nil else { return }
        self.sheetNo = sheetNo
        self.repository = ScanRepository(context: context)
        reload()
    }

    func reload() {
        locations = repository?.locations(sheetNo: sheetNo) ?? []
    }

    func location(id: UUID) -> InventoryLocation? {
        locations.first { $0.locationId == id }
    }

    func clearToast() {
        toast = ""
    }

    // MARK: - 库位增删改

    func addLocation(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let repository else { return }

        do {
            let location = try repository.addLocation(name: trimmed, sheetNo: sheetNo)
            reload()
            // 新增后直接把 ID 交给界面，由界面决定是否跳转扫码页
            NotificationCenter.default.post(name: .addLocationSuccess, object: location.locationId)
        } catch {
            toast = error.localizedDescription
        }
    }

    func deleteLocation(id: UUID) {
        guard let repository else { return }
        do {
            try repository.deleteLocation(id: id)
            reload()
            toast = "库位已删除"
        } catch {
            toast = error.localizedDescription
        }
    }

    func resetStatus(id: UUID) {
        guard let repository else { return }
        do {
            try repository.updateLocation(id: id, isUploaded: false, isError: false)
            reload()
        } catch {
            toast = error.localizedDescription
        }
    }

    /// 保存：待提交数量并入已扫数量，库位变为「待上传」
    func save(id: UUID) {
        guard let repository else { return }
        do {
            try repository.submit(locationId: id)
            reload()
            toast = "已提交，等待上传"
        } catch {
            toast = error.localizedDescription
        }
    }

    // MARK: - 上传

    func upload(id: UUID) {
        guard !isProcessing else {
            toast = "正在处理中，请稍后..."
            return
        }
        guard let repository, let location = repository.location(id: id) else { return }

        isProcessing = true
        progressText = "正在校准货架数据..."

        Task {
            defer {
                isProcessing = false
                progressText = ""
            }

            do {
                // 1. 先校准：把服务器上该货架已有的明细 ID 回填到本地
                try await calibrate(shelfNo: location.name)

                // 2. 校准之后再取待上传明细（此时 burgeonID 才是最新的）
                let items = repository.pendingItems(locationId: id)
                guard !items.isEmpty else {
                    toast = "货架数据为空"
                    return
                }

                // 3. 组装并发送
                let result = try await send(items: items, shelfName: location.name)
                try repository.flush("保存上传结果")

                if result.success == items.count {
                    try repository.updateLocation(id: id, isUploaded: true, isError: false)
                    toast = "货架同步成功"
                } else {
                    try repository.updateLocation(id: id, isUploaded: false, isError: true)
                    toast = "部分上传失败（成功 \(result.success)/\(items.count)）"
                }
                reload()
            } catch {
                toast = "上传失败：\(error.localizedDescription)"
                reload()
            }
        }
    }

    func batchUpload() {
        guard !isProcessing else {
            toast = "正在处理中，请勿重复点击"
            return
        }
        guard let repository else { return }

        isProcessing = true
        progressText = "正在校准服务器数据..."

        Task {
            defer {
                isProcessing = false
                progressText = ""
            }

            do {
                // 1. 全局校准一次（与安卓一致）
                try await calibrate(shelfNo: nil)

                let pending = repository.locations(sheetNo: sheetNo)
                    .filter { $0.status == "2" && !$0.isUploaded }

                guard !pending.isEmpty else {
                    toast = "未发现待上传的货架记录"
                    return
                }

                var succeeded = 0
                var failed = 0
                var empty = 0

                for (index, location) in pending.enumerated() {
                    try Task.checkCancellation()
                    progressText = "正在同步：\(location.name) (\(index + 1)/\(pending.count))"

                    let items = repository.pendingItems(locationId: location.locationId)
                    guard !items.isEmpty else {
                        // 没有明细也要标记完成，否则会一直卡在待上传
                        try repository.updateLocation(id: location.locationId, isUploaded: true, isError: false)
                        empty += 1
                        continue
                    }

                    do {
                        let result = try await send(items: items, shelfName: location.name)
                        try repository.flush("保存上传结果")

                        if result.success == items.count {
                            try repository.updateLocation(id: location.locationId, isUploaded: true, isError: false)
                            succeeded += 1
                        } else {
                            try repository.updateLocation(id: location.locationId, isUploaded: false, isError: true)
                            failed += 1
                        }
                    } catch {
                        Self.logger.error("库位 \(location.name, privacy: .public) 上传失败：\(error.localizedDescription, privacy: .public)")
                        try repository.updateLocation(id: location.locationId, isUploaded: false, isError: true)
                        failed += 1
                    }
                }

                reload()

                if succeeded + failed == 0 {
                    toast = "操作完成：所选库位无扫描明细"
                } else {
                    var summary = "批量同步完成：成功 \(succeeded)"
                    if failed > 0 { summary += "，失败 \(failed)" }
                    if empty > 0 { summary += "，跳过 \(empty)（无明细）" }
                    toast = summary
                }
            } catch {
                toast = "同步失败：\(error.localizedDescription)"
                reload()
            }
        }
    }

    // MARK: - 私有

    /// 组装报文并发送，返回成功的明细条数
    private func send(items: [ScanItem], shelfName: String) async throws -> (success: Int, total: Int) {
        var payload: [EncodableBox] = []
        var mapping: [String: ScanItem] = [:]
        payload.reserveCapacity(items.count)
        mapping.reserveCapacity(items.count)

        for item in items {
            let prefix = item.burgeonID > 0 ? "MOD" : "CRE"
            let tempId = APIClient.makeTransactionId(prefix: prefix)

            if item.burgeonID > 0 {
                payload.append(EncodableBox(ObjectModifyTransaction(
                    id: tempId,
                    burgeonId: item.burgeonID,
                    qty: item.scannedQty
                )))
            } else {
                payload.append(EncodableBox(ObjectCreateTransaction(
                    transactionId: tempId,
                    docno: sheetNo,
                    barcode: item.barcode,
                    shelfNo: shelfName,
                    qty: item.scannedQty
                )))
            }
            // 直接映射到对象本身。原实现映射到 item.id，而 id 恒为 0，
            // 导致所有回执都落到第一条明细上（错标红/错标绿）。
            mapping[tempId] = item
        }

        let responses = try await APIClient.shared.execute(
            transactions: payload,
            appKey: AppConfig.appKey,
            secret: AppConfig.appSecret
        )

        var success = 0
        var matched = Set<String>()
        for response in responses {
            guard let tempId = response.id, let item = mapping[tempId] else { continue }
            matched.insert(tempId)
            if response.isOK {
                item.isError = false
                success += 1
            } else {
                item.isError = true
                Self.logger.error("明细 \(item.barcode, privacy: .public) 上传失败：\(response.message ?? "-", privacy: .public)")
            }
        }

        // 服务端没回执的明细也算失败，不能当成功
        for (tempId, item) in mapping where !matched.contains(tempId) {
            item.isError = true
        }

        return (success, items.count)
    }

    /// 校准：查询服务器上该单据（可限定货架）已有的明细，回填本地 burgeonID
    private func calibrate(shelfNo: String?) async throws {
        var params: [String: AnyCodable]
        if let shelfNo, !shelfNo.isEmpty {
            params = [
                "combine": AnyCodable("and"),
                "expr1": AnyCodable([
                    "column": AnyCodable("M_INVENTORY_ID;DOCNO"),
                    "condition": AnyCodable(sheetNo)
                ]),
                "expr2": AnyCodable([
                    "column": AnyCodable("SHELFNO"),
                    "condition": AnyCodable(shelfNo)
                ])
            ]
        } else {
            params = [
                "column": AnyCodable("M_INVENTORY_ID;DOCNO"),
                "condition": AnyCodable(sheetNo)
            ]
        }

        let param = QueryParam(
            table: "M_INVENTORY_SHELFITEM",
            columns: ["ID", "M_PRODUCTALIAS_ID;NO", "SHELFNO", "QTY", "M_INVENTORY_ID;DOCNO"],
            start: 0,
            range: 9999,
            params: params,
            count: true
        )

        let response = try await APIClient.shared.query(
            param,
            appKey: AppConfig.appKey,
            secret: AppConfig.appSecret,
            timeout: 120
        )

        guard response.isOK else {
            throw APIError.business("校准失败：\(response.message ?? "code \(response.code)")")
        }

        try repository?.applyRemoteIDs(rows: response.rows ?? [], sheetNo: sheetNo)
    }
}

extension Notification.Name {
    static let addLocationSuccess = Notification.Name("addLocationSuccess")
}
