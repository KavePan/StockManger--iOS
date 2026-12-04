import Foundation

@MainActor
final class HomeViewModel: ObservableObject {
    @Published var userName: String {
        didSet {
            // Trigger UI update
        }
    }

    init() {
        self.userName = AppConfig.trueName
    }

    func logout() {
        AppConfig.clearCredentials()
        SecureStorage.clearCredentials()
    }
}
