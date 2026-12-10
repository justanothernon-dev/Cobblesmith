import CobbleSemanticIndex
import CobbleVoiceMemos
import Foundation
import SmithCore
import SmithMLContract

extension SearchHostSources {
    /// Builds a streaming, incremental ingestion plan for one `(domain, account)` slice.
    func planSlice(
        in domain: SearchDomainKind,
        account: String?,
        indexURL: URL,
        rebuildFirst: Bool,
        repairIncomplete: Bool = true,
        now: Date = Date()
    ) async throws -> SemanticSlicePlan {
        switch domain {
        case .mail:
            return try await planMail(
                account: account, indexURL: indexURL, rebuildFirst: rebuildFirst, repairIncomplete: repairIncomplete
            )
        case .messages:
            return try await planMessages(account: account, indexURL: indexURL, rebuildFirst: rebuildFirst, now: now)
        case .memos:
            return try await planMemos(
                indexURL: indexURL, rebuildFirst: rebuildFirst, repairIncomplete: repairIncomplete
            )
        case .photos:
            let page = try await run(["photos", "query", "--all", "--view", "full", "--include-search-labels"])
            let degraded = page.warnings?.contains { $0.localizedCaseInsensitiveContains("search index") } == true
            let active = Set(page.results.compactMap { $0["id"]?.text })
            return SemanticSlicePlan(
                streamPages: { consume in
                    try await consume(page.results.flatMap { Self.mediaAssetDocuments($0, textComplete: !degraded) })
                },
                activeSourceIDs: degraded ? nil : { @Sendable in active }
            )
        case .calendar:
            return try await planCalendar(now: now)
        case .reminders:
            let page = try await run(["reminders", "list", "--all-lists", "--completed", "--all", "--view", "full"])
            let items = page.results
            let active = Set(items.compactMap { $0["id"]?.text })
            // A partial read (any warning) still upserts what it returned but never prunes what it missed.
            let complete = page.warnings?.isEmpty ?? true
            return SemanticSlicePlan(
                streamPages: { consume in try await consume(items.flatMap(Self.reminderDocuments)) },
                activeSourceIDs: complete ? { @Sendable in active } : nil
            )
        case .contacts:
            let items = try await run(["contacts", "find", "", "--all", "--view", "full"]).results
            let active = Set(items.compactMap { $0["id"]?.text })
            return SemanticSlicePlan(
                streamPages: { consume in try await consume(items.flatMap(Self.contactDocuments)) },
                activeSourceIDs: { active }
            )
        }
    }

    // MARK: - Mail (incremental local .emlx body batching)

    private func planMail(
        account: String?, indexURL: URL, rebuildFirst: Bool, repairIncomplete: Bool
    ) async throws -> SemanticSlicePlan {
        let selection = account.map { ["--account", $0] } ?? ["--all-accounts"]
        let headers = try await run(["mail", "search", "--all"] + selection + ["--", "-in:trash"]).results
        let activeIDs = Set(headers.compactMap { $0["emailId"]?.text })
        let indexed = rebuildFirst
            ? [:]
            : try SemanticIndexDatabase.readIndexedTextTimestamps(
                domain: .mail, account: account, at: indexURL, includingIncomplete: !repairIncomplete
            )
        let pendingHeaders = headers.filter { header in
            guard let id = header["emailId"]?.text else { return false }
            return indexed[id] != Self.epochSeconds(header["dateReceived"]?.text)
        }
        return SemanticSlicePlan(
            streamPages: { consume in
                let byAccount = Dictionary(grouping: pendingHeaders) { $0["account"]?.text ?? "" }
                for (acct, items) in byAccount where !acct.isEmpty {
                    var start = 0
                    while start < items.count {
                        let batch = Array(items[start..<min(start + Self.mailBodyBatchSize, items.count)])
                        start += batch.count
                        let docs = try await self.readMailBatch(batch, account: acct)
                        if !docs.isEmpty { try await consume(docs) }
                    }
                }
            },
            activeSourceIDs: { activeIDs }
        )
    }

    private func readMailBatch(_ headers: [JSONValue], account: String) async throws -> [SemanticSourceDocument] {
        let ids = headers.compactMap { $0["emailId"]?.text }
        guard !ids.isEmpty else { return [] }
        let bodiesByID: [String: JSONValue]
        if let page = try? await run(["mail", "read", "--account", account, "--ids", ids.joined(separator: ",")]) {
            bodiesByID = Dictionary(
                page.results.compactMap { item in item["emailId"]?.text.map { ($0, item) } },
                uniquingKeysWith: { first, _ in first }
            )
        } else {
            bodiesByID = [:]
        }
        return headers.flatMap { header in
            let id = header["emailId"]?.text ?? ""
            return Self.emailDocuments(bodiesByID[id] ?? header, fallbackSender: header["sender"])
        }
    }

