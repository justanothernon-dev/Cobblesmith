import Darwin
import Foundation

/// Private `0700` temporary directory holding one invocation's transport files.
final class PermissionHostTransportDirectory: Sendable {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("granny-host-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
    }

    func path(_ name: String) -> String {
        url.appendingPathComponent(name, isDirectory: false).path
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}

/// The launched process plus, for streams, the PID the child recorded for itself inside Granny.app.
final class PermissionHostChildHandle: @unchecked Sendable {
    private let lock = NSLock()
    private let pidFilePath: String?
    private var process: Process?
    private var terminationRequested = false

    init(pidFilePath: String? = nil) {
        self.pidFilePath = pidFilePath
    }

    func attach(_ process: Process) {
        let shouldTerminate = lock.withLock { () -> Bool in
            self.process = process
            return terminationRequested
        }
        if shouldTerminate {
            terminate()
        }
    }

    /// Sends SIGTERM to the recorded child and the launched process, waits briefly for both to exit,
    /// then kills whatever is left so no orphan remains.
    func terminate(grace: TimeInterval = 2) {
        let process = lock.withLock { () -> Process? in
            terminationRequested = true
            return self.process
        }
        let recordedPID = self.recordedPID()
        if let recordedPID {
            kill(recordedPID, SIGTERM)
        }
        if process?.isRunning == true {
            process?.terminate()
        }
        let deadline = Date().addingTimeInterval(grace)
        while Self.isAlive(process: process, recordedPID: recordedPID), Date() < deadline {
            usleep(20_000)
        }
        if let recordedPID, kill(recordedPID, 0) == 0, recordedPID != process?.processIdentifier {
            kill(recordedPID, SIGKILL)
        }
        if let process, process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
        process?.waitUntilExit()
    }

    private func recordedPID() -> pid_t? {
        guard let pidFilePath,
              let text = try? String(contentsOfFile: pidFilePath, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              pid > 1 else {
            return nil
        }
        return pid
    }

    private static func isAlive(process: Process?, recordedPID: pid_t?) -> Bool {
        if process?.isRunning == true {
            return true
        }
        guard let recordedPID, recordedPID != process?.processIdentifier else {
            return false
        }
        return kill(recordedPID, 0) == 0
    }
}

/// Registers process-wide SIGINT/SIGTERM/SIGHUP cleanup callbacks shared across Permission Host and domain modules.
public enum GrannySignalCleanup {
    public static var isTerminating: Bool {
        PermissionHostSignalCleanup.shared.isTerminating
    }

    public static func register(_ cleanup: @escaping @Sendable () -> Void) -> UUID {
        PermissionHostSignalCleanup.shared.register(cleanup)
    }

    public static func unregister(_ token: UUID) {
        PermissionHostSignalCleanup.shared.unregister(token)
    }
}

/// Runs registered cleanups on SIGINT/SIGTERM/SIGHUP, then lets the signal take its previous effect.
final class PermissionHostSignalCleanup: @unchecked Sendable {
    static let shared = PermissionHostSignalCleanup()
    private static let handledSignals: [Int32] = [SIGINT, SIGTERM, SIGHUP]

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "granny.permission-host.signals")
    private var cleanups: [UUID: @Sendable () -> Void] = [:]
    private var sources: [DispatchSourceSignal] = []
    private var previous: [Int32: sig_t] = [:]
    private var terminating = false

    var isTerminating: Bool {
        lock.withLock { terminating }
    }

    func register(_ cleanup: @escaping @Sendable () -> Void) -> UUID {
        let token = UUID()
        lock.withLock {
            cleanups[token] = cleanup
            if sources.isEmpty {
                install()
            }
        }
        return token
    }

    func unregister(_ token: UUID) {
        lock.withLock {
            cleanups[token] = nil
            guard cleanups.isEmpty else { return }
            sources.forEach { $0.cancel() }
            sources = []
            for number in Self.handledSignals {
                signal(number, previous[number] ?? SIG_DFL)
            }
            previous = [:]
        }
    }

    private func install() {
        for number in Self.handledSignals {
            // Dispatch only sees a signal whose default action is suppressed.
            previous[number] = signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
            source.setEventHandler { [self] in handle(number) }
            source.resume()
            sources.append(source)
        }
    }

