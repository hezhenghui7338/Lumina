import Foundation

enum ReaderContentMode: String, CaseIterable {
    case summary
    case original

    var label: String {
        switch self {
        case .summary: "摘要"
        case .original: "原文"
        }
    }
}

enum ReaderPreferences {
    private static var defaults: UserDefaults { .standard }
    private static let resumeBookKey = "lumina.reader.resumeBookID"

    static var resumeBookID: String? { defaults.string(forKey: resumeBookKey) }

    static func confirmReading(bookID: String) {
        defaults.set(bookID, forKey: resumeBookKey)
    }

    private static func storageKey(for bookId: String) -> String {
        "lumina.reader.contentMode.\(bookId)"
    }

    private static func progressKey(for bookId: String) -> String {
        "lumina.reader.progress.\(bookId)"
    }

    /// Persisted reading position. Segment index is the only resume target;
    /// pixel offsets are deliberately absent.
    struct CachedProgress: Codable, Equatable {
        var index: Int
        var segmentCount: Int

        init(index: Int, segmentCount: Int) {
            self.index = index
            self.segmentCount = segmentCount
        }

        enum CodingKeys: String, CodingKey {
            case index, segmentCount
        }
    }

    static func contentMode(for bookId: String) -> ReaderContentMode {
        guard let raw = defaults.string(forKey: storageKey(for: bookId)),
              let mode = ReaderContentMode(rawValue: raw)
        else {
            return .summary
        }
        return mode
    }

    static func setContentMode(_ mode: ReaderContentMode, for bookId: String) {
        defaults.set(mode.rawValue, forKey: storageKey(for: bookId))
    }

    static func cachedProgress(for bookId: String) -> CachedProgress? {
        guard let data = defaults.data(forKey: progressKey(for: bookId)) else { return nil }
        return try? JSONDecoder().decode(CachedProgress.self, from: data)
    }

    static func setCachedProgress(index: Int, segmentCount: Int, for bookId: String) {
        let cached = CachedProgress(index: max(index, BookReadingItem.introIndex), segmentCount: max(segmentCount, 0))
        guard let data = try? JSONEncoder().encode(cached) else { return }
        defaults.set(data, forKey: progressKey(for: bookId))
    }

    static func clearCachedProgress(for bookId: String) {
        defaults.removeObject(forKey: progressKey(for: bookId))
    }
}

enum ReadingContinuity {
    static func resumeBook(in books: [BookSummary], preferredID: String?) -> BookSummary? {
        let candidates = books.filter {
            !$0.isTrashed && !$0.isSegmenting && !$0.isIngestFailed && $0.readingProgressBucket == .reading
        }
        if let preferred = candidates.first(where: { $0.id == preferredID }) { return preferred }
        let formatter = ISO8601DateFormatter()
        let fractionalFormatter = ISO8601DateFormatter()
        fractionalFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return candidates.map { book in
            let raw = book.last_opened_at ?? ""
            let date = formatter.date(from: raw) ?? fractionalFormatter.date(from: raw) ?? .distantPast
            return (book, date)
        }.max { lhs, rhs in
            if lhs.1 == rhs.1 { return lhs.0.id < rhs.0.id }
            return lhs.1 < rhs.1
        }?.0
    }

    static func resumeLabel(for book: BookSummary) -> String {
        if book.current_segment_index == BookReadingItem.introIndex { return "AI 导读" }
        return "第 \(book.readingCurrent) 段"
    }

    static func clampedOffset(_ offset: CGFloat, rowHeight: CGFloat) -> CGFloat {
        min(max(offset, 0), max(rowHeight - 1, 0))
    }
}

struct ReadingPlace: Equatable {
    let bookID: String
    let index: Int
    let segmentID: String?
    let offset: CGFloat
    let mode: ReaderContentMode
    let sourceExpanded: Bool
    let summaryExpanded: Bool
    var sourceOffset: CGFloat? = nil

    func targetIndex(in segments: [SegmentRow]) -> Int? {
        if index == BookReadingItem.introIndex { return segments.isEmpty ? nil : index }
        guard let segmentID else { return nil }
        return segments.first(where: { $0.id == segmentID })?.idx
    }
}

struct ReadingExcursion {
    private(set) var origin: ReadingPlace?

    mutating func begin(at place: ReadingPlace) {
        if origin == nil { origin = place }
    }

    @discardableResult
    mutating func finish() -> ReadingPlace? {
        defer { origin = nil }
        return origin
    }
}

struct ReaderLookupRequest: Equatable {
    let id = UUID()
    let bookID: String
    let index: Int?
}

