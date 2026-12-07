import Foundation
import SmithCore

/// Owner-only cache for Transit Feeds (`feeds/`, 30 s) and static stop indexes (`static/`, 7 d). Directories
/// are `0700` and files `0600`, written through a temporary file and a rename. A symlink anywhere in the
/// cache's own directories or at a cache file makes the cache unusable instead of being followed.
public struct MTACacheStore: Sendable {
    static let feedTTL: TimeInterval = 30
    static let staticTTL: TimeInterval = 7 * 24 * 60 * 60
    static let maxCachedBytes = 16 << 20

    struct Entry {
        let data: Data
        /// Seconds since the entry was written; negative when the entry is newer than the clock.
        let age: TimeInterval
    }

    private struct Refused: Error {}

    let directoryURL: URL

    public static func defaultDirectoryURL(home: URL = SmithPaths.homeDirectoryURL()) -> URL {
        home.appendingPathComponent("Library/Caches/Cobblesmith/maps/mta", isDirectory: true)
    }

    func read(_ folder: String, _ name: String, now: Date) -> Entry? {
        guard Self.isSafeName(name), let dirFD = try? openDirectory(folder, create: false) else { return nil }
        defer { close(dirFD) }
        // O_NONBLOCK keeps a FIFO planted at the leaf from blocking the open before fstat rejects it.
        let descriptor = openat(dirFD, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
            info.st_mode & 0o7777 == 0o600, info.st_size >= 0, info.st_size <= Int64(Self.maxCachedBytes)
        else { return nil }
        let data: Data
        do {
            data = try handle.read(upToCount: Self.maxCachedBytes + 1) ?? Data()
        } catch {
            return nil
        }
        guard data.count <= Self.maxCachedBytes else { return nil }
        return Entry(data: data, age: now.timeIntervalSince1970 - TimeInterval(info.st_mtimespec.tv_sec))
    }

    func write(_ data: Data, folder: String, name: String, now: Date) throws {
        guard Self.isSafeName(name), data.count <= Self.maxCachedBytes else { throw Refused() }
        let dirFD = try openDirectory(folder, create: true)
        defer { close(dirFD) }
        try verifyWritableLeaf(in: dirFD, name: name)
        let tempName = ".\(name).\(UUID().uuidString).tmp"
        let descriptor = openat(dirFD, tempName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Refused() }
        do {
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            guard fchmod(descriptor, 0o600) == 0 else { throw Refused() }
            // The entry's age is measured against the injected clock, so stamp it with that clock.
            let stamp = timeval(tv_sec: Int(now.timeIntervalSince1970), tv_usec: 0)
            guard futimes(descriptor, [stamp, stamp]) == 0 else { throw Refused() }
            try handle.close()
            try verifyWritableLeaf(in: dirFD, name: name)
            guard renameat(dirFD, tempName, dirFD, name) == 0 else { throw Refused() }
        } catch {
            unlinkat(dirFD, tempName, 0)
            throw error
        }
    }

    private static func isSafeName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }

    private func verifyWritableLeaf(in dirFD: Int32, name: String) throws {
        var info = stat()
        if fstatat(dirFD, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid() else { throw Refused() }
        } else if errno != ENOENT {
            throw Refused()
        }
    }

