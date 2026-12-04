import Foundation

// MARK: - Query Transaction Models

struct QueryParam: Codable {
    let table: String
    let columns: [String]
    let start: Int64
    let range: Int64
    let params: [String: AnyCodable]?
    let count: Bool?
    let orderby: [OrderByItem]?

    struct OrderByItem: Codable {
        let column: String
        let asc: Bool
    }

    init(table: String,
         columns: [String],
         start: Int64 = 0,
         range: Int64 = 0,
         params: [String: AnyCodable]? = nil,
         count: Bool? = nil,
         orderby: [OrderByItem]? = nil) {
        self.table = table
        self.columns = columns
        self.start = start
        self.range = range
        self.params = params
        self.count = count
        self.orderby = orderby
    }
}

struct QueryTransaction: Codable {
    let id: String
    let command: String
    let params: QueryParam

    init(id: String, command: String = "Query", params: QueryParam) {
        self.id = id
        self.command = command
        self.params = params
    }
}

// MARK: - Object Create / Modify Transaction Models

struct ObjectCreateParam: Codable {
    let table: String
    let M_INVENTORY_ID__DOCNO: String
    let M_PRODUCT_ID__NAME: String
    let M_ATTRIBUTESETINSTANCE_ID__ID: Int
    let SHELFNO: String
    let QTY: Int

    init(table: String, docno: String, barcode: String, shelfNo: String, qty: Int) {
        self.table = table
        self.M_INVENTORY_ID__DOCNO = docno
        self.M_PRODUCT_ID__NAME = barcode
        self.M_ATTRIBUTESETINSTANCE_ID__ID = 0
        self.SHELFNO = shelfNo
        self.QTY = qty
    }
}

struct ObjectCreateTransaction: Codable {
    let id: String
    let command: String
    let params: ObjectCreateParam

    init(transactionId: String, docno: String, barcode: String, shelfNo: String, qty: Int) {
        self.id = transactionId
        self.command = "ObjectCreate"
        self.params = ObjectCreateParam(table: "M_INVENTORY_SHELFITEM", docno: docno, barcode: barcode, shelfNo: shelfNo, qty: qty)
    }
}

struct ObjectModifyParam: Codable {
    let table: String
    let qty: Int
    let partial_update: Bool?
    let id: Int64

    init(table: String, qty: Int, id: Int64) {
        self.table = table
        self.qty = qty
        self.partial_update = true
        self.id = id
    }
}

struct ObjectModifyTransaction: Codable {
    let id: String
    let command: String
    let params: ObjectModifyParam

    init(id: String, burgeonId: Int64, qty: Int) {
        self.id = id
        self.command = "ObjectModify"
        self.params = ObjectModifyParam(table: "M_INVENTORY_SHELFITEM", qty: qty, id: burgeonId)
    }
}

// MARK: - 类型擦除编码

/// 把任意 Encodable 装进同一数组再编码。
///
/// 原实现用 `AnyCodable(ObjectModifyTransaction(...))`：`AnyCodable.encode(to:)`
/// 只认识 Int/Double/String/Bool/Array/Dictionary，遇到自定义结构体会走
/// `encodeNil()`，于是上传报文实际是 `[null, null, ...]`，服务端永远报错。
struct EncodableBox: Encodable {
    private let encodeClosure: (Encoder) throws -> Void

    init<T: Encodable>(_ value: T) {
        encodeClosure = { encoder in try value.encode(to: encoder) }
    }

    func encode(to encoder: Encoder) throws {
        try encodeClosure(encoder)
    }
}

// MARK: - Transaction Response

struct TransactionResponse {
    var id: String?
    var code: Int64 = 0
    var count: Int64 = 0
    var message: String?
    var objectid: Int64 = 0
    var rows: [[AnyCodable]]?

    var isOK: Bool { code == 0 }
}

// MARK: - AnyCodable

struct AnyCodable: Codable {
    var value: Any

    init(_ value: Any) {
        self.value = value
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let boolVal = try? container.decode(Bool.self) {
            value = boolVal
        } else if let intVal = try? container.decode(Int64.self) {
            value = intVal
        } else if let doubleVal = try? container.decode(Double.self) {
            value = doubleVal
        } else if let stringVal = try? container.decode(String.self) {
            value = stringVal
        } else if let arrayVal = try? container.decode([AnyCodable].self) {
            value = arrayVal.map { $0.value }
        } else if let dictVal = try? container.decode([String: AnyCodable].self) {
            value = dictVal.mapValues { $0.value }
        } else {
            value = NSNull()
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch value {
        case let nested as AnyCodable:
            // 嵌套条件（如 expr1 里的 {column, condition}）必须递归编码，
            // 否则会落进 default 分支变成 null，服务端收到空条件。
            try nested.encode(to: encoder)
        case let nested as [String: AnyCodable]:
            try container.encode(nested.mapValues { AnyCodable($0.value) })
        case let nested as [AnyCodable]:
            try container.encode(nested.map { AnyCodable($0.value) })
        case let val as Bool:
            try container.encode(val)
        case let val as Int64:
            try container.encode(val)
        case let val as Int:
            try container.encode(val)
        case let val as Double:
            try container.encode(val)
        case let val as String:
            try container.encode(val)
        case let val as [Any]:
            try container.encode(val.map { AnyCodable($0) })
        case let val as [String: Any]:
            try container.encode(val.mapValues { AnyCodable($0) })
        default:
            try container.encodeNil()
        }
    }

    /// 统一转字符串：服务端同一列有时返回字符串、有时返回数字
    var stringValue: String {
        switch value {
        case let string as String:
            return string
        case let number as NSNumber:
            // 整数不要输出成 "1.0"
            let doubleValue = number.doubleValue
            if doubleValue == doubleValue.rounded(), abs(doubleValue) < 9e15 {
                return String(number.int64Value)
            }
            return number.stringValue
        case let int as Int:
            return String(int)
        case let int64 as Int64:
            return String(int64)
        case let double as Double:
            return double == double.rounded() ? String(Int64(double)) : String(double)
        case let bool as Bool:
            return bool ? "true" : "false"
        case is NSNull:
            return ""
        default:
            return String(describing: value)
        }
    }

    var int64Value: Int64 {
        switch value {
        case let int64 as Int64: return int64
        case let int as Int: return Int64(int)
        case let number as NSNumber: return number.int64Value
        case let double as Double: return Int64(double)
        case let string as String: return Int64(string) ?? 0
        default: return 0
        }
    }

    var intValue: Int { Int(int64Value) }
}
