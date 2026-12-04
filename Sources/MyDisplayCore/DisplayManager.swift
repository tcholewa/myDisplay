import AppKit
import CoreGraphics
import Foundation

public struct DisplaySnapshot: Sendable {
    public let displayID: CGDirectDisplayID
    public let name: String
    public let isBuiltin: Bool
    public let supportsDDC: Bool
    public let vendorID: UInt32
    public let productID: UInt32
    public let serialNumber: UInt32
    public let dispextPort: String?
    public let currentBrightness: UInt16?
    public let maxBrightness: UInt16
    public let normalizedBrightness: Double?

    public var percentBrightness: Int? {
        normalizedBrightness.map { BrightnessMath.percentFromNormalized($0) }
    }
}

public struct BrightnessUpdate: Sendable {
    public let displayID: CGDirectDisplayID
    public let displayName: String
    public let normalizedBrightness: Double
    public let hardwareValue: UInt16
    public let maxValue: UInt16
}

public final class DisplayManager: @unchecked Sendable {
    private struct ManagedDisplay {
        let discovered: DiscoveredDisplay
        var maxBrightness: UInt16
        var currentHardware: UInt16?
        var normalizedBrightness: Double
        var hasVerifiedRead: Bool
    }

    private let lock = NSLock()
    private let ddcQueue = DispatchQueue(label: "com.diffico.mydisplay.ddc", qos: .userInteractive)
    private var displays: [CGDirectDisplayID: ManagedDisplay] = [:]
    private var orderedIDs: [CGDirectDisplayID] = []

    // Coalescing write state (guarded by `lock`)
    private var pendingWrites: [CGDirectDisplayID: UInt16] = [:]
    private var isFlushing: Bool = false
    private let minWriteInterval: TimeInterval = 0.045

    private var reconfigurationRegistered = false
    private var wakeObserver: NSObjectProtocol?
    private var pendingRefreshWorkItem: DispatchWorkItem?

    public init() {}

    deinit {
        stopObservingSystemEvents()
    }

    /// Scans connected displays and optionally queries each DDC monitor's live brightness.
    public func refreshDisplays(readHardwareBrightness: Bool = true) {
        let discovered = AppleSiliconDDC.discoverDisplays()

        lock.lock()
        let previous = displays
        var nextDisplays: [CGDirectDisplayID: ManagedDisplay] = [:]
        var nextOrder: [CGDirectDisplayID] = []

        for item in discovered {
            let existing = previous[item.displayID]
            let managed = ManagedDisplay(
                discovered: item,
                maxBrightness: existing?.maxBrightness ?? 100,
                currentHardware: existing?.currentHardware,
                normalizedBrightness: existing?.normalizedBrightness ?? 0.5,
                hasVerifiedRead: existing?.hasVerifiedRead ?? false
            )
            nextDisplays[item.displayID] = managed
            nextOrder.append(item.displayID)
        }

        displays = nextDisplays
        orderedIDs = nextOrder
        lock.unlock()

        if readHardwareBrightness {
            for item in discovered where item.supportsDDC {
                _ = readAndCacheBrightnessSync(for: item.displayID)
            }
        }
    }

    public func refreshDisplaysAsync(delay: TimeInterval = 0.0) {
        lock.lock()
        pendingRefreshWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.refreshDisplays(readHardwareBrightness: true)
        }
        pendingRefreshWorkItem = workItem
        lock.unlock()

        ddcQueue.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    public func allDisplays() -> [DisplaySnapshot] {
        lock.lock()
        let ids = orderedIDs
        let map = displays
        lock.unlock()

        return ids.compactMap { id in
            guard let item = map[id] else { return nil }
            return makeSnapshot(from: item)
        }
    }

    public func snapshot(for displayID: CGDirectDisplayID) -> DisplaySnapshot? {
        lock.lock()
        let item = displays[displayID]
        lock.unlock()
        return item.map(makeSnapshot(from:))
    }

