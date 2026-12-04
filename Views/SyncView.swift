import SwiftUI
import SwiftData

struct SyncView: View {
    @Environment(\.modelContext) private var modelContext
    @StateObject private var viewModel = SyncViewModel()
    @State private var showFullSyncConfirm = false

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                summaryCard

                if viewModel.isRunning {
                    progressCard
                }

                if case .success(let message) = viewModel.syncState {
                    notice(message, color: .green, icon: "checkmark.circle")
                }
                if case .error(let message) = viewModel.syncState {
                    notice(message, color: .red, icon: "exclamationmark.triangle")
                }

                VStack(spacing: 12) {
                    Button {
                        viewModel.startSyncProcess()
                    } label: {
                        Label("增量同步", systemImage: "arrow.triangle.2.circlepath")
                            .frame(maxWidth: .infinity)
                            .frame(height: 50)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(viewModel.isRunning)

                    Button {
                        showFullSyncConfirm = true
                    } label: {
                        Label("全量同步（故障恢复）", systemImage: "exclamationmark.arrow.triangle.2.circlepath")
                            .frame(maxWidth: .infinity)
                            .frame(height: 50)
                    }
                    .buttonStyle(.bordered)
                    .tint(.orange)
                    .disabled(viewModel.isRunning)
                }

                Text("增量同步只拉取「上次同步日期之后」有变更的条码；\n全量同步会先清空条码表再全量拉取，耗时较长。\n两种同步都不会影响已录入的盘点数据。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 8)
            }
            .padding()
        }
        .navigationTitle("条码同步")
        .navigationBarTitleDisplayMode(.inline)
        .task { viewModel.bind(context: modelContext) }
        .alert("确认全量同步", isPresented: $showFullSyncConfirm) {
            Button("开始", role: .destructive) { viewModel.startFullSyncProcess() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将清空本地条码库并重新拉取全部条码，期间无法扫码。盘点单据与扫描明细不受影响。")
        }
    }

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("本地条码数").font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Text("\(viewModel.uiState.totalCount)")
                    .font(.title2).fontWeight(.bold).monospacedDigit()
            }
            HStack {
                Text("上次同步").font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Text(viewModel.uiState.lastSyncTime).font(.subheadline)
            }
        }
        .padding()
        .frame(maxWidth: .infinity)
        .background(Color.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
    }

    private var progressCard: some View {
        VStack(spacing: 10) {
            ProgressView(value: Double(viewModel.uiState.percent), total: 100)
            HStack {
                Text("已导入 \(viewModel.uiState.imported) / \(viewModel.uiState.totalCount)")
                Spacer()
                Text("\(viewModel.uiState.percent)%")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private func notice(_ message: String, color: Color, icon: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).foregroundStyle(color)
            Text(message).font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
    }
}
