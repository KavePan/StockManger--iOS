import Foundation
import CryptoKit
import CommonCrypto

enum SignUtils {

    /// Get Beijing timestamp in format: yyyy-MM-dd HH:mm:ss.SSS
    static func getBjTimestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        return formatter.string(from: Date())
    }

    /// MD5 hash of string
    static func md5(_ string: String) -> String {
        let data = Data(string.utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        _ = data.withUnsafeBytes { ptr in
            CC_MD5(ptr.baseAddress, CC_LONG(data.count), &digest)
        }
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Generate sign: md5(appKey + timestamp + md5(secret))
    static func generateSign(appKey: String, timestamp: String, secret: String) -> String {
        let secretMd5 = md5(secret)
        return md5(appKey + timestamp + secretMd5)
    }
}