    // MARK: - Voice Memos (embedded transcript + in-memory Parakeet Ultra fallback)

    private func planMemos(
        indexURL: URL, rebuildFirst: Bool, repairIncomplete: Bool
    ) async throws -> SemanticSlicePlan {
        let memos = try await run(["memos", "list", "--all"]).results
        let activeIDs = Set(memos.compactMap { $0["id"]?.text })
        let indexed = rebuildFirst
            ? [:]
            : try SemanticIndexDatabase.readIndexedTextTimestamps(
                domain: .memos, at: indexURL, includingIncomplete: !repairIncomplete
            )
        return SemanticSlicePlan(
            streamPages: { consume in
                var batch: [SemanticSourceDocument] = []
                for memo in memos {
                    guard let id = memo["id"]?.text, memo["deleted"] != .bool(true) else { continue }
                    let stamp = Self.epochSeconds(memo["date"]?.text)
                    if indexed[id] == stamp, stamp > 0 { continue }
                    batch += try await self.memoSlices(memo, id: id, updatedAt: stamp)
                    if batch.count >= 32 {
                        try await consume(batch)
                        batch.removeAll(keepingCapacity: true)
                    }
                }
                if !batch.isEmpty { try await consume(batch) }
            },
            activeSourceIDs: { activeIDs }
        )
    }

    private func memoSlices(_ memo: JSONValue, id: String, updatedAt: Int64) async throws -> [SemanticSourceDocument] {
        let title = memo["title"]?.text
        if memo["hasEmbeddedTranscript"] == .bool(true),
           let transcript = (try? await run(["memos", "transcript", id, "--view", "full"]).results.first) {
            let timed = Self.timedSegments(from: transcript)
            let fullText = transcript["text"]?.text
            let timedChars = timed.reduce(0) { $0 + $1.text.filter { !$0.isWhitespace }.count }
            let fullChars = (fullText ?? "").filter { !$0.isWhitespace }.count
            if !timed.isEmpty, timedChars >= fullChars {
                return SemanticDocumentChunker.chunkTimedSegments(
                    sourceID: id, updatedAt: updatedAt, title: title, baseEpoch: updatedAt, segments: timed
                )
            }
            if let text = fullText {
                return SemanticDocumentChunker.chunkTextRecord(
                    domain: .memos, sourceID: id, updatedAt: updatedAt, title: title, body: text,
                    maxTotalChars: SemanticDocumentChunker.defaultMaxTranscriptChars
                )
            }
        }
        if memo["local"] != .bool(false), let segments = await transcribeMemoInMemory(id: id, title: title) {
            if !segments.timed.isEmpty {
                return SemanticDocumentChunker.chunkTimedSegments(
                    sourceID: id, updatedAt: updatedAt, title: title, baseEpoch: updatedAt, segments: segments.timed
                )
            }
            return SemanticDocumentChunker.chunkTextRecord(
                domain: .memos, sourceID: id, updatedAt: updatedAt, title: title, body: segments.text,
                maxTotalChars: SemanticDocumentChunker.defaultMaxTranscriptChars
            )
        }
        return SemanticDocumentChunker.chunkTextRecord(
            domain: .memos, sourceID: id, updatedAt: updatedAt, title: title, body: title ?? id, textComplete: false
        )
    }