    /// Fast, lock-only check safe to call directly from a CGEventTap callback.
    public func isExternalDDCDisplay(_ displayID: CGDirectDisplayID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let item = displays[displayID] else { return false }
        return item.discovered.supportsDDC
    }

    /// Resolves a display matching an optional CLI selector (numeric display ID or case-insensitive name substring).
    public func resolveExternalDisplay(matching query: String? = nil) -> DisplaySnapshot? {
        let external = allDisplays().filter { $0.supportsDDC }
        guard let query, !query.isEmpty else {
            let mainID = CGMainDisplayID()
            return external.first(where: { $0.displayID == mainID }) ?? external.first
        }
        if let numericID = UInt32(query),
           let exact = external.first(where: { $0.displayID == numericID })
        {
            return exact
        }
        let needle = query.lowercased()
        return external.first(where: { $0.name.lowercased().contains(needle) })
    }

    /// Synchronously reads live brightness from hardware via DDC/CI and updates cached state.
    public func readBrightnessSync(for displayID: CGDirectDisplayID) -> DDCValue? {
        ddcQueue.sync {
            readAndCacheBrightnessSync(for: displayID)
        }
    }

    /// Adjusts brightness by one standard (1/16) or fine (1/64) step, updating cache immediately
    /// and coalescing hardware DDC writes on the background queue.
    public func adjustBrightness(
        displayID: CGDirectDisplayID,
        direction: BrightnessDirection,
        fine: Bool,
        synchronous: Bool = false
    ) -> BrightnessUpdate? {
        lock.lock()
        guard var item = displays[displayID], item.discovered.supportsDDC else {
            lock.unlock()
            return nil
        }

        let nextNormalized = BrightnessMath.step(
            from: item.normalizedBrightness,
            direction: direction,
            fine: fine
        )
        let hardwareValue = BrightnessMath.toHardwareValue(
            normalized: nextNormalized,
            maxValue: item.maxBrightness
        )
        item.normalizedBrightness = nextNormalized
        item.currentHardware = hardwareValue
        displays[displayID] = item
        let transport = item.discovered.transport
        let name = item.discovered.name
        let maxBrightness = item.maxBrightness
        lock.unlock()

        if synchronous {
            ddcQueue.sync {
                _ = transport?.writeVCP(code: DDCConstants.vcpBrightness, value: hardwareValue)
            }
        } else {
            enqueueCoalescedWrite(displayID: displayID, hardwareValue: hardwareValue)
        }

        return BrightnessUpdate(
            displayID: displayID,
            displayName: name,
            normalizedBrightness: nextNormalized,
            hardwareValue: hardwareValue,
            maxValue: maxBrightness
        )
    }

    /// Sets brightness to an explicit percentage `[0, 100]`.
    public func setBrightness(
        displayID: CGDirectDisplayID,
        percent: Double,
        synchronous: Bool = false
    ) -> BrightnessUpdate? {
        lock.lock()
        guard var item = displays[displayID], item.discovered.supportsDDC else {
            lock.unlock()
            return nil
        }

        let normalized = BrightnessMath.normalizedFromPercent(percent)
        let hardwareValue = BrightnessMath.toHardwareValue(
            normalized: normalized,
            maxValue: item.maxBrightness
        )
        item.normalizedBrightness = normalized
        item.currentHardware = hardwareValue
        displays[displayID] = item
        let transport = item.discovered.transport
        let name = item.discovered.name
        let maxBrightness = item.maxBrightness
        lock.unlock()

        if synchronous {
            ddcQueue.sync {
                _ = transport?.writeVCP(code: DDCConstants.vcpBrightness, value: hardwareValue)
            }
        } else {
            enqueueCoalescedWrite(displayID: displayID, hardwareValue: hardwareValue)
        }

        return BrightnessUpdate(
            displayID: displayID,
            displayName: name,
            normalizedBrightness: normalized,
            hardwareValue: hardwareValue,
            maxValue: maxBrightness
        )
    }

