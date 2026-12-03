import Foundation

public struct EDIDInfo: Equatable, Sendable {
    public let vendorID: UInt32
    public let productID: UInt32
    public let serialNumber: UInt32
    public let productName: String?
    public let alphanumericSerial: String?

    public init(
        vendorID: UInt32,
        productID: UInt32,
        serialNumber: UInt32,
        productName: String? = nil,
        alphanumericSerial: String? = nil
    ) {
        self.vendorID = vendorID
        self.productID = productID
        self.serialNumber = serialNumber
        self.productName = productName
        self.alphanumericSerial = alphanumericSerial
    }
}

public enum EDIDParser {
    private static let expectedHeader: [UInt8] = [0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00]

    public static func parse(_ data: Data) -> EDIDInfo? {
        let bytes = [UInt8](data)
        return parse(bytes)
    }

    public static func parse(_ bytes: [UInt8]) -> EDIDInfo? {
        guard bytes.count >= 128 else { return nil }
        guard Array(bytes[0..<8]) == expectedHeader else { return nil }

        // Manufacturer ID (bytes 8..9, big-endian EISA 16-bit ID matching CGDisplayVendorNumber)
        let vendorID = (UInt32(bytes[8]) << 8) | UInt32(bytes[9])
        // Product ID (bytes 10..11, little-endian matching CGDisplayModelNumber)
        let productID = UInt32(bytes[10]) | (UInt32(bytes[11]) << 8)
        // 32-bit Serial Number (bytes 12..15, little-endian matching CGDisplaySerialNumber)
        let serialNumber =
            UInt32(bytes[12]) |
            (UInt32(bytes[13]) << 8) |
            (UInt32(bytes[14]) << 16) |
            (UInt32(bytes[15]) << 24)

        var productName: String?
        var alphanumericSerial: String?

        // Four 18-byte descriptor blocks at offsets 54, 72, 90, 108
        for descriptorOffset in stride(from: 54, through: 108, by: 18) {
            if bytes[descriptorOffset] == 0x00,
               bytes[descriptorOffset + 1] == 0x00,
               bytes[descriptorOffset + 2] == 0x00
            {
                let tag = bytes[descriptorOffset + 3]
                let textRange = (descriptorOffset + 5)..<(descriptorOffset + 18)
                let rawText = decodeDescriptorText(bytes[textRange])
                if tag == 0xFC, !rawText.isEmpty {
                    productName = rawText
                } else if tag == 0xFF, !rawText.isEmpty {
                    alphanumericSerial = rawText
                }
            }
        }

        return EDIDInfo(
            vendorID: vendorID,
            productID: productID,
            serialNumber: serialNumber,
            productName: productName,
            alphanumericSerial: alphanumericSerial
        )
    }

    private static func decodeDescriptorText(_ slice: ArraySlice<UInt8>) -> String {
        var chars: [UInt8] = []
        for byte in slice {
            if byte == 0x0A || byte == 0x00 {
                break
            }
            chars.append(byte)
        }
        return String(bytes: chars, encoding: .ascii)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}
