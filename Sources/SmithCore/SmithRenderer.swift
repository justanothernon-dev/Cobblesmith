import Foundation

/// Single rendering boundary for all one-shot CLI responses (lists, lookups, writes, singletons, and fatal errors).
public enum SmithRenderer {
    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    /// Renders a `SmithPage` as one valid JSON document laid out one item per line with empty `stderr`.
    public static func renderList<Extras: SmithDomainOutcomeExtras, Item: Encodable & Sendable>(
        _ page: SmithPage<Extras, Item>
    ) throws -> PermissionHostOneShotResult {
        let encoder = makeEncoder()
        let lineOneKeys = try mergedLineOneObject(outcome: page.outcome, extras: page.extras, encoder: encoder)

        var output = Data()
        if page.results.isEmpty {
            if lineOneKeys.isEmpty {
                output.append(Data("{\"results\":[]}\n".utf8))
            } else {
                let headerBytes = try encoder.encode(JSONValue.object(lineOneKeys))
                output.append(headerBytes.dropLast()) // drop trailing "}"
                output.append(Data(",\"results\":[]}\n".utf8))
            }
            return PermissionHostOneShotResult(
                exitCode: page.resolvedExitCode.rawValue,
                stdout: output,
                stderr: Data()
            )
        }

        if lineOneKeys.isEmpty {
            output.append(Data("{\"results\":[\n".utf8))
        } else {
            let headerBytes = try encoder.encode(JSONValue.object(lineOneKeys))
            output.append(headerBytes.dropLast()) // drop trailing "}"
            output.append(Data(",\"results\":[\n".utf8))
        }

        let lastIndex = page.results.count - 1
        for (index, item) in page.results.enumerated() {
            let itemBytes = try encoder.encode(item)
            output.append(itemBytes)
            if index < lastIndex {
                output.append(Data(",\n".utf8))
            } else {
                output.append(Data("\n".utf8))
            }
        }
        output.append(Data("]}\n".utf8))

        return PermissionHostOneShotResult(
            exitCode: page.resolvedExitCode.rawValue,
            stdout: output,
            stderr: Data()
        )
    }

    /// Renders a flat minified sorted-key JSON singleton object on `stdout` with empty `stderr`.
    public static func renderSingleton<Value: Encodable & Sendable>(
        _ value: Value,
        exitCode: SmithExitCode = .success
    ) throws -> PermissionHostOneShotResult {
        let encoder = makeEncoder()
        let data = try encoder.encode(value)
        return PermissionHostOneShotResult(
            exitCode: exitCode.rawValue,
            stdout: data + Data("\n".utf8),
            stderr: Data()
        )
    }

    /// Renders a fatal error as `{"error":{...}}\n` on `stdout`, populating build `version` and `commit`.
    public static func renderError(_ error: any Error) -> PermissionHostOneShotResult {
        let structured = (error as? SmithError) ?? SmithError(
            code: "unexpected_error",
            message: error.localizedDescription,
            exitCode: .genericFailure
        )
        let payload = structured.payload
        let enriched = SmithErrorPayload(
            code: payload.code,
            message: payload.message,
            missingPermission: payload.missingPermission,
            status: payload.status,
            responsibleBundle: payload.responsibleBundle,
            remediation: payload.remediation,
            retrySafe: payload.retrySafe,
            hint: payload.hint,
            nextCommand: payload.nextCommand,
            candidates: payload.candidates,
            newMessages: payload.newMessages,
            version: payload.version ?? SmithCore.version,
            commit: payload.commit ?? SmithCore.buildCommit
        )
        let encoder = makeEncoder()
        if let data = try? encoder.encode(SmithErrorEnvelope(error: enriched)) {
            return PermissionHostOneShotResult(
                exitCode: structured.exitCode.rawValue,
                stdout: data + Data("\n".utf8),
                stderr: Data()
            )
        }
        return PermissionHostOneShotResult(
            exitCode: structured.exitCode.rawValue,
            stdout: Data(),
            stderr: Data((structured.message + "\n").utf8)
        )
    }

    private static func mergedLineOneObject<Extras: SmithDomainOutcomeExtras>(
        outcome: SmithOutcome,
        extras: Extras,
        encoder: JSONEncoder
    ) throws -> [String: JSONValue] {
        let decoder = JSONDecoder()
        let outcomeData = try encoder.encode(outcome)
        var merged = try decoder.decode([String: JSONValue].self, from: outcomeData)
        let extrasData = try encoder.encode(extras)
        let extrasMap = try decoder.decode([String: JSONValue].self, from: extrasData)
        for (key, value) in extrasMap {
            merged[key] = value
        }
        return merged
    }
}
