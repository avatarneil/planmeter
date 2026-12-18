import Foundation

/// Per-file parse output kept in the scan cache so warm refreshes only touch
/// files whose size or mtime changed.
public struct FileScanEntry: Codable, Sendable {
    public var size: Int64
    public var mtimeMs: Int64
    public var cells: [CellEntry]
    public var rateLimits: RateLimitSnapshot?
    public var malformed: Int
    public var threads: [ThreadCellEntry] = []

    public init(size: Int64, mtimeMs: Int64, cells: [CellEntry], rateLimits: RateLimitSnapshot?, malformed: Int) {
        self.size = size
        self.mtimeMs = mtimeMs
        self.cells = cells
        self.rateLimits = rateLimits
        self.malformed = malformed
    }
}

public struct CellEntry: Codable, Sendable {
    public var key: CellKey
    public var cell: Cell
}

struct ScanCacheDocument: Codable {
    var version: Int
    var files: [String: FileScanEntry]
}

/// Disk-backed cache of per-file parse results.
public actor ScanCache {
    /// Bump whenever parser output changes shape or semantics; cached entries
    /// are keyed only on file size and mtime, so stale logic would otherwise
    /// survive a rebuild. Version 10 recognizes Gemini 4 IDs and free ChatGPT reviews.
    static let version = 10
    let url: URL
    var files: [String: FileScanEntry] = [:]
    var dirty = false
    var lastSaved = Date.distantPast

    public init(url: URL = PlanMeterPaths.stateDirectory().appendingPathComponent("scan-cache.json")) {
        self.url = url
    }

    public func load() {
        guard let data = try? Data(contentsOf: url) else { return }
        guard let doc = try? JSONDecoder().decode(ScanCacheDocument.self, from: data), doc.version == Self.version else { return }
        files = doc.files
    }

    public func entry(for path: String, size: Int64, mtimeMs: Int64) -> FileScanEntry? {
        guard let e = files[path], e.size == size, e.mtimeMs == mtimeMs else { return nil }
        return e
    }

    public func store(_ entry: FileScanEntry, for path: String) {
        files[path] = entry
        dirty = true
    }

    public func prune(keeping live: Set<String>) {
        let before = files.count
        files = files.filter { live.contains($0.key) }
        if files.count != before { dirty = true }
    }

    /// Writes at most every two minutes unless forced; files changed since the
    /// last write are simply re-parsed on the next launch.
    public func save(force: Bool = false) {
        guard dirty, force || Date().timeIntervalSince(lastSaved) >= 120 else { return }
        lastSaved = Date()
        let doc = ScanCacheDocument(version: Self.version, files: files)
        guard let data = try? JSONEncoder().encode(doc) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
        dirty = false
    }
}

public struct ScanOutput: Sendable {
    public var cells: [CellKey: Cell]
    public var threads: [ThreadCellEntry] = []
    /// Latest Codex subscription-window reading per plan type.
    public var rateLimits: [String: RateLimitSnapshot]
    public var sources: [SourceReport]
    public var scannedAt: Date

    public init(cells: [CellKey: Cell] = [:], rateLimits: [String: RateLimitSnapshot] = [:], sources: [SourceReport] = [], scannedAt: Date = Date()) {
        self.cells = cells
        self.rateLimits = rateLimits
        self.sources = sources
        self.scannedAt = scannedAt
    }
}

struct TranscriptFile: Sendable {
    var path: String
    var size: Int64
    var mtimeMs: Int64
    var dbMtimeMs: Int64?
}

