import Darwin
import launch
import SmithCore
import SmithMLContract

/// The listening socket launchd binds for the Model Listener and hands over when a client first connects.
public enum LaunchdSocket {
    /// Takes over the socket this process's launchd job declares as `name`. Only a process launchd started
    /// for that job has one.
    public static func activate(name: String = ModelListenerLaunchAgent.socketName) throws -> Int32 {
        let descriptors = UnsafeMutablePointer<UnsafeMutablePointer<Int32>>.allocate(capacity: 1)
        defer { descriptors.deallocate() }
        var count = 0
        let status = launch_activate_socket(name, descriptors, &count)
        guard status == 0 else {
            throw SmithError(
                code: "listener_not_socket_activated",
                message: "launchd handed over no \(name) socket (\(String(cString: strerror(status)))).",
                exitCode: .usageError,
                remediation: "Install the listener with cobble ml listener install, or run cobble-ml serve --port."
            )
        }
        let list = descriptors.pointee
        defer { free(list) }
        guard count > 0 else {
            throw SmithError(
                code: "listener_not_socket_activated",
                message: "The launchd job declares no \(name) socket.",
                exitCode: .usageError,
                remediation: "Reinstall the listener with cobble ml listener install."
            )
        }
        // The job declares one loopback address, so one socket. Any other would never be served.
        for index in 1..<count { close(list[index]) }
        return list[0]
    }

    /// Refuses a socket bound anywhere but loopback, so an edited job file cannot expose the listener.
    static func requireLoopback(_ descriptor: Int32) throws {
        var storage = sockaddr_storage()
        var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let status = withUnsafeMutablePointer(to: &storage) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        guard status == 0, isLoopback(storage) else {
            throw SmithError(
                code: "listener_not_loopback",
                message: "The Model Listener serves only a socket bound to 127.0.0.1.",
                exitCode: .usageError,
                remediation: "Reinstall the listener with cobble ml listener install."
            )
        }
    }

    private static func isLoopback(_ storage: sockaddr_storage) -> Bool {
        var storage = storage
        switch Int32(storage.ss_family) {
        case AF_INET:
            return withUnsafePointer(to: &storage) { pointer in
                pointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    UInt32(bigEndian: $0.pointee.sin_addr.s_addr) >> 24 == 127
                }
            }
        case AF_INET6:
            return withUnsafePointer(to: &storage) { pointer in
                pointer.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                    var address = $0.pointee.sin6_addr
                    var loopback = in6addr_loopback
                    return memcmp(&address, &loopback, MemoryLayout<in6_addr>.size) == 0
                }
            }
        default:
            return false
        }
    }
}
