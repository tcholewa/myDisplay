import Foundation

public struct LaunchAgentStatus: Sendable {
    public let plistExists: Bool
    public let isLoaded: Bool
    public let pid: Int?
    public let plistPath: String
    public let logPath: String
}

public enum LaunchAgentError: LocalizedError {
    case commandFailed(String)

    public var errorDescription: String? {
        switch self {
        case .commandFailed(let detail):
            return detail
        }
    }
}

public enum LaunchAgentManager {
    public static let label = "com.mydisplay.daemon"

    public static var defaultAppBundlePath: String {
        NSHomeDirectory() + "/Applications/MyDisplay.app"
    }

    public static var defaultExecutablePath: String {
        defaultAppBundlePath + "/Contents/MacOS/myDisplay"
    }

    public static var defaultPlistPath: String {
        NSHomeDirectory() + "/Library/LaunchAgents/\(label).plist"
    }

    public static var defaultLogPath: String {
        NSHomeDirectory() + "/Library/Logs/myDisplay.log"
    }

    public static func generatePlist(
        executablePath: String,
        logPath: String = defaultLogPath
    ) -> String {
        let escapedExec = xmlEscape(executablePath)
        let escapedLog = xmlEscape(logPath)
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(label)</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(escapedExec)</string>
                <string>daemon</string>
            </array>
            <key>RunAtLoad</key>
            <true/>
            <key>KeepAlive</key>
            <true/>
            <key>ProcessType</key>
            <string>Interactive</string>
            <key>StandardOutPath</key>
            <string>\(escapedLog)</string>
            <key>StandardErrorPath</key>
            <string>\(escapedLog)</string>
        </dict>
        </plist>
        """
    }

    public static func install(executablePath: String = defaultExecutablePath) throws {
        let plistPath = defaultPlistPath
        let plistDir = (plistPath as NSString).deletingLastPathComponent
        let logDir = (defaultLogPath as NSString).deletingLastPathComponent

        try FileManager.default.createDirectory(atPath: plistDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: logDir, withIntermediateDirectories: true)

        // Unload existing instance if present (ignore errors if not loaded)
        _ = runLaunchctl(["bootout", domainTarget()])

        let plistContent = generatePlist(executablePath: executablePath, logPath: defaultLogPath)
        try plistContent.write(toFile: plistPath, atomically: true, encoding: .utf8)

        let result = runLaunchctl(["bootstrap", guiDomain(), plistPath])
        if result.exitCode != 0 {
            throw LaunchAgentError.commandFailed("launchctl bootstrap failed: \(result.output)")
        }
    }

    public static func uninstall() throws {
        _ = runLaunchctl(["bootout", domainTarget()])
        let plistPath = defaultPlistPath
        if FileManager.default.fileExists(atPath: plistPath) {
            try FileManager.default.removeItem(atPath: plistPath)
        }
    }

    public static func restart() throws {
        let result = runLaunchctl(["kickstart", "-k", domainTarget()])
        if result.exitCode != 0 {
            throw LaunchAgentError.commandFailed("launchctl kickstart failed: \(result.output)")
        }
    }

    public static func status() -> LaunchAgentStatus {
        let plistPath = defaultPlistPath
        let plistExists = FileManager.default.fileExists(atPath: plistPath)
        let result = runLaunchctl(["print", domainTarget()])
        let isLoaded = result.exitCode == 0

        var pid: Int?
        if isLoaded {
            for line in result.output.split(separator: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("pid = ") {
                    let value = trimmed.replacingOccurrences(of: "pid = ", with: "")
                    pid = Int(value)
                    break
                }
            }
        }

        return LaunchAgentStatus(
            plistExists: plistExists,
            isLoaded: isLoaded,
            pid: pid,
            plistPath: plistPath,
            logPath: defaultLogPath
        )
    }

    private static func guiDomain() -> String {
        "gui/\(getuid())"
    }

    private static func domainTarget() -> String {
        "\(guiDomain())/\(label)"
    }

    private static func runLaunchctl(_ arguments: [String]) -> (exitCode: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        do {
            try process.run()
            process.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (process.terminationStatus, output)
        } catch {
            return (-1, error.localizedDescription)
        }
    }

    private static func xmlEscape(_ input: String) -> String {
        input
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
