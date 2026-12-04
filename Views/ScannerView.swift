import SwiftUI
import SwiftData
import AVFoundation
import AudioToolbox

struct ScannerView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @StateObject private var viewModel = ScannerViewModel()
    @StateObject private var camera = BarcodeScannerController()

    let locationId: UUID

    @State private var scanBuffer = ""
    @State private var debounceTask: Task<Void, Never>?
    @State private var editingItem: ScanItem?
    @State private var showResetConfirm = false
    /// 对焦框位置（预览区域坐标系）
    @State private var focusPoint: CGPoint?

    var body: some View {
        VStack(spacing: 0) {
            header
            cameraArea
            scanList
            bottomBar
        }
        .navigationTitle(viewModel.locationName.isEmpty ? "扫码盘点" : viewModel.locationName)
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .bottom) { toastView }
        .onAppear {
            viewModel.bind(context: modelContext, locationId: locationId)
            camera.onCode = { code in submit(code) }
        }
        .onDisappear {
            camera.stop()
            debounceTask?.cancel()
        }
        .onChange(of: viewModel.successTick) { _, _ in HapticFeedback.success() }
        .onChange(of: viewModel.errorTick) { _, _ in HapticFeedback.error() }
        .sheet(item: $editingItem) { item in
            EditQtySheet(item: item) { scanned, pending in
                viewModel.updateQty(item: item, scannedQty: scanned, pendingQty: pending)
                editingItem = nil
            } onCancel: {
                editingItem = nil
            }
        }
        .alert("确认重置", isPresented: $showResetConfirm) {
            Button("清空", role: .destructive) { viewModel.resetPending() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只清空本库位的「待提交」数量，已提交数量不受影响。")
        }
    }

    // MARK: - 顶部汇总

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("已扫描 \(viewModel.totalScanned)").font(.subheadline)
                Text("待提交 \(viewModel.totalPending)")
                    .font(.subheadline)
                    .foregroundStyle(viewModel.totalPending > 0 ? .orange : .secondary)
            }
            Spacer()
            Text("\(viewModel.scanItems.count) 个条码")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemBackground))
    }

    // MARK: - 相机预览

    private var cameraArea: some View {
        ZStack {
            if camera.permissionDenied {
                VStack(spacing: 8) {
                    Image(systemName: "camera.badge.xmark").font(.system(size: 30))
                    Text("相机权限未开启").font(.subheadline)
                    Text("到「设置 → 隐私与安全性 → 相机」中允许访问")
                        .font(.caption).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 220)
                .background(Color(.secondarySystemBackground))
            } else {
                GeometryReader { geo in
                    CameraPreviewView(session: camera.session) { point in
                        // 点击对焦：把触点交给控制器换算成设备坐标
                        camera.focus(at: point, in: geo.size)
                        focusPoint = point
                        Task {
                            try? await Task.sleep(nanoseconds: 900_000_000)
                            if focusPoint == point { focusPoint = nil }
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()

                    // 对焦框
                    if let point = focusPoint {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.yellow, lineWidth: 2)
                            .frame(width: 72, height: 72)
                            .position(x: point.x, y: point.y)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }

                    // 未启动时的遮罩
                    if !camera.isRunning {
                        VStack(spacing: 6) {
                            Image(systemName: "camera.viewfinder").font(.system(size: 30))
                            Text("点击下方「相机」开启预览").font(.caption)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.black.opacity(0.45))
                        .foregroundStyle(.white)
                        .allowsHitTesting(false)
                    }

                    // 配置失败提示
                    if let error = camera.setupError {
                        VStack(spacing: 4) {
                            Image(systemName: "exclamationmark.triangle").font(.title3)
                            Text(error).font(.caption).multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.black.opacity(0.6))
                        .foregroundStyle(.yellow)
                        .allowsHitTesting(false)
                    }

                    // 状态角标
                    VStack {
                        HStack {
                            Spacer()
                            Text(camera.isRunning
                                 ? "扫描中 · 轻点对焦"
                                 : (camera.justCaptured ? "已记录 · 点相机继续扫描" : "相机未开启"))
                                .font(.caption2)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(camera.isRunning
                                            ? Color.red
                                            : (camera.justCaptured ? Color.green.opacity(0.85) : Color.gray.opacity(0.7)),
                                            in: Capsule())
                                .foregroundStyle(.white)
                        }
                        Spacer()
                    }
                    .padding(8)
                    .allowsHitTesting(false)
                }
                .frame(height: 220)
            }
        }
        .background(Color.black)
    }

    // MARK: - 明细列表

    private var scanList: some View {
        List {
            if viewModel.scanItems.isEmpty {
                ContentUnavailableView {
                    Label("还没有扫描记录", systemImage: "barcode.viewfinder")
                } description: {
                    Text("用扫码枪或相机扫描商品条码")
                }
                .listRowSeparator(.hidden)
            } else {
                ForEach(viewModel.scanItems) { item in
                    row(for: item)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button("删除", role: .destructive) {
                                viewModel.delete(item: item)
                            }
                            if item.pendingQty > 0 {
                                Button("清待提交") {
                                    viewModel.updateQty(item: item, scannedQty: item.scannedQty, pendingQty: 0)
                                }
                                .tint(.orange)
                            }
                        }
                }
            }
        }
        .listStyle(.plain)
    }

    private func row(for item: ScanItem) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.itemCode).font(.headline)
                HStack(spacing: 10) {
                    Text("条码 \(item.barcode)")
                    if !item.size.isEmpty { Text("尺码 \(item.size)") }
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                HStack(spacing: 12) {
                    Text("已扫 \(item.scannedQty)").font(.caption)
                    Text("待提交 \(item.pendingQty)")
                        .font(.caption)
                        .foregroundStyle(item.pendingQty > 0 ? .orange : .secondary)
                    if item.isError {
                        Text("同步失败").font(.caption).foregroundStyle(.red)
                    }
                }
            }
            Spacer()
            Button {
                editingItem = item
            } label: {
                Image(systemName: "square.and.pencil")
            }
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 2)
    }

    // MARK: - 底部操作

    private var bottomBar: some View {
        VStack(spacing: 8) {
            // 隐藏输入：不弹软键盘，但仍接收 PDA / 蓝牙扫码枪的硬件键盘输入
            HiddenScannerInput(text: $scanBuffer) {
                commitBuffer()
            }
            .frame(width: 1, height: 1)
            .opacity(0.01)

            HStack(spacing: 10) {
                Button {
                    camera.isRunning ? camera.stop() : camera.start()
                } label: {
                    Label(camera.isRunning ? "关闭相机" : "相机", systemImage: "camera")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button {
                    viewModel.submitAll()
                } label: {
                    Label("提交", systemImage: "checkmark.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.totalPending == 0)

                Button(role: .destructive) {
                    showResetConfirm = true
                } label: {
                    Label("重置", systemImage: "arrow.counterclockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(12)
        .background(.bar)
    }

    // MARK: - 扫码输入处理

    /// PDA 扫码枪逐字符输入；回车立即提交，否则静默 130ms 后提交（兼容不发回车的设备）。
    private func handleInputChange(_ value: String) {
        if value.contains("\n") || value.contains("\r") {
            commitBuffer()
            return
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        debounceTask?.cancel()
        debounceTask = Task {
            try? await Task.sleep(nanoseconds: 130_000_000)
            guard !Task.isCancelled else { return }
            commitBuffer()
        }
    }

    private func commitBuffer() {
        debounceTask?.cancel()
        let code = scanBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        scanBuffer = ""
        guard !code.isEmpty else { return }
        submit(code)
    }

    private func submit(_ code: String) {
        viewModel.handleScan(code)
    }

    @ViewBuilder
    private var toastView: some View {
        if !viewModel.toast.isEmpty {
            Text(viewModel.toast)
                .font(.subheadline)
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.black.opacity(0.8), in: Capsule())
                .padding(.bottom, 120)
                .task(id: viewModel.toast) {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    viewModel.clearToast()
                }
        }
    }
}

// MARK: - 隐藏扫码输入框

/// 用空 `inputView` 阻止系统软键盘弹出，同时保持第一响应者身份，
/// 这样 PDA / 蓝牙扫码枪的硬件键盘输入仍能送达。
private struct HiddenScannerInput: UIViewRepresentable {
    @Binding var text: String
    var onCommit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        // 关键：空输入视图 → 不弹软键盘，但外接硬件键盘依旧可输入
        field.inputView = UIView(frame: .zero)
        field.inputAccessoryView = UIView(frame: .zero)
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.keyboardType = .asciiCapable
        field.returnKeyType = .done
        field.text = text
        field.delegate = context.coordinator
        field.isHidden = false
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        if field.text != text { field.text = text }
        context.coordinator.onCommit = onCommit
        DispatchQueue.main.async {
            if !field.isFirstResponder, windowReady(field) {
                field.becomeFirstResponder()
            }
        }
    }

    private func windowReady(_ view: UIView) -> Bool { view.window != nil }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: HiddenScannerInput
        var onCommit: (() -> Void)?

        init(_ parent: HiddenScannerInput) {
            self.parent = parent
            self.onCommit = parent.onCommit
        }

        func textField(_ field: UITextField,
                       shouldChangeCharactersIn range: NSRange,
                       replacementString string: String) -> Bool {
            let current = field.text ?? ""
            let next = (current as NSString).replacingCharacters(in: range, with: string)

            if next.contains("\n") || next.contains("\r") {
                field.text = ""
                parent.text = ""
                onCommit?()
                return false
            }

            parent.text = next
            return true
        }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            let code = (field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            field.text = ""
            parent.text = ""
            if !code.isEmpty { onCommit?() }
            return false
        }
    }
}

// MARK: - 相机控制

/// 相机 + 条码识别 + 点击对焦。
final class BarcodeScannerController: NSObject, ObservableObject, AVCaptureMetadataOutputObjectsDelegate {

    @Published private(set) var isRunning = false
    @Published private(set) var permissionDenied = false
    @Published private(set) var setupError: String?
    /// 刚刚识别成功并自动关闭相机，界面据此提示用户
    @Published private(set) var justCaptured = false

    let session = AVCaptureSession()
    var onCode: ((String) -> Void)?

    private let sessionQueue = DispatchQueue(label: "com.kave.stockmanager.camera")
    private var isConfigured = false
    private var videoInput: AVCaptureDeviceInput?
    private var lastCode = ""
    private var lastCodeTime: TimeInterval = 0
    /// 一次识别只允许回调一次，防止 stopRunning() 生效前的连续帧重复计数
    private var isCapturing = false

    func start() {
        // 重新开启时清掉上次的识别状态，否则同一个条码扫第二件会被误判为重复
        justCaptured = false
        isCapturing = false
        lastCode = ""
        lastCodeTime = 0

        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            startSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted {
                        self?.permissionDenied = false
                        self?.startSession()
                    } else {
                        self?.permissionDenied = true
                    }
                }
            }
        default:
            permissionDenied = true
        }
    }

    func stop() {
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
            DispatchQueue.main.async { self.isRunning = false }
        }
    }

    /// 点击对焦：把预览层坐标换算成摄像头感兴趣区域（0~1）
    func focus(at point: CGPoint, in size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let normalized = CGPoint(x: min(max(point.x / size.width, 0), 1),
                                 y: min(max(point.y / size.height, 0), 1))

        sessionQueue.async { [weak self] in
            guard let self, let device = self.videoInput?.device else { return }
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }

                if device.isFocusPointOfInterestSupported && device.isFocusModeSupported(.autoFocus) {
                    device.focusPointOfInterest = normalized
                    device.focusMode = .autoFocus
                }
                if device.isExposurePointOfInterestSupported && device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposurePointOfInterest = normalized
                    device.exposureMode = .continuousAutoExposure
                } else if device.isExposurePointOfInterestSupported && device.isExposureModeSupported(.autoExpose) {
                    device.exposurePointOfInterest = normalized
                    device.exposureMode = .autoExpose
                }
            } catch {
                // 设备正在被其它会话占用时忽略，不影响扫码
            }
        }
    }

    private func startSession() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.configureIfNeeded()
            guard self.isConfigured else { return }
            if !self.session.isRunning { self.session.startRunning() }
            DispatchQueue.main.async {
                self.setupError = nil
                self.isRunning = true
            }
        }
    }

    private func configureIfNeeded() {
        guard !isConfigured else { return }

        session.beginConfiguration()
        defer { session.commitConfiguration() }

        session.sessionPreset = .high

        guard let device = AVCaptureDevice.default(for: .video) else {
            fail("未找到可用摄像头（模拟器无真实相机）")
            return
        }

        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else {
                fail("摄像头输入不可用")
                return
            }
            session.addInput(input)
            videoInput = input

            // 默认连续自动对焦，保证画面清晰
            try device.lockForConfiguration()
            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
            device.unlockForConfiguration()
        } catch {
            fail("摄像头打开失败：\(error.localizedDescription)")
            return
        }

        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else {
            fail("扫码输出不可用")
            return
        }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.ean8, .ean13, .code39, .code93, .code128, .itf14, .upce, .qr, .pdf417, .aztec]

        isConfigured = true
    }

    private func fail(_ message: String) {
        DispatchQueue.main.async {
            self.setupError = message
            self.isRunning = false
        }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput,
                        didOutput metadataObjects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        // 正在处理上一次识别 / 相机已停止时，直接丢弃后续帧
        guard !isCapturing, isRunning else { return }
        guard let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let value = object.stringValue,
              !value.isEmpty else { return }

        // 同一码 1.2 秒内只认一次（相机刚重启时状态已清空，不影响连续扫同一个商品）
        let now = Date().timeIntervalSince1970
        if value == lastCode, now - lastCodeTime < 1.2 { return }

        // 上锁：stopRunning() 生效前可能还有若干帧在队列里排队，全部丢弃
        isCapturing = true
        lastCode = value
        lastCodeTime = now

        onCode?(value)

        // 识别成功就关相机，与安卓版行为一致
        justCaptured = true
        stop()
    }
}

