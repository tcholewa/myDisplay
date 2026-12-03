import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import MyDisplayCore

@MainActor
private final class DaemonRuntime {
    private let displayManager = DisplayManager()
    private let hud = BrightnessHUD()
    private var keyTap: BrightnessKeyTap?
    private var sigIntSource: DispatchSourceSignal?
    private var sigTermSource: DispatchSourceSignal?

    func run() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        displayManager.refreshDisplays(readHardwareBrightness: true)
        displayManager.startObservingSystemEvents()

        let tap = BrightnessKeyTap(displayManager: displayManager) { [weak self] displayID, direction, fine in
            guard let self else { return }
            if let update = self.displayManager.adjustBrightness(
                displayID: displayID,
                direction: direction,
                fine: fine
            ) {
                self.hud.show(update: update)
            }
        }
        keyTap = tap
        tap.start()

        installSignalHandlers()
        fputs("[myDisplay] Daemon started.\n", stderr)
        fflush(stderr)

        app.run()
        exit(0)
    }

    private func installSignalHandlers() {
        signal(SIGINT, SIG_IGN)
        signal(SIGTERM, SIG_IGN)

        let intSrc = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        intSrc.setEventHandler { [weak self] in
            self?.shutdown()
        }
        intSrc.resume()
        sigIntSource = intSrc

        let termSrc = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        termSrc.setEventHandler { [weak self] in
            self?.shutdown()
        }
        termSrc.resume()
        sigTermSource = termSrc
    }

    private func shutdown() {
        fputs("[myDisplay] Shutting down...\n", stderr)
        fflush(stderr)
        keyTap?.stop()
        displayManager.stopObservingSystemEvents()
        NSApplication.shared.terminate(nil)
    }
}

private func parseDisplayOption(from args: [String]) -> String? {
    var i = 0
    while i < args.count {
        if args[i] == "--display", i + 1 < args.count {
            return args[i + 1]
        }
        if args[i].hasPrefix("--display=") {
            return String(args[i].dropFirst("--display=".count))
        }
        i += 1
    }
    return nil
}

private func printUsage() {
    let usage = """
    myDisplay — Native macOS headless brightness controller (Apple Silicon DDC/CI)

    Usage:
      mydisplay [daemon]                         Run headless background brightness daemon
      mydisplay list                             List detected displays and DDC brightness
      mydisplay get [--display <id|name>]        Read current hardware brightness
      mydisplay set <0-100> [--display <id|name>] Set hardware brightness percentage
      mydisplay up [--fine] [--display <id|name>] Increase brightness by 1/16 (or 1/64 with --fine)
      mydisplay down [--fine] [--display <id|name>] Decrease brightness by 1/16 (or 1/64 with --fine)
      mydisplay permissions                      Prompt Accessibility for MyDisplay.app & open Settings
      mydisplay debug-keys                       Print live keyboard/media events (Ctrl+C to stop)
      mydisplay install [--binary <path>]        Install & start LaunchAgent at login
      mydisplay uninstall                        Stop & remove LaunchAgent
      mydisplay restart                          Restart running LaunchAgent
      mydisplay status                           Show LaunchAgent & permission status
    """
    print(usage)
}

