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
    public static let protectedHomeRelativePaths: [[String]] = [
        [".config", "cobble"],
        [".local", "state", "cobble"],
        [".local", "opt", "cobble"],
        ["Library", "Mail"],
        ["Library", "Messages"],
        ["Library", "Containers"],
        ["Library", "Group Containers"],
        ["Library", "Calendars"],
        ["Library", "Reminders"],
        ["Library", "Keychains"],
        ["Library", "Cookies"],
        ["Library", "Preferences"],
        ["Library", "Application Support", "Cobblesmith"],
        ["Library", "Application Support", "AddressBook"],
        ["Library", "Application Support", "com.apple.TCC"],
        ["Pictures", "Photos Library.photoslibrary"]
    ]

    public static func canonicalComponents(forPath rawPath: String) -> [String] {
        var components = rawPath.split(separator: "/").filter { $0 != "." }.map(String.init)
        if components.prefix(3).map({ $0.lowercased() }) == ["system", "volumes", "data"] {
            components.removeFirst(3)
        }
        if let first = components.first?.lowercased(), ["tmp", "var", "etc"].contains(first) {
            components.replaceSubrange(0..<1, with: ["private", first])
        }
        return components
    }

    static func canonicalURL(_ url: URL) -> URL {
        URL(fileURLWithPath: "/" + canonicalComponents(forPath: url.path).joined(separator: "/"))
    }

    public static func resolvingExistingPrefix(_ url: URL) -> URL {
        (try? resolvedPath(url, followDangling: false, onSymlinkLimit: SmithPathSafetyErrorPolicy.standard.invalidPath))
            ?? url
    }

    /// Resolves a dangling link's intended destination as well as links in the deepest existing ancestor.
    package static func resolvedPath(
        _ url: URL, followDangling: Bool = true, onSymlinkLimit: (String) -> SmithError
    ) throws -> URL {
        var existing = canonicalURL(url)
        var pending: [String] = []
        var links = 0
        while true {
            if let physical = realpath(existing.path, nil) {
                defer { free(physical) }
                return pending.reversed().reduce(URL(fileURLWithPath: String(cString: physical))) {
                    if $1 == ".." { return $0.deletingLastPathComponent() }
                    return $1 == "." ? $0 : $0.appendingPathComponent($1)
                }
            }
            guard errno != ELOOP, links < 32 else {
                throw onSymlinkLimit("Refusing destination with excessive symlink depth at \(url.path).")
            }
            guard existing.path != "/", !existing.path.isEmpty else { return url }
            let parent = existing.deletingLastPathComponent()
            if followDangling, let target = try? FileManager.default.destinationOfSymbolicLink(atPath: existing.path) {
                existing = URL(fileURLWithPath: target, relativeTo: parent).absoluteURL
                links += 1
            } else {
                pending.append(existing.lastPathComponent)
                existing = parent
            }
        }
    }

    private static let accountHome = getpwuid(getuid())?.pointee.pw_dir.map {
        URL(fileURLWithPath: String(cString: $0), isDirectory: true)
    }

    package static func liveHomes(environment: [String: String] = ProcessInfo.processInfo.environment) -> [URL] {
        var homes = [SmithPaths.homeDirectoryURL(environment: environment),
                     FileManager.default.homeDirectoryForCurrentUser]
        if let accountHome { homes.append(accountHome) }
        return Array(Set(homes))
    }

    @discardableResult
    public static func validateDestinationURL(
        _ destination: URL,
        context: SmithPathValidationContext = .init()
    ) throws -> URL {
        guard destination.isFileURL, !destination.path.contains("\0") else {
            throw context.policy.invalidPath("Export needs a local file path.")
        }
        let lexical = canonicalURL(destination)
        let resolved = try resolvedPath(lexical, onSymlinkLimit: context.policy.invalidPath)
        let parent = try resolvedPath(lexical.deletingLastPathComponent(), onSymlinkLimit: context.policy.invalidPath)
        let candidates = [lexical, resolved, parent].map { canonicalComponents(forPath: $0.path.lowercased()) }
        let homes = context.homeDirectories.isEmpty
            ? liveHomes(environment: context.environment) : context.homeDirectories
        let roots = homes.flatMap { home in
            protectedHomeRelativePaths.map { home.appendingPathComponent($0.joined(separator: "/")) }
        } + context.additionalProtectedRoots + [URL(fileURLWithPath: "/System")]
        for root in roots {
            for path in [root, resolvingExistingPrefix(root)] {
                let prefix = canonicalComponents(forPath: path.path.lowercased())
                if candidates.contains(where: { $0.starts(with: prefix) }) {
                    throw context.policy.protectedPath(
                        "Export destination resolves inside a protected location (\(root.lastPathComponent))."
                    )
                }
            }
        }
        return resolved
    }

    public static func validatedOutputDirectory(
        _ rawPath: String, context: SmithPathValidationContext = .init()
    ) throws -> URL {
        guard !rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !rawPath.contains("\0") else {
            throw context.policy.invalidPath("Export needs a destination directory.")
        }
        let url = URL(fileURLWithPath: rawPath)
        // Keep a dangling directory component for the no-follow walk to refuse.
        let resolved = resolvingExistingPrefix(url)
        try validateDestinationURL(url, context: context)
        try validateDestinationURL(resolved, context: context)
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory), !isDirectory.boolValue {
            throw context.policy.invalidPath("Export destination exists and is not a directory.")
        }
        return resolved
    }

    /// Returns the lexical spelling so the descriptor walk can refuse even symlinks to otherwise safe paths.
    public static func validatedOutputFile(
        _ rawPath: String, requireAbsolute: Bool = false, context: SmithPathValidationContext = .init()
    ) throws -> URL {
        let parts = rawPath.split(separator: "/")
        guard !parts.isEmpty, !rawPath.hasSuffix("/"), !rawPath.contains("\0"),
              !parts.contains("."), !parts.contains(".."), !requireAbsolute || rawPath.hasPrefix("/") else {
            throw context.policy.invalidPath("Export needs a direct destination file path.")
        }
        let url = canonicalURL(URL(fileURLWithPath: rawPath))
        try validateDestinationURL(url, context: context)
        var info = stat()
        if lstat(url.path, &info) == 0, info.st_mode & S_IFMT != S_IFREG {
            throw context.policy.protectedPath("The export target must be a regular file.")
        }
        return url
    }

    public static func sanitizeFilename(_ name: String, fallback: String = "asset") -> String {
        let unsafe = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        let cleaned = String(String.UnicodeScalarView(name.unicodeScalars.map { unsafe.contains($0) ? "_" : $0 }))
        if cleaned.hasPrefix(".") { return "_" + cleaned.dropFirst() }
        return cleaned.isEmpty ? fallback : cleaned
    }

    public static func childURL(
        in directory: URL, filename: String, fallback: String = "asset", policy: SmithPathSafetyErrorPolicy = .standard
    ) throws -> URL {
        let name = sanitizeFilename(filename, fallback: fallback)
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else {
            throw policy.protectedPath("Resource filename would escape the export directory.")
        }
        return directory.appendingPathComponent(name, isDirectory: false)
    }

    public static func openOutputDirectory(
        _ url: URL, createIntermediate: Bool = true, policy: SmithPathSafetyErrorPolicy = .standard,
        ioError: (@Sendable (Int32) -> SmithError)? = nil
    ) throws -> Int32 {
        func failure(_ reason: Int32) -> SmithError {
            if reason != ELOOP, reason != ENOTDIR, let ioError { return ioError(reason) }
            return policy.protectedPath("Cannot safely open the export directory.")
        }
        let components = canonicalComponents(forPath: url.path)
        guard url.isFileURL, !url.path.contains("\0"), !components.contains("..") else { throw failure(ELOOP) }
        let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW
        var directory = open("/", flags)
        guard directory >= 0 else { throw failure(errno) }
        do {
            for name in components {
                var next = openat(directory, name, flags)
                if next < 0, errno == ENOENT, createIntermediate {
                    guard mkdirat(directory, name, 0o755) == 0 || errno == EEXIST else { throw failure(errno) }
                    next = openat(directory, name, flags)
                }
                guard next >= 0 else { throw failure(errno) }
                close(directory)
                directory = next
            }
            return directory
        } catch {
            close(directory)
            throw error
        }
    }
}
