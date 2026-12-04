import SwiftUI
import SwiftData

struct LocationListView: View {
    @Environment(\.modelContext) private var modelContext
    @StateObject private var viewModel = LocationViewModel()

    let sheetNo: String

    /// 与 InventoryListView 一样，用显式 item 绑定做导航。
    /// 原实现在这里嵌套了一个 NavigationStack(path:)，
    /// 导致系统返回按钮作用在错误的栈上 —— 从扫描页一下弹回主页。
    @State private var selectedLocationId: UUID?
    @State private var showAddDialog = false
    @State private var newLocationName = ""
    @State private var pendingDelete: InventoryLocation?

    var body: some View {
        Group {
            if viewModel.locations.isEmpty {
                ContentUnavailableView("暂无库位", systemImage: "list.bullet", description: Text("点击左上角 + 新增库位"))
            } else {
                locationList
            }
        }
        .navigationTitle("库位管理")
        .navigationBarTitleDisplayMode(.inline)
        // 统一使用 HomeView 的主导航栈
        .navigationDestination(item: $selectedLocationId) { locationId in
            ScannerView(locationId: locationId)
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { showAddDialog = true } label: { Image(systemName: "plus") }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    viewModel.batchUpload()
                } label: {
                    if viewModel.isProcessing {
                        ProgressView()
                    } else {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
                .disabled(viewModel.isProcessing)
            }
        }
        .overlay(alignment: .bottom) { toastView }
        .overlay {
            if viewModel.isProcessing, !viewModel.progressText.isEmpty {
                ProgressHUD(text: viewModel.progressText)
            }
        }
        .sheet(isPresented: $showAddDialog) { addSheet }
        .alert("删除库位", isPresented: deleteAlertBinding, presenting: pendingDelete) { location in
            Button("删除", role: .destructive) {
                viewModel.deleteLocation(id: location.locationId)
                pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: { location in
            Text("确定删除库位「\(location.name)」？该库位下的扫描记录会一并删除。")
        }
        .task {
            viewModel.bind(context: modelContext, sheetNo: sheetNo)
        }
        .onReceive(NotificationCenter.default.publisher(for: .addLocationSuccess)) { note in
            guard let id = note.object as? UUID else { return }
            selectedLocationId = id
        }
        .onChange(of: viewModel.toast) { _, newValue in
            guard !newValue.isEmpty else { return }
            Task {
                try? await Task.sleep(nanoseconds: 2_200_000_000)
                if viewModel.toast == newValue { viewModel.clearToast() }
            }
        }
    }

    // MARK: - 列表

    private var locationList: some View {
        List {
            ForEach(viewModel.locations) { location in
                LocationRowView(
                    location: location,
                    onTap: { selectedLocationId = location.locationId },
                    onSave: { viewModel.save(id: location.locationId) },
                    onUpload: { viewModel.upload(id: location.locationId) },
                    onReset: { viewModel.resetStatus(id: location.locationId) },
                    onDelete: { pendingDelete = location }
                )
            }
        }
        .refreshable { viewModel.reload() }
    }

    // MARK: - 弹窗

    private var addSheet: some View {
        NavigationStack {
            Form {
                TextField("库位名称（如 A-01）", text: $newLocationName)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.characters)
            }
            .navigationTitle("新增库位")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        newLocationName = ""
                        showAddDialog = false
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") {
                        viewModel.addLocation(name: newLocationName)
                        newLocationName = ""
                        showAddDialog = false
                    }
                    .disabled(newLocationName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .presentationDetents([.height(200)])
    }

    private var deleteAlertBinding: Binding<Bool> {
        Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        )
    }

    @ViewBuilder
    private var toastView: some View {
        if !viewModel.toast.isEmpty {
            Text(viewModel.toast)
                .font(.subheadline)
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.black.opacity(0.78), in: Capsule())
                .padding(.bottom, 24)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }
}

// MARK: - 行

private struct LocationRowView: View {
    let location: InventoryLocation
    var onTap: () -> Void
    var onSave: () -> Void
    var onUpload: () -> Void
    var onReset: () -> Void
    var onDelete: () -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                Text(location.name).font(.headline)
                statusBadge.font(.caption)
            }

            Spacer()

            actionButton
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("删除", role: .destructive, action: onDelete)
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        if location.status == "1" && location.hasPending {
            Button("保存", action: onSave)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        } else if location.isError || (location.status == "2" && !location.isUploaded) {
            Button("上传", action: onUpload)
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.small)
        } else if location.status == "2" && location.isUploaded {
            Button("重置", action: onReset)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch location.status {
        case "0":
            Text("未开始").foregroundStyle(.gray)
        case "1":
            Text(location.hasPending ? "盘点中・待保存" : "盘点中").foregroundStyle(.blue)
        case "2":
            if location.isError {
                Text("上传失败").foregroundStyle(.red)
            } else if location.isUploaded {
                Text("已上传").foregroundStyle(.green)
            } else {
                Text("待上传").foregroundStyle(.orange)
            }
        default:
            Text("未知").foregroundStyle(.gray)
        }
    }
}

// MARK: - 忙碌指示

struct ProgressHUD: View {
    let text: String

    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(text)
                .font(.footnote)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(maxWidth: 280)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .shadow(radius: 12, y: 4)
    }
}
