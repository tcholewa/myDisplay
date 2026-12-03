import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import MyDisplayCore

@MainActor
final class BrightnessKeyTap {
    private static let nxSysDefinedRawValue: UInt32 = 14
    private static let nxSubtypeAuxControlButtons: Int16 = 8
    private static let nxKeyTypeBrightnessUp: Int = 2
    private static let nxKeyTypeBrightnessDown: Int = 3
    private static let keyStateDown: Int = 0x0A
    private static let keyStateUp: Int = 0x0B

    // Standard macOS external keyboard brightness key codes (F14 / F15 and virtual brightness keys)
    private static let keyCodeF14: Int64 = 107
    private static let keyCodeF15: Int64 = 113
    private static let keyCodeBrightnessDown: Int64 = 145
    private static let keyCodeBrightnessUp: Int64 = 144

    private let displayManager: DisplayManager
    private let onBrightnessKey: @MainActor (CGDirectDisplayID, BrightnessDirection, Bool) -> Void
    private let debugLogEvents: Bool

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var permissionPollTimer: Timer?
    private var loggedPermissionWarning = false

    init(
        displayManager: DisplayManager,
        debugLogEvents: Bool = false,
        onBrightnessKey: @escaping @MainActor (CGDirectDisplayID, BrightnessDirection, Bool) -> Void
    ) {
        self.displayManager = displayManager
        self.debugLogEvents = debugLogEvents
        self.onBrightnessKey = onBrightnessKey
    }

    func start() {
        if installTap() {
            fputs("[myDisplay] Keyboard tap active.\n", stderr)
            fflush(stderr)
            return
        }

        if !loggedPermissionWarning {
            loggedPermissionWarning = true
            fputs(
                "[myDisplay] Accessibility permission not granted yet. Enable MyDisplay.app in System Settings -> Privacy & Security -> Accessibility (or run `mydisplay permissions`). Waiting...\n",
                stderr
            )
            fflush(stderr)
        }

        startPermissionPolling()
    }

    func stop() {
        permissionPollTimer?.invalidate()
        permissionPollTimer = nil

        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        runLoopSource = nil
        eventTap = nil
    }

