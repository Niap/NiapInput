import Foundation

public final class NiapLogger {
    public static let shared = NiapLogger()

    private let queue = DispatchQueue(label: "com.niap.input.logger", qos: .utility)
    private let logURL: URL
    private let formatter: ISO8601DateFormatter

    private init() {
        let fm = FileManager.default
        let logsDir = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/NiapInput", isDirectory: true)
        try? fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
        self.logURL = logsDir.appendingPathComponent("niap.log")
        self.formatter = ISO8601DateFormatter()
        self.formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    }

    public var logFilePath: String {
        logURL.path
    }

    public func log(_ message: String, level: String = "INFO") {
        let line = "[\(formatter.string(from: Date()))] [\(level)] \(message)\n"
        queue.async { [logURL] in
            guard let data = line.data(using: .utf8) else { return }
            if FileManager.default.fileExists(atPath: logURL.path) {
                if let handle = try? FileHandle(forWritingTo: logURL) {
                    defer { try? handle.close() }
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: data)
                }
            } else {
                try? data.write(to: logURL)
            }
        }
    }
}