struct ReadingPosition: Equatable {
    var index: Int
    var total: Int

    var percent: Double {
        ReadingProgress.percent(index: index, count: total)
    }
}

/// The single source of truth for reading progress.
///
/// The reader records the segment pinned to the top of the viewport; everything
/// else (library rows, sidebar) reads back from here. Local storage wins over
/// the server, which is only a backup. All state is keyed by book id so
/// switching books can never mix two books' positions.
@MainActor
final class ReadingProgressStore: ObservableObject {
    static let shared = ReadingProgressStore()

    /// Bumped on every recorded position so observers can re-read.
    @Published private(set) var positions: [String: ReadingPosition] = [:]

    private weak var core: CoreClient?
    /// Recorded but not yet accepted by the sidecar.
    private var pending: [String: Int] = [:]
    /// Last index the sidecar acknowledged, to skip redundant PATCHes.
    private var synced: [String: Int] = [:]
    private var saveTasks: [String: Task<Void, Never>] = [:]

    private static let patchDebounceNanoseconds: UInt64 = 300_000_000

    func attach(core: CoreClient) {
        self.core = core
    }

    /// In-memory position, falling back to disk. Never mutates published state.
    func position(for bookId: String) -> ReadingPosition? {
        if let position = positions[bookId] { return position }
        guard let cached = ReaderPreferences.cachedProgress(for: bookId) else { return nil }
        return ReadingPosition(index: cached.index, total: cached.segmentCount)
    }

    /// Resume target for a book, preferring the local record unless the book
    /// was resegmented since it was written.
    func resumeIndex(bookId: String, serverIndex: Int, segmentCount: Int) -> Int {
        let local = position(for: bookId)
        return ReadingProgress.restoreIndex(
            serverIndex: serverIndex,
            localIndex: local?.index,
            localSegmentCount: local?.total,
            currentSegmentCount: segmentCount
        )
    }

    /// Record the segment currently being read. Local write is immediate;
    /// the sidecar PATCH is coalesced per book.
    func record(bookId: String, index: Int, total: Int, forceSync: Bool = false) {
        guard !bookId.isEmpty, total > 0 else { return }
        let idx = min(max(index, BookReadingItem.introIndex), total - 1)
        let next = ReadingPosition(index: idx, total: total)
        if positions[bookId] != next {
            ReaderPreferences.setCachedProgress(index: idx, segmentCount: total, for: bookId)
            positions[bookId] = next
        } else if !forceSync {
            return
        }

        guard forceSync || synced[bookId] != idx else {
            pending.removeValue(forKey: bookId)
            return
        }
        pending[bookId] = idx
        saveTasks[bookId]?.cancel()
        saveTasks[bookId] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.patchDebounceNanoseconds)
            guard !Task.isCancelled else { return }
            await self?.flush(bookId: bookId)
        }
    }

    /// Adopt a server-provided position without scheduling a write back.
    func hydrate(bookId: String, index: Int, total: Int) {
        guard !bookId.isEmpty, total > 0 else { return }
        let idx = min(max(index, BookReadingItem.introIndex), total - 1)
        let next = ReadingPosition(index: idx, total: total)
        guard positions[bookId] != next else { return }
        positions[bookId] = next
        synced[bookId] = idx
    }

    func flush(bookId: String, timeoutNanoseconds: UInt64 = 2_000_000_000) async {
        saveTasks[bookId]?.cancel()
        saveTasks.removeValue(forKey: bookId)
        guard let index = pending[bookId], let core else { return }
        pending.removeValue(forKey: bookId)

        let save = Task {
            try await core.saveReadingProgress(bookId: bookId, segmentIndex: index)
        }
        let timeout = Task {
            try await Task.sleep(nanoseconds: timeoutNanoseconds)
            save.cancel()
        }
        do {
            try await save.value
            timeout.cancel()
            synced[bookId] = index
        } catch {
            timeout.cancel()
            // Keep it pending unless a newer position already replaced it.
            if pending[bookId] == nil {
                pending[bookId] = index
            }
        }
    }

    func flushAll() async {
        for bookId in pending.keys {
            await flush(bookId: bookId)
        }
    }

    func forget(bookId: String) {
        saveTasks[bookId]?.cancel()
        saveTasks.removeValue(forKey: bookId)
        pending.removeValue(forKey: bookId)
        synced.removeValue(forKey: bookId)
        positions.removeValue(forKey: bookId)
        ReaderPreferences.clearCachedProgress(for: bookId)
    }
}
