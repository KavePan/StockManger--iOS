import Foundation
import SwiftData
import os

struct SyncUiState: Equatable {
    var totalCount: Int64 = 0
    var imported: Int64 = 0
    var lastSyncTime: String = "从未同步"
    var percent: Int = 0
}

/// 条码资料同步页。
///
/// 原实现的三个硬伤：
/// 1. `startSyncProcess` 从不设置 `.syncing`，`finishSyncFlow` 也从不设置 `.success`，
///    所以进度条永远不出现、同步完也没有任何反馈；
/// 2. 在 `Task.detached` 里直接使用主线程的 `ModelContext` 并写 `@Published`（数据竞争）；
/// 3. 「全量同步」用裸 SQLite 删表（见 ProductSyncEngine 注释）。
@MainActor
final class SyncViewModel: ObservableObject {

    private static let logger = Logger(subsystem: "com.kave.stockmanager", category: "sync")

    @Published private(set) var uiState = SyncUiState()
    @Published private(set) var syncState: SyncState = .idle
    @Published private(set) var isRunning = false

    private var context: ModelContext?
    private let engine = ProductSyncEngine()

    func bind(context: ModelContext) {
        guard self.context == nil else { return }
        self.context = context
        loadInitialData()
    }

    func loadInitialData() {
        guard let context else { return }
        let count = Int64((try? context.fetchCount(FetchDescriptor<Product>())) ?? 0)
        let status = currentStatus()
        uiState = SyncUiState(
            totalCount: count,
            imported: 0,
            lastSyncTime: status?.lastSyncTime.isEmpty == false ? status!.lastSyncTime : "从未同步",
            percent: 0
        )
    }

    func startSyncProcess() {
        run(fullSync: false)
    }

    func startFullSyncProcess() {
        run(fullSync: true)
    }

    private func run(fullSync: Bool) {
        guard !isRunning else { return }
        isRunning = true
        syncState = .syncing
        uiState.imported = 0
        uiState.percent = 0

        let sinceDate = fullSync ? "20170101" : lastSyncDateParam()
        let appKey = AppConfig.appKey
        let secret = AppConfig.appSecret

        Task {
            do {
                let total = try await engine.sync(
                    sinceDate: sinceDate,
                    appKey: appKey,
                    secret: secret,
                    fullSync: fullSync
                ) { progress in
                    await MainActor.run {
                        self.uiState.imported = progress.imported
                        self.uiState.totalCount = max(progress.total, progress.imported)
                        self.uiState.percent = progress.percent
                    }
                }

                finishSync(total: total, fullSync: fullSync)
            } catch is CancellationError {
                syncState = .error("同步已取消")
                isRunning = false
            } catch {
                Self.logger.error("同步失败：\(error.localizedDescription, privacy: .public)")
                syncState = .error(error.localizedDescription)
                isRunning = false
                loadInitialData()
            }
        }
    }

    private func finishSync(total: Int64, fullSync: Bool) {
        guard let context else {
            isRunning = false
            return
        }

        let now = Date()
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        formatter.locale = Locale(identifier: "zh_CN")
        let timeText = formatter.string(from: now)

        let realCount = Int64((try? context.fetchCount(FetchDescriptor<Product>())) ?? 0)

        if let status = currentStatus() {
            status.totalCount = Int(realCount)
            status.lastSyncTime = timeText
            status.syncRemark = fullSync ? "全量同步完成" : "增量同步完成"
        } else {
            context.insert(SyncStatus(
                id: 1,
                totalCount: Int(realCount),
                lastSyncTime: timeText,
                syncRemark: fullSync ? "全量同步完成" : "增量同步完成"
            ))
        }
        try? context.commit("保存同步状态")

        uiState = SyncUiState(totalCount: realCount, imported: total, lastSyncTime: timeText, percent: 100)
        syncState = .success(fullSync ? "全量同步完成，共 \(realCount) 条" : "同步完成，共 \(realCount) 条")
        isRunning = false
    }

    private func currentStatus() -> SyncStatus? {
        guard let context else { return nil }
        let descriptor = FetchDescriptor<SyncStatus>(predicate: #Predicate { $0.id == 1 })
        return try? context.fetch(descriptor).first
    }

    /// 增量同步起点：上次同步日期，没有记录就从头拉
    private func lastSyncDateParam() -> String {
        guard let last = currentStatus()?.lastSyncTime, !last.isEmpty else {
            return "20170101"
        }
        let input = DateFormatter()
        input.dateFormat = "yyyy-MM-dd HH:mm:ss"
        input.locale = Locale(identifier: "zh_CN")
        guard let date = input.date(from: last) else { return "20170101" }

        let output = DateFormatter()
        output.dateFormat = "yyyyMMdd"
        output.locale = Locale(identifier: "zh_CN")
        return output.string(from: date)
    }
}
