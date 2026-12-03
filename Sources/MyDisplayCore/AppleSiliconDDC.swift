import CAppleSiliconDDC
import ColorSync
import CoreGraphics
import Foundation
import IOKit

public final class AVServiceTransport: @unchecked Sendable {
    private let service: IOAVService
    public let dispextPort: String?
    public let edid: EDIDInfo?

    public init(service: IOAVService, dispextPort: String?, edid: EDIDInfo?) {
        self.service = service
        self.dispextPort = dispextPort
        self.edid = edid
    }

    public func readVCP(
        code: UInt8 = DDCConstants.vcpBrightness,
        retries: Int = 3,
        readDelayMicroseconds: useconds_t = 45_000
    ) -> DDCValue? {
        var request = DDCPacket.encodeGetVCP(code: code)
        var reply = [UInt8](repeating: 0, count: DDCConstants.vcpReplyLength)

        for attempt in 0..<max(retries, 1) {
            let writeStatus = request.withUnsafeMutableBytes { buf -> IOReturn in
                guard let base = buf.baseAddress else { return kIOReturnBadArgument }
                return IOAVServiceWriteI2C(
                    service,
                    DDCConstants.chipAddress,
                    DDCConstants.dataAddress,
                    base,
                    UInt32(buf.count)
                )
            }

            if writeStatus == KERN_SUCCESS {
                usleep(readDelayMicroseconds)
                reply.withUnsafeMutableBytes { buf in
                    if let base = buf.baseAddress {
                        memset(base, 0, buf.count)
                    }
                }

                let readStatus = reply.withUnsafeMutableBytes { buf -> IOReturn in
                    guard let base = buf.baseAddress else { return kIOReturnBadArgument }
                    return IOAVServiceReadI2C(
                        service,
                        DDCConstants.chipAddress,
                        0,
                        base,
                        UInt32(buf.count)
                    )
                }

                if readStatus == KERN_SUCCESS,
                   let value = DDCPacket.decodeGetVCPReply(reply, expectedCode: code)
                {
                    return value
                }
            }

            if attempt + 1 < retries {
                usleep(25_000)
            }
        }

        return nil
    }

    @discardableResult
    public func writeVCP(
        code: UInt8 = DDCConstants.vcpBrightness,
        value: UInt16,
        writeCycles: Int = 2,
        cycleDelayMicroseconds: useconds_t = 10_000
    ) -> Bool {
        var packet = DDCPacket.encodeSetVCP(code: code, value: value)
        var succeeded = false

        for cycle in 0..<max(writeCycles, 1) {
            let status = packet.withUnsafeMutableBytes { buf -> IOReturn in
                guard let base = buf.baseAddress else { return kIOReturnBadArgument }
                return IOAVServiceWriteI2C(
                    service,
                    DDCConstants.chipAddress,
                    DDCConstants.dataAddress,
                    base,
                    UInt32(buf.count)
                )
            }
            if status == KERN_SUCCESS {
                succeeded = true
            }
            if cycle + 1 < writeCycles {
                usleep(cycleDelayMicroseconds)
            }
        }

        return succeeded
    }
}

public struct DiscoveredDisplay: Sendable {
    public let displayID: CGDirectDisplayID
    public let name: String
    public let isBuiltin: Bool
    public let vendorID: UInt32
    public let productID: UInt32
    public let serialNumber: UInt32
    public let uuidString: String?
    public let dispextPort: String?
    public let transport: AVServiceTransport?

    public var supportsDDC: Bool {
        !isBuiltin && transport != nil
    }
}

public enum AppleSiliconDDC {
    private struct CLCDMetadata {
        let uuidString: String
        let dispextPort: String?
        let productName: String?
    }

    /// Discovers all online displays and matches external displays to their Apple Silicon `IOAVService` transport.
    public static func discoverDisplays() -> [DiscoveredDisplay] {
        let onlineIDs = onlineDisplayIDs()
        let clcdByUUID = collectCLCDMetadata()
        var availableTransports = collectExternalAVServices()

        var results: [DiscoveredDisplay] = []

        for displayID in onlineIDs {
            let isBuiltin = CGDisplayIsBuiltin(displayID) != 0
            let vendorID = CGDisplayVendorNumber(displayID)
            let productID = CGDisplayModelNumber(displayID)
            let serialNumber = CGDisplaySerialNumber(displayID)
            let uuidString = displayUUIDString(for: displayID)
            let clcd = uuidString.flatMap { clcdByUUID[$0] }

            var matchedTransport: AVServiceTransport?
            if !isBuiltin {
                matchedTransport = takeBestMatchingTransport(
                    from: &availableTransports,
                    dispextPort: clcd?.dispextPort,
                    vendorID: vendorID,
                    productID: productID,
                    serialNumber: serialNumber
                )
            }

            let resolvedName =
                clcd?.productName
                ?? matchedTransport?.edid?.productName
                ?? (isBuiltin ? "Built-in Display" : "External Display \(displayID)")

            results.append(
                DiscoveredDisplay(
                    displayID: displayID,
                    name: resolvedName,
                    isBuiltin: isBuiltin,
                    vendorID: vendorID,
                    productID: productID,
                    serialNumber: serialNumber,
                    uuidString: uuidString,
                    dispextPort: clcd?.dispextPort ?? matchedTransport?.dispextPort,
                    transport: matchedTransport
                )
            )
        }

        return results
    }

