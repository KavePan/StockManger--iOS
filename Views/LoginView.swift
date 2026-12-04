import SwiftUI

struct LoginView: View {
    @StateObject private var viewModel = LoginViewModel()
    @Binding var isLoggedIn: Bool

    @State private var username = ""
    @State private var password = ""
    @State private var isSecure = true
    @State private var showServerSettings = false
    @State private var draftBaseURL = AppConfig.baseURL
    @State private var testResult: String = ""
    @State private var isTesting = false
    @FocusState private var focus: Field?

    private enum Field { case account, password, server }

    private var isLoading: Bool { viewModel.state == .loading }

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 64))
                    .foregroundStyle(.blue)
                    .padding(.top, 30)

                Text("库存盘点系统")
                    .font(.title2)
                    .fontWeight(.semibold)

                VStack(spacing: 16) {
                    TextField("账号", text: $username)
                        .textContentType(.username)
                        .keyboardType(.asciiCapable)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .focused($focus, equals: .account)
                        .submitLabel(.next)
                        .onSubmit { focus = .password }
                        .padding(12)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))

                    HStack {
                        Group {
                            if isSecure {
                                SecureField("密码", text: $password)
                            } else {
                                TextField("密码", text: $password)
                            }
                        }
                        .textContentType(.password)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .focused($focus, equals: .password)
                        .submitLabel(.go)
                        .onSubmit(login)

                        Button {
                            isSecure.toggle()
                        } label: {
                            Image(systemName: isSecure ? "eye.slash" : "eye")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(12)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))

                    Button(action: login) {
                        Group {
                            if isLoading {
                                ProgressView().tint(.white)
                            } else {
                                Text("登 录").fontWeight(.semibold)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(username.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty || isLoading)
                }
                .padding(.horizontal, 28)

                if case .error(let message) = viewModel.state {
                    Text(message)
                        .foregroundStyle(.red)
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }

                Spacer()

                // 服务器地址入口
                Button {
                    draftBaseURL = AppConfig.baseURL
                    showServerSettings = true
                } label: {
                    VStack(spacing: 2) {
                        Label("服务器设置", systemImage: "server.rack")
                            .font(.subheadline)
                        Text(AppConfig.displayBaseURL)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
                .padding(.bottom, 16)
            }
            .navigationTitle("登录")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: viewModel.state) { _, newState in
                guard case .success(let name) = newState else { return }
                AppConfig.setCredentials(key: username.trimmingCharacters(in: .whitespaces), secret: password, trueName: name)
                SecureStorage.saveCredentials(key: username.trimmingCharacters(in: .whitespaces), secret: password, name: name)
                isLoggedIn = true
            }
            .sheet(isPresented: $showServerSettings) { serverSettingsSheet }
        }
    }

    private func login() {
        focus = nil
        viewModel.performLogin(username: username, password: password)
    }

    // MARK: - 服务器设置

    private var serverSettingsSheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("http://erp.example.com:90/", text: $draftBaseURL)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .focused($focus, equals: .server)
                        .submitLabel(.done)
                } header: {
                    Text("接口地址")
                } footer: {
                    Text("填写服务器根地址，可省略 http:// 和结尾的 /。修改后立即生效，重启 App 也会保留。")
                }

                Section {
                    Button("恢复默认地址") {
                        draftBaseURL = AppConfig.defaultBaseURL
                    }
                    .foregroundStyle(.orange)
                }

                Section {
                    Button {
                        Task { await testConnection() }
                    } label: {
                        HStack {
                            Text("测试连接")
                            Spacer()
                            if isTesting { ProgressView() }
                        }
                    }
                    .disabled(draftBaseURL.trimmingCharacters(in: .whitespaces).isEmpty || isTesting)

                    if !testResult.isEmpty {
                        Text(testResult)
                            .font(.caption)
                            .foregroundStyle(testResult.hasPrefix("连接成功") ? .green : .red)
                    }
                }
            }
            .navigationTitle("服务器设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showServerSettings = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        AppConfig.saveBaseURL(draftBaseURL)
                        showServerSettings = false
                    }
                }
            }
            .onAppear { focus = .server }
        }
        .presentationDetents([.medium])
    }

    @MainActor
    private func testConnection() async {
        isTesting = true
        testResult = ""
        defer { isTesting = false }

        let candidate = AppConfig.normalize(draftBaseURL)
        guard let url = URL(string: candidate + "servlets/binserv/Rest") else {
            testResult = "地址格式不正确"
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 8
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = "sip_appkey=&sip_timestamp=&sip_sign=&transactions=%5B%5D"
            .data(using: .utf8)

        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            testResult = "连接成功（HTTP \(code)）"
        } catch {
            testResult = "连接失败：\(error.localizedDescription)"
        }
    }
}