/// Walks provider transcript directories, parses what changed, and folds the
/// records into per-minute cells keyed by account and model.
public enum Scanner {
    public static func scan(sources: [ScanSource], openCodeDatabase: String?, sinceMs: Int64, cache: ScanCache) async -> ScanOutput {
        var output = ScanOutput()
        var live: Set<String> = []

        for source in sources {
            guard var files = listFiles(root: source.rootDir, sinceMs: sinceMs, fileName: source.fileName, provider: source.provider) else {
                output.sources.append(SourceReport(provider: source.provider, path: source.rootDir, status: .missing, scannedFiles: 0, reusedFiles: 0, skippedFiles: 0, message: "Directory not found."))
                continue
            }
            var scanned = 0
            var reused = 0
            var skipped = 0
            var malformed = 0
            // Session databases indicate activity, but aren't usage reports.
            if source.provider == .grok {
                let count = files.count
                files.removeAll { $0.path.hasSuffix("/session.sqlite") }
                skipped = count - files.count
            }
            let missingUsage = skipped

            // Parse in parallel; the JSONL parsing dominates and is CPU bound.
            let entries: [(String, FileScanEntry, Bool)] = await withTaskGroup(of: (String, FileScanEntry, Bool)?.self) { group in
                var results: [(String, FileScanEntry, Bool)] = []
                var pending = files.makeIterator()
                var inFlight = 0
                let width = max(2, min(8, ProcessInfo.processInfo.activeProcessorCount))
                func launch(_ file: TranscriptFile) {
                    group.addTask {
                        if let cached = await cache.entry(for: file.path, size: file.size, mtimeMs: file.mtimeMs) {
                            return (file.path, cached, true)
                        }
                        guard let entry = parseFile(file, source: source) else { return nil }
                        await cache.store(entry, for: file.path)
                        return (file.path, entry, false)
                    }
                }
                while inFlight < width, let next = pending.next() { launch(next); inFlight += 1 }
                while let result = await group.next() {
                    inFlight -= 1
                    if let result { results.append(result) } else { skipped += 1 }
                    if let next = pending.next() { launch(next); inFlight += 1 }
                }
                return results
            }

            for (path, entry, wasCached) in entries {
                live.insert(path)
                if wasCached { reused += 1 } else { scanned += 1 }
                malformed += entry.malformed
                output.threads.append(contentsOf: entry.threads)
                for ce in entry.cells {
                    if var existing = output.cells[ce.key] {
                        existing.merge(ce.cell)
                        output.cells[ce.key] = existing
                    } else {
                        output.cells[ce.key] = ce.cell
                    }
                }
                if let limits = entry.rateLimits {
                    if let held = output.rateLimits[limits.planType], held.timestampMs >= limits.timestampMs { continue }
                    output.rateLimits[limits.planType] = limits
                }
            }
            let status: SourceStatus = (skipped > 0 || malformed > 0) ? .partial : .ok
            var message: String?
            if skipped > missingUsage { message = "\(skipped - missingUsage) files could not be read." }
            if missingUsage > 0 {
                message = (message.map { $0 + " " } ?? "") + "Found \(missingUsage) Grok session(s) with session.sqlite but no usage.json. Token counts are unavailable for those sessions."
            }
            if malformed > 0 { message = (message.map { $0 + " " } ?? "") + "\(malformed) malformed lines." }
            output.sources.append(SourceReport(provider: source.provider, path: source.rootDir, status: status, scannedFiles: scanned, reusedFiles: reused, skippedFiles: skipped, message: message))
        }

        if let db = openCodeDatabase {
            let result = OpenCodeReader.read(databasePath: db, sinceMs: sinceMs)
            var seen: Set<String> = []
            for record in result.records {
                if let key = record.dedupeKey {
                    if seen.contains(key) { continue }
                    seen.insert(key)
                }
                let key = CellKey(startMs: CellKey.minuteStart(forMs: record.timestampMs), accountId: Account.openCodeLocalId, model: record.model)
                var cell = output.cells[key] ?? Cell()
                cell.add(record)
                output.cells[key] = cell
                if !record.sessionId.isEmpty {
                    var threadCell = Cell()
                    threadCell.add(record)
                    output.threads.append(ThreadCellEntry(sessionId: record.sessionId, key: key, cell: threadCell, sourcePath: db))
                }
            }
            output.sources.append(SourceReport(provider: .opencode, path: db, status: result.status, scannedFiles: result.status == .ok || result.status == .partial ? 1 : 0, reusedFiles: 0, skippedFiles: 0, message: result.message))
        }

        await cache.prune(keeping: live)
        await cache.save()
        output.scannedAt = Date()
        return output
    }