    public func startObservingSystemEvents() {
        lock.lock()
        let shouldRegisterReconfig = !reconfigurationRegistered
        reconfigurationRegistered = true
        lock.unlock()

        if shouldRegisterReconfig {
            let userInfo = Unmanaged.passUnretained(self).toOpaque()
            CGDisplayRegisterReconfigurationCallback(displayReconfigurationCallback, userInfo)
        }

        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                self?.refreshDisplaysAsync(delay: 1.5)
            }
        }
    }

    public func stopObservingSystemEvents() {
        lock.lock()
        let wasRegistered = reconfigurationRegistered
        reconfigurationRegistered = false
        pendingRefreshWorkItem?.cancel()
        pendingRefreshWorkItem = nil
        lock.unlock()

        if wasRegistered {
            let userInfo = Unmanaged.passUnretained(self).toOpaque()
            CGDisplayRemoveReconfigurationCallback(displayReconfigurationCallback, userInfo)
        }

        if let observer = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            wakeObserver = nil
        }
    }

    private func readAndCacheBrightnessSync(for displayID: CGDirectDisplayID) -> DDCValue? {
        lock.lock()
        let transport = displays[displayID]?.discovered.transport
        lock.unlock()

        guard let transport, let value = transport.readVCP(code: DDCConstants.vcpBrightness) else {
            return nil
        }

        let effectiveMax = value.maximum > 0 ? value.maximum : 100
        let normalized = BrightnessMath.toNormalized(hardwareValue: value.current, maxValue: effectiveMax)

        lock.lock()
        if var item = displays[displayID] {
            item.maxBrightness = effectiveMax
            item.currentHardware = value.current
            item.normalizedBrightness = normalized
            item.hasVerifiedRead = true
            displays[displayID] = item
        }
        lock.unlock()

        return DDCValue(current: value.current, maximum: effectiveMax)
    }

    private func enqueueCoalescedWrite(displayID: CGDirectDisplayID, hardwareValue: UInt16) {
        lock.lock()
        pendingWrites[displayID] = hardwareValue
        let shouldStart = !isFlushing
        if shouldStart {
            isFlushing = true
        }
        lock.unlock()

        if shouldStart {
            ddcQueue.async { [weak self] in
                self?.flushPendingWritesLoop()
            }
        }
    }

    private func flushPendingWritesLoop() {
        while true {
            lock.lock()
            guard let (displayID, value) = pendingWrites.first else {
                isFlushing = false
                lock.unlock()
                return
            }
            pendingWrites.removeValue(forKey: displayID)
            let transport = displays[displayID]?.discovered.transport
            lock.unlock()

            _ = transport?.writeVCP(code: DDCConstants.vcpBrightness, value: value)
            Thread.sleep(forTimeInterval: minWriteInterval)
        }
    }

    private func makeSnapshot(from item: ManagedDisplay) -> DisplaySnapshot {
        DisplaySnapshot(
            displayID: item.discovered.displayID,
            name: item.discovered.name,
            isBuiltin: item.discovered.isBuiltin,
            supportsDDC: item.discovered.supportsDDC,
            vendorID: item.discovered.vendorID,
            productID: item.discovered.productID,
            serialNumber: item.discovered.serialNumber,
            dispextPort: item.discovered.dispextPort,
            currentBrightness: item.currentHardware,
            maxBrightness: item.maxBrightness,
            normalizedBrightness: item.discovered.supportsDDC ? item.normalizedBrightness : nil
        )
    }
}

private func displayReconfigurationCallback(
    display: CGDirectDisplayID,
    flags: CGDisplayChangeSummaryFlags,
    userInfo: UnsafeMutableRawPointer?
) {
    guard !flags.contains(.beginConfigurationFlag), let userInfo else { return }
    let manager = Unmanaged<DisplayManager>.fromOpaque(userInfo).takeUnretainedValue()
    manager.refreshDisplaysAsync(delay: 1.0)
}
