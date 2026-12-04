import Foundation

/// 全局配置。API 地址可在登录页设置，持久化到 Keychain。
enum AppConfig {
    /// 安卓版使用的默认地址
    static let defaultBaseURL = "http://erp.nthjty.com:90/"

    static var appKey: String = ""
    static var appSecret: String = ""
    static var trueName: String = ""
    /// 当前生效的服务地址（含 scheme、host、port、结尾 /）
    static var baseURL: String = defaultBaseURL

    static func setCredentials(key: String, secret: String, trueName: String) {
        appKey = key
        appSecret = secret
        self.trueName = trueName
    }

    static func clearCredentials() {
        appKey = ""
        appSecret = ""
        trueName = ""
    }

    /// 启动/登录页加载已保存的地址；没配过就用默认值
    static func loadBaseURL() {
        let saved = SecureStorage.getBaseURL() ?? ""
        baseURL = Self.normalize(saved.isEmpty ? defaultBaseURL : saved)
    }

    /// 保存新地址并立即生效
    static func saveBaseURL(_ value: String) {
        let normalized = Self.normalize(value)
        SecureStorage.saveBaseURL(normalized)
        baseURL = normalized
    }

    /// 规范化：去空白、补全 scheme、确保结尾斜杠
    static func normalize(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return defaultBaseURL }
        if !text.contains("://") { text = "http://" + text }
        if !text.hasSuffix("/") { text += "/" }
        return text
    }

    /// 给界面显示用的简短地址
    static var displayBaseURL: String {
        var text = baseURL
        if let schemeRange = text.range(of: "://") {
            text = String(text[schemeRange.upperBound...])
        }
        return text.hasSuffix("/") ? String(text.dropLast()) : text
    }
}