    /// Lists transcripts and Grok sessions missing usage reports under `root`
    /// modified at or after `sinceMs`. Returns nil when the root does not exist.
    static func listFiles(root: String, sinceMs: Int64, fileName: String?, provider: ProviderKind = .claude) -> [TranscriptFile]? {
        let fm = FileManager.default
        guard PathUtil.isDirectory(root) else { return nil }
        let rootURL = URL(fileURLWithPath: root)
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        guard let enumerator = fm.enumerator(at: rootURL, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return [] }
        var out: [TranscriptFile] = []
        var seenPaths: Set<String> = []
        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            let grokDatabase = provider == .grok && fileName == "usage.json" && name == "session.sqlite"
            if grokDatabase {
                let usage = url.deletingLastPathComponent().appendingPathComponent("usage.json")
                if fm.fileExists(atPath: usage.path) { continue }
            } else if let fileName {
                if name != fileName { continue }
            } else if provider == .antigravity {
                if !name.hasSuffix(".db") || name == "conversation_summaries.db" { continue }
            } else if !name.hasSuffix(".jsonl") {
                continue
            }
            let targetURL = (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
                ? url.resolvingSymlinksInPath()
                : url
            guard let values = try? targetURL.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            let dbMtimeMs = Int64(((values.contentModificationDate ?? .distantPast).timeIntervalSince1970 * 1000).rounded())
            var size = Int64(values.fileSize ?? 0)
            var mtimeMs = dbMtimeMs
            if provider == .antigravity || grokDatabase {
                let walURL = URL(fileURLWithPath: targetURL.path + "-wal")
                if let walValues = try? walURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                   walValues.isRegularFile == true {
                    size += Int64(walValues.fileSize ?? 0)
                    let walMtimeMs = Int64(((walValues.contentModificationDate ?? .distantPast).timeIntervalSince1970 * 1000).rounded())
                    if walMtimeMs > mtimeMs { mtimeMs = walMtimeMs }
                }
                guard seenPaths.insert(targetURL.path).inserted else { continue }
            }
            if mtimeMs < sinceMs { continue }
            out.append(TranscriptFile(path: provider == .antigravity ? targetURL.path : url.path, size: size, mtimeMs: mtimeMs, dbMtimeMs: dbMtimeMs))
        }
        return out
    }

    static func parseFile(_ file: TranscriptFile, source: ScanSource) -> FileScanEntry? {
        var cells: [CellKey: Cell] = [:]
        struct ThreadKey: Hashable { var session: String; var cell: CellKey }
        var threadCells: [ThreadKey: Cell] = [:]
        var seenKeys: Set<String> = []
        // Parsers drop unreadable lines silently; the count is kept in the
        // entry so a future parser can start reporting it without a cache bump.
        let malformed = 0

        func fold(_ record: UsageRecord) {
            if let key = record.dedupeKey {
                if seenKeys.contains(key) { return }
                seenKeys.insert(key)
            }
            let accountId: String
            switch source.provider {
            case .codex:
                accountId = Account.codexId(planType: record.planType ?? "unknown")
            default:
                accountId = source.fixedAccountId ?? Account.placeholder(id: "\(source.provider.rawValue):unattributed").id
            }
            let key = CellKey(startMs: CellKey.minuteStart(forMs: record.timestampMs), accountId: accountId, model: record.model)
            var cell = cells[key] ?? Cell()
            cell.add(record)
            cells[key] = cell
            if !record.sessionId.isEmpty {
                let threadKey = ThreadKey(session: record.sessionId, cell: key)
                var threadCell = threadCells[threadKey] ?? Cell()
                threadCell.add(record)
                threadCells[threadKey] = threadCell
            }
        }

        var codexState = CodexScanState()
        if source.provider == .antigravity {
            guard let records = AntigravityReader.parseDatabase(path: file.path, fallbackTimestampMs: file.dbMtimeMs ?? file.mtimeMs) else {
                return nil
            }
            for record in records { fold(record) }
        } else {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: file.path), options: [.mappedIfSafe]) else { return nil }
            if source.provider == .grok && source.fileName == "usage.json" {
                guard let records = GrokParser.parseUsageFile(data) else { return nil }
                for record in records { fold(record) }
            } else {
                if source.provider == .codex { codexState = CodexParser.preparedState(data: data) }
                data.forEachLine { line in
                    switch source.provider {
                    case .claude:
                        if let r = ClaudeParser.parse(line: line) { fold(r) }
                    case .codex:
                        if let r = CodexParser.parse(line: line, state: &codexState) { fold(r) }
                    case .grok:
                        for r in GrokParser.parse(line: line) { fold(r) }
                    case .antigravity, .opencode, .cursor:
                        break
                    }
                }
            }
        }

        var entry = FileScanEntry(
            size: file.size,
            mtimeMs: file.mtimeMs,
            cells: cells.map { CellEntry(key: $0.key, cell: $0.value) },
            rateLimits: codexState.latestRateLimits,
            malformed: malformed
        )
        entry.threads = threadCells.map { ThreadCellEntry(sessionId: $0.key.session, key: $0.key.cell, cell: $0.value, sourcePath: file.path) }
        return entry
    }
}
