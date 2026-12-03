import Foundation
import MyDisplayCore
import XCTest

final class MyDisplayCoreTests: XCTestCase {
    // MARK: - DDCPacket

    func testEncodeGetVCPBrightnessPacket() {
        let packet = DDCPacket.encodeGetVCP(code: DDCConstants.vcpBrightness)
        XCTAssertEqual(packet.count, 4)
        XCTAssertEqual(packet[0], 0x82)
        XCTAssertEqual(packet[1], 0x01)
        XCTAssertEqual(packet[2], 0x10)
        // Checksum: 0x6E ^ 0x51 ^ 0x82 ^ 0x01 ^ 0x10 = 0xAC
        XCTAssertEqual(packet[3], 0x6E ^ 0x51 ^ 0x82 ^ 0x01 ^ 0x10)
    }

    func testEncodeSetVCPBrightnessPacket() {
        let packet50 = DDCPacket.encodeSetVCP(code: DDCConstants.vcpBrightness, value: 50)
        XCTAssertEqual(packet50.count, 6)
        XCTAssertEqual(Array(packet50[0..<5]), [0x84, 0x03, 0x10, 0x00, 50])
        XCTAssertEqual(packet50[5], 0x6E ^ 0x51 ^ 0x84 ^ 0x03 ^ 0x10 ^ 0x00 ^ 50)

        let packetHigh = DDCPacket.encodeSetVCP(code: DDCConstants.vcpBrightness, value: 0x012C)
        XCTAssertEqual(Array(packetHigh[0..<5]), [0x84, 0x03, 0x10, 0x01, 0x2C])
        XCTAssertEqual(packetHigh[5], 0x6E ^ 0x51 ^ 0x84 ^ 0x03 ^ 0x10 ^ 0x01 ^ 0x2C)
    }

    func testDecodeValidGetVCPReply() {
        // Max = 100 (0x0064), Current = 75 (0x004B)
        var reply: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 100, 0x00, 75, 0x00]
        reply[10] = DDCPacket.replyChecksum(for: reply[0..<10])

