import Foundation

/// Finds developer tools. Apps launched from Finder do not inherit the shell PATH,
/// so look in the usual install locations explicitly.
public struct ToolLocator: Sendable {
    public let home: URL

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
    }

    public var searchDirectories: [URL] {
        var dirs = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/local/go/bin", "/usr/bin", "/bin"].map { URL(fileURLWithPath: $0) }
        dirs += [".local/bin", "Library/pnpm", "go/bin", ".cargo/bin"].map { home.appendingPathComponent($0) }
        // Newest nvm-installed Node, if any.
        let nvm = home.appendingPathComponent(".nvm/versions/node")
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvm.path) {
            let newest = versions.sorted { $0.compare($1, options: .numeric) == .orderedAscending }.last
            if let newest { dirs.insert(nvm.appendingPathComponent(newest).appendingPathComponent("bin"), at: 0) }
        }
        return dirs
    }

    public var pathEnvironment: String { searchDirectories.map(\.path).joined(separator: ":") }

    public func find(_ name: String) -> URL? {
        searchDirectories
            .map { $0.appendingPathComponent(name) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
}

public enum Shell {
    public struct Output: Sendable {
        public let status: Int32
        public let text: String
    }

    /// Runs a tool and waits for it, killing it after `timeout` seconds.
    public static func run(_ executable: URL, _ arguments: [String], path: String, timeout: TimeInterval = 600) throws -> Output {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = path + ":" + (env["PATH"] ?? "")
        process.environment = env
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()

        let deadline = DispatchTime.now() + timeout
        DispatchQueue.global().asyncAfter(deadline: deadline) { [weak process] in
            if let process, process.isRunning { process.terminate() }
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Output(status: process.terminationStatus, text: String(decoding: data, as: UTF8.self))
    }

    /// True if a process with exactly this name is running for any user.
    public static func isProcessRunning(_ name: String) -> Bool {
        guard let out = try? run(URL(fileURLWithPath: "/usr/bin/pgrep"), ["-x", name], path: "", timeout: 10) else { return false }
        return out.status == 0
    }
}