    private func transcribeMemoInMemory(
        id: String, title: String?
    ) async -> (text: String, timed: [SemanticTimedSegment])? {
        guard let reply = try? await send(["memos", "stage", "--", id]),
              reply.exitCode == 0,
              let staged = try? Transcribe.stagedMemo(fromHostReply: reply.stdout) else { return nil }
        defer { Transcribe.removeStagingDirectory(staged.tempDir) }
        let library = LiveTSRPVoiceMemosStore().recordingsDirectory
        var forwarded = ["transcribe", "--view", "full", "--inline", "--memo-id", staged.memo.id]
        forwarded += ["--memo-title", title ?? staged.memo.title]
        if let library { forwarded += ["--protected-root", library.path] }
        forwarded += ["--", staged.stagedPath]
        let forwardedArgs = forwarded
        let options = TranscriptionOptions(inline: true, view: .full)
        guard let result = try? await MLBridge.transcriptionTransport(
            runSubprocess: { try await MLBridge.verified().forward(forwardedArgs) }
        ).transcribe(
            .resolved(
                URL(fileURLWithPath: staged.stagedPath),
                source: TranscriptionSourceLabel(memoId: staged.memo.id, title: title ?? staged.memo.title),
                protectedRoots: library.map { [$0] } ?? []
            ),
            options: options
        ),
        result.exitCode == 0,
        let decodedPage = try? JSONDecoder().decode(HostPage.self, from: result.stdout),
        let first: JSONValue = decodedPage.results.first else { return nil }
        let text = first["text"]?.text
        let timed = Self.timedSegments(from: first)
        guard text != nil || !timed.isEmpty else { return nil }
        return (text ?? "", timed)
    }

    private static func timedSegments(from payload: JSONValue) -> [SemanticTimedSegment] {
        (payload["segments"]?.items ?? []).compactMap { seg -> SemanticTimedSegment? in
            guard let line = seg["text"]?.text, !line.isEmpty else { return nil }
            let start = wholeSeconds(seg["start"])
            let end = max(start, wholeSeconds(seg["end"]))
            return SemanticTimedSegment(startOffset: start, endOffset: end, text: line)
        }
    }

    private static func wholeSeconds(_ value: JSONValue?) -> Int64 {
        switch value {
        case let .double(num)?: Int64(num.rounded(.down))
        case let .int(num)?: Int64(num)
        default: 0
        }
    }

    // MARK: - Calendar

    private func planCalendar(now: Date) async throws -> SemanticSlicePlan {
        // Seven years in two reads, because one Calendar read covers at most four.
        let bounds = [-5, -1, 2].map { years in
            let date = now.addingTimeInterval(Double(years * 365 * 86_400))
            return Self.isoString(epochSeconds: Int64(date.timeIntervalSince1970))
        }
        var documents: [SemanticSourceDocument] = []
        var seen = Set<String>()
        var incomplete = false
        for (from, end) in zip(bounds, bounds.dropFirst()) {
            let page = try await run([
                "calendar", "events", "--all-calendars", "--all", "--view", "full", "--from", from, "--to", end
            ])
            incomplete = incomplete || (page.calendarsSkipped?.isEmpty == false) || (page.warnings?.isEmpty == false)
            // An Event that spans the split is returned by both reads.
            for event in page.results where event["id"]?.text.map({ seen.insert($0).inserted }) == true {
                documents += Self.calendarDocuments(event)
            }
        }
        let finalizedDocuments = documents
        let active = seen
        return SemanticSlicePlan(
            streamPages: { consume in try await consume(finalizedDocuments) },
            activeSourceIDs: incomplete ? nil : { @Sendable in active }
        )
    }

    // MARK: - Document Formatters

    static func emailDocuments(_ email: JSONValue, fallbackSender: JSONValue? = nil) -> [SemanticSourceDocument] {
        guard let id = email["emailId"]?.text, let account = email["account"]?.text else { return [] }
        let sender = fallbackSender?["name"]?.text
            ?? email["sender"]?["name"]?.text
            ?? fallbackSender?["handle"]?.text
            ?? email["sender"]?["handle"]?.text
        let prefix = sender.map { "from: \($0)" }
        let body = email["body"]?.text
        return SemanticDocumentChunker.chunkTextRecord(
            domain: .mail, accountScope: account, sourceID: id,
            updatedAt: epochSeconds(email["dateReceived"]?.text),
            title: email["subject"]?.text, headerPrefix: prefix, body: body ?? email["summary"]?.text ?? "",
            textComplete: email["bodyDownloaded"] == .bool(true) || body != nil
        )
    }

