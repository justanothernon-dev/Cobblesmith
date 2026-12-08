import Foundation

/// Caches read-only manifest and binary inspection outputs (`swift package describe`, `otool -L`, `nm`)
/// once per test process so multiple boundary suites share a single subprocess invocation.
/// Failed tasks and non-zero exits are evicted so transient failures never poison subsequent tests.
package actor TestPackageInspection {
    private struct NMKey: Hashable {
        let flags: [String]
        let path: String
    }

    private struct Entry {
        let id: UUID
        let task: Task<TestProcessOutput, Error>
    }

    package static let shared = TestPackageInspection()

    private var describeEntry: Entry?
    private var otoolEntries: [String: Entry] = [:]
    private var nmEntries: [NMKey: Entry] = [:]

    package func packageDescribeJSON() async throws -> TestProcessOutput {
        let entry: Entry
        if let existing = describeEntry {
            entry = existing
        } else {
            let task = Task {
                try await TestProcess.run(
                    executable: URL(fileURLWithPath: "/usr/bin/env"),
                    arguments: ["swift", "package", "describe", "--type", "json"],
                    workingDirectory: TestCLI.repoRoot,
                    timeout: .seconds(120)
                )
            }
            entry = Entry(id: UUID(), task: task)
            describeEntry = entry
        }
        do {
            let output = try await entry.task.value
            if output.exitCode != 0, describeEntry?.id == entry.id {
                describeEntry = nil
            }
            return output
        } catch {
            if describeEntry?.id == entry.id {
                describeEntry = nil
            }
            throw error
        }
    }

    package func otoolLinks(for binary: URL) async throws -> TestProcessOutput {
        let key = binary.resolvingSymlinksInPath().path
        let entry: Entry
        if let existing = otoolEntries[key] {
            entry = existing
        } else {
            let task = Task {
                try await TestProcess.run(
                    executable: URL(fileURLWithPath: "/usr/bin/otool"),
                    arguments: ["-L", key],
                    standardInput: .nullDevice
                )
            }
            entry = Entry(id: UUID(), task: task)
            otoolEntries[key] = entry
        }
        do {
            let output = try await entry.task.value
            if output.exitCode != 0, otoolEntries[key]?.id == entry.id {
                otoolEntries.removeValue(forKey: key)
            }
            return output
        } catch {
            if otoolEntries[key]?.id == entry.id {
                otoolEntries.removeValue(forKey: key)
            }
            throw error
        }
    }

    package func nmOutput(flags: [String], for binary: URL) async throws -> TestProcessOutput {
        let path = binary.resolvingSymlinksInPath().path
        let key = NMKey(flags: flags, path: path)
        let entry: Entry
        if let existing = nmEntries[key] {
            entry = existing
        } else {
            let task = Task {
                try await TestProcess.run(
                    executable: URL(fileURLWithPath: "/usr/bin/nm"),
                    arguments: flags + [path],
                    standardInput: .nullDevice,
                    timeout: .seconds(60)
                )
            }
            entry = Entry(id: UUID(), task: task)
            nmEntries[key] = entry
        }
        do {
            let output = try await entry.task.value
            if output.exitCode != 0, nmEntries[key]?.id == entry.id {
                nmEntries.removeValue(forKey: key)
            }
            return output
        } catch {
            if nmEntries[key]?.id == entry.id {
                nmEntries.removeValue(forKey: key)
            }
            throw error
        }
    }
}