    private func handle(_ number: Int32) {
        let (pending, prior) = lock.withLock { () -> ([@Sendable () -> Void], sig_t?) in
            terminating = true
            return (Array(cleanups.values), previous[number])
        }
        pending.forEach { $0() }
        signal(number, prior ?? SIG_DFL)
        kill(getpid(), number)
    }
}

/// Parent side of a one-shot run: stdout, stderr and exit status come back as files.
enum PermissionHostOneShotTransport {
    static func run(
        spawner: LivePermissionHostLauncher.HostProcessSpawner,
        appBundleURL: URL,
        arguments: [String]
    ) throws -> PermissionHostOneShotResult {
        let directory = try PermissionHostTransportDirectory()
        let child = PermissionHostChildHandle(pidFilePath: directory.path("pid"))
        let token = PermissionHostSignalCleanup.shared.register {
            child.terminate()
            directory.remove()
        }
        defer {
            PermissionHostSignalCleanup.shared.unregister(token)
            directory.remove()
        }

        let process = try spawner(appBundleURL, arguments + [
            PermissionHostTrampolineFlag.stdout, directory.path("stdout"),
            PermissionHostTrampolineFlag.stderr, directory.path("stderr"),
            PermissionHostTrampolineFlag.exit, directory.path("exit"),
            PermissionHostTrampolineFlag.pid, directory.path("pid")
        ])
        child.attach(process)
        process.waitUntilExit()

        guard let exitText = try? String(contentsOfFile: directory.path("exit"), encoding: .utf8),
              let exitCode = Int32(exitText.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw GrannyError(
                code: "permission_host_no_exit_status",
                message: "The Permission Host at \(appBundleURL.path) ended without reporting an exit status "
                    + "(launcher status \(process.terminationStatus)).",
                exitCode: .runtimeOrUncertainFailure,
                remediation: "Check that Granny.app launches, or pass --direct to run with the caller's own grants."
            )
        }
        return PermissionHostOneShotResult(
            exitCode: exitCode,
            stdout: FileManager.default.contents(atPath: directory.path("stdout")) ?? Data(),
            stderr: FileManager.default.contents(atPath: directory.path("stderr")) ?? Data()
        )
    }
}

/// Parent side of a streaming run: the child writes newline-delimited lines into a FIFO.
enum PermissionHostStreamTransport {
    static func run(
        spawner: LivePermissionHostLauncher.HostProcessSpawner,
        appBundleURL: URL,
        arguments: [String],
        onLine: @escaping @Sendable (String) -> Void,
        shouldTerminate: (@Sendable () -> Bool)?
    ) throws -> Int32 {
        let directory = try PermissionHostTransportDirectory()
        let child = PermissionHostChildHandle(pidFilePath: directory.path("pid"))
        let token = PermissionHostSignalCleanup.shared.register {
            child.terminate()
            directory.remove()
        }
        defer {
            PermissionHostSignalCleanup.shared.unregister(token)
            directory.remove()
        }

        let reader = try PermissionHostFIFOReader(path: directory.path("stream"))
        defer { reader.close() }
        let process = try spawner(appBundleURL, arguments + [
            PermissionHostTrampolineFlag.stream, directory.path("stream"),
            PermissionHostTrampolineFlag.pid, directory.path("pid"),
            PermissionHostTrampolineFlag.stderr, directory.path("stderr"),
            PermissionHostTrampolineFlag.exit, directory.path("exit")
        ])
        child.attach(process)

        while true {
            let exited = !process.isRunning
            let lines = exited ? reader.remainingLines() : reader.nextLines(timeoutMilliseconds: 100)
            for line in lines {
                onLine(line)
                if shouldTerminate?() == true { break }
            }
            if shouldTerminate?() == true {
                child.terminate()
                return 0
            }
            if exited { break }
        }
        process.waitUntilExit()
        if let errBytes = FileManager.default.contents(atPath: directory.path("stderr")), !errBytes.isEmpty {
            FileHandle.standardError.write(errBytes)
        }
        if let exitText = try? String(contentsOfFile: directory.path("exit"), encoding: .utf8),
           let recordedExit = Int32(exitText.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return recordedExit
        }
        return process.terminationStatus
    }
}

/// Non-blocking line reader over a FIFO it creates with mode `0600`.
final class PermissionHostFIFOReader {
    private let readDescriptor: Int32
    private let keepAliveDescriptor: Int32
    private var buffer = Data()

    init(path: String) throws {
        guard mkfifo(path, 0o600) == 0 else {
            throw Self.failure("create", path)
        }
        readDescriptor = open(path, O_RDONLY | O_NONBLOCK)
        // Holding a writer open keeps the read end from reporting end-of-file before the child connects.
        keepAliveDescriptor = open(path, O_WRONLY | O_NONBLOCK)
        guard readDescriptor >= 0, keepAliveDescriptor >= 0 else {
            close()
            throw Self.failure("open", path)
        }
    }

    func close() {
        for descriptor in [readDescriptor, keepAliveDescriptor] where descriptor >= 0 {
            Darwin.close(descriptor)
        }
    }

    /// Complete lines available within the timeout; returns as soon as the child flushes any.
    func nextLines(timeoutMilliseconds: Int32) -> [String] {
        var descriptor = pollfd(fd: readDescriptor, events: Int16(POLLIN), revents: 0)
        guard poll(&descriptor, 1, timeoutMilliseconds) > 0 else { return [] }
        return readAvailableLines()
    }

    /// Everything left after the child exited, including a final line with no newline.
    func remainingLines() -> [String] {
        var lines = readAvailableLines()
        if !buffer.isEmpty {
            lines.append(Self.text(buffer))
            buffer = Data()
        }
        return lines
    }

    private func readAvailableLines() -> [String] {
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(readDescriptor, &chunk, chunk.count)
            guard count > 0 else { break }
            buffer.append(contentsOf: chunk[0..<count])
        }
        var lines: [String] = []
        while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
            let line = buffer[buffer.startIndex..<newline]
            lines.append(Self.text(line))
            buffer = Data(buffer[buffer.index(after: newline)...])
        }
        return lines
    }

    /// UTF-8 text, falling back to a byte-for-byte reading so a malformed line is still delivered.
    private static func text(_ bytes: Data) -> String {
        String(bytes: bytes, encoding: .utf8) ?? String(String.UnicodeScalarView(bytes.map { Unicode.Scalar($0) }))
    }

    private static func failure(_ action: String, _ path: String) -> GrannyError {
        GrannyError(
            code: "permission_host_transport_failed",
            message: "Unable to \(action) the Permission Host stream at \(path): \(String(cString: strerror(errno)))",
            exitCode: .runtimeOrUncertainFailure
        )
    }
}