        let decoded = DDCPacket.decodeGetVCPReply(reply, expectedCode: DDCConstants.vcpBrightness)
        XCTAssertEqual(decoded, DDCValue(current: 75, maximum: 100))
        XCTAssertEqual(decoded?.normalized ?? -1, 0.75, accuracy: 1e-6)
    }

    func testDecodeRejectsBadChecksumOrMismatchedCode() {
        var badChecksum: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 100, 0x00, 50, 0xFF]
        badChecksum[10] = DDCPacket.replyChecksum(for: badChecksum[0..<10]) ^ 0x01
        XCTAssertNil(DDCPacket.decodeGetVCPReply(badChecksum, expectedCode: 0x10))

        var wrongCode: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x12, 0x00, 0x00, 100, 0x00, 50, 0x00]
        wrongCode[10] = DDCPacket.replyChecksum(for: wrongCode[0..<10])
        XCTAssertNil(DDCPacket.decodeGetVCPReply(wrongCode, expectedCode: 0x10))

        var errorReply: [UInt8] = [0x6E, 0x88, 0x02, 0x01, 0x10, 0x00, 0x00, 100, 0x00, 50, 0x00]
        errorReply[10] = DDCPacket.replyChecksum(for: errorReply[0..<10])
        XCTAssertNil(DDCPacket.decodeGetVCPReply(errorReply, expectedCode: 0x10))

        XCTAssertNil(DDCPacket.decodeGetVCPReply([0x6E, 0x88], expectedCode: 0x10))
    }

    // MARK: - EDIDParser

    func testEDIDParserExtractsIdentifiersAndDescriptors() {
        var edid = [UInt8](repeating: 0, count: 128)
        // Standard EDID header
        let header: [UInt8] = [0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00]
        edid.replaceSubrange(0..<8, with: header)

        // Vendor ID "TST" = 21108 = 0x5274 (big-endian)
        edid[8] = 0x52
        edid[9] = 0x74
        // Product ID 4660 = 0x1234 (little-endian)
        edid[10] = 0x34
        edid[11] = 0x12
        // Serial number 16909060 = 0x01020304 (little-endian)
        edid[12] = 0x04
        edid[13] = 0x03
        edid[14] = 0x02
        edid[15] = 0x01

        // Monitor name descriptor (tag 0xFC) at offset 54
        edid[54] = 0x00
        edid[55] = 0x00
        edid[56] = 0x00
        edid[57] = 0xFC
        edid[58] = 0x00
        let nameBytes = Array("TESTMON27\n".utf8)
        for (i, byte) in nameBytes.enumerated() {
            edid[59 + i] = byte
        }

        // Alphanumeric serial descriptor (tag 0xFF) at offset 72
        edid[72] = 0x00
        edid[73] = 0x00
        edid[74] = 0x00
        edid[75] = 0xFF
        edid[76] = 0x00
        let serialBytes = Array("TESTSERIAL01\n".utf8)
        for (i, byte) in serialBytes.enumerated() {
            edid[77 + i] = byte
        }

        let parsed = EDIDParser.parse(edid)
        XCTAssertEqual(parsed?.vendorID, 21_108)
        XCTAssertEqual(parsed?.productID, 4_660)
        XCTAssertEqual(parsed?.serialNumber, 16_909_060)
        XCTAssertEqual(parsed?.productName, "TESTMON27")
        XCTAssertEqual(parsed?.alphanumericSerial, "TESTSERIAL01")
    }

    func testEDIDParserRejectsInvalidData() {
        XCTAssertNil(EDIDParser.parse([UInt8](repeating: 0, count: 64)))
        XCTAssertNil(EDIDParser.parse([UInt8](repeating: 0, count: 128)))
    }

    // MARK: - BrightnessMath

    func testStandardStepsTraverse16SegmentsCleanly() {
        var value = 0.0
        for tick in 1...16 {
            value = BrightnessMath.step(from: value, direction: .up, fine: false)
            XCTAssertEqual(value, Double(tick) / 16.0, accuracy: 1e-9)
        }
        // Clamps at 1.0
        XCTAssertEqual(BrightnessMath.step(from: 1.0, direction: .up, fine: false), 1.0, accuracy: 1e-9)

        for tick in stride(from: 15, through: 0, by: -1) {
            value = BrightnessMath.step(from: value, direction: .down, fine: false)
            XCTAssertEqual(value, Double(tick) / 16.0, accuracy: 1e-9)
        }
        // Clamps at 0.0
        XCTAssertEqual(BrightnessMath.step(from: 0.0, direction: .down, fine: false), 0.0, accuracy: 1e-9)
    }

    func testFineStepsAreMonotonicOn100Scale() {
        var normalized = 0.0
        var previousHardware: UInt16 = 0
        for tick in 1...64 {
            normalized = BrightnessMath.step(from: normalized, direction: .up, fine: true)
            XCTAssertEqual(normalized, Double(tick) / 64.0, accuracy: 1e-9)
            let hw = BrightnessMath.toHardwareValue(normalized: normalized, maxValue: 100)
            XCTAssertGreaterThan(hw, previousHardware, "Each 1/64 fine step must advance integer hardware value on 0..100 scale")
            previousHardware = hw
        }
        XCTAssertEqual(previousHardware, 100)
    }

    func testStandardStepSnapsCleanlyFromFractionalFinePosition() {
        let fractional = 3.25 / 16.0
        XCTAssertEqual(BrightnessMath.step(from: fractional, direction: .up, fine: false), 4.0 / 16.0, accuracy: 1e-9)
        XCTAssertEqual(BrightnessMath.step(from: fractional, direction: .down, fine: false), 3.0 / 16.0, accuracy: 1e-9)
    }

    // MARK: - LaunchAgentManager

    func testLaunchAgentPlistIsValidXML() throws {
        let xml = LaunchAgentManager.generatePlist(
            executablePath: "/Users/test/Applications/MyDisplay.app/Contents/MacOS/myDisplay",
            logPath: "/Users/test/Library/Logs/myDisplay.log"
        )
        let data = try XCTUnwrap(xml.data(using: .utf8))
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )

        XCTAssertEqual(plist["Label"] as? String, LaunchAgentManager.label)
        XCTAssertEqual(
            plist["ProgramArguments"] as? [String],
            ["/Users/test/Applications/MyDisplay.app/Contents/MacOS/myDisplay", "daemon"]
        )
        XCTAssertEqual(plist["RunAtLoad"] as? Bool, true)
        XCTAssertEqual(plist["KeepAlive"] as? Bool, true)
        XCTAssertEqual(plist["ProcessType"] as? String, "Interactive")
    }
}
