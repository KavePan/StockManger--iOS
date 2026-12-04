import Foundation
import SwiftData
import os

enum SyncState: Equatable {
    case idle
    case syncing
    case success(String)
    case error(String)
}

/// 盘点单据列表。
@MainActor
final class InventoryViewModel: ObservableObject {

    @Published private(set) var sheets: [InventorySheet] = []
    @Published private(set) var uiState: SyncState = .idle

    private var repository: SheetRepository?

    func bind(context: ModelContext) {
        guard repository == nil else { return }
        repository = SheetRepository(context: context)
        loadActiveSheets()
    }

    func loadActiveSheets() {
        sheets = repository?.activeSheets() ?? []
    }

    /// 从 ERP 同步盘点单据（旧单自动归档为「提交」，不再显示）
    func startSyncInventory() {
        guard uiState != .syncing else { return }
        uiState = .syncing

        Task {
            do {
                let param = QueryParam(
                    table: "M_INVENTORY",
                    columns: ["DOCNO", "BILLDATE", "DOCTYPE", "C_STORE_ID;NAME", "STATUS"],
                    start: 0,
                    range: 100,
                    params: [
                        "combine": AnyCodable("and"),
                        "expr1": AnyCodable([
                            "column": AnyCodable("ISACTIVE"),
                            "condition": AnyCodable("Y")
                        ]),
                        "expr2": AnyCodable([
                            "column": AnyCodable("STATUS"),
                            "condition": AnyCodable("1")
                        ])
                    ],
                    orderby: [QueryParam.OrderByItem(column: "ID", asc: false)]
                )

                let response = try await APIClient.shared.query(
                    param,
                    appKey: AppConfig.appKey,
                    secret: AppConfig.appSecret
                )

                guard response.isOK else {
                    uiState = .error(response.message ?? "服务端返回 code \(response.code)")
                    return
                }

                let count = try repository?.syncSheets(rows: response.rows ?? []) ?? 0
                loadActiveSheets()

                // 顺手清一次 60 天前的旧单据
                _ = try? repository?.cleanupExpired()

                uiState = count == 0
                    ? .success("当前没有进行中的盘点单")
                    : .success("已同步 \(count) 张盘点单")
            } catch {
                uiState = .error(error.localizedDescription)
            }
        }
    }
}
