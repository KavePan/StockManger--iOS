import Foundation
import SwiftData
import os

/// 数据库入口：容器创建、后台上下文、破坏性降级。
///
/// 对齐安卓 `AppDatabase` 的两点做法：
/// - `setJournalMode(WRITE_AHEAD_LOGGING)`：SwiftData/CoreData 默认即 WAL，无需额外配置；
/// - `fallbackToDestructiveMigration()`：模型结构变化打不开库时删库重建，而不是 `fatalError` 崩溃。
enum AppDatabase {

    private static let logger = Logger(subsystem: "com.kave.stockmanager", category: "db")

    static let schema = Schema([
        Product.self,
        SyncStatus.self,
        InventorySheet.self,
        InventoryLocation.self,
        ScanItem.self
    ])

    static let container: ModelContainer = makeContainer()

    private static func makeContainer() -> ModelContainer {
        let configuration = ModelConfiguration("StockManager", schema: schema)
        do {
            return try ModelContainer(for: schema, configurations: [configuration])
        } catch {
            logger.error("打开数据库失败，执行破坏性重建：\(error.localizedDescription, privacy: .public)")
            removeStoreFiles(at: configuration.url)
            do {
                return try ModelContainer(for: schema, configurations: [configuration])
            } catch {
                // 走到这里说明磁盘空间/权限有问题，只能终止，但要留下明确原因
                fatalError("无法创建本地数据库: \(error)")
            }
        }
    }

    private static func removeStoreFiles(at url: URL) {
        let fm = FileManager.default
        for suffix in ["", "-shm", "-wal"] {
            let target = URL(fileURLWithPath: url.path + suffix)
            try? fm.removeItem(at: target)
        }
    }

    /// 后台写入上下文（导入条码、批量校准等），必须只在创建它的任务里使用。
    static func makeBackgroundContext() -> ModelContext {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        return context
    }
}

extension ModelContext {
    /// 统一提交：失败时抛出，不再用 `try?` 静默吞掉（吞掉会导致「界面显示成功、数据其实没落库」）。
    func commit(_ action: String) throws {
        guard hasChanges else { return }
        do {
            try save()
        } catch {
            rollback()
            throw StoreError.saveFailed(action: action, underlying: error.localizedDescription)
        }
    }
}

enum StoreError: LocalizedError {
    case saveFailed(action: String, underlying: String)
    case notFound(String)

    var errorDescription: String? {
        switch self {
        case let .saveFailed(action, underlying):
            return "\(action)失败：\(underlying)"
        case let .notFound(what):
            return "\(what)不存在，可能已被删除"
        }
    }
}
