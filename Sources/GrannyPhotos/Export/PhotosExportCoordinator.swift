// Copyright 2025 Tijs Teulings
// SPDX-License-Identifier: Apache-2.0
// Adapted from LadderKit's PhotoExporter.swift and Hasher.swift.
// Modified for GrannySwift: CryptoKit streaming SHA-256, owner-only
// temp files staged on the destination volume, collision checks and atomic commit; no AppleScript fallback.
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

import CryptoKit
import Darwin
import Foundation
import GrannyCore

/// Plans, stages and atomically commits every file of one `granny photos export` request.
struct PhotosExportCoordinator {
    let engine: any PhotosLibraryEngine
    let request: PhotosExportRequest
    let directory: URL
    var now: @Sendable () -> ContinuousClock.Instant = { .now }

    /// Resource (or preview, when `resourceID` is nil) chosen for one export variant.
    struct ResourcePick: Equatable {
        let role: String
        let resourceID: String?
        let filename: String
    }

    private struct PlannedFile {
        let role: String
        let resourceID: String?
        let destination: URL
    }

    private struct PlannedAsset {
        let id: String
        let localIdentifier: String
        let files: [PlannedFile]
    }

    private struct StagedFile {
        let role: String
        let temp: URL
        let destination: URL
        let byteCount: Int64
        let sha256: String
    }

