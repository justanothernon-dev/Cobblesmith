import Foundation

/// Orders frames from a synchronous emitter without blocking the handler's executor on a slow consumer.
final class PermissionHostStream: Sendable {
    private let peer: PermissionHostSocket
    private let output = DispatchQueue(label: "cobble.permission-host.stream-output")
    private let available = DispatchSemaphore(value: 512)
    private let monitor: DispatchSourceRead
    private let producer: Task<Int32, Error>

    init(peer: PermissionHostSocket, request: PermissionHostWireRequest, context: PermissionHostRequestContext,
         handler: @escaping PermissionHostServer.StreamHandler) {
        self.peer = peer
        monitor = DispatchSource.makeReadSource(fileDescriptor: peer.descriptor, queue: .global())
        producer = Task { [output, available] in
            try await handler(request, context) { line in
                // Allow bounded catch-up replay bursts while disconnecting consumers stalled past 5 seconds.
                guard available.wait(timeout: .now() + .seconds(5)) == .success else {
                    peer.disconnect()
                    return
                }
                output.async {
                    defer { available.signal() }
                    do { try peer.send(PermissionHostFrame.line(line)) } catch { peer.disconnect() }
                }
            }
        }
        // All request bytes have been consumed. EOF (including a hangup) or extra input ends the stream.
        monitor.setEventHandler { [weak self] in
            self?.monitor.cancel()
            self?.cancel()
        }
        monitor.resume()
    }

    func cancel() {
        peer.disconnect()
        producer.cancel()
    }

    func finish() async {
        let frame: PermissionHostFrame
        do {
            frame = .result(.init(exitCode: try await producer.value))
        } catch {
            frame = .failure(error)
        }
        monitor.cancel()
        await withCheckedContinuation { continuation in
            output.async { [peer] in
                try? peer.send(frame)
                continuation.resume()
            }
        }
    }
}
