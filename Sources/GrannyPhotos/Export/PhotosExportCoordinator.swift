// SPDX-License-Identifier: Apache-2.0
// Adapted from LadderKit's PhotoExporter.swift and Hasher.swift.
// Modified for GrannySwift: CryptoKit streaming SHA-256, owner-only
// temp files staged beside the destination, collision checks and atomic commit; no AppleScript fallback.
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
        let files: [PlannedFile]
    }

    private struct StagedFile {
        let role: String
        let temp: URL
        let destination: URL
        let byteCount: Int64
        let sha256: String
    }

    func run(assets: [PhotoEngineAssetRecord]) async throws -> [PhotoExportReceipt] {
        let plan = try makePlan(assets)
        try preflight(plan)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var staged: [URL] = []
        var receipts: [PhotoExportReceipt] = []
        var commits: [StagedFile] = []
        do {
            for asset in plan {
                let (receipt, files) = try await stage(asset) { staged.append($0) }
                receipts.append(receipt)
                commits += files
            }
            for file in commits {
                try commit(file)
                staged.removeAll { $0 == file.temp }
            }
        } catch {
            for temp in staged { try? FileManager.default.removeItem(at: temp) }
            throw error
        }
        return receipts
    }

    /// Stages every file of one asset; `track` records each temp file so the caller can clean up on failure.
    private func stage(
        _ asset: PlannedAsset,
        track: (URL) -> Void
    ) async throws -> (PhotoExportReceipt, [StagedFile]) {
        var degraded: Bool?
        var downloaded = false
        var files: [StagedFile] = []
        for file in asset.files {
            let temp = try Self.makeTempFile(in: directory)
            track(temp)
            if let resourceID = file.resourceID {
                downloaded = try await engine.streamResource(
                    assetID: asset.id, resourceID: resourceID, destinationURL: temp,
                    allowNetwork: request.download, timeoutSeconds: request.timeoutSeconds
                ) || downloaded
            } else {
                let preview = try await engine.renderPreviewJPEG(
                    assetID: asset.id, allowNetwork: request.download, timeoutSeconds: request.timeoutSeconds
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
                var name = PhotosPathSafety.sanitizeFilename(pick.filename)
                if usedNames.contains(name.lowercased()) { name = "\(asset.id)_\(name)" }
                usedNames.insert(name.lowercased())
                return PlannedFile(
                    role: pick.role, resourceID: pick.resourceID,
                    destination: try PhotosPathSafety.childURL(in: directory, filename: name)
                )
            }
            return PlannedAsset(id: asset.id, files: files)
        }
    }

    static func selectFiles(
        _ asset: PhotoEngineAssetRecord,
        variant: PhotoExportVariant
    ) throws -> [ResourcePick] {
        func first(_ role: String) -> PhotoEngineResourceDescriptor? {
            asset.resources.first { $0.role == role }
        }
        let primary = first("photo") ?? first("video")
        var chosen: [PhotoEngineResourceDescriptor]
        switch variant {
        case .preview:
            let stem = primary.map { ($0.filename as NSString).deletingPathExtension } ?? asset.id
            return [ResourcePick(role: "preview", resourceID: nil, filename: "\(stem)_preview.jpg")]
        case .original:
            chosen = [primary, first("paired_video"), first("raw_alternate")].compactMap { $0 }
        case .current:
            let edited = first("full_size_photo") ?? first("full_size_video")
            if asset.isEdited, let edited {
                let pairedVideo = asset.isLivePhoto
                    ? first("full_size_paired_video") ?? first("paired_video")
                    : nil
                chosen = [edited, pairedVideo].compactMap { $0 }
            } else {
                chosen = [primary, first("paired_video")].compactMap { $0 }
            }
        }
        guard !chosen.isEmpty else {
            throw GrannyError(
                code: "no_exportable_resource",
                message: "Media Asset \(asset.id) has no \(variant.rawValue) resource to export.",
                exitCode: .notFound
            )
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

    private func commit(_ file: StagedFile) throws {
        if let type = Self.itemType(file.destination), type != .typeRegular {
            throw GrannyError(
                code: "protected_output_path",
                message: "Destination \(file.destination.lastPathComponent) exists and is not a regular file.",
                exitCode: .permissionOrGuardBlocked
            )
        }
        let flags = request.overwrite ? 0 : UInt32(RENAME_EXCL)
        guard renamex_np(file.temp.path, file.destination.path, flags) == 0 else {
            let code = errno
            if code == EEXIST { throw Self.destinationExists(file.destination) }
            throw GrannyError(
                code: "export_failed",
                message: "Could not move staged export into place: \(String(cString: strerror(code))).",
                exitCode: .runtimeOrUncertainFailure
            )
        }
    }

    private static func destinationExists(_ url: URL) -> GrannyError {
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
        var hasher = SHA256()
        var bytes: Int64 = 0
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
            bytes += Int64(chunk.count)
        }
        return (bytes, hasher.finalize().map { String(format: "%02x", $0) }.joined())
    }
}
