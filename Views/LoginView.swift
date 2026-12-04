import SwiftUI

struct LoginView: View {
    @StateObject private var viewModel = LoginViewModel()
    @Binding var isLoggedIn: Bool

    @State private var username = ""
    @State private var password = ""
    @State private var isSecure = true
    @FocusState private var focus: Field?

    private enum Field { case account, password }

    private var isLoading: Bool { viewModel.state == .loading }

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 64))
                    .foregroundStyle(.blue)
                    .padding(.top, 40)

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
            }
            .navigationTitle("登录")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: viewModel.state) { _, newState in
                guard case .success(let name) = newState else { return }
                AppConfig.setCredentials(key: username.trimmingCharacters(in: .whitespaces), secret: password, trueName: name)
                SecureStorage.saveCredentials(key: username.trimmingCharacters(in: .whitespaces), secret: password, name: name)
                isLoggedIn = true
            }
        }
    }

    private func login() {
        focus = nil
        viewModel.performLogin(username: username, password: password)
    }
}
