import Foundation
import SmithCore

/// Owner-only cache for Transit Feeds (`feeds/`, 30 s) and static stop indexes (`static/`, 7 d). Directories
/// are `0700` and files `0600`, written through a temporary file and a rename. A symlink anywhere in the
/// cache's own directories or at a cache file makes the cache unusable instead of being followed.
public struct MTACacheStore: Sendable {
    static let feedTTL: TimeInterval = 30
    static let staticTTL: TimeInterval = 7 * 24 * 60 * 60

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
        guard let directory = try? directory(folder, create: false) else { return nil }
        let descriptor = open(directory.appendingPathComponent(name).path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
            let data = try? handle.readToEnd()
        else { return nil }
        return Entry(data: data, age: now.timeIntervalSince1970 - TimeInterval(info.st_mtimespec.tv_sec))
    }

    func write(_ data: Data, folder: String, name: String, now: Date) throws {
        let directory = try directory(folder, create: true)
        let temporary = directory.appendingPathComponent(".\(name).\(UUID().uuidString).tmp").path
        let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Refused() }
        do {
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            // The entry's age is measured against the injected clock, so stamp it with that clock.
            let stamp = timeval(tv_sec: Int(now.timeIntervalSince1970), tv_usec: 0)
            guard futimes(descriptor, [stamp, stamp]) == 0 else { throw Refused() }
            try handle.close()
            guard rename(temporary, directory.appendingPathComponent(name).path) == 0 else { throw Refused() }
        } catch {
            unlink(temporary)
            throw error
        }
    }

    /// Resolves `folder` under the cache root, checking the cache's own three directory levels and the
    /// folder: each must be a real directory, and the root and folder must be `0700`.
    private func directory(_ folder: String, create: Bool) throws -> URL {
        let parent = directoryURL.deletingLastPathComponent()
        let levels = [
            parent.deletingLastPathComponent(), parent, directoryURL,
            directoryURL.appendingPathComponent(folder, isDirectory: true)
        ]
        if create {
            try FileManager.default.createDirectory(
                at: levels[0].deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        for (depth, level) in levels.enumerated() {
            var info = stat()
            if lstat(level.path, &info) != 0 {
                guard create, mkdir(level.path, 0o700) == 0 || errno == EEXIST, lstat(level.path, &info) == 0
                else { throw Refused() }
            }
            guard info.st_mode & S_IFMT == S_IFDIR else { throw Refused() }
            if depth >= 2, info.st_mode & 0o777 != 0o700 {
                guard create, chmod(level.path, 0o700) == 0 else { throw Refused() }
            }
        }
        return levels[3]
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
        _ zip: MinimalZIPReader, _ name: String, _ columns: [String], visit: ([String]) -> Void
    ) throws -> Bool {
        var reader = GTFSCSVReader(columns: columns)
        let found = try zip.stream(name, maxBytes: cap(name)) { reader.feed($0, row: visit) }
        reader.finish(row: visit)
        return found
    }

    /// Indexes `stops.txt`, `routes.txt`, `trips.txt`, `transfers.txt`, and a streamed `stop_times.txt`.
    static func build(archive: Data) throws -> MTAStaticIndex {
        let zip = try MinimalZIPReader(data: archive)
        var index = MTAStaticIndex()
        var stops: [String: Station] = [:]
        var tripRoutes: [String: String] = [:]
        let required = [
            try rows(zip, "stops.txt", ["stop_id", "stop_name", "parent_station", "stop_code"]) { row in
                guard !row[0].isEmpty else { return }
                stops[row[0]] = Station(name: row[1], code: row[3].isEmpty ? nil : row[3], complex: row[0], lines: [])
                if !row[2].isEmpty { index.parents[row[0]] = row[2] }
            },
            try rows(zip, "routes.txt", ["route_id", "route_short_name", "route_long_name"]) { row in
                guard !row[0].isEmpty else { return }
                index.routes[row[0]] = row[1].isEmpty ? (row[2].isEmpty ? row[0] : row[2]) : row[1]
            },
            try rows(zip, "trips.txt", ["trip_id", "route_id"]) { tripRoutes[$0[0]] = $0[1] }
        ]
        index.parents = index.parents.filter { stops[$0.value] != nil && $0.key != $0.value }
        index.stations = stops.filter { index.parents[$0.key] == nil }

        var complexes = StationComplexes()
        _ = try rows(zip, "transfers.txt", ["from_stop_id", "to_stop_id", "transfer_type"]) { row in
            guard row[2] == "2", let from = index.station(of: row[0]), let other = index.station(of: row[1])
            else { return }
            complexes.join(from, other)
        }
        var served: [String: Set<String>] = [:]
        let timed = try rows(zip, "stop_times.txt", ["trip_id", "stop_id"]) { row in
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
