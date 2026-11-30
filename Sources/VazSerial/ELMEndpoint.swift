#if os(macOS)
import Foundation
import VazCore

extension SerialKLineTransport: ELMLink {}

/// Where an ELM327 is reached. `source` is the string kept in the source picker.
public enum ELMEndpoint: Equatable, Sendable {
    /// Classic Bluetooth (SPP): macOS shows a paired adapter as `/dev/cu.<name>`.
    case serial(path: String)
    /// Wi-Fi: the adapter is its own access point.
    case tcp(host: String, port: Int)

    public static let defaultWiFiAddress = "192.168.0.10:35000"
    private static let defaultPort = 35000
    private static let serialPrefix = "elm:"
    private static let tcpPrefix = "elmtcp:"

    public init?(source: String) {
        if source.hasPrefix(Self.tcpPrefix) {
            self.init(wifiAddress: String(source.dropFirst(Self.tcpPrefix.count)))
        } else if source.hasPrefix(Self.serialPrefix) {
            self = .serial(path: String(source.dropFirst(Self.serialPrefix.count)))
        } else {
            return nil
        }
    }

    /// `host` or `host:port`, as typed by the owner.
    public init(wifiAddress: String) {
        let parts = wifiAddress.trimmingCharacters(in: .whitespaces).split(separator: ":", maxSplits: 1)
        let host = parts.first.map(String.init) ?? ""
        self = .tcp(host: host, port: parts.count > 1 ? Int(parts[1]) ?? Self.defaultPort : Self.defaultPort)
    }

    public var source: String {
        switch self {
        case .serial(let path): Self.serialPrefix + path
        case .tcp(let host, let port): "\(Self.tcpPrefix)\(host):\(port)"
        }
    }

    public var title: String {
        switch self {
        case .serial(let path): "ELM327 " + path.replacingOccurrences(of: "/dev/cu.", with: "")
        case .tcp(let host, let port): "ELM327 Wi-Fi \(host):\(port)"
        }
    }

    /// What to check when the adapter cannot be reached.
    public var hint: String {
        switch self {
        case .serial: "Адаптер должен быть сопряжён в настройках Bluetooth macOS."
        case .tcp: "Mac должен быть подключён к сети Wi-Fi адаптера (интернета при этом не будет)."
        }
    }

    /// Opening a Bluetooth port connects to the adapter and can take seconds: never on the main actor.
    public func open() async throws -> any ELMLink {
        switch self {
        case .serial(let path):
            // RFCOMM ignores the rate; a wired ELM327 is usually 38400.
            try await Task.detached { try SerialKLineTransport(path: path, baud: 38400) }.value
        case .tcp(let host, let port):
            try await Task.detached { try TCPELMLink(host: host, port: port) }.value
        }
    }

    /// Bluetooth serial ports. macOS gives no sign of what is behind one, so headphones are listed too.
    public static func bluetoothPorts() -> [ELMEndpoint] {
        let wired = ["cu.usbserial", "cu.usbmodem", "cu.SLAB"]
        let system = ["cu.Bluetooth-Incoming-Port", "cu.wlan-debug", "cu.debug-console"]
        let names = (try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? []
        return names
            .filter { name in
                name.hasPrefix("cu.") && !wired.contains { name.hasPrefix($0) } && !system.contains(name)
            }
            .sorted()
            .map { .serial(path: "/dev/" + $0) }
    }
}
#endif
