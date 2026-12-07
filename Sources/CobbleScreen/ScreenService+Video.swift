import Foundation
import SmithCore

extension ScreenService {
    // The recording route supplies all the caller's capture and publication options.
    // swiftlint:disable:next function_parameter_count
    public func recordWindow(
        windowId: UInt32, outPath: String, options: ScreenRecordOptions, overwrite: Bool,
        config: CobbleScreenConfig, scope: ScreenScopeContext, videoBackend: any ScreenVideoBackend
    ) async throws -> ScreenRecordingReceipt {
        throw SmithError(code: "screen_video_unimplemented", message: "Window Recording acceptance scaffold.")
    }
}
