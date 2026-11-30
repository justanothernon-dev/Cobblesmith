// Copyright (c) 2026 Chris Hall
// PhotoKit change-request result handling adapted from swift-photos-automation (MIT).
import Foundation
import GrannyCore
import os
import Photos

enum PhotoKitWriteDriver {
    /// PhotoKit runs the change block on its own queue. Publish placeholder IDs only after commit.
    /// A block can reject preflight before staging its first change.
    static func changes<Value: Sendable>(
        _ stage: @escaping @Sendable () throws(GrannyError) -> Value
    ) async throws -> Value {
        let result = OSAllocatedUnfairLock(initialState: Optional<Result<Value, GrannyError>>.none)
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let staged = Result(catching: stage)
                result.withLock { $0 = staged }
            }
        } catch {
            throw PhotosErrorTranslator.translate(error)
        }
        guard let staged = result.withLock({ $0 }) else {
            throw PhotosErrorTranslator.uncertain("the PhotoKit transaction")
        }
        return try staged.get()
    }
}
