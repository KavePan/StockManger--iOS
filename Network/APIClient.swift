import Foundation
import os

private let apiLogger = Logger(subsystem: "com.kave.stockmanager", category: "api")

enum APIError: LocalizedError {
    case network(String)
    case sip(String)
    case parse(String)
    case emptyResponse
    case business(String)

    var errorDescription: String? {
        switch self {
        case .network(let message): return "网络异常：\(message)"
        case .sip(let message): return message
        case .parse(let message): return "返回数据解析失败：\(message)"
        case .emptyResponse: return "服务器返回内容为空"
        case .business(let message): return message
        }
    }
}

final class APIClient {

    static let shared = APIClient()

    /// 每次请求都从 AppConfig 读取当前地址，登录页改完立即生效，无需重启 App
    private var baseURL: URL {
        URL(string: AppConfig.baseURL) ?? URL(string: AppConfig.defaultBaseURL)!
    }
    private let session: URLSession

    private init() {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 300
        configuration.httpMaximumConnectionsPerHost = 4
        configuration.waitsForConnectivity = true
        session = URLSession(configuration: configuration)
    }

    // MARK: - 通用请求

    /// 发送一组事务（Query / ObjectCreate / ObjectModify 可混合），返回解析后的事务结果。
    func execute(transactions: [EncodableBox],
                 appKey: String,
                 secret: String,
                 timeout: TimeInterval? = nil) async throws -> [TransactionResponse] {
        let json = try JSONEncoder().encode(transactions)
        guard let jsonString = String(data: json, encoding: .utf8) else {
            throw APIError.parse("事务序列化失败")
        }
        let body = try await post(jsonBody: jsonString, appKey: appKey, secret: secret, timeout: timeout)
        return try parseTransactionResponse(json: body)
    }

    /// 便捷方法：单条 Query
    func query(_ param: QueryParam,
               transactionId: String? = nil,
               appKey: String,
               secret: String,
               timeout: TimeInterval? = nil) async throws -> TransactionResponse {
        let transaction = QueryTransaction(
            id: transactionId ?? Self.makeTransactionId(prefix: "QRY"),
            params: param
        )
        let responses = try await execute(
            transactions: [EncodableBox(transaction)],
            appKey: appKey,
            secret: secret,
            timeout: timeout
        )
        guard let first = responses.first else { throw APIError.emptyResponse }
        return first
    }

    // MARK: - 底层 POST

    private func post(jsonBody: String, appKey: String, secret: String, timeout: TimeInterval?) async throws -> String {
        let timestamp = SignUtils.getBjTimestamp()
        let sign = SignUtils.generateSign(appKey: appKey, timestamp: timestamp, secret: secret)

        var request = URLRequest(url: baseURL.appendingPathComponent("servlets/binserv/Rest"))
        request.httpMethod = "POST"
        request.timeoutInterval = timeout ?? 60
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")

        // 严格按 RFC 3986 编码。原实现用 .urlQueryAllowed，
        // 它不会转义 & + = 等字符，库位名里带这些符号就会把表单拆坏。
        let body = [
            "sip_appkey=\(appKey.formURLEncoded)",
            "sip_timestamp=\(timestamp.formURLEncoded)",
            "sip_sign=\(sign.formURLEncoded)",
            "transactions=\(jsonBody.formURLEncoded)"
        ].joined(separator: "&")

        request.httpBody = body.data(using: .utf8)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let urlError as URLError {
            throw APIError.network(urlError.localizedDescription)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw APIError.network("响应无效")
        }

        let sipStatus = httpResponse.value(forHTTPHeaderField: "sip_status")
        let bodyString = String(data: data, encoding: .utf8) ?? ""

        if sipStatus == "9999" {
            guard !bodyString.isEmpty else { throw APIError.emptyResponse }
            return bodyString
        }

        // 服务端偶尔只返回 HTTP 200 + JSON 业务错误，没有 sip_status
        if sipStatus == nil, httpResponse.statusCode == 200,
           bodyString.hasPrefix("[") || bodyString.hasPrefix("{") {
            return bodyString
        }

        let message: String
        switch sipStatus {
        case "1001": message = "签名验证失败（请检查密码）"
        case "1002": message = "请求已过期（请检查手机时间）"
        case "1003", "1004", "1009": message = "账号认证失败，请重新登录"
        case "1005": message = "缺少 AppKey"
        case "1006": message = "缺少服务名"
        case "1007": message = "缺少签名"
        case "1008": message = "缺少时间戳"
        case "1010": message = "无权访问该服务"
        case "1011": message = "服务不存在"
        case "9998": message = "业务系统连接超时，请稍后重试"
        default: message = "SIP 状态码 \(sipStatus ?? "HTTP \(httpResponse.statusCode)")"
        }

        apiLogger.error("请求失败：\(message, privacy: .public)，body=\(bodyString.prefix(300), privacy: .public)")
        throw APIError.sip(message)
    }

    // MARK: - 解析

    func parseTransactionResponse(json: String) throws -> [TransactionResponse] {
        guard let data = json.data(using: .utf8) else {
            throw APIError.parse("JSON 数据无效")
        }

        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw APIError.parse("不是合法 JSON：\(json.prefix(120))")
        }

        guard let array = object as? [[String: Any]] else {
            throw APIError.parse("返回结构不是事务数组")
        }

        return array.map { dict in
            var response = TransactionResponse()
            response.id = dict["id"] as? String
            response.code = (dict["code"] as? NSNumber)?.int64Value ?? 0
            response.count = (dict["count"] as? NSNumber)?.int64Value ?? 0
            response.objectid = (dict["objectid"] as? NSNumber)?.int64Value ?? 0
            response.message = dict["message"] as? String

            if let rows = dict["rows"] as? [[Any]] {
                response.rows = rows.map { $0.map { AnyCodable($0) } }
            }
            return response
        }
    }

    static func makeTransactionId(prefix: String) -> String {
        "\(prefix)_\(Int64(Date().timeIntervalSince1970 * 1000))_\(Sequence.next())"
    }

    /// 保证同一毫秒内批量生成的临时事务 ID 不会重复
    enum Sequence {
        private static let lock = NSLock()
        private static var value: Int = 0
        static func next() -> Int {
            lock.lock()
            defer { lock.unlock() }
            value += 1
            return value
        }
    }
}

extension String {
    /// RFC 3986 严格编码：只保留 unreserved 字符
    var formURLEncoded: String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return addingPercentEncoding(withAllowedCharacters: allowed) ?? self
    }
}