// MARK: - 相机预览层

private struct CameraPreviewView: UIViewRepresentable {
    let session: AVCaptureSession
    var onTap: (CGPoint) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PreviewContainerView {
        let view = PreviewContainerView()
        // 始终绑定 session，即使尚未 startRunning；启动后自动出画面
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        view.backgroundColor = .black

        let tap = UITapGestureRecognizer(target: context.coordinator,
                                         action: #selector(Coordinator.handleTap(_:)))
        view.addGestureRecognizer(tap)
        context.coordinator.onTap = onTap
        return view
    }

    func updateUIView(_ uiView: PreviewContainerView, context: Context) {
        context.coordinator.onTap = onTap
        if uiView.previewLayer.session !== session {
            uiView.previewLayer.session = session
        }
    }

    final class Coordinator: NSObject {
        var onTap: ((CGPoint) -> Void)?

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view else { return }
            onTap?(gesture.location(in: view))
        }
    }
}

final class PreviewContainerView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}

// MARK: - 修改数量

private struct EditQtySheet: View {
    let item: ScanItem
    var onConfirm: (Int, Int) -> Void
    var onCancel: () -> Void

    @State private var scannedQty: Int = 0
    @State private var pendingQty: Int = 0
    @FocusState private var focus: Field?

    private enum Field { case scanned, pending }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("货号", value: item.itemCode)
                    LabeledContent("条码", value: item.barcode)
                    if !item.size.isEmpty {
                        LabeledContent("尺码", value: item.size)
                    }
                }

                Section("数量") {
                    HStack {
                        Text("已扫描")
                        Spacer()
                        TextField("0", value: $scannedQty, format: .number)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 90)
                            .focused($focus, equals: .scanned)
                    }
                    HStack {
                        Text("待提交")
                        Spacer()
                        TextField("0", value: $pendingQty, format: .number)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 90)
                            .focused($focus, equals: .pending)
                    }
                }
            }
            .navigationTitle("修改数量")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") { onConfirm(scannedQty, pendingQty) }
                }
            }
            .onAppear {
                scannedQty = item.scannedQty
                pendingQty = item.pendingQty
            }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - 反馈

enum HapticFeedback {
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let heavy = UIImpactFeedbackGenerator(style: .heavy)

    static func success() {
        light.prepare()
        light.impactOccurred()
        AudioServicesPlaySystemSound(1057)
    }

    static func error() {
        heavy.prepare()
        heavy.impactOccurred()
        AudioServicesPlaySystemSound(1100)
    }
}