    private func startPermissionPolling() {
        permissionPollTimer?.invalidate()
        permissionPollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if AXIsProcessTrusted(), self.installTap() {
                    self.permissionPollTimer?.invalidate()
                    self.permissionPollTimer = nil
                    fputs("[myDisplay] Accessibility permission granted; keyboard tap active.\n", stderr)
                    fflush(stderr)
                }
            }
        }
    }

    @discardableResult
    private func installTap() -> Bool {
        guard eventTap == nil else { return true }
        guard AXIsProcessTrusted() else { return false }

        let eventMask: CGEventMask =
            (1 << Self.nxSysDefinedRawValue) |
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue)

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: brightnessTapCallback,
            userInfo: userInfo
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        eventTap = tap
        runLoopSource = source
        return true
    }

    fileprivate func shouldConsumeEvent(
        type: CGEventType,
        event: CGEvent
    ) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return false
        }

        if debugLogEvents {
            logDebugEvent(type: type, event: event)
        }

        guard let parsed = parseBrightnessEvent(type: type, event: event) else {
            return false
        }

        let targetDisplayID = resolveCursorDisplayID()
        guard displayManager.isExternalDDCDisplay(targetDisplayID) else {
            // Leave built-in and non-DDC displays to macOS native handling
            return false
        }

        if parsed.isKeyDown {
            let direction = parsed.direction
            let fine = parsed.isFine
            DispatchQueue.main.async { [weak self] in
                self?.onBrightnessKey(targetDisplayID, direction, fine)
            }
        }

        // Consume both keyDown and keyUp for external DDC displays
        return true
    }

    private struct ParsedKeyEvent {
        let direction: BrightnessDirection
        let isKeyDown: Bool
        let isFine: Bool
    }

    private func parseBrightnessEvent(type: CGEventType, event: CGEvent) -> ParsedKeyEvent? {
        let flags = event.flags

        // Pass through Command, Control, or bare Option (Option+Brightness opens Display Settings)
        if flags.contains(.maskCommand) || flags.contains(.maskControl) {
            return nil
        }
        let hasOption = flags.contains(.maskAlternate)
        let hasShift = flags.contains(.maskShift)
        if hasOption && !hasShift {
            return nil
        }
        let isFine = hasOption && hasShift

        // 1. Standard Apple media brightness keys (NX_SYSDEFINED)
        if type.rawValue == Self.nxSysDefinedRawValue {
            guard let nsEvent = NSEvent(cgEvent: event),
                  nsEvent.subtype.rawValue == Self.nxSubtypeAuxControlButtons
            else {
                return nil
            }

            let data1 = nsEvent.data1
            let keyCode = (data1 & 0xFFFF0000) >> 16
            let keyFlags = data1 & 0x0000FFFF
            let keyState = (keyFlags & 0xFF00) >> 8

            let direction: BrightnessDirection
            switch keyCode {
            case Self.nxKeyTypeBrightnessUp:
                direction = .up
            case Self.nxKeyTypeBrightnessDown:
                direction = .down
            default:
                return nil
            }

            if keyState == Self.keyStateDown {
                return ParsedKeyEvent(direction: direction, isKeyDown: true, isFine: isFine)
            } else if keyState == Self.keyStateUp {
                return ParsedKeyEvent(direction: direction, isKeyDown: false, isFine: isFine)
            }
            return nil
        }

        // 2. External keyboard F14/F15 or macOS virtual brightness keycodes (145/144)
        if type == .keyDown || type == .keyUp {
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            let direction: BrightnessDirection
            switch keyCode {
            case Self.keyCodeF14, Self.keyCodeBrightnessDown:
                direction = .down
            case Self.keyCodeF15, Self.keyCodeBrightnessUp:
                direction = .up
            default:
                return nil
            }
            return ParsedKeyEvent(direction: direction, isKeyDown: type == .keyDown, isFine: isFine)
        }

        return nil
    }

    private func logDebugEvent(type: CGEventType, event: CGEvent) {
        let flagsRaw = event.flags.rawValue
        if type.rawValue == Self.nxSysDefinedRawValue {
            if let nsEvent = NSEvent(cgEvent: event) {
                let data1 = nsEvent.data1
                let keyCode = (data1 & 0xFFFF0000) >> 16
                let keyFlags = data1 & 0x0000FFFF
                let keyState = (keyFlags & 0xFF00) >> 8
                print(String(
                    format: "[debug] NX_SYSDEFINED subtype=%d keyCode=%d keyState=0x%02X flags=0x%llX",
                    nsEvent.subtype.rawValue, keyCode, keyState, flagsRaw
                ))
                fflush(stdout)
            }
        } else if type == .keyDown {
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            print(String(
                format: "[debug] keyDown keyCode=%lld flags=0x%llX",
                keyCode, flagsRaw
            ))
            fflush(stdout)
        }
    }

    private func resolveCursorDisplayID() -> CGDirectDisplayID {
        let mouseLocation = NSEvent.mouseLocation
        for screen in NSScreen.screens where screen.frame.contains(mouseLocation) {
            if let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                return CGDirectDisplayID(screenNumber.uint32Value)
            }
        }
        return CGMainDisplayID()
    }
}

private func brightnessTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else {
        return Unmanaged.passUnretained(event)
    }
    let controller = Unmanaged<BrightnessKeyTap>.fromOpaque(userInfo).takeUnretainedValue()
    nonisolated(unsafe) let rawEvent = event
    let consume = MainActor.assumeIsolated {
        controller.shouldConsumeEvent(type: type, event: rawEvent)
    }
    return consume ? nil : Unmanaged.passUnretained(event)
}