    /// Walks the cache's own directory levels and `folder` with `O_NOFOLLOW | O_DIRECTORY`, returning a pinned
    /// directory descriptor. The cache root and `folder` must be owner-only (`0700`) and owned by the caller.
    private func openDirectory(_ folder: String, create: Bool) throws -> Int32 {
        guard Self.isSafeName(folder) else { throw Refused() }
        let parent = directoryURL.deletingLastPathComponent()
        let grandparent = parent.deletingLastPathComponent()
        let anchor = grandparent.deletingLastPathComponent()
        let components = [grandparent.lastPathComponent, parent.lastPathComponent, directoryURL.lastPathComponent,
                          folder]
        if create {
            try FileManager.default.createDirectory(at: anchor, withIntermediateDirectories: true)
        }
        var currentFD = open(anchor.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard currentFD >= 0 else { throw Refused() }
        for (depth, name) in components.enumerated() {
            do {
                let nextFD = try openComponent(name, in: currentFD, enforceOwnerMode: depth >= 2, create: create)
                close(currentFD)
                currentFD = nextFD
            } catch {
                close(currentFD)
                throw error
            }
        }
        return currentFD
    }

    private func openComponent(
        _ name: String, in parentFD: Int32, enforceOwnerMode: Bool, create: Bool
    ) throws -> Int32 {
        guard Self.isSafeName(name) else { throw Refused() }
        var descriptor = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if descriptor < 0, errno == ENOENT, create {
            guard mkdirat(parentFD, name, 0o700) == 0 || errno == EEXIST else { throw Refused() }
            descriptor = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else { throw Refused() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            close(descriptor)
            throw Refused()
        }
        if enforceOwnerMode {
            guard info.st_uid == getuid() else {
                close(descriptor)
                throw Refused()
            }
            if info.st_mode & 0o7777 != 0o700 {
                guard create, fchmod(descriptor, 0o700) == 0 else {
                    close(descriptor)
                    throw Refused()
                }
            }
        }
        return descriptor
    }
}

/// Compact stop lookup built from one static GTFS archive and cached as JSON.
struct MTAStaticIndex: Codable, Sendable, Equatable {
    struct Station: Codable, Sendable, Equatable {
        var name: String
        var code: String?
        /// The smallest stop ID in this station's complex.
        var complex: String
        /// Sorted route IDs that stop here.
        var lines: [String]
    }

    /// Stations keyed by stop ID. A platform's stop ID maps to its station through `parents`.
    var stations: [String: Station] = [:]
    var parents: [String: String] = [:]
    /// Rider-facing route names keyed by route ID.
    var routes: [String: String] = [:]

    func station(of stopId: String) -> String? {
        stations[stopId] != nil ? stopId : parents[stopId].flatMap { stations[$0] != nil ? $0 : nil }
    }

    /// The station's own stop ID plus the stop IDs of its platforms.
    func platforms(of station: String) -> Set<String> {
        Set(parents.filter { $0.value == station }.keys).union([station])
    }

    func members(ofComplex complex: String) -> [String] {
        stations.filter { $0.value.complex == complex }.keys.sorted()
    }

    func lines(ofComplex complex: String) -> [String] {
        Set(stations.values.filter { $0.complex == complex }.flatMap(\.lines)).sorted()
    }

    /// Route IDs whose ID or rider-facing name equals `line`, ignoring case.
    func routeIds(matching line: String) -> Set<String> {
        let wanted = line.lowercased()
        return Set(routes.filter { $0.key.lowercased() == wanted || $0.value.lowercased() == wanted }.keys)
    }

    /// Stations whose name equals `query` ignoring case, accents, and spacing; else those containing it.
    func stations(named query: String) -> [String] {
        let wanted = Self.normalized(query)
        guard !wanted.isEmpty else { return [] }
        let names = stations.mapValues { Self.normalized($0.name) }
        let exact = names.filter { $0.value == wanted }.keys.sorted()
        return exact.isEmpty ? names.filter { $0.value.contains(wanted) }.keys.sorted() : exact
    }

    private static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

extension MTAStaticIndex {
    private static func cap(_ name: String) -> Int {
        switch name {
        case "stop_times.txt": 64 << 20
        case "trips.txt": 4 << 20
        default: 2 << 20
        }
    }

    private static func rows(
        _ zip: MinimalZIPReader, _ name: String, _ columns: [String], required: [String] = [],
        visit: ([String]) -> Void
    ) throws -> Bool {
        var reader = GTFSCSVReader(columns: columns)
        let found = try zip.stream(name, maxBytes: cap(name)) { reader.feed($0, row: visit) }
        reader.finish(row: visit)
        if found, !required.isEmpty, !reader.hasColumns(required) { throw MapsTransitError.malformed }
        return found
    }

    /// Indexes `stops.txt`, `routes.txt`, `trips.txt`, `transfers.txt`, and a streamed `stop_times.txt`.
    static func build(archive: Data) throws -> MTAStaticIndex {
        let zip = try MinimalZIPReader(data: archive)
        var index = MTAStaticIndex()
        var stops: [String: Station] = [:]
        var tripRoutes: [String: String] = [:]
        let required = [
            try rows(
                zip, "stops.txt", ["stop_id", "stop_name", "parent_station", "stop_code"],
                required: ["stop_id", "stop_name"]
            ) { row in
                guard !row[0].isEmpty else { return }
                stops[row[0]] = Station(name: row[1], code: row[3].isEmpty ? nil : row[3], complex: row[0], lines: [])
                if !row[2].isEmpty { index.parents[row[0]] = row[2] }
            },
            try rows(zip, "routes.txt", ["route_id", "route_short_name", "route_long_name"], required: ["route_id"]) {
                guard !$0[0].isEmpty else { return }
                index.routes[$0[0]] = $0[1].isEmpty ? ($0[2].isEmpty ? $0[0] : $0[2]) : $0[1]
            },
            try rows(zip, "trips.txt", ["trip_id", "route_id"], required: ["trip_id", "route_id"]) {
                tripRoutes[$0[0]] = $0[1]
            }
        ]
        index.parents = index.parents.filter { stops[$0.value] != nil && $0.key != $0.value }
        index.stations = stops.filter { index.parents[$0.key] == nil }

        var complexes = StationComplexes()
        let transferColumns = ["from_stop_id", "to_stop_id", "transfer_type"]
        _ = try rows(zip, "transfers.txt", transferColumns, required: transferColumns) { row in
            guard row[2] == "2", let from = index.station(of: row[0]), let other = index.station(of: row[1])
            else { return }
            complexes.join(from, other)
        }
        var served: [String: Set<String>] = [:]
        let timed = try rows(zip, "stop_times.txt", ["trip_id", "stop_id"], required: ["trip_id", "stop_id"]) { row in
            guard let route = tripRoutes[row[0]], !route.isEmpty, let station = index.station(of: row[1])
            else { return }
            served[station, default: []].insert(route)
        }
        guard !required.contains(false), timed, !index.stations.isEmpty else { throw MapsTransitError.malformed }
        let primary = Dictionary(grouping: index.stations.keys, by: complexes.root).values
            .flatMap { members in members.map { ($0, members.min() ?? $0) } }
        for (station, complex) in primary {
            index.stations[station]?.complex = complex
            index.stations[station]?.lines = (served[station] ?? []).sorted()
        }
        return index
    }
}

/// Union-find over station stop IDs, joined by `transfer_type == 2` rows of `transfers.txt`.
private struct StationComplexes {
    private var parent: [String: String] = [:]

    func root(_ station: String) -> String {
        var current = station
        while let next = parent[current], next != current { current = next }
        return current
    }

    mutating func join(_ first: String, _ second: String) {
        let (left, right) = (root(first), root(second))
        if left != right { parent[max(left, right)] = min(left, right) }
    }
}
