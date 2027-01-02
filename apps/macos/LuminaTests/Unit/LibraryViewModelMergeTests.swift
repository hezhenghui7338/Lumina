import XCTest
@testable import Lumina

@MainActor
final class LibraryViewModelMergeTests: XCTestCase {
    private func book(
        id: String,
        title: String = "Book",
        status: String = "reading",
        segmentCount: Int? = 10,
        summaryReady: Int? = nil,
        summaryTotal: Int? = nil,
        summarizeState: String? = nil,
        lastOpenedAt: String? = nil,
        currentSegmentIndex: Int? = nil,
        isFavorite: Bool? = nil,
        category: String? = nil,
        createdAt: String? = nil,
        readingPercent: Double? = nil,
        rating: Int? = nil
    ) -> BookSummary {
        BookSummary(
            id: id,
            title: title,
            status: status,
            segment_count: segmentCount,
            is_favorite: isFavorite,
            category: category,
            last_opened_at: lastOpenedAt,
            current_segment_index: currentSegmentIndex,
            created_at: createdAt,
            summary_ready_count: summaryReady,
            summary_total_count: summaryTotal,
            summarize_state: summarizeState,
            rating: rating,
            readingPercent: readingPercent
        )
    }

    func testMergePreservingOrder_keepsOrderAndUpdatesFields() {
        let existing = [
            book(id: "a", title: "Alpha", summaryReady: 1, summaryTotal: 5),
            book(id: "b", title: "Beta", summaryReady: 2, summaryTotal: 5),
            book(id: "c", title: "Gamma", summaryReady: 3, summaryTotal: 5),
        ]
        let fetched = [
            book(id: "c", title: "Gamma", summaryReady: 5, summaryTotal: 5),
            book(id: "a", title: "Alpha", summaryReady: 4, summaryTotal: 5),
            book(id: "b", title: "Beta", summaryReady: 3, summaryTotal: 5),
        ]

        let merged = LibraryViewModel.mergePreservingOrder(existing: existing, fetched: fetched)

        XCTAssertEqual(merged.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(merged[0].summaryReady, 4)
        XCTAssertEqual(merged[1].summaryReady, 3)
        XCTAssertEqual(merged[2].summaryReady, 5)
    }

    func testMergePreservingOrder_removesBooksNoLongerInCollection() {
        let existing = [
            book(id: "a"),
            book(id: "b"),
            book(id: "c"),
        ]
        let fetched = [
            book(id: "c"),
            book(id: "a"),
        ]

        let merged = LibraryViewModel.mergePreservingOrder(existing: existing, fetched: fetched)

        XCTAssertEqual(merged.map(\.id), ["a", "c"])
    }

    func testMergePreservingOrder_appendsNewBooksAtEnd() {
        let existing = [
            book(id: "a"),
            book(id: "b"),
        ]
        let fetched = [
            book(id: "c"),
            book(id: "a"),
            book(id: "b"),
        ]

        let merged = LibraryViewModel.mergePreservingOrder(existing: existing, fetched: fetched)

        XCTAssertEqual(merged.map(\.id), ["a", "b", "c"])
    }

    func testPrioritizeSummarizeActivity_runningThenQueuedThenRest() {
        let books = [
            book(id: "idle", summarizeState: "idle"),
            book(id: "running", summarizeState: "running"),
            book(id: "recent", lastOpenedAt: "2024-05-01T00:00:00Z"),
            book(id: "queued", summarizeState: "queued"),
        ]

        let prioritized = LibraryViewModel.prioritizeSummarizeActivity(books)

        XCTAssertEqual(prioritized.map(\.id), ["running", "queued", "idle", "recent"])
    }

    func testNeedsSummarizePolling_ignoresIdleIncompleteBooks() {
        let viewModel = LibraryViewModel()
        viewModel.books = [
            book(
                id: "partial",
                summaryReady: 3,
                summaryTotal: 10,
                summarizeState: "idle"
            )
        ]
        viewModel.summarizeOverview = nil
        XCTAssertFalse(
            viewModel.needsSummarizePolling,
            "idle partial progress must not keep a 3s bookshelf refresh loop"
        )

        viewModel.books = [
            book(
                id: "running",
                summaryReady: 3,
                summaryTotal: 10,
                summarizeState: "running"
            )
        ]
        XCTAssertTrue(viewModel.needsSummarizePolling)

        viewModel.books = [
            book(id: "queued", summarizeState: "queued")
        ]
        XCTAssertTrue(viewModel.needsSummarizePolling)

        viewModel.books = [
            book(id: "segmenting", status: "processing", summarizeState: "segmenting")
        ]
        XCTAssertTrue(viewModel.needsSummarizePolling)
    }

    /// `displayedBooks` sorts by recency first and only then lifts summarize
    /// activity, so the books that are neither running nor queued must stay in
    /// recency order — not in the order they happened to arrive in.
    func testDisplayedBooks_prioritizesSummarizeActivityWhenRecent() {
        let viewModel = LibraryViewModel()
        viewModel.sort = .recent
        viewModel.books = [
            book(id: "idle", summarizeState: "idle", lastOpenedAt: "2024-01-01T00:00:00Z"),
            book(id: "running", summarizeState: "running", lastOpenedAt: "2024-02-01T00:00:00Z"),
            book(id: "recent", lastOpenedAt: "2024-05-01T00:00:00Z"),
            book(id: "queued", summarizeState: "queued", lastOpenedAt: "2024-03-01T00:00:00Z"),
        ]

        // Recency alone would be recent, queued, running, idle.
        XCTAssertEqual(viewModel.displayedBooks.map(\.id), ["running", "queued", "recent", "idle"])
    }

    func testSummarizingCollectionIncludesQueuedBooks() {
        let viewModel = LibraryViewModel()
        viewModel.query.summary = .summarizing
        viewModel.books = [
            book(id: "running", summarizeState: "running"),
            book(id: "queued", summarizeState: "queued"),
            book(id: "idle", summarizeState: "idle"),
        ]

        XCTAssertEqual(viewModel.displayedBooks.map(\.id), ["running", "queued"])
    }

    func testSegmentingCollectionIncludesProcessingBooks() {
        let viewModel = LibraryViewModel()
        viewModel.query.summary = .segmenting
        viewModel.books = [
            book(id: "importing", status: "processing", segmentCount: 0, summarizeState: "segmenting"),
            book(id: "resegment", status: "processing", summarizeState: "segmenting"),
            book(id: "idle", summarizeState: "idle"),
            book(id: "running", summarizeState: "running"),
            book(
                id: "was-done",
                status: "processing",
                summaryReady: 10,
                summaryTotal: 10,
                summarizeState: "segmenting"
            ),
        ]

        XCTAssertEqual(
            Set(viewModel.displayedBooks.map(\.id)),
            ["importing", "resegment", "was-done"]
        )
        viewModel.query.summary = .summarized
        XCTAssertFalse(viewModel.displayedBooks.map(\.id).contains("was-done"))
        viewModel.query.summary = .idle
        XCTAssertEqual(viewModel.displayedBooks.map(\.id), ["idle"])
    }

    func testEmptyUnreadBookIsSegmentingNotSummarized() {
        let viewModel = LibraryViewModel()
        let hole = book(
            id: "hole",
            status: "unread",
            segmentCount: 0,
            summaryReady: 0,
            summaryTotal: 0,
            summarizeState: "summarized"
        )
        let idle = book(id: "idle", status: "unread", summarizeState: "idle")
        viewModel.books = [hole, idle]

        XCTAssertEqual(hole.summaryFacetLabel, "分段中")
        XCTAssertTrue(hole.isSegmenting)
        XCTAssertTrue(hole.canOpenInReader)
        XCTAssertFalse(hole.hasCompletedSummary)

        viewModel.query.summary = .segmenting
        XCTAssertEqual(viewModel.displayedBooks.map(\.id), ["hole"])
        viewModel.query.summary = .idle
        XCTAssertEqual(viewModel.displayedBooks.map(\.id), ["idle"])
        viewModel.query.summary = .summarized
        XCTAssertFalse(viewModel.displayedBooks.map(\.id).contains("hole"))
        viewModel.query.summary = .ingestFailed
        XCTAssertTrue(viewModel.displayedBooks.isEmpty)
    }

    func testDisplayedBooks_doesNotReorderForTitleSort() {
        let viewModel = LibraryViewModel()
        viewModel.sort = .title
        viewModel.sortOrder = .ascending
        viewModel.books = [
            book(id: "idle", title: "Idle", summarizeState: "idle"),
            book(id: "running", title: "Running", summarizeState: "running"),
            book(id: "queued", title: "Queued", summarizeState: "queued"),
        ]

        XCTAssertEqual(viewModel.displayedBooks.map(\.id), ["idle", "queued", "running"])
    }

    func testReadingCollectionsIgnoreSummarizedStatus() {
        let viewModel = LibraryViewModel()
        viewModel.books = [
            book(id: "unread", lastOpenedAt: nil, currentSegmentIndex: 0),
            book(
                id: "reading",
                lastOpenedAt: "2024-05-01T00:00:00Z",
                currentSegmentIndex: 2
            ),
            book(
                id: "finished",
                lastOpenedAt: "2024-06-01T00:00:00Z",
                currentSegmentIndex: 9,
                readingPercent: 1.0
            ),
            book(
                id: "short",
                segmentCount: 1,
                lastOpenedAt: "2024-07-01T00:00:00Z",
                currentSegmentIndex: 0
            ),
        ]

        viewModel.query.reading = .unread
        XCTAssertEqual(viewModel.displayedBooks.map(\.id), ["unread"])
        viewModel.query.reading = .reading
        XCTAssertEqual(Set(viewModel.displayedBooks.map(\.id)), ["reading", "short"])
        viewModel.query.reading = .finished
        XCTAssertEqual(viewModel.displayedBooks.map(\.id), ["finished"])
    }

    func testApplyReadingProgress_updatesLabelWithoutMarkingFinishedEarly() {
        let viewModel = LibraryViewModel()
        viewModel.books = [
            book(
                id: "reading",
                lastOpenedAt: "2024-05-01T00:00:00Z",
                currentSegmentIndex: 1
            )
        ]

        viewModel.applyLocalProgress { _ in ReadingPosition(index: 4, total: 10) }

        XCTAssertEqual(viewModel.books[0].current_segment_index, 4)
        XCTAssertEqual(viewModel.books[0].readingStatusLabel, "在读 · 5/10 段")
        XCTAssertEqual(viewModel.books[0].readingProgressBucket, .reading)

        viewModel.applyLocalProgress { _ in ReadingPosition(index: 9, total: 10) }
        XCTAssertEqual(viewModel.books[0].readingStatusLabel, "已读完")
        XCTAssertEqual(viewModel.books[0].readingProgressBucket, .finished)
    }

    /// The shelf must show what the reader actually recorded, for every book,
    /// not just the one that was open last.
    func testApplyLocalProgress_updatesEveryBookFromTheStore() {
        let viewModel = LibraryViewModel()
        viewModel.books = [
            book(id: "a", lastOpenedAt: "2024-05-01T00:00:00Z", currentSegmentIndex: 0),
            book(id: "b", lastOpenedAt: "2024-05-01T00:00:00Z", currentSegmentIndex: 0),
        ]

        let positions: [String: ReadingPosition] = [
            "a": ReadingPosition(index: 5, total: 10),
            "b": ReadingPosition(index: 8, total: 10),
        ]
        viewModel.applyLocalProgress { positions[$0] }

        XCTAssertEqual(viewModel.books[0].readingStatusLabel, "在读 · 6/10 段")
        XCTAssertEqual(viewModel.books[1].readingStatusLabel, "在读 · 9/10 段")
    }

    /// The overlay lookup is consulted per book, so a position that only
    /// exists deeper in the store chain (memory not yet published, or the disk
    /// cache) still reaches the row — the shelf can never keep a stale baked
    /// value the reader's resume would not use.
    func testApplyLocalProgress_consultsLookupForEveryRow() {
        let viewModel = LibraryViewModel()
        viewModel.books = [
            book(id: "a", lastOpenedAt: "2024-05-01T00:00:00Z", currentSegmentIndex: 1),
            book(id: "b", lastOpenedAt: "2024-05-01T00:00:00Z", currentSegmentIndex: 2),
        ]
        var consulted: [String] = []
        viewModel.applyLocalProgress { id in
            consulted.append(id)
            return id == "b" ? ReadingPosition(index: 7, total: 10) : nil
        }
        XCTAssertEqual(Set(consulted), ["a", "b"])
        XCTAssertEqual(viewModel.books[0].current_segment_index, 1)
        XCTAssertEqual(viewModel.books[1].current_segment_index, 7)
    }

    /// The shelf overlay must use the store's full memory → published → disk
    /// lookup — the same chain the reader's resume uses — not just the
    /// published positions dictionary.
    func testShelfOverlayUsesFullProgressLookup() throws {
        let macosRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let content = try String(
            contentsOf: macosRoot.appendingPathComponent("Lumina/ContentView.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(
            content.contains("viewModel.applyLocalProgress { readingProgress.position(for: $0) }"),
            "shelf overlay must read through ReadingProgressStore.position(for:)"
        )
    }

    func testToolbarSummarizeRefreshesLibraryImmediately() throws {
        let macosRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let content = try String(
            contentsOf: macosRoot.appendingPathComponent("Lumina/ContentView.swift"),
            encoding: .utf8
        )
        let startBlock = content
            .components(separatedBy: "private func startSummarizeAction")
            .last?
            .components(separatedBy: "private func stopSummarizeAction")
            .first ?? ""
        XCTAssertTrue(
            startBlock.contains("NotificationCenter.default.post(name: .luminaLibraryRefresh"),
            "toolbar 全部开始摘要 must refresh shelf state without waiting for 3s poll"
        )
        let stopBlock = content
            .components(separatedBy: "private func stopSummarizeAction")
            .last?
            .components(separatedBy: "}\n}")
            .first ?? ""
        XCTAssertTrue(
            stopBlock.contains("NotificationCenter.default.post(name: .luminaLibraryRefresh"),
            "toolbar stop summarize must also refresh shelf"
        )
    }

    func testApplyReadingProgress_setsOpenedAtWhenUnread() {
        let viewModel = LibraryViewModel()
        viewModel.books = [book(id: "unread", lastOpenedAt: nil, currentSegmentIndex: 0)]

        let opened = Date(timeIntervalSince1970: 1_700_000_000)
        viewModel.applyLocalProgress(openedAt: opened) { _ in
            ReadingPosition(index: 2, total: 10)
        }

        XCTAssertNotNil(viewModel.books[0].last_opened_at)
        XCTAssertEqual(viewModel.books[0].current_segment_index, 2)
        XCTAssertEqual(viewModel.books[0].readingProgressBucket, .reading)
    }

    func testOverlayLocalProgress_prefersCacheWhenSegmentCountMatches() {
        let books = [
            book(id: "a", segmentCount: 10, currentSegmentIndex: 0),
            book(id: "b", segmentCount: 10, currentSegmentIndex: 1),
        ]
        let overlaid = LibraryViewModel.overlayLocalProgress(books) { id in
            id == "a" ? ReadingPosition(index: 6, total: 10) : nil
        }
        XCTAssertEqual(overlaid[0].current_segment_index, 6)
        XCTAssertEqual(overlaid[0].readingPercent, 0.6)
        XCTAssertEqual(overlaid[1].current_segment_index, 1)
    }

    func testOverlayLocalProgress_usesCachedIndexForOpenedBookLabel() {
        let books = [
            book(
                id: "a",
                segmentCount: 10,
                lastOpenedAt: "2024-05-01T00:00:00Z",
                currentSegmentIndex: 0
            )
        ]
        let overlaid = LibraryViewModel.overlayLocalProgress(books) { _ in
            ReadingPosition(index: 4, total: 10)
        }
        XCTAssertEqual(overlaid[0].readingStatusLabel, "在读 · 5/10 段")
        XCTAssertEqual(overlaid[0].readingProgressBucket, .reading)
    }

    func testOverlayLocalProgress_ignoresCacheAfterResegment() {
        let books = [book(id: "a", segmentCount: 4, currentSegmentIndex: 0)]
        let overlaid = LibraryViewModel.overlayLocalProgress(books) { _ in
            ReadingPosition(index: 9, total: 12)
        }
        XCTAssertEqual(overlaid[0].current_segment_index, 0)
    }

    func testSortBySegmentCountDescending() {
        let viewModel = LibraryViewModel()
        viewModel.sort = .segments
        viewModel.books = [
            book(id: "short", title: "Short", segmentCount: 3),
            book(id: "long", title: "Long", segmentCount: 40),
            book(id: "mid", title: "Mid", segmentCount: 12),
        ]

        XCTAssertEqual(viewModel.displayedBooks.map(\.id), ["long", "mid", "short"])
    }

    func testSortByReadingProgressDescending() {
        let viewModel = LibraryViewModel()
        viewModel.sort = .progress
        viewModel.books = [
            book(id: "unread", title: "Unread", lastOpenedAt: nil, currentSegmentIndex: 0),
            book(
                id: "mid",
                title: "Mid",
                lastOpenedAt: "2024-05-01T00:00:00Z",
                currentSegmentIndex: 4
            ),
            book(
                id: "done",
                title: "Finished",
                lastOpenedAt: "2024-06-01T00:00:00Z",
                currentSegmentIndex: 9,
                readingPercent: 1.0
            ),
            book(
                id: "low",
                title: "Low",
                lastOpenedAt: "2024-04-01T00:00:00Z",
                currentSegmentIndex: 1
            ),
            book(
                id: "stale",
                title: "StaleUnread",
                lastOpenedAt: nil,
                currentSegmentIndex: 7
            ),
        ]

        XCTAssertEqual(
            viewModel.displayedBooks.map(\.id),
            ["done", "mid", "low", "stale", "unread"]
        )
    }

    func testSortOrderAscendingReversesDefaultDirection() {
        let books = [
            book(id: "short", title: "Short", segmentCount: 3, isFavorite: false),
            book(id: "long", title: "Long", segmentCount: 40, isFavorite: true),
            book(id: "mid", title: "Mid", segmentCount: 12, isFavorite: false),
        ]
        XCTAssertEqual(
            LibraryViewModel.sorted(books, by: .segments, order: .ascending).map(\.id),
            ["short", "mid", "long"]
        )
        XCTAssertEqual(
            LibraryViewModel.sorted(books, by: .title, order: .descending).map(\.id),
            ["short", "mid", "long"]
        )
        XCTAssertEqual(
            LibraryViewModel.sorted(books, by: .favorite, order: .ascending).map(\.id),
            ["mid", "short", "long"]
        )
        XCTAssertEqual(
            LibraryViewModel.sorted(books, by: .favorite, order: .descending).map(\.id),
            ["long", "short", "mid"]
        )
    }

    func testTitleDefaultOrderIsAscendingOthersDescending() {
        XCTAssertEqual(LibrarySort.title.defaultOrder, .ascending)
        XCTAssertEqual(LibrarySort.recent.defaultOrder, .descending)
        XCTAssertEqual(LibrarySort.segments.defaultOrder, .descending)
        XCTAssertEqual(LibrarySort.favorite.defaultOrder, .descending)
        XCTAssertEqual(LibrarySort.rating.defaultOrder, .descending)
    }

    func testSortByRatingTreatsUnratedAsThreeStars() {
        let books = [
            book(id: "five", title: "Five", rating: 5),
            book(id: "one", title: "One", rating: 1),
            book(id: "bare", title: "Bare"),
            book(id: "three", title: "Three", rating: 3),
            book(id: "also", title: "Also", rating: 3),
        ]
        XCTAssertEqual(
            LibraryViewModel.sorted(books, by: .rating, order: .descending).map(\.id),
            ["five", "also", "bare", "three", "one"]
        )
        XCTAssertEqual(
            LibraryViewModel.sorted(books, by: .rating, order: .ascending).map(\.id),
            ["one", "three", "bare", "also", "five"]
        )
    }

    func testRatingTapSetsAndClears() {
        XCTAssertEqual(BookRating.nextValue(current: nil, tapped: 3), 3)
        XCTAssertEqual(BookRating.nextValue(current: 3, tapped: 3), nil)
        XCTAssertEqual(BookRating.nextValue(current: 4, tapped: 2), 2)
        XCTAssertNil(BookSummary(
            id: "x",
            title: "X",
            status: "unread",
            segment_count: 1
        ).starRating)
        XCTAssertEqual(BookSummary(
            id: "x",
            title: "X",
            status: "unread",
            segment_count: 1
        ).sortRating, 3)
    }

    func testRecentAscendingStillPinsSummarizeActivity() {
        let viewModel = LibraryViewModel()
        viewModel.sort = .recent
        viewModel.sortOrder = .ascending
        viewModel.books = [
            book(id: "idle", summarizeState: "idle", lastOpenedAt: "2024-01-01T00:00:00Z"),
            book(id: "running", summarizeState: "running", lastOpenedAt: "2024-02-01T00:00:00Z"),
            book(id: "recent", lastOpenedAt: "2024-05-01T00:00:00Z"),
            book(id: "queued", summarizeState: "queued", lastOpenedAt: "2024-03-01T00:00:00Z"),
        ]

        // Recency ascending: idle, running, queued, recent; then pin running/queued.
        XCTAssertEqual(viewModel.displayedBooks.map(\.id), ["running", "queued", "idle", "recent"])
    }

    func testTitleQueryFiltersDisplayedBooks() {
        let viewModel = LibraryViewModel()
        viewModel.books = [
            book(id: "a", title: "史记"),
            book(id: "b", title: "黑客与画家"),
        ]
        viewModel.titleQuery = "黑客"
        XCTAssertEqual(viewModel.displayedBooks.map(\.id), ["b"])
    }

    func testTitleQueryMatchesChineseAndOriginalTitles() {
        let viewModel = LibraryViewModel()
        let bilingual = BookSummary(
            id: "bilingual",
            title: "Pride and Prejudice",
            status: "unread",
            segment_count: 1,
            original_title: "Pride and Prejudice",
            chinese_title: "傲慢与偏见"
        )
        viewModel.books = [bilingual, book(id: "other", title: "史记")]

        for query in ["pReJuDiCe", "傲慢"] {
            viewModel.titleQuery = query
            XCTAssertEqual(viewModel.displayedBooks.map(\.id), [bilingual.id])
        }
        XCTAssertEqual(bilingual.fullTitles, "傲慢与偏见\nPride and Prejudice")
    }

    func testFromLegacyCollectionRestoresUnreadReadingAndCategory() {
        XCTAssertEqual(LibraryFacetQuery.fromLegacyCollection("unread").reading, .unread)
        XCTAssertEqual(LibraryFacetQuery.fromLegacyCollection("reading").reading, .reading)
        XCTAssertTrue(LibraryFacetQuery.fromLegacyCollection("all").isDefault)
        XCTAssertTrue(LibraryFacetQuery.fromLegacyCollection("recent").isDefault)
        XCTAssertEqual(LibraryFacetQuery.fromLegacyCollection("文学").category, .category("文学"))
        XCTAssertEqual(LibraryFacetQuery.fromLegacyCollection("summarized").summary, .summarized)
        XCTAssertEqual(LibraryFacetQuery.fromLegacyCollection("segmenting").summary, .segmenting)
        XCTAssertEqual(LibraryFacetQuery.fromLegacyCollection("error").summary, .ingestFailed)
        XCTAssertTrue(LibraryFacetQuery.fromLegacyCollection("favorite").isDefault)
    }

    func testIngestFailedCollectionIsFindableAndExcludedFromOtherSummaryFacets() {
        let viewModel = LibraryViewModel()
        let failed = book(
            id: "fail",
            title: "坏书",
            status: "error",
            segmentCount: 0,
            summarizeState: "summarized"
        )
        let cancelled = book(
            id: "cancel",
            title: "取消",
            status: "error",
            segmentCount: 0,
            summarizeState: "idle"
        )
        let idle = book(
            id: "idle",
            status: "unread",
            summarizeState: "idle"
        )
        let summarized = book(
            id: "done",
            status: "summarized",
            summaryReady: 10,
            summaryTotal: 10,
            summarizeState: "summarized"
        )
        viewModel.books = [failed, cancelled, idle, summarized]

        XCTAssertTrue(viewModel.query.isDefault)
        XCTAssertEqual(Set(viewModel.displayedBooks.map(\.id)), ["fail", "cancel", "idle", "done"])

        viewModel.selectFacet(.ingestFailed)
        XCTAssertEqual(viewModel.query.title, "导入失败")
        XCTAssertEqual(Set(viewModel.displayedBooks.map(\.id)), ["fail", "cancel"])
        XCTAssertEqual(viewModel.count(for: .ingestFailed), 2)

        viewModel.selectFacet(.idle)
        XCTAssertEqual(viewModel.displayedBooks.map(\.id), ["idle"])

        viewModel.selectFacet(.summarized)
        XCTAssertEqual(viewModel.displayedBooks.map(\.id), ["done"])

        viewModel.selectFacet(.summaryAll)
        XCTAssertEqual(Set(viewModel.displayedBooks.map(\.id)), ["fail", "cancel", "idle", "done"])
    }

    func testDefaultFacetsAreAllAndCombineWithAND() {
        let viewModel = LibraryViewModel()
        XCTAssertTrue(viewModel.query.isDefault)
        XCTAssertEqual(viewModel.query.title, "书架")
        viewModel.books = [
            book(
                id: "hit",
                title: "史记",
                summarizeState: "summarized",
                lastOpenedAt: nil,
                currentSegmentIndex: 0,
                category: "历史"
            ),
            book(
                id: "wrong-category",
                title: "黑客与画家",
                summarizeState: "summarized",
                lastOpenedAt: nil,
                currentSegmentIndex: 0,
                category: "科技"
            ),
            book(
                id: "wrong-summary",
                title: "未摘要的史书",
                summarizeState: "idle",
                lastOpenedAt: nil,
                currentSegmentIndex: 0,
                category: "历史"
            ),
            book(
                id: "opened",
                title: "在读的史书",
                summarizeState: "summarized",
                lastOpenedAt: "2024-05-01T00:00:00Z",
                currentSegmentIndex: 2,
                category: "历史"
            ),
        ]

        viewModel.selectFacet(.summarized)
        viewModel.selectFacet(.unread)
        viewModel.selectFacet(.category("历史"))

        XCTAssertEqual(viewModel.displayedBooks.map(\.id), ["hit"])
        XCTAssertEqual(viewModel.query.title, "已摘要 · 未读 · 历史")
        XCTAssertEqual(viewModel.query.summary, .summarized)
        XCTAssertEqual(viewModel.query.reading, .unread)
        XCTAssertEqual(viewModel.query.category, .category("历史"))
    }

    func testSelectFacetKeepsOtherDimensions() {
        var query = LibraryFacetQuery()
        query.apply(.summarized)
        query.apply(.unread)
        query.apply(.summaryAll)
        XCTAssertEqual(query.summary, .summaryAll)
        XCTAssertEqual(query.reading, .unread)
        XCTAssertEqual(query.category, .categoryAll)
    }

    func testFacetedCountRespectsOtherFilters() {
        let viewModel = LibraryViewModel()
        viewModel.books = [
            book(
                id: "history-unread-summarized",
                summarizeState: "summarized",
                lastOpenedAt: nil,
                category: "历史"
            ),
            book(
                id: "history-unread-idle",
                summarizeState: "idle",
                lastOpenedAt: nil,
                category: "历史"
            ),
            book(
                id: "tech-unread-summarized",
                summarizeState: "summarized",
                lastOpenedAt: nil,
                category: "科技"
            ),
        ]
        viewModel.selectFacet(.summarized)
        XCTAssertEqual(viewModel.count(for: .unread), 2)
        viewModel.selectFacet(.category("历史"))
        XCTAssertEqual(viewModel.count(for: .unread), 1)
        XCTAssertEqual(viewModel.count(for: .summaryAll), 2)
        XCTAssertEqual(viewModel.count(for: .categoryAll), 2)
    }

    func testSidebarItemsLeadEachSectionWithAll() {
        let items = LibraryCollection.sidebarItems(categories: ["历史"])
        XCTAssertEqual(items.first { $0.section == .summary }, .summaryAll)
        XCTAssertEqual(items.first { $0.section == .reading }, .readingAll)
        XCTAssertEqual(items.first { $0.section == .category }, .categoryAll)
        XCTAssertTrue(items.contains(.idle))
        XCTAssertTrue(items.contains(.segmenting))
        XCTAssertTrue(items.contains(.ingestFailed))
        XCTAssertTrue(items.contains(.unread))
        XCTAssertTrue(items.contains(.category("历史")))
    }

    func testFacetQueryCodableRoundTrip() throws {
        let query = LibraryFacetQuery(
            summary: .summarized,
            reading: .unread,
            category: .category("历史")
        )
        let data = try JSONEncoder().encode(query)
        let decoded = try JSONDecoder().decode(LibraryFacetQuery.self, from: data)
        XCTAssertEqual(decoded, query)
    }

    func testFacetQueryIgnoresLegacyFavoriteKey() throws {
        let data = Data(#"{"summary":"all","reading":"all","category":"all","favorite":true}"#.utf8)
        let decoded = try JSONDecoder().decode(LibraryFacetQuery.self, from: data)
        XCTAssertTrue(decoded.isDefault)
    }

    func testIngestProgressLabel_includesPercentWhenTotalKnown() {
        let progress = IngestProgress(page: 25, total: 100, message: "正在按窗口切分阅读单元…")
        XCTAssertEqual(progress.label, "正在按窗口切分阅读单元… · 25%")
        let spinning = IngestProgress(page: 0, total: 0, message: "排队等待分段…")
        XCTAssertEqual(spinning.label, "排队等待分段…")
    }

    func testBookshelfPaging_pageCountAndSlice() {
        XCTAssertEqual(BookshelfPaging.defaultPageSize, 10)
        XCTAssertEqual(BookshelfPaging.allowedPageSizes, [10, 20, 50, 100])
        XCTAssertEqual(BookshelfPaging.normalizedPageSize(10), 10)
        XCTAssertEqual(BookshelfPaging.normalizedPageSize(48), 10)
        XCTAssertEqual(BookshelfPaging.pageCount(total: 0, pageSize: 10), 0)
        XCTAssertEqual(BookshelfPaging.pageCount(total: 10, pageSize: 10), 1)
        XCTAssertEqual(BookshelfPaging.pageCount(total: 11, pageSize: 10), 2)
        XCTAssertEqual(BookshelfPaging.pageCount(total: 100, pageSize: 50), 2)

        let items = Array(0..<100)
        XCTAssertEqual(BookshelfPaging.slice(items, pageIndex: 0, pageSize: 10), Array(0..<10))
        XCTAssertEqual(BookshelfPaging.slice(items, pageIndex: 1, pageSize: 10), Array(10..<20))
        XCTAssertEqual(BookshelfPaging.slice(items, pageIndex: 9, pageSize: 10), Array(90..<100))
        XCTAssertEqual(
            BookshelfPaging.slice(items, pageIndex: 99, pageSize: 10),
            Array(90..<100),
            "out-of-range page clamps to last"
        )
        XCTAssertEqual(BookshelfPaging.clampedPageIndex(-1, pageCount: 3), 0)
        XCTAssertEqual(BookshelfPaging.clampedPageIndex(3, pageCount: 3), 2)
        XCTAssertEqual(BookshelfPaging.clampedPageIndex(0, pageCount: 0), 0)
    }

    func testBookshelfPaging_nearbyPageIndicesAndTokens() {
        XCTAssertEqual(BookshelfPaging.nearbyPageIndices(current: 0, pageCount: 0), [])
        XCTAssertEqual(BookshelfPaging.nearbyPageIndices(current: 2, pageCount: 5), [0, 1, 2, 3, 4])
        XCTAssertEqual(BookshelfPaging.nearbyPageIndices(current: 0, pageCount: 7), Array(0..<7))

        XCTAssertEqual(
            BookshelfPaging.nearbyPageIndices(current: 5, pageCount: 20),
            [0, 3, 4, 5, 6, 7, 19]
        )
        XCTAssertEqual(
            BookshelfPaging.nearbyPageIndices(current: 0, pageCount: 20),
            [0, 1, 2, 19]
        )
        XCTAssertEqual(
            BookshelfPaging.nearbyPageIndices(current: 19, pageCount: 20),
            [0, 17, 18, 19]
        )

        XCTAssertEqual(
            BookshelfPaging.pagePickerTokens(current: 5, pageCount: 20),
            [
                .page(0), .ellipsis,
                .page(3), .page(4), .page(5), .page(6), .page(7),
                .ellipsis, .page(19),
            ]
        )
        XCTAssertEqual(
            BookshelfPaging.pagePickerTokens(current: 0, pageCount: 20),
            [.page(0), .page(1), .page(2), .ellipsis, .page(19)]
        )
    }

    func testBookshelfPaging_pageIndexFromUserInput() {
        XCTAssertNil(BookshelfPaging.pageIndex(fromUserInput: "", pageCount: 10))
        XCTAssertNil(BookshelfPaging.pageIndex(fromUserInput: "  ", pageCount: 10))
        XCTAssertNil(BookshelfPaging.pageIndex(fromUserInput: "abc", pageCount: 10))
        XCTAssertNil(BookshelfPaging.pageIndex(fromUserInput: "1", pageCount: 0))

        XCTAssertEqual(BookshelfPaging.pageIndex(fromUserInput: "1", pageCount: 10), 0)
        XCTAssertEqual(BookshelfPaging.pageIndex(fromUserInput: "10", pageCount: 10), 9)
        XCTAssertEqual(BookshelfPaging.pageIndex(fromUserInput: " 3 ", pageCount: 10), 2)
        XCTAssertEqual(BookshelfPaging.pageIndex(fromUserInput: "0", pageCount: 10), 0)
        XCTAssertEqual(BookshelfPaging.pageIndex(fromUserInput: "99", pageCount: 10), 9)
        XCTAssertEqual(BookshelfPaging.pageIndex(fromUserInput: "-5", pageCount: 10), 0)
    }

    func testSetPageFromUserInput() {
        let viewModel = LibraryViewModel()
        viewModel.pageSize = 10
        viewModel.books = (0..<25).map { book(id: "\($0)", title: "T\($0)") }

        XCTAssertFalse(viewModel.setPage(fromUserInput: "nope"))
        XCTAssertEqual(viewModel.pageIndex, 0)

        XCTAssertTrue(viewModel.setPage(fromUserInput: "3"))
        XCTAssertEqual(viewModel.pageIndex, 2)

        XCTAssertTrue(viewModel.setPage(fromUserInput: "99"))
        XCTAssertEqual(viewModel.pageIndex, 2)
    }

    func testPagedBooks_slicesMatchedAndResetsOnFacetChange() {
        let viewModel = LibraryViewModel()
        viewModel.pageSize = 10
        viewModel.sort = .title
        viewModel.sortOrder = .ascending
        viewModel.books = (0..<25).map { index in
            book(id: String(format: "%02d", index), title: String(format: "Book %02d", index))
        }

        XCTAssertEqual(viewModel.matchedBooks.count, 25)
        XCTAssertEqual(viewModel.pageCount, 3)
        XCTAssertTrue(viewModel.showsPagination)
        XCTAssertEqual(viewModel.pagedBooks.map(\.id), (0..<10).map { String(format: "%02d", $0) })

        viewModel.setPage(2)
        XCTAssertEqual(viewModel.pageIndex, 2)
        XCTAssertEqual(viewModel.pagedBooks.map(\.id), ["20", "21", "22", "23", "24"])

        viewModel.setPage(99)
        XCTAssertEqual(viewModel.pageIndex, 2)

        viewModel.selectFacet(.unread)
        XCTAssertEqual(viewModel.pageIndex, 0)
    }

    func testSetSortResetsPageIndex() {
        let viewModel = LibraryViewModel()
        viewModel.pageSize = 5
        viewModel.books = (0..<12).map { book(id: "\($0)", title: "T\($0)") }
        viewModel.setPage(1)
        XCTAssertEqual(viewModel.pageIndex, 1)
        viewModel.setSort(.title)
        XCTAssertEqual(viewModel.pageIndex, 0)
    }

    func testSetPageSize_resetsPageAndNormalizes() {
        let viewModel = LibraryViewModel()
        viewModel.books = (0..<30).map { book(id: "\($0)", title: "T\($0)") }
        viewModel.setPageSize(10)
        viewModel.setPage(2)
        XCTAssertEqual(viewModel.pageIndex, 2)

        viewModel.setPageSize(20)
        XCTAssertEqual(viewModel.pageSize, 20)
        XCTAssertEqual(viewModel.pageIndex, 0)
        XCTAssertEqual(viewModel.pageCount, 2)

        viewModel.setPageSize(48)
        XCTAssertEqual(viewModel.pageSize, 10)
        XCTAssertEqual(viewModel.pageIndex, 0)
    }

    func testShowsPagination_whenMatchedBooksExistEvenIfSinglePage() {
        let viewModel = LibraryViewModel()
        viewModel.pageSize = 100
        viewModel.books = [book(id: "1", title: "Only")]
        XCTAssertTrue(viewModel.showsPagination)
        viewModel.books = []
        XCTAssertFalse(viewModel.showsPagination)
    }
    func testTrashIsIndependentFromReadingCategoryAndTitleFilters() {
        let model = LibraryViewModel()
        var hidden = book(id: "hidden", title: "Discarded", category: "历史")
        hidden.trashed_at = "2026-11-14T00:00:00Z"
        model.books = [book(id: "active", title: "Reading", category: "文学"), hidden]
        model.titleQuery = "Reading"
        model.selectFacet(.category("文学"))
        XCTAssertEqual(model.matchedBooks.map(\.id), ["active"])
        XCTAssertEqual(model.count(for: .category("历史")), 0)
        model.trashBooks = [hidden]
        model.selectTrash()
        XCTAssertTrue(model.showsTrash)
        XCTAssertEqual(model.titleQuery, "")
        XCTAssertEqual(model.matchedBooks.map(\.id), ["hidden"])
        model.selectFacet(.category("文学"))
        XCTAssertFalse(model.showsTrash)
        XCTAssertEqual(model.titleQuery, "Reading")
        XCTAssertEqual(model.matchedBooks.map(\.id), ["active"])
    }

    func testTrashSortsByMoveTimeAndAllowsReadingWithoutGeneration() {
        let model = LibraryViewModel()
        var earlier = book(id: "earlier", title: "Z", summaryReady: 0, summaryTotal: 3,
                           summarizeState: "paused")
        earlier.trashed_at = "2026-11-13T00:00:00Z"
        var later = earlier
        later.trashed_at = "2026-11-14T00:00:00Z"
        model.trashBooks = [earlier, BookSummary(id: "later", title: "A", status: "reading",
            segment_count: 3, trashed_at: later.trashed_at)]
        model.selectTrash()
        XCTAssertEqual(model.matchedBooks.map(\.id), ["later", "earlier"])
        XCTAssertTrue(earlier.canOpenInReader)
        XCTAssertFalse(earlier.canStartSummarize)
        XCTAssertFalse(earlier.canStopSummarize)
        XCTAssertFalse(earlier.canResegment)
    }

    private func trashTestClient() -> CoreClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TrashTestURLProtocol.self]
        return CoreClient(baseURL: URL(string: "https://lumina-trash.test")!,
                          session: URLSession(configuration: configuration))
    }

    func testBatchTrashKeepsSuccessfulChangesWhenAnotherBookAndRefreshFail() async {
        let model = LibraryViewModel()
        model.books = [book(id: "a", title: "Alpha"), book(id: "b", title: "Beta")]
        TrashTestURLProtocol.respond = { request in
            if request.url?.path == "/books/a/trash" {
                return (200, #"{"id":"a","title":"Alpha","status":"reading","segment_count":10,"trashed_at":"2026-11-14T00:00:00Z"}"#, 0)
            }
            return (500, #"{"detail":"Test failure"}"#, 0)
        }
        defer { TrashTestURLProtocol.respond = nil }
        do {
            try await model.performBookLifecycle(ids: ["a", "b"], using: trashTestClient(), action: .trash)
            XCTFail("The failed book must be reported")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Beta"))
        }
        XCTAssertEqual(model.books.map(\.id), ["b"])
        XCTAssertEqual(model.trashBooks.map(\.id), ["a"])
    }

    func testRestoreImmediatelyUpdatesBothListsEvenIfRefreshFails() async throws {
        let model = LibraryViewModel()
        let hidden = BookSummary(id: "a", title: "Alpha", status: "reading", segment_count: 10,
                                 trashed_at: "2026-11-14T00:00:00Z")
        model.trashBooks = [hidden]
        model.selectTrash()
        TrashTestURLProtocol.respond = { request in
            if request.url?.path == "/books/a/restore" {
                return (200, #"{"id":"a","title":"Alpha","status":"reading","segment_count":10,"trashed_at":null}"#, 0)
            }
            return (500, #"{"detail":"Test failure"}"#, 0)
        }
        defer { TrashTestURLProtocol.respond = nil }
        try await model.performBookLifecycle(ids: ["a"], using: trashTestClient(), action: .restore)
        XCTAssertTrue(model.trashBooks.isEmpty)
        XCTAssertEqual(model.books.map(\.id), ["a"])
        XCTAssertFalse(model.books[0].isTrashed)
    }

    func testPermanentDeleteUsesTrashGuardOnlyForTrashedBooks() async throws {
        let model = LibraryViewModel()
        model.books = [book(id: "active", title: "Active")]
        model.trashBooks = [BookSummary(id: "trashed", title: "Trashed", status: "reading",
                                        segment_count: 10, trashed_at: "2026-11-14T00:00:00Z")]
        TrashTestURLProtocol.respond = { request in
            switch (request.httpMethod, request.url?.path, request.url?.query) {
            case ("DELETE", "/books/active", "only_trashed=false"),
                 ("DELETE", "/books/trashed", "only_trashed=true"):
                return (200, #"{"status":"deleted"}"#, 0)
            default:
                return (500, #"{"detail":"Unexpected request"}"#, 0)
            }
        }
        defer { TrashTestURLProtocol.respond = nil }
        let core = trashTestClient()

        try await model.performBookLifecycle(ids: ["active"], using: core, action: .delete(onlyTrashed: false))
        XCTAssertTrue(model.books.isEmpty)
        XCTAssertEqual(model.trashBooks.map(\.id), ["trashed"])

        try await model.performBookLifecycle(ids: ["trashed"], using: core, action: .delete(onlyTrashed: true))
        XCTAssertTrue(model.trashBooks.isEmpty)
    }

    func testOldRefreshCannotPutATrashedBookBackOnTheShelf() async throws {
        let model = LibraryViewModel()
        model.books = [book(id: "a", title: "Alpha")]
        let requestStarted = expectation(description: "The old refresh started")
        let lock = NSLock()
        var shelfRequests = 0
        TrashTestURLProtocol.respond = { request in
            if request.httpMethod == "GET", request.url?.path == "/books" {
                lock.lock()
                shelfRequests += 1
                let isFirst = shelfRequests == 1
                lock.unlock()
                if isFirst {
                    requestStarted.fulfill()
                    return (200, #"{"books":[{"id":"a","title":"Alpha","status":"reading","segment_count":10}]}"#, 0.15)
                }
                return (200, #"{"books":[]}"#, 0)
            }
            if request.url?.path == "/books/a/trash" {
                return (200, #"{"id":"a","title":"Alpha","status":"reading","segment_count":10,"trashed_at":"2026-11-14T00:00:00Z"}"#, 0)
            }
            return (200, "{}", 0)
        }
        defer { TrashTestURLProtocol.respond = nil }
        let core = trashTestClient()
        let oldRefresh = Task { try await model.refresh(using: core) }
        await fulfillment(of: [requestStarted], timeout: 2)
        try await model.performBookLifecycle(ids: ["a"], using: core, action: .trash)
        try await oldRefresh.value
        XCTAssertTrue(model.books.isEmpty)
        XCTAssertEqual(model.trashBooks.map(\.id), ["a"])
    }

}


private final class TrashTestURLProtocol: URLProtocol {
    static var respond: ((URLRequest) -> (Int, String, TimeInterval))?

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "lumina-trash.test"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let (status, body, delay) = Self.respond?(request) ?? (500, "{}", 0)
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
            let response = HTTPURLResponse(url: self.request.url!, statusCode: status,
                                           httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: Data(body.utf8))
            self.client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}
