import SwiftUI
import SwiftData

struct InventoryListView: View {
    @Environment(\.modelContext) private var modelContext
    @StateObject private var viewModel = InventoryViewModel()
    /// 用显式路径做导航：不再依赖 `NavigationLink(value: String)`。
    /// 单据同步会替换列表里的对象，值导航的 String 一旦与当前列表状态不匹配，
    /// SwiftUI 会把整个栈弹回主页 —— 这正是「点单据号被弹回」的根因。
    @State private var selectedSheetNo: String?

    var body: some View {
        Group {
            if viewModel.uiState == .syncing && viewModel.sheets.isEmpty {
                ProgressView("正在同步盘点单据...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if viewModel.sheets.isEmpty {
                emptyState
            } else {
                sheetList
            }
        }
        .navigationTitle("盘点单据")
        .navigationBarTitleDisplayMode(.inline)
        // 显式绑定选中的对象，导航栈不受同步刷新影响
        .navigationDestination(item: $selectedSheetNo) { sheetNo in
            LocationListView(sheetNo: sheetNo)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    viewModel.startSyncInventory()
                } label: {
                    if viewModel.uiState == .syncing {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .disabled(viewModel.uiState == .syncing)
            }
        }
        .task {
            viewModel.bind(context: modelContext)
            viewModel.startSyncInventory()
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if case .error(let message) = viewModel.uiState {
            ContentUnavailableView {
                Label("同步失败", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("重试") { viewModel.startSyncInventory() }
            }
        } else {
            ContentUnavailableView("暂无盘点单据", systemImage: "doc.text", description: Text("点击右上角刷新"))
        }
    }

    private var sheetList: some View {
        List {
            if case .error(let message) = viewModel.uiState {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }

            ForEach(viewModel.sheets) { sheet in
                // 点击时先把稳定的 sheetNo 存进 State，再触发导航。
                Button {
                    selectedSheetNo = sheet.sheetNo
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(sheet.sheetNo).font(.headline)
                        HStack(spacing: 6) {
                            Text(sheet.type)
                            Text("·")
                            Text(sheet.storeName)
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        Text(sheet.date).font(.caption).foregroundStyle(.gray)
                    }
                    .padding(.vertical, 4)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
            }
        }
    }
}
