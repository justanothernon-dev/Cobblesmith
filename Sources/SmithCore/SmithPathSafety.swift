// Copyright 2025 Tijs Teulings
// SPDX-License-Identifier: Apache-2.0
// Adapted from LadderKit's PathSafety.swift.
// Modified for Cobblesmith: unified 16-root protected container guard,
// canonical volume/symlink resolution, O_NOFOLLOW directory traversal, and caller error policies.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     https://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import Darwin
import Foundation

/// Caller-supplied error mapping for `SmithPathSafety` validation and directory opening.
public struct SmithPathSafetyErrorPolicy: Sendable {
    public var invalidPath: @Sendable (String) -> SmithError
    public var protectedPath: @Sendable (String) -> SmithError

    public init(
        invalidPath: @escaping @Sendable (String) -> SmithError,
        protectedPath: @escaping @Sendable (String) -> SmithError
    ) {
        self.invalidPath = invalidPath
        self.protectedPath = protectedPath
    }

    public static let standard = Self(
        invalidPath: { detail in
            SmithError(code: "invalid_output_path", message: detail, exitCode: .usageError)
        },
        protectedPath: { detail in
            SmithError(
                code: "protected_output_path",
                message: detail,
                exitCode: .permissionOrGuardBlocked,
                remediation: "Choose a destination outside protected Apple containers and Cobblesmith state."
            )
        }
    )
}

/// Environment and caller overrides supplied when validating an export path.
public struct SmithPathValidationContext: Sendable {
    public var homeDirectories: [URL]
    public var additionalProtectedRoots: [URL]
    public var environment: [String: String]
    public var policy: SmithPathSafetyErrorPolicy

    public init(
        homeDirectories: [URL] = [],
        additionalProtectedRoots: [URL] = [],
        environment: [String: String] = ProcessInfo.processInfo.environment,
        policy: SmithPathSafetyErrorPolicy = .standard
    ) {
        self.homeDirectories = homeDirectories
        self.additionalProtectedRoots = additionalProtectedRoots
        self.environment = environment
        self.policy = policy
    }
}

/// Unified zero-dependency destination path guard and `O_NOFOLLOW` directory traversal helper.
public enum SmithPathSafety {
    /// The 16 protected home-relative directory roots blocked across all Cobblesmith file exports.
    public static var protectedHomeRelativePaths: [[String]] { [] }

    /// Normalizes `/System/Volumes/Data` and `/tmp`, `/var`, `/etc` root aliases into canonical path components.
    public static func canonicalComponents(forPath rawPath: String) -> [String] { [] }

    /// Resolves symlinks in the deepest existing ancestor and re-appends components that do not exist yet.
    public static func resolvingExistingPrefix(_ url: URL) -> URL { url }

    /// Validates that `destination` does not resolve inside `/System`, the 16 home-relative protected roots,
    /// or `context.additionalProtectedRoots`.
    @discardableResult
    public static func validateDestinationURL(
        _ destination: URL,
        context: SmithPathValidationContext = .init()
    ) throws -> URL {
        throw SmithError(code: "not_implemented", message: "SmithPathSafety.validateDestinationURL not implemented.")
    }

    /// Resolves and validates an output directory path, refusing blank, non-directory, or protected destinations.
    public static func validatedOutputDirectory(
        _ rawPath: String,
        context: SmithPathValidationContext = .init()
    ) throws -> URL {
        throw SmithError(code: "not_implemented", message: "SmithPathSafety.validatedOutputDirectory not implemented.")
    }

    /// Resolves and validates an output file path (and its parent directory) against protected roots and symlinks.
    public static func validatedOutputFile(
        _ rawPath: String,
        requireAbsolute: Bool = false,
        context: SmithPathValidationContext = .init()
    ) throws -> URL {
        throw SmithError(code: "not_implemented", message: "SmithPathSafety.validatedOutputFile not implemented.")
    }

    /// Replaces path separators, control characters, and leading dots so a resource filename stays one component.
    public static func sanitizeFilename(_ name: String, fallback: String = "asset") -> String { "" }

    /// Returns a sanitized child file URL inside `directory`, refusing names that would escape `directory`.
    public static func childURL(
        in directory: URL,
        filename: String,
        fallback: String = "asset",
        policy: SmithPathSafetyErrorPolicy = .standard
    ) throws -> URL {
        throw SmithError(code: "not_implemented", message: "SmithPathSafety.childURL not implemented.")
    }

    /// Walks from `/` using `openat` + `O_NOFOLLOW` (creating missing segments with `mkdirat` when requested)
    /// and returns a pinned directory file descriptor.
    public static func openOutputDirectory(
        _ url: URL,
        createIntermediate: Bool = true,
        policy: SmithPathSafetyErrorPolicy = .standard,
        ioError: (@Sendable (Int32) -> SmithError)? = nil
    ) throws -> Int32 {
        throw SmithError(code: "not_implemented", message: "SmithPathSafety.openOutputDirectory not implemented.")
    }
}
