import SwiftData
import Foundation

@Model
final class Product {
    @Attribute(.unique) var barcode: String
    var name: String
    var size: String
    var category: String
    var updatedAt: Double

    init(barcode: String, name: String, size: String, category: String, updatedAt: Double = Date().timeIntervalSince1970) {
        self.barcode = barcode
        self.name = name
        self.size = size
        self.category = category
        self.updatedAt = updatedAt
    }
}