    private static func onlineDisplayIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else {
            return []
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else {
            return []
        }
        return Array(ids.prefix(Int(count)))
    }

    private static func displayUUIDString(for displayID: CGDirectDisplayID) -> String? {
        guard let unmanagedUUID = CGDisplayCreateUUIDFromDisplayID(displayID) else {
            return nil
        }
        let uuid = unmanagedUUID.takeRetainedValue()
        return CFUUIDCreateString(kCFAllocatorDefault, uuid) as String?
    }

    private static func collectCLCDMetadata() -> [String: CLCDMetadata] {
        var result: [String: CLCDMetadata] = [:]
        guard let matching = IOServiceMatching("AppleCLCD2") else { return result }

        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return result
        }
        defer { IOObjectRelease(iterator) }

        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            defer { IOObjectRelease(service) }

            guard let uuid = IORegistryEntryCreateCFProperty(
                service,
                "IOMFBUUID" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? String else {
                continue
            }

            let dispextPort = parentDispextName(for: service)
            let productName = extractProductName(from: service)
            result[uuid] = CLCDMetadata(
                uuidString: uuid,
                dispextPort: dispextPort,
                productName: productName
            )
        }

        return result
    }

    private static func collectExternalAVServices() -> [AVServiceTransport] {
        var transports: [AVServiceTransport] = []
        guard let matching = IOServiceMatching("DCPAVServiceProxy") else { return transports }

        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return transports
        }
        defer { IOObjectRelease(iterator) }

        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            defer { IOObjectRelease(service) }

            let location = IORegistryEntryCreateCFProperty(
                service,
                "Location" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? String

            guard location == "External" else { continue }

            let dispextPort = parentDispextName(for: service)
            guard let avService = IOAVServiceCreateWithService(kCFAllocatorDefault, service) else {
                continue
            }

            var unmanagedEDID: Unmanaged<CFData>?
            let edidStatus = IOAVServiceCopyEDID(avService, &unmanagedEDID)
            let edidData: Data? = (edidStatus == KERN_SUCCESS) ? (unmanagedEDID?.takeRetainedValue() as Data?) : nil
            let edidInfo = edidData.flatMap { EDIDParser.parse($0) }

            // Skip inactive embedded-pipe proxy (e.g., dispextE with no external EDID)
            if dispextPort == "dispextE", edidInfo == nil {
                continue
            }

            transports.append(
                AVServiceTransport(
                    service: avService,
                    dispextPort: dispextPort,
                    edid: edidInfo
                )
            )
        }

        return transports
    }

    private static func takeBestMatchingTransport(
        from candidates: inout [AVServiceTransport],
        dispextPort: String?,
        vendorID: UInt32,
        productID: UInt32,
        serialNumber: UInt32
    ) -> AVServiceTransport? {
        // 1. Exact IOKit dispextN port match (deterministic even for identical twin monitors)
        if let port = dispextPort,
           let idx = candidates.firstIndex(where: { $0.dispextPort == port })
        {
            return candidates.remove(at: idx)
        }

        // 2. Exact EDID match on vendor + product + serial
        if let idx = candidates.firstIndex(where: { candidate in
            guard let edid = candidate.edid else { return false }
            return edid.vendorID == vendorID &&
                edid.productID == productID &&
                edid.serialNumber == serialNumber
        }) {
            return candidates.remove(at: idx)
        }

        // 3. EDID match on vendor + product
        if let idx = candidates.firstIndex(where: { candidate in
            guard let edid = candidate.edid else { return false }
            return edid.vendorID == vendorID && edid.productID == productID
        }) {
            return candidates.remove(at: idx)
        }

        // 4. Last-resort fallback if a single non-embedded external transport remains
        if candidates.count == 1, candidates[0].dispextPort != "dispextE" {
            return candidates.remove(at: 0)
        }

        return nil
    }

    private static func parentDispextName(for entry: io_registry_entry_t) -> String? {
        var current: io_registry_entry_t = entry
        IOObjectRetain(current)
        defer { IOObjectRelease(current) }

        for _ in 0..<6 {
            var parent: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent) == KERN_SUCCESS else {
                break
            }
            IOObjectRelease(current)
            current = parent

            var nameBuf = [CChar](repeating: 0, count: 128)
            guard IORegistryEntryGetName(current, &nameBuf) == KERN_SUCCESS else { continue }
            let rawName = String(decoding: nameBuf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)

            // Match either "dispext0:dcpav-service-epic:0" or "dispext0@88000000" or "dcpext0@89C00000"
            if rawName.hasPrefix("dispext") {
                let prefix = rawName.split(whereSeparator: { $0 == ":" || $0 == "@" }).first
                if let prefix { return String(prefix) }
            } else if rawName.hasPrefix("dcpext") {
                let prefix = rawName.split(whereSeparator: { $0 == ":" || $0 == "@" || $0 == "-" }).first
                if let prefix {
                    return String(prefix).replacingOccurrences(of: "dcpext", with: "dispext")
                }
            }
        }
        return nil
    }

    private static func extractProductName(from service: io_service_t) -> String? {
        guard let attrs = IORegistryEntryCreateCFProperty(
            service,
            "DisplayAttributes" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() as? [String: Any],
              let productAttrs = attrs["ProductAttributes"] as? [String: Any],
              let productName = productAttrs["ProductName"] as? String,
              !productName.isEmpty
        else {
            return nil
        }
        return productName
    }
}