    static func mediaAssetDocuments(_ asset: JSONValue, textComplete: Bool = true) -> [SemanticSourceDocument] {
        guard let id = asset["id"]?.text else { return [] }
        let keywords = (asset["keywords"]?.items ?? []).compactMap(\.text)
        let persons = (asset["persons"]?.items ?? []).compactMap(\.text)
        let albums = (asset["albums"]?.items ?? []).compactMap(\.text)
        let labelsObj = asset["searchLabels"]
        let scenes = ((labelsObj?["labels"]?.items ?? []) + (labelsObj?["richLabels"]?.items ?? [])
            + (labelsObj?["landmarks"]?.items ?? []) + (labelsObj?["documentTypes"]?.items ?? [])).compactMap(\.text)
        let ocr = (labelsObj?["detectedText"]?.items ?? []).compactMap(\.text)
        let placeObj = asset["place"]
        let placeParts = [
            placeObj?["name"]?.text, placeObj?["locality"]?.text,
            placeObj?["administrativeArea"]?.text, placeObj?["country"]?.text
        ].compactMap { $0 }.filter { !$0.isEmpty }
        let parts: [String] = [
            asset["caption"]?.text,
            keywords.isEmpty ? nil : "keywords: " + keywords.joined(separator: ", "),
            persons.isEmpty ? nil : "people: " + persons.joined(separator: ", "),
            albums.isEmpty ? nil : "albums: " + albums.joined(separator: ", "),
            placeParts.isEmpty ? nil : "place: " + placeParts.joined(separator: ", "),
            scenes.isEmpty ? nil : "scenes: " + Array(Set(scenes)).sorted().joined(separator: ", "),
            ocr.isEmpty ? nil : "text: " + ocr.joined(separator: " ")
        ].compactMap { $0 }.filter { !$0.isEmpty }
        guard !parts.isEmpty || asset["title"]?.text?.isEmpty == false else { return [] }
        return SemanticDocumentChunker.chunkTextRecord(
            domain: .photos, sourceID: id, updatedAt: epochSeconds(asset["creationDate"]?.text),
            title: asset["title"]?.text, body: parts.joined(separator: "\n"), textComplete: textComplete
        )
    }

    static func calendarDocuments(_ event: JSONValue) -> [SemanticSourceDocument] {
        guard let id = event["id"]?.text else { return [] }
        let parts = [
            event["calendar"]?.text.map { "calendar: \($0)" },
            event["location"]?.text.map { "location: \($0)" },
            event["notes"]?.text,
            event["url"]?.text
        ].compactMap { $0 }.filter { !$0.isEmpty }
        return SemanticDocumentChunker.chunkTextRecord(
            domain: .calendar, sourceID: id, updatedAt: epochSeconds(event["start"]?.text),
            title: event["title"]?.text, body: parts.joined(separator: "\n")
        )
    }

    static func reminderDocuments(_ reminder: JSONValue) -> [SemanticSourceDocument] {
        guard let id = reminder["id"]?.text else { return [] }
        let tags = (reminder["tags"]?.items ?? []).compactMap(\.text)
        let subtasks = (reminder["subtasks"]?.items ?? []).compactMap { $0["title"]?.text }
        let parts = [
            reminder["listTitle"]?.text.map { "list: \($0)" },
            reminder["section"]?["title"]?.text.map { "section: \($0)" },
            tags.isEmpty ? nil : "tags: " + tags.joined(separator: ", "),
            reminder["notes"]?.text,
            subtasks.isEmpty ? nil : "subtasks: " + subtasks.joined(separator: "; "),
            reminder["url"]?.text
        ].compactMap { $0 }.filter { !$0.isEmpty }
        let stamp = epochSeconds(reminder["dueDate"]?.text ?? reminder["startDate"]?.text)
        return SemanticDocumentChunker.chunkTextRecord(
            domain: .reminders, sourceID: id, updatedAt: stamp,
            title: reminder["title"]?.text, body: parts.joined(separator: "\n")
        )
    }

    static func contactDocuments(_ card: JSONValue) -> [SemanticSourceDocument] {
        guard let id = card["id"]?.text else { return [] }
        let phones = (card["phones"]?.items ?? []).compactMap { $0["value"]?.text }
        let emails = (card["emails"]?.items ?? []).compactMap { $0["value"]?.text }
        let parts = [
            card["nickname"]?.text.flatMap { $0.isEmpty ? nil : "nickname: \($0)" },
            card["organizationName"]?.text.flatMap { $0.isEmpty ? nil : "org: \($0)" },
            card["jobTitle"]?.text.flatMap { $0.isEmpty ? nil : "role: \($0)" },
            emails.isEmpty ? nil : "emails: " + emails.joined(separator: ", "),
            phones.isEmpty ? nil : "phones: " + phones.joined(separator: ", "),
            card["note"]?.text
        ].compactMap { $0 }.filter { !$0.isEmpty }
        return SemanticDocumentChunker.chunkTextRecord(
            domain: .contacts, sourceID: id, updatedAt: 0,
            title: card["displayName"]?.text, body: parts.joined(separator: "\n")
        )
    }
}
