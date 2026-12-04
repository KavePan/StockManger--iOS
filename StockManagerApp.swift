import SwiftUI
import SwiftData

@main
struct StockManagerApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
        }
        // 统一走 AppDatabase：结构变更时自动破坏性重建，而不是启动崩溃
        .modelContainer(AppDatabase.container)
    }
}

struct RootView: View {
    @State private var isLoggedIn = false

    var body: some View {
        Group {
            if isLoggedIn {
                HomeView(isLoggedIn: $isLoggedIn)
            } else {
                LoginView(isLoggedIn: $isLoggedIn)
            }
        }
        .onAppear(perform: restoreSession)
    }

    private func restoreSession() {
        AppConfig.loadBaseURL()
        guard let key = SecureStorage.getAppKey(), !key.isEmpty else { return }
        AppConfig.appKey = key
        AppConfig.appSecret = SecureStorage.getAppSecret() ?? ""
        AppConfig.trueName = SecureStorage.getUserName()
        isLoggedIn = true
    }
}
