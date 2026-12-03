import Foundation

public enum DDCConstants {
    /// 7-bit I2C chip address for DDC/CI monitors (0x6E write / 0x6F read in 8-bit form).
    public static let chipAddress: UInt32 = 0x37
    /// Host source address in DDC/CI packets.
    public static let dataAddress: UInt32 = 0x51
    /// VCP code for display Luminance (hardware backlight brightness).
    public static let vcpBrightness: UInt8 = 0x10
    /// Expected length of a VCP Feature Reply message.
    public static let vcpReplyLength: Int = 11
}

public struct DDCValue: Equatable, Sendable {
    public let current: UInt16
    public let maximum: UInt16

    public init(current: UInt16, maximum: UInt16) {
        self.current = current
        self.maximum = maximum
    }

    public var normalized: Double {
        guard maximum > 0 else { return 0.0 }
        return min(max(Double(current) / Double(maximum), 0.0), 1.0)
    }
}

public enum DDCPacket {
    /// Computes the DDC/CI write XOR checksum over the given payload bytes.
    /// Initial value is `(chipAddress << 1) ^ dataAddress` (`0x6E ^ 0x51 = 0x3F`).
    public static func writeChecksum<C: Collection>(for payload: C) -> UInt8 where C.Element == UInt8 {
        let initial = UInt8((DDCConstants.chipAddress << 1) & 0xFF) ^ UInt8(DDCConstants.dataAddress & 0xFF)
        return payload.reduce(initial, ^)
    }

    /// Computes the DDC/CI read reply XOR checksum over the first 10 bytes of an 11-byte reply.
    /// Per VESA DDC/CI 1.1, slave-to-host checksum includes implicit host address `0x50`.
    public static func replyChecksum<C: Collection>(for bytes: C) -> UInt8 where C.Element == UInt8 {
        return bytes.reduce(0x50, ^)
    }

    /// Encodes a Set VCP Feature command (`[0x84, 0x03, code, hi, lo, checksum]`).
    public static func encodeSetVCP(code: UInt8, value: UInt16) -> [UInt8] {
        let highByte = UInt8((value >> 8) & 0xFF)
        let lowByte = UInt8(value & 0xFF)
        var packet: [UInt8] = [0x84, 0x03, code, highByte, lowByte, 0x00]
        packet[5] = writeChecksum(for: packet[0..<5])
        return packet
    }

    /// Encodes a Get VCP Feature request (`[0x82, 0x01, code, checksum]`).
    public static func encodeGetVCP(code: UInt8) -> [UInt8] {
        var packet: [UInt8] = [0x82, 0x01, code, 0x00]
        packet[3] = writeChecksum(for: packet[0..<3])
        return packet
    }

    /// Decodes an 11-byte Get VCP Feature Reply and verifies framing, result code, VCP code, and checksum.
    public static func decodeGetVCPReply(_ reply: [UInt8], expectedCode: UInt8) -> DDCValue? {
        guard reply.count >= DDCConstants.vcpReplyLength else {
            return nil
        }
        // Byte 0: source address (0x6E), Byte 1: length (0x88 = 8), Byte 2: VCP reply opcode (0x02)
        guard reply[0] == 0x6E, reply[1] == 0x88, reply[2] == 0x02 else {
            return nil
        }
        // Byte 3: result code (0x00 = No Error), Byte 4: VCP code
        guard reply[3] == 0x00, reply[4] == expectedCode else {
            return nil
        }
        let expectedChecksum = replyChecksum(for: reply[0..<10])
        guard reply[10] == expectedChecksum else {
            return nil
        }

        let maximum = (UInt16(reply[6]) << 8) | UInt16(reply[7])
        let current = (UInt16(reply[8]) << 8) | UInt16(reply[9])
        return DDCValue(current: current, maximum: maximum)
    }
}
