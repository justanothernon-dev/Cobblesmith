// Copyright 2025 Tijs Teulings
// SPDX-License-Identifier: Apache-2.0
// Adapted from LadderKit's PathSafety.swift.
// Modified for GrannySwift: typed errors, protected Apple containers,
// System Photo Library refusal and symlink-resolved destination checks.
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

import Foundation
import GrannyCore

/// Guards export destinations against protected Apple containers, the System Photo Library and symlink escapes.
enum PhotosPathSafety {
    /// Resolves the output directory and refuses empty, non-directory, or protected destinations.
    static func validatedOutputDirectory(
        _ rawPath: String,
        homeDirectory: URL,
        systemLibrary: URL
    ) throws -> URL {
        guard !rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GrannyError(
                code: "invalid_output_path",
                message: "Export needs a destination directory.",
                exitCode: .usageError
            )
        }
        let lexical = URL(fileURLWithPath: rawPath).standardizedFileURL
        let resolved = resolvingExistingPrefix(lexical)
        let accountHome = FileManager.default.homeDirectoryForCurrentUser
        let homes = Set([homeDirectory, GrannyPaths.homeDirectoryURL(), accountHome])
        let guarded = homes.flatMap { home in
            ["Messages", "Group Containers", "Containers"].map { home.appendingPathComponent("Library/" + $0) }
        } + [systemLibrary.standardizedFileURL]
        let guardedPaths = Set(guarded.flatMap { [$0.path, resolvingExistingPrefix($0).path] })
        for candidate in [lexical.path, resolved.path] {
            if let root = guardedPaths.first(where: { isInside(candidate, root: $0) }) {
                throw GrannyError(
                    code: "protected_output_path",
                    message: "Export destination resolves inside a protected location (\(lastComponent(root))).",
                    exitCode: .permissionOrGuardBlocked,
                    remediation: "Choose a destination outside Apple app containers and Photo Library bundles."
                )
            }
        }
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory), !isDirectory.boolValue {
            throw GrannyError(
                code: "invalid_output_path",
                message: "Export destination exists and is not a directory.",
                exitCode: .usageError
            )
        }
        return resolved
    }

    /// Replaces path separators, control characters and leading dots so a resource name stays one component.
    static func sanitizeFilename(_ name: String) -> String {
        let unsafe = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        var cleaned = String(String.UnicodeScalarView(name.unicodeScalars.map { unsafe.contains($0) ? "_" : $0 }))
        while cleaned.hasPrefix(".") { cleaned = "_" + cleaned.dropFirst() }
        return cleaned.isEmpty ? "asset" : cleaned
    }

    /// Returns a child URL of `directory`, refusing names that would leave it.
    static func childURL(in directory: URL, filename: String) throws -> URL {
        let child = directory.appendingPathComponent(sanitizeFilename(filename), isDirectory: false)
        guard child.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path else {
            throw GrannyError(
                code: "protected_output_path",
                message: "Resource filename would escape the export directory.",
                exitCode: .permissionOrGuardBlocked
            )
        }
        return child
    }

    /// Resolves symlinks in the deepest existing ancestor and re-appends the components still to be created.
    static func resolvingExistingPrefix(_ url: URL) -> URL {
        var existing = url
        var pending: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path), existing.path != "/" {
            pending.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        // Foundation normalizes /private/var back to /var. Keep the physical spelling for no-follow traversal.
        guard let path = realpath(existing.path, nil) else { return url }
        defer { free(path) }
        var resolved = URL(fileURLWithPath: String(cString: path))
        for component in pending { resolved.appendPathComponent(component) }
        return resolved
    }

    /// Opens every component relative to its verified parent so a later symlink cannot redirect publication.
    static func openOutputDirectory(_ url: URL) throws -> Int32 {
        let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW
        var parent = open("/", flags)
        guard parent >= 0 else { throw POSIXError(.EIO) }
        do {
            for name in url.pathComponents.dropFirst() {
                var next = openat(parent, name, flags)
                if next < 0, errno == ENOENT {
                    guard mkdirat(parent, name, 0o755) == 0 || errno == EEXIST else { throw directoryError() }
                    next = openat(parent, name, flags)
                }
                guard next >= 0 else { throw directoryError() }
                close(parent)
                parent = next
            }
            return parent
        } catch {
            close(parent)
            throw error
        }
    }

    private static func directoryError() -> GrannyError {
        GrannyError(code: "protected_output_path", message: "Cannot safely open the export directory.",
                   exitCode: .permissionOrGuardBlocked)
    }

    private static func isInside(_ path: String, root: String) -> Bool {
        let lhs = path.lowercased()
        let rhs = root.lowercased()
        return lhs == rhs || lhs.hasPrefix(rhs.hasSuffix("/") ? rhs : rhs + "/")
    }

    private static func lastComponent(_ path: String) -> String {
        URL(fileURLWithPath: path).lastPathComponent
    }
}
