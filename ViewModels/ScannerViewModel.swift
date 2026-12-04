import Foundation
import SwiftData
import os

/// 单个库位的扫码作业。
///
/// 性能对比（原实现 → 现实现）：
/// - 校验条码：`fetch(所有 product)` 遍历 → `WHERE barcode = ? LIMIT 1` + LRU 缓存；
/// - 查重：`fetch(所有 scanItem)` 遍历 → `WHERE scanKey = ? LIMIT 1`（唯一索引）；
/// - 每次扫码只落一次盘，不再每条记录一次 `save()`。
@MainActor
final class ScannerViewModel: ObservableObject {

    private static let logger = Logger(subsystem: "com.kave.stockmanager", category: "scanner")

    @Published private(set) var scanItems: [ScanItem] = []
    @Published private(set) var totalScanned: Int = 0
    @Published private(set) var totalPending: Int = 0
    @Published private(set) var locationName: String = ""

    @Published private(set) var toast: String = ""
    /// 递增计数，界面据此播放「扫码失败」提示音
    @Published private(set) var errorTick: Int = 0
    /// 递增计数，界面据此播放「扫码成功」提示音
    @Published private(set) var successTick: Int = 0

    private var scanRepository: ScanRepository?
    private var productRepository: ProductRepository?
    private var locationId: UUID?

    // MARK: - 绑定

    func bind(context: ModelContext, locationId: UUID) {
        guard self.locationId != locationId else { return }
        self.locationId = locationId

        let scans = ScanRepository(context: context)
        let products = ProductRepository(context: context)
        scanRepository = scans
        productRepository = products

        locationName = scans.location(id: locationId)?.name ?? ""
        reload()
    }

    func reload() {
        guard let scanRepository, let locationId else { return }
        // 最后扫的那条置顶，其余按首次扫码时间倒序
        let items = scanRepository.items(locationId: locationId)
        scanItems = items
        totalScanned = items.reduce(0) { $0 + $1.scannedQty }
        totalPending = items.reduce(0) { $0 + $1.pendingQty }
    }

    // MARK: - 扫码

    func handleScan(_ rawCode: String, autoSubmit: Bool = false) {
        let barcode = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !barcode.isEmpty else { return }
        guard let scanRepository, let productRepository, let locationId else { return }

        // 1. 条码资料校验（索引查询 + 缓存）
        guard let product = productRepository.product(barcode: barcode) else {
            toast = "条码不存在：\(barcode)"
            errorTick += 1
            return
        }

        // 2. 写入/累加明细
        do {
            try scanRepository.handleScan(barcode: barcode, locationId: locationId, product: product)

            // 3. 库位状态改为「盘点中」（只在需要时写）
            if let location = scanRepository.location(id: locationId),
               location.status != "1" || !location.hasPending {
                try scanRepository.updateLocation(
                    id: locationId,
                    hasPending: true,
                    status: "1",
                    isUploaded: false,
                    isError: false,
                    touch: true
                )
            } else {
                try scanRepository.updateLocation(id: locationId, touch: true)
            }

            successTick += 1
            reload()
        } catch {
            toast = error.localizedDescription
            errorTick += 1
        }
    }

    // MARK: - 提交 / 重置

    func submitAll() {
        guard let scanRepository, let locationId else { return }
        guard totalPending > 0 else {
            toast = "没有待提交的记录"
            return
        }

        do {
            try scanRepository.submit(locationId: locationId)
            reload()
            toast = "提交成功"
        } catch {
            toast = error.localizedDescription
        }
    }

    func resetPending() {
        guard let scanRepository, let locationId else { return }
        do {
            try scanRepository.resetPending(locationId: locationId)
            reload()
            toast = "已清空待提交数量"
        } catch {
            toast = error.localizedDescription
        }
    }

    func updateQty(item: ScanItem, scannedQty: Int, pendingQty: Int) {
        guard let scanRepository, let locationId else { return }
        do {
            try scanRepository.updateQty(item: item, scannedQty: scannedQty, pendingQty: pendingQty)
            try scanRepository.updateLocation(id: locationId, hasPending: true, status: "1", isUploaded: false)
            reload()
            toast = "数量已更新"
        } catch {
            toast = error.localizedDescription
        }
    }

    func delete(item: ScanItem) {
        guard let scanRepository else { return }
        do {
            try scanRepository.delete(item: item)
            reload()
        } catch {
            toast = error.localizedDescription
        }
    }

    func clearToast() {
        toast = ""
    }
}