@MainActor
private func runCLI() -> Int32 {
    let args = Array(CommandLine.arguments.dropFirst())
    let command = args.first ?? "daemon"
    let subArgs = Array(args.dropFirst())

    switch command {
    case "daemon":
        let runtime = DaemonRuntime()
        runtime.run()

    case "list":
        let manager = DisplayManager()
        manager.refreshDisplays(readHardwareBrightness: true)
        let displays = manager.allDisplays()
        if displays.isEmpty {
            print("No online displays detected.")
            return 0
        }
        for display in displays {
            let kind = display.isBuiltin ? "Built-in" : (display.supportsDDC ? "External (DDC/CI)" : "External (No DDC)")
            let portText = display.dispextPort.map { " [\($0)]" } ?? ""
            let brightnessText: String
            if let cur = display.currentBrightness, let pct = display.percentBrightness {
                brightnessText = "\(pct)% (\(cur)/\(display.maxBrightness))"
            } else if display.supportsDDC {
                brightnessText = "unavailable"
            } else {
                brightnessText = "macOS native"
            }
            print("[\(display.displayID)] \(display.name)\(portText) — \(kind) — Brightness: \(brightnessText)")
        }
        return 0

    case "get":
        let manager = DisplayManager()
        manager.refreshDisplays(readHardwareBrightness: false)
        let query = parseDisplayOption(from: subArgs)
        guard let target = manager.resolveExternalDisplay(matching: query) else {
            fputs("Error: No matching external DDC/CI display found.\n", stderr)
            return 1
        }
        guard let value = manager.readBrightnessSync(for: target.displayID) else {
            fputs("Error: Failed to read DDC/CI brightness from \(target.name) [\(target.displayID)].\n", stderr)
            return 1
        }
        let pct = BrightnessMath.percentFromNormalized(value.normalized)
        print("\(target.name) [\(target.displayID)]: \(pct)% (\(value.current)/\(value.maximum))")
        return 0

    case "set":
        guard let valueStr = subArgs.first(where: { !$0.hasPrefix("-") }),
              let percent = Double(valueStr),
              percent >= 0, percent <= 100
        else {
            fputs("Usage: mydisplay set <0-100> [--display <id|name>]\n", stderr)
            return 2
        }
        let manager = DisplayManager()
        manager.refreshDisplays(readHardwareBrightness: true)
        let query = parseDisplayOption(from: subArgs)
        guard let target = manager.resolveExternalDisplay(matching: query) else {
            fputs("Error: No matching external DDC/CI display found.\n", stderr)
            return 1
        }
        guard let update = manager.setBrightness(displayID: target.displayID, percent: percent, synchronous: true) else {
            fputs("Error: Failed to set brightness on \(target.name).\n", stderr)
            return 1
        }
        let pct = BrightnessMath.percentFromNormalized(update.normalizedBrightness)
        print("\(update.displayName) [\(update.displayID)]: set to \(pct)% (\(update.hardwareValue)/\(update.maxValue))")
        return 0

    case "up", "down":
        let direction: BrightnessDirection = (command == "up") ? .up : .down
        let fine = subArgs.contains("--fine")
        let query = parseDisplayOption(from: subArgs)
        let manager = DisplayManager()
        manager.refreshDisplays(readHardwareBrightness: true)
        guard let target = manager.resolveExternalDisplay(matching: query) else {
            fputs("Error: No matching external DDC/CI display found.\n", stderr)
            return 1
        }
        guard let update = manager.adjustBrightness(
            displayID: target.displayID,
            direction: direction,
            fine: fine,
            synchronous: true
        ) else {
            fputs("Error: Failed to adjust brightness on \(target.name).\n", stderr)
            return 1
        }
        let pct = BrightnessMath.percentFromNormalized(update.normalizedBrightness)
        print("\(update.displayName) [\(update.displayID)]: \(pct)% (\(update.hardwareValue)/\(update.maxValue))")
        return 0

    case "_prompt-permissions":
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        fputs("[myDisplay] _prompt-permissions AXIsProcessTrusted=\(trusted)\n", stderr)
        fflush(stderr)
        // Brief pause so macOS TCC registers the prompt before exit
        Thread.sleep(forTimeInterval: 0.4)
        return trusted ? 0 : 1

    case "permissions":
        let appPath = LaunchAgentManager.defaultAppBundlePath
        if FileManager.default.fileExists(atPath: appPath) {
            // Launch via LaunchServices (`open`) so macOS attributes TCC to MyDisplay.app,
            // NOT the calling terminal!
            let openProc = Process()
            openProc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            openProc.arguments = ["-n", appPath, "--args", "_prompt-permissions"]
            try? openProc.run()
            openProc.waitUntilExit()

            let settingsProc = Process()
            settingsProc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            settingsProc.arguments = ["x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"]
            try? settingsProc.run()
            settingsProc.waitUntilExit()

            print("Requested Accessibility permission for MyDisplay.app and opened System Settings.")
            print("1. Enable 'MyDisplay' in Privacy & Security -> Accessibility (or click '+' and select \(appPath)).")
            print("2. If the daemon is already running, restart it with: ~/.local/bin/mydisplay restart")
            return 0
        } else {
            fputs("Error: \(appPath) not found. Run ./scripts/build-app.sh first.\n", stderr)
            return 1
        }

    case "debug-keys":
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let manager = DisplayManager()
        manager.refreshDisplays(readHardwareBrightness: false)
        let tap = BrightnessKeyTap(displayManager: manager, debugLogEvents: true) { displayID, direction, fine in
            print("[debug] MATCHED brightness key: display=\(displayID) direction=\(direction) fine=\(fine)")
            fflush(stdout)
        }
        print("Listening for key events (press F1/F2 on your keyboard; Ctrl+C to quit)...")
        fflush(stdout)
        tap.start()
        app.run()
        return 0

    case "install":
        let customPath: String? = {
            if let idx = subArgs.firstIndex(of: "--binary"), idx + 1 < subArgs.count {
                return subArgs[idx + 1]
            }
            return nil
        }()
        let executablePath = customPath ?? LaunchAgentManager.defaultExecutablePath
        guard FileManager.default.isExecutableFile(atPath: executablePath) else {
            fputs("Error: Executable not found at \(executablePath).\nRun ./scripts/build-app.sh first.\n", stderr)
            return 1
        }
        do {
            try LaunchAgentManager.install(executablePath: executablePath)
            print("Installed and started LaunchAgent: \(LaunchAgentManager.defaultPlistPath)")
            print("Logs: \(LaunchAgentManager.defaultLogPath)")
            return 0
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return 1
        }

    case "uninstall":
        do {
            try LaunchAgentManager.uninstall()
            print("Uninstalled LaunchAgent (\(LaunchAgentManager.label)).")
            return 0
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return 1
        }

    case "restart":
        do {
            try LaunchAgentManager.restart()
            print("Restarted LaunchAgent (\(LaunchAgentManager.label)).")
            return 0
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return 1
        }

    case "status":
        let st = LaunchAgentManager.status()
        print("LaunchAgent:   \(LaunchAgentManager.label)")
        print("Plist exists:  \(st.plistExists ? "yes" : "no") (\(st.plistPath))")
        print("Loaded:        \(st.isLoaded ? "yes" : "no")")
        if let pid = st.pid {
            print("PID:           \(pid)")
        }
        let logLines = (try? String(contentsOfFile: st.logPath, encoding: .utf8))?
            .split(separator: "\n")
            .map(String.init) ?? []
        let lastTapEvent = logLines.last(where: {
            $0.localizedCaseInsensitiveContains("keyboard tap active") ||
            $0.localizedCaseInsensitiveContains("accessibility permission not granted")
        })
        if let lastTapEvent, lastTapEvent.localizedCaseInsensitiveContains("keyboard tap active") {
            print("Daemon tap:    ACTIVE (Accessibility granted to MyDisplay.app)")
        } else if lastTapEvent != nil {
            print("Daemon tap:    WAITING FOR ACCESSIBILITY (run `mydisplay permissions` & enable MyDisplay.app)")
        } else {
            print("Daemon tap:    unknown (check \(st.logPath))")
        }
        print("Log file:      \(st.logPath)")
        return 0

    case "help", "-h", "--help":
        printUsage()
        return 0

    default:
        fputs("Unknown command: \(command)\n\n", stderr)
        printUsage()
        return 2
    }
}

exit(runCLI())
