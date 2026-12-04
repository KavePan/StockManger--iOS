import Foundation

/// Global app configuration (replaces Android AppConfig)
enum AppConfig {
    static var appKey: String = ""
    static var appSecret: String = ""
    static var trueName: String = ""
    static var dbURL: URL? = nil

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
}
