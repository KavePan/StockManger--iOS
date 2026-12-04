import Foundation
import os

private let logger = Logger(subsystem: "com.kave.stockmanager", category: "login")

@MainActor
final class LoginViewModel: ObservableObject {

    enum LoginState: Equatable {
        case idle
        case loading
        case success(String)
        case error(String)
    }

    @Published private(set) var state: LoginState = .idle

    func performLogin(username: String, password: String) {
        let account = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !account.isEmpty, !password.isEmpty else {
            state = .error("请输入账号和密码")
            return
        }
        guard state != .loading else { return }

        state = .loading

        Task {
            do {
                let param = QueryParam(
                    table: "10085",
                    columns: ["ID", "HR_EMPLOYEE_ID", "TRUENAME"],
                    start: 0,
                    range: 1,
                    params: [
                        "column": AnyCodable("EMAIL"),
                        "condition": AnyCodable(account)
                    ]
                )

                let response = try await APIClient.shared.query(
                    param,
                    appKey: account,
                    secret: password
                )

                guard response.isOK else {
                    state = .error(response.message ?? "登录失败（code \(response.code)）")
                    return
                }

                guard let row = response.rows?.first, row.count > 2 else {
                    state = .error("账号或密码不正确")
                    return
                }

                let trueName = row[2].stringValue
                guard !trueName.isEmpty else {
                    state = .error("未获取到用户信息")
                    return
                }

                logger.log("登录成功")
                state = .success(trueName)
            } catch {
                logger.error("登录失败：\(error.localizedDescription, privacy: .public)")
                state = .error(error.localizedDescription)
            }
        }
    }
}