    func run(assets: [PhotoEngineAssetRecord]) async throws -> (receipts: [PhotoExportReceipt], warnings: [String]) {
        let plan = try makePlan(assets)
        try preflight(plan)
        let output = try PhotosPathSafety.openOutputDirectory(directory)
        defer { close(output) }
        let scratch = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                  appropriateFor: directory, create: true)
        // rmdir only removes an empty directory. A backup needed for manual recovery must survive.
        defer { rmdir(scratch.path) }
        var staged: [URL] = []
        defer { for temp in staged { unlink(temp.path) } }
        var receipts: [PhotoExportReceipt] = []
        var commits: [StagedFile] = []
        for asset in plan {
            try Task.checkCancellation()
            let (receipt, files) = try await stage(asset, in: scratch) { staged.append($0) }
            receipts.append(receipt)
            commits += files
        }
        let warnings = try publish(commits, in: output, scratch: scratch)
        return (receipts, warnings)
    }

    private func publish(_ commits: [StagedFile], in output: Int32, scratch: URL) throws -> [String] {
        var published: [PhotosPublishedFile] = []
        do {
            for file in commits {
                try Task.checkCancellation()
                var pinned = stat()
                var current = stat()
                guard fstat(output, &pinned) == 0, lstat(directory.path, &current) == 0,
                      pinned.st_dev == current.st_dev, pinned.st_ino == current.st_ino else {
                    throw GrannyError(code: "protected_output_path",
                                     message: "Export directory changed during staging.",
                                      exitCode: .permissionOrGuardBlocked)
                }
                published.append(try PhotosPublishedFile.publish(temp: file.temp, to: file.destination,
                                                                 in: output, overwrite: request.overwrite))
            }
        } catch {
            var rollbackFailed = false
            for file in published.reversed() where !file.rollback() { rollbackFailed = true }
            if rollbackFailed {
                throw GrannyError(code: "export_rollback_failed",
                                     message: "Inspect the export and backups in \(scratch.path).",
                                  exitCode: .runtimeOrUncertainFailure, retrySafe: false)
            }
            throw error
        }
        return published.compactMap { file in
            guard let backup = file.backup, unlink(backup.path) != 0 else { return nil }
            return "Export committed. Could not remove backup at \(backup.path)."
        }
    }

    /// Stages every file of one asset; `track` records each temp file so the caller can clean up on failure.
    private func stage(
        _ asset: PlannedAsset, in scratch: URL,
        track: (URL) -> Void
    ) async throws -> (PhotoExportReceipt, [StagedFile]) {
        var degraded: Bool?
        var downloaded = false
        var files: [StagedFile] = []
        // Very large finite CLI values can exceed Duration's range.
        let deadline = now().advanced(by: .seconds(min(request.timeoutSeconds, Double(Int64.max))))
        for file in asset.files {
            let temp = try Self.makeTempFile(in: scratch)
            track(temp)
            let remaining = now().duration(to: deadline) / .seconds(1)
            guard remaining > 0 else { throw PhotoKitExportDriver.timedOut() }
            if let resourceID = file.resourceID {
                downloaded = try await engine.streamResource(
                    assetID: asset.localIdentifier, resourceID: resourceID, destinationURL: temp,
                    allowNetwork: request.download, timeoutSeconds: remaining
                ) || downloaded
            } else {
                let preview = try await engine.renderPreviewJPEG(
                    assetID: asset.localIdentifier, allowNetwork: request.download,
                    timeoutSeconds: remaining
                )
                try preview.jpegData.write(to: temp)
                degraded = preview.degraded
                downloaded = preview.downloadedFromCloud
            }
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temp.path)
            let digest = try Self.digest(of: temp)
            files.append(StagedFile(role: file.role, temp: temp, destination: file.destination,
                                    byteCount: digest.bytes, sha256: digest.hex))
        }
        guard now() < deadline else { throw PhotoKitExportDriver.timedOut() }
        let receipt = PhotoExportReceipt(
            id: asset.id, variant: request.variant, degraded: degraded, downloadedFromCloud: downloaded,
            files: files.map {
                PhotoExportedFile(role: $0.role, path: $0.destination.path, byteCount: $0.byteCount, sha256: $0.sha256)
            }
        )
        return (receipt, files)
    }

    // MARK: - Planning

    private func makePlan(_ assets: [PhotoEngineAssetRecord]) throws -> [PlannedAsset] {
        var usedNames: Set<String> = []
        return try assets.map { asset in
            let picks = try Self.selectFiles(asset, variant: request.variant)
            let files = try picks.map { pick -> PlannedFile in
                let original = PhotosPathSafety.sanitizeFilename(pick.filename)
                let prefix = PhotosPathSafety.sanitizeFilename(asset.id)
                var name = original
                var attempt = 0
                while usedNames.contains(name.lowercased()) {
                    attempt += 1
                    name = attempt == 1 ? "\(prefix)_\(original)" : "\(prefix)_\(attempt)_\(original)"
                }
                usedNames.insert(name.lowercased())
                return PlannedFile(
                    role: pick.role, resourceID: pick.resourceID,
                    destination: try PhotosPathSafety.childURL(in: directory, filename: name)
                )
            }
            return PlannedAsset(id: asset.id, localIdentifier: asset.localIdentifier, files: files)
        }
    }

    static func selectFiles(
        _ asset: PhotoEngineAssetRecord,
        variant: PhotoExportVariant
    ) throws -> [ResourcePick] {
        func first(_ role: String) -> PhotoEngineResourceDescriptor? {
            asset.resources.first { $0.role == role }
        }
        func unavailable() -> GrannyError {
            GrannyError(code: "no_exportable_resource",
                       message: "Media Asset \(asset.id) lacks a required \(variant.rawValue) resource.",
                       exitCode: .notFound)
        }
        let primary = first("photo") ?? first("video")
        var chosen: [PhotoEngineResourceDescriptor]
        switch variant {
        case .preview:
            let stem = primary.map { ($0.filename as NSString).deletingPathExtension } ?? asset.id
            return [ResourcePick(role: "preview", resourceID: nil, filename: "\(stem)_preview.jpg")]
        case .current where asset.isEdited:
            guard let edited = first("full_size_photo") ?? first("full_size_video") else { throw unavailable() }
            chosen = [edited]
            if asset.isLivePhoto {
                guard let motion = first("full_size_paired_video") else { throw unavailable() }
                chosen.append(motion)
            }
        case .original, .current:
            guard let primary else { throw unavailable() }
            let motion = first("paired_video")
            let raw = asset.isRawPair ? first("raw_alternate") : nil
            guard !asset.isLivePhoto || (primary.role == "photo" && motion != nil),
                  !asset.isRawPair || (primary.role == "photo" && raw != nil) else { throw unavailable() }
            chosen = [primary, motion, raw].compactMap { $0 }
        }
        return chosen.map { ResourcePick(role: $0.role, resourceID: $0.resourceId, filename: $0.filename) }
    }

    // MARK: - Staging and commit

    private func preflight(_ plan: [PlannedAsset]) throws {
        for file in plan.flatMap(\.files) {
            guard let type = Self.itemType(file.destination) else { continue }
            if type != .typeRegular {
                throw GrannyError(
                    code: "protected_output_path",
                    message: "Destination \(file.destination.lastPathComponent) exists and is not a regular file.",
                    exitCode: .permissionOrGuardBlocked
                )
            }
            if !request.overwrite { throw Self.destinationExists(file.destination) }
        }
    }

    static func destinationExists(_ url: URL) -> GrannyError {
        GrannyError(
            code: "destination_exists",
            message: "Destination \(url.lastPathComponent) already exists.",
            exitCode: .permissionOrGuardBlocked,
            remediation: "Re-run with --overwrite to replace it, or choose another --out directory."
        )
    }

    private static func itemType(_ url: URL) -> FileAttributeType? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
    }

    static func makeTempFile(in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(".granny-export-\(UUID().uuidString).partial")
        let descriptor = open(url.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        guard descriptor >= 0 else {
            throw GrannyError(
                code: "export_failed",
                message: "Could not create a staging file: \(String(cString: strerror(errno))).",
                exitCode: .runtimeOrUncertainFailure
            )
        }
        close(descriptor)
        return url
    }

    static func digest(of url: URL) throws -> (bytes: Int64, hex: String) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try digest(of: handle)
    }

    static func digest(of handle: FileHandle) throws -> (bytes: Int64, hex: String) {
        var hasher = SHA256()
        var bytes: Int64 = 0
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
            bytes += Int64(chunk.count)
        }
        return (bytes, hasher.finalize().map { String(format: "%02x", $0) }.joined())
    }
}
