import AppKit
import Foundation
import SmithCore
import SmithSubprocess

/// Production `NotesShortcutsControlling` implementation backed by `/usr/bin/shortcuts` and `NSWorkspace`.
public struct LiveNotesShortcutsController: NotesShortcutsControlling {
    private static let tool = "/usr/bin/shortcuts"

    public init() {}

    public func listInstalledShortcuts() async throws -> [InstalledShortcutInfo] {
        let failure = SmithError(
            code: "notes_shortcut_list_failed", message: "Installed Shortcuts could not be listed.",
            exitCode: .runtimeOrUncertainFailure, retrySafe: true
        )
        guard let result = try? await run(["list", "--show-identifiers"], timeout: .seconds(10)),
              result.exitCode == 0 else { throw failure }
        return (String(bytes: result.stdout, encoding: .utf8) ?? "").split(separator: "\n").compactMap(Self.parse)
    }

    public func signWorkflow(unsignedURL: URL, signedURL: URL) async throws {
        let arguments = ["sign", "--mode", "anyone", "--input", unsignedURL.path, "--output", signedURL.path]
        guard let result = try? await run(arguments, timeout: .seconds(60)), result.exitCode == 0,
              FileManager.default.fileExists(atPath: signedURL.path) else {
            throw SmithError(
                code: "notes_shortcut_sign_failed", message: "The helper Shortcut could not be signed.",
                exitCode: .runtimeOrUncertainFailure, retrySafe: true
            )
        }
    }

    public func openShortcutForImport(_ signedURL: URL) async throws {
        guard NSWorkspace.shared.open(signedURL) else {
            throw SmithError(
                code: "notes_shortcut_import_failed", message: "Shortcuts could not open the helper Shortcut.",
                exitCode: .runtimeOrUncertainFailure, retrySafe: true
            )
        }
    }

    public func runShortcut(
        uuid: String,
        inputFiles: [URL],
        outputURL: URL,
        outputTypeUTI: String,
        timeoutMilliseconds: Int
    ) async throws {
        let arguments = ["run", uuid] + inputFiles.flatMap { ["--input-path", $0.path] }
            + ["--output-path", outputURL.path, "--output-type", outputTypeUTI]
        let result: SubprocessResult
        do {
            result = try await run(arguments, timeout: .milliseconds(timeoutMilliseconds))
        } catch SubprocessFailure.timedOut {
            throw SmithError(
                code: "notes_shortcut_timeout", message: "The helper Shortcut did not finish in time.",
                exitCode: .runtimeOrUncertainFailure
            )
        } catch {
            throw Self.runFailed
        }
        guard result.exitCode == 0 else { throw Self.runFailed }
    }

    private static var runFailed: SmithError {
        SmithError(
            code: "notes_shortcut_failed", message: "The helper Shortcut stopped with an error.",
            exitCode: .runtimeOrUncertainFailure
        )
    }

    private func run(_ arguments: [String], timeout: Duration) async throws -> SubprocessResult {
        try await LiveSubprocessRunner().run(
            SubprocessInvocation(executablePath: Self.tool, arguments: arguments, timeout: timeout)
        )
    }

    /// One `Name (UUID)` line; a Shortcut name may itself contain parentheses.
    private static func parse(_ line: Substring) -> InstalledShortcutInfo? {
        guard line.hasSuffix(")"), let open = line.lastIndex(of: "(") else { return nil }
        let uuid = String(line[line.index(after: open)..<line.index(before: line.endIndex)])
        guard UUID(uuidString: uuid) != nil else { return nil }
        let name = line[..<open].trimmingCharacters(in: .whitespaces)
        return InstalledShortcutInfo(name: name, uuid: uuid)
    }
}
