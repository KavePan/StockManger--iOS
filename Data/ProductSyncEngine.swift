import Foundation
import SwiftData
import os

struct SyncProgress: Sendable, Equatable {
    var imported: Int64
    var total: Int64
    var percent: Int {
        guard total > 0 else { return 0 }
        return min(100, Int(Double(imported) / Double(total) * 100))
    }
}

enum ProductSyncError: LocalizedError {
    case queryFailed(String)
    case unexpectedResponse

    var errorDescription: String? {
        switch self {
        case .queryFailed(let message): return "条码资料查询失败：\(message)"
        case .unexpectedResponse: return "条码资料返回格式异常"
        }
    }
}

/// 条码资料同步引擎（后台执行，不占用主线程）。
///
/// 相对原实现的改动：
/// 1. 原版在 `Task.detached` 里直接用主线程的 `ModelContext`，并让 `@Published` 属性跨线程读写；
///    这里每个任务内新建独立的后台 `ModelContext`，主线程只接收进度回调。
/// 2. 原版每 1 万条调一次 `save()`，且所有对象一直挂在同一个上下文里，百万级会持续涨内存。
///    这里每 1000 条落库一次，每 3 万条换一个新上下文，内存占用是平稳的。
/// 3. 原版「全量同步」是拿裸 SQLite 打开 `*.sqlite` 文件删表——SwiftData 的库文件叫 `default.store`，
///    这个循环根本匹配不到文件（等于没清）；而真匹配到又会绕过 SwiftData 破坏 WAL。
///    这里改用 `context.delete(model:)` 批量删除，且只删条码表，绝不动盘点明细。
struct ProductSyncEngine {

    private static let logger = Logger(subsystem: "com.kave.stockmanager", category: "sync")

    private let container: ModelContainer
    private let pageSize: Int64 = 10_000
    private let saveChunkSize = 1_000
    private let contextRecycleRowCount = 30_000

    init(container: ModelContainer = AppDatabase.container) {
        self.container = container
    }

    /// 拉取条码资料并入库
    /// - Parameters:
    ///   - sinceDate: `yyyyMMdd` 格式的起始日期（增量同步用上次同步日，全量用 20170101）
    ///   - fullSync: 是否在入库前清空条码表
    ///   - progress: 进度回调（在主线程之外的任意线程调用）
    /// - Returns: 服务器报告的总条数
    @discardableResult
    func sync(sinceDate: String,
              appKey: String,
              secret: String,
              fullSync: Bool,
              progress: @escaping @Sendable (SyncProgress) async -> Void) async throws -> Int64 {

        let firstPage = try await fetchPage(start: 0, range: pageSize, sinceDate: sinceDate, appKey: appKey, secret: secret)
        guard firstPage.isOK else {
            throw ProductSyncError.queryFailed(firstPage.message ?? "code \(firstPage.code)")
        }

        let total = max(firstPage.count, Int64(firstPage.rows?.count ?? 0))
        Self.logger.log("开始同步条码：总 \(total) 条，起始日期 \(sinceDate)")

        var context = AppDatabase.makeBackgroundContext()
        if fullSync {
            try context.delete(model: Product.self)
            try context.save()
            Self.logger.log("全量同步：已清空条码表")
        }

        var imported: Int64 = 0
        var rowsInContext = 0

        func consume(_ rows: [[AnyCodable]]) throws {
            guard !rows.isEmpty else { return }

            var index = 0
            while index < rows.count {
                let end = min(index + saveChunkSize, rows.count)
                let now = Date().timeIntervalSince1970
                var seen = Set<String>()
                seen.reserveCapacity(end - index)

                for row in rows[index..<end] {
                    guard let barcode = row.first?.stringValue, !barcode.isEmpty else { continue }
                    // 同一批次内去重，避免唯一索引冲突导致整批失败
                    guard seen.insert(barcode).inserted else { continue }

                    context.insert(Product(
                        barcode: barcode,
                        name: row.count > 1 ? row[1].stringValue : "",
                        size: row.count > 2 ? row[2].stringValue : "",
                        category: row.count > 3 ? row[3].stringValue : "",
                        updatedAt: now
                    ))
                }

                try context.save()
                imported += Int64(end - index)
                rowsInContext += end - index
                index = end

                // 定期更换上下文，释放已经落库的对象引用
                if rowsInContext >= contextRecycleRowCount {
                    context = AppDatabase.makeBackgroundContext()
                    rowsInContext = 0
                }
            }
        }

        try consume(firstPage.rows ?? [])
        await progress(SyncProgress(imported: imported, total: total))

        var start: Int64 = pageSize
        while start < total {
            try Task.checkCancellation()

            let range = min(pageSize, total - start)
            let page = try await fetchPage(start: start, range: range, sinceDate: sinceDate, appKey: appKey, secret: secret)
            guard page.isOK else {
                throw ProductSyncError.queryFailed(page.message ?? "code \(page.code)")
            }

            let rows = page.rows ?? []
            try consume(rows)
            start += range

            await progress(SyncProgress(imported: imported, total: total))

            if rows.isEmpty {
                // 服务端提前返回空页，避免死循环
                Self.logger.log("第 \(start) 条返回空页，提前结束")
                break
            }
        }

        Self.logger.log("条码同步完成，共写入 \(imported) 条")
        return total
    }

    private func fetchPage(start: Int64,
                           range: Int64,
                           sinceDate: String,
                           appKey: String,
                           secret: String) async throws -> TransactionResponse {
        let param = QueryParam(
            table: "22874",
            columns: ["NO", "PRODUCT_NAME", "SIZE_VALUE", "DIM2_NAME"],
            start: start,
            range: range,
            params: [
                "column": AnyCodable("MODIFIEDDATE"),
                "condition": AnyCodable(">=\(sinceDate)")
            ],
            count: true
        )
        return try await APIClient.shared.query(
            param,
            transactionId: APIClient.makeTransactionId(prefix: "PRD"),
            appKey: appKey,
            secret: secret,
            timeout: 180
        )
    }
}
