import Foundation

public protocol ScreenVideoBackend: Sendable {
    func recordWindow(windowId: UInt32, options: ScreenRecordOptions,
                      tempURL: URL) async throws -> ScreenRecordingMetrics
    func startReplaySession(windowId: UInt32,
                            options: ScreenBufferStartOptions) async throws -> any ScreenReplayHandle
}

public protocol ScreenReplayHandle: Sendable {
    func exportClip(to tempURL: URL, durationSeconds: Double) async throws -> ScreenRecordingMetrics
    func stop() async
}
