import Foundation

/// Session log of debug mode (`-debug` or `--debug`, `tools/run-app-debug.sh`): one file per app
/// run in Documents/<edition>/Debug with every byte on the K-line of a loader session, port
/// state and operation context. Does nothing without the flag.
public final class DebugLog: @unchecked Sendable {
    public static let shared = DebugLog()
    public static let isEnabled = CommandLine.arguments.contains("-debug") || CommandLine.arguments.contains("--debug")

    public static var directory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Edition.dataFolder, isDirectory: true)
            .appendingPathComponent("Debug", isDirectory: true)
    }

    private let lock = NSLock()
    private var handle: FileHandle?
    private let time: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    /// Appends one line; opens the session file on first use.
    public func write(_ tag: String, _ message: String) {
        guard Self.isEnabled else { return }
        lock.lock()
        defer { lock.unlock() }
        if handle == nil { open() }
        handle?.write(Data("\(time.string(from: Date())) [\(tag)] \(message)\n".utf8))
    }

    private func open() {
        let name = DateFormatter()
        name.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        let url = Self.directory.appendingPathComponent("session_\(name.string(from: Date())).log")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try? FileHandle(forWritingTo: url)
        let info = ProcessInfo.processInfo
        let header = "\(Edition.name) \(AppVersion.current), pid \(info.processIdentifier), macOS \(info.operatingSystemVersionString)\n"
            + "args: \(CommandLine.arguments.dropFirst().joined(separator: " "))\n"
        handle?.write(Data(header.utf8))
    }
}
