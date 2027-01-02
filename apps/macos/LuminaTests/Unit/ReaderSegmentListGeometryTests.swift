import AppKit
import CoreGraphics
import XCTest
@testable import Lumina

final class ReadingContinuityTests: XCTestCase {
    func testResumePrefersConfirmedBookOverRecentAccess() {
        let primary = book("A", index: 3, opened: "2026-12-10T00:00:00Z")
        let recent = book("B", index: 1, opened: "2026-12-12T00:00:00Z")

        XCTAssertEqual(ReadingContinuity.resumeBook(in: [recent, primary], preferredID: "A")?.id, "A")
        XCTAssertEqual(ReadingContinuity.resumeLabel(for: primary), "第 4 段")
    }

    func testResumeFallsBackToValidLegacyProgressIncludingIntro() {
        let intro = book("intro", index: -1, opened: "2026-12-10T00:00:00Z")
        let unavailable = [
            book("unopened", opened: nil),
            book("complete", index: 4),
            book("pending", status: "processing"),
            book("failed", status: "error"),
            book("trashed", trashed: true),
        ]

        XCTAssertNil(ReadingContinuity.resumeBook(in: unavailable, preferredID: "trashed"))
        XCTAssertEqual(ReadingContinuity.resumeBook(in: unavailable + [intro], preferredID: "trashed")?.id, "intro")
        XCTAssertEqual(ReadingContinuity.resumeLabel(for: intro), "AI 导读")
    }

    func testAnExcursionKeepsItsFirstPlaceUntilItEnds() {
        let departure = place()
        let other = place(bookID: "B")
        var excursion = ReadingExcursion()

        excursion.begin(at: departure)
        excursion.begin(at: other)
        XCTAssertEqual(excursion.origin, departure)
        XCTAssertEqual(excursion.origin?.mode, .original)
        XCTAssertEqual(excursion.origin?.offset, 410)
        XCTAssertEqual(excursion.finish(), departure)
        XCTAssertNil(excursion.finish())
        excursion.begin(at: other)
        XCTAssertEqual(excursion.origin, other)
    }

    func testReturnFindsOriginalSegmentByIdentityAndClampsOffset() {
        let departure = place()
        XCTAssertEqual(departure.targetIndex(in: [segment("saved", index: 4)]), 4)
        XCTAssertNil(departure.targetIndex(in: [segment("replacement", index: 2)]))
        XCTAssertEqual(ReadingContinuity.clampedOffset(410, rowHeight: 315), 314)
        XCTAssertEqual(ReadingContinuity.clampedOffset(410, rowHeight: 901), 410)
        XCTAssertEqual(ReadingContinuity.clampedOffset(-8, rowHeight: 901), 0)
    }

    @MainActor
    func testReturnRestoresOffsetInAnAppKitScrollView() {
        let visibleFrame = NSRect(x: 0, y: 0, width: 500, height: 350)
        let window = NSWindow(contentRect: visibleFrame, styleMask: .borderless, backing: .buffered, defer: false)
        let scroll = NSScrollView(frame: visibleFrame)
        let document = FlippedDocument(frame: NSRect(x: 0, y: 0, width: 500, height: 1800))
        let segment = NSView(frame: NSRect(x: 0, y: 500, width: 500, height: 800))
        document.addSubview(segment)
        scroll.documentView = document
        window.contentView = scroll

        let viewport = ReadingViewport()
        viewport.register(segment, index: 3, insideSource: false)
        viewport.restore(410, at: 3)

        XCTAssertEqual(viewport.offset(for: 3), 410)
        XCTAssertEqual(scroll.contentView.bounds.minY, 910, accuracy: 0.5)
    }

    func testLookupAtSavedSegmentStillRequiresReadingBeyondTheLanding() {
        var gate = ReadingProgressCommitGate()
        XCTAssertTrue(gate.beginSeek(at: 4, savedIndex: 4, keepGateAtSavedIndex: true))
        XCTAssertFalse(gate.shouldCommit(pinned: 4))
        XCTAssertFalse(gate.shouldCommit(pinned: 5))
        XCTAssertFalse(gate.shouldCommit(pinned: 6))
        XCTAssertTrue(gate.shouldCommit(pinned: 7))
    }

    @MainActor
    func testCrossBookLookupLoadsTheLandingWithoutOpeningOrSavingTheBook() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LookupURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let core = CoreClient(baseURL: try XCTUnwrap(URL(string: "http://127.0.0.1:9")),
                              session: session, longSession: session, sseSession: session)
        let bookID = "lookup-\(UUID().uuidString)"
        let reader = ReaderViewModel()
        defer {
            reader.cancelAllTasks()
            ReadingProgressStore.shared.forget(bookId: bookID)
        }

        await reader.load(bookId: bookID, core: core, initialSegmentIndex: 2, opensForLookup: true)
        XCTAssertNil(reader.loadError)
        XCTAssertEqual(reader.selectedIdx, 2)
        XCTAssertEqual(reader.savedReadingIndex, 0)
        for _ in 0..<40 where !reader.progressPhase.recordsProgress {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertTrue(reader.progressPhase.recordsProgress)
        reader.noteTopSegment(2)
        await reader.flushProgressSave()
        XCTAssertNil(ReadingProgressStore.shared.position(for: bookID))
    }

    private final class LookupURLProtocol: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url else { return }
            let bookID = url.pathComponents.dropFirst(2).first ?? ""
            let body: String
            let status: Int
            switch (request.httpMethod, url.path) {
            case ("GET", "/settings"):
                body = #"{"target_language":"zh-CN"}"#
                status = 200
            case ("GET", "/books/\(bookID)"):
                body = #"{"id":"\#(bookID)","title":"查证书","status":"unread","segment_count":3,"current_segment_index":0}"#
                status = 200
            case ("GET", "/books/\(bookID)/intro"):
                body = #"{"status":"skipped"}"#
                status = 200
            case ("GET", "/books/\(bookID)/segments"):
                body = #"{"segments":[{"id":"start","idx":0,"summary_status":"pending"},{"id":"middle","idx":1,"summary_status":"pending"},{"id":"target","idx":2,"summary_status":"pending"}],"total":3}"#
                status = 200
            case ("GET", "/books/\(bookID)/events"):
                body = ""
                status = 200
            default:
                XCTFail("Temporary lookup sent an unexpected request: \(request.httpMethod ?? "") \(url.path)")
                body = "{}"
                status = 418
            }
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                           headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    private final class FlippedDocument: NSView {
        override var isFlipped: Bool { true }
    }

    private func book(
        _ id: String,
        index: Int = 1,
        status: String = "ready",
        opened: String? = "2026-12-12T00:00:00Z",
        trashed: Bool = false
    ) -> BookSummary {
        BookSummary(
            id: id, title: id, status: status, segment_count: 5,
            last_opened_at: opened, current_segment_index: index,
            trashed_at: trashed ? "2026-12-12T00:00:00Z" : nil
        )
    }

    private func place(bookID: String = "A") -> ReadingPlace {
        ReadingPlace(bookID: bookID, index: 2, segmentID: "saved", offset: 410,
                     mode: .original, sourceExpanded: false, summaryExpanded: true)
    }

    private func segment(_ id: String, index: Int) -> SegmentRow {
        SegmentRow(id: id, idx: index, summary_status: "pending", raw_text: nil)
    }
}

final class ReaderCoverPagePolicyTests: XCTestCase {
    func testToggle_opensSegmentsWithoutAnInlineColumn() {
        let next = ReaderCoverPagePolicy.toggle(.none, to: .segments)
        XCTAssertEqual(next, .segments)
        XCTAssertTrue(next.showsSegments)
        XCTAssertTrue(next.isOpen)
    }

    func testToggle_sameTargetCloses() {
        XCTAssertEqual(
            ReaderCoverPagePolicy.toggle(.segments, to: .segments),
            .none
        )
    }

    func testSelectItemAndClose_returnToReading() {
        XCTAssertEqual(ReaderCoverPagePolicy.selectItem(), .none)
        XCTAssertEqual(ReaderCoverPagePolicy.close(), .none)
        XCTAssertEqual(ReaderCoverPagePolicy.toggle(.none, to: .none), .none)
    }
}

final class ReaderCoverPageArchitectureTests: XCTestCase {
    private func source(_ relativePath: String) throws -> String {
        let macosRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(
            contentsOf: macosRoot.appendingPathComponent(relativePath),
            encoding: .utf8
        )
    }

    func testReaderDoesNotSqueezeWithInlineSegmentColumn() throws {
        let reader = try source("Lumina/Features/Reader/ReaderView.swift")
        for banned in [
            "segmentListInlineVisible",
            "segmentListOverlayVisible",
            "segmentListPinned",
            "beginEdgePeek",
            "ReaderSegmentListPolicy",
            "frame(width: segmentsWidth)",
            "ReaderEdgeIcon",
            "EdgeHoverTracker",
            "handleEdgePointer",
        ] {
            XCTAssertFalse(reader.contains(banned), "\(banned) squeezes or peeks the reading surface")
        }
        XCTAssertTrue(
            reader.contains("ReaderCoverPageShell"),
            "segment list must overlay the feed without inserting a column"
        )
        XCTAssertTrue(reader.contains("toggleCoverPage(.segments)"))
    }

    func testReadingHasNoRecentsList() throws {
        let reader = try source("Lumina/Features/Reader/ReaderView.swift")
        let content = try source("Lumina/ContentView.swift")
        for banned in ["LibraryRecentsView", "展开最近阅读", "toggleCoverPage(.recents)"] {
            XCTAssertFalse(reader.contains(banned), "\(banned) brings back the reading recents list")
            XCTAssertFalse(content.contains(banned), "\(banned) brings back the reading recents list")
        }
        XCTAssertFalse(content.contains("recentsWidth"))
        XCTAssertFalse(reader.contains("sidebar.left"))
    }

    func testSegmentJumpBoundsAndCancelsSummaryPrefetch() throws {
        let reader = try source("Lumina/Features/Reader/ReaderView.swift")
        guard
            let start = reader.range(of: "func prefetchSummaries("),
            let end = reader.range(
                of: "\n    func hydrateSummary(",
                range: start.lowerBound..<reader.endIndex
            )
        else {
            return XCTFail("missing summary prefetch implementation")
        }
        let prefetch = String(reader[start.lowerBound..<end.lowerBound])
        XCTAssertTrue(prefetch.contains("summaryPrefetchTask?.cancel()"))
        XCTAssertTrue(prefetch.contains("hydrateSummary(idx: idx"))
        XCTAssertTrue(prefetch.contains("Task(priority: .utility)"))
        XCTAssertTrue(prefetch.contains("for neighbour in neighbours"))
        XCTAssertFalse(
            prefetch.contains("for i in start...end"),
            "a segment jump must not fan out every summary request at once"
        )
    }

    func testSegmentCoverSlidesFromBottomAboveTheBottomBar() throws {
        let reader = try source("Lumina/Features/Reader/ReaderView.swift")
        let layout = readerLayoutSource(reader)
        let coverBlock = coverPageBlock(layout)

        XCTAssertTrue(
            coverBlock.contains("ReaderCoverPageShell"),
            "the catalog must still be a cover overlay"
        )
        XCTAssertTrue(
            coverBlock.contains(".move(edge: .bottom)"),
            "the catalog must slide up from the bottom"
        )
        XCTAssertFalse(
            coverBlock.contains(".move(edge: .top)"),
            "the catalog must not slide in from the top"
        )
        XCTAssertTrue(
            coverBlock.contains(".padding(.bottom, overlayBottomPadding)"),
            "the catalog must sit above the bottom bar and the listen mini-bar"
        )
        XCTAssertTrue(
            coverBlock.contains(".padding(.top, ReaderChromeBarMetrics.height)"),
            "the catalog header must sit below the revealed top chrome bar"
        )
        XCTAssertFalse(
            coverBlock.contains("zIndex(1)"),
            "zIndex(1) covers the bottom bar so the catalog toggle cannot be reached"
        )

        guard
            let coverRange = layout.range(of: "ReaderCoverPageShell"),
            let bottomRange = layout.range(of: "readerBottomBarOverlay")
        else {
            return XCTFail("readerLayout must host both the catalog shell and the bottom bar")
        }
        XCTAssertLessThan(
            coverRange.lowerBound,
            bottomRange.lowerBound,
            "the bottom bar must be above the catalog in ZStack order"
        )
    }

    func testBarsStayVisibleWhileSegmentCoverIsOpen() throws {
        let reader = try source("Lumina/Features/Reader/ReaderView.swift")
        let after = reader.components(separatedBy: "private var barsVisible: Bool").last ?? ""
        let body = after.components(separatedBy: "private var librarySummarizeOverviewActive").first ?? ""
        XCTAssertTrue(
            body.contains("coverPage != .none") || body.contains("coverPage.isOpen"),
            "the bottom bar must stay up while the catalog is open so it can close it"
        )
    }

    func testOpeningOverlayClosesSegmentCover() throws {
        let reader = try source("Lumina/Features/Reader/ReaderView.swift")
        let after = reader.components(separatedBy: "private func openOverlay").last ?? ""
        let body = after.components(separatedBy: "private func toggleOverlay").first ?? ""
        XCTAssertTrue(
            body.contains("ReaderCoverPagePolicy.close()"),
            "notes/chat must dismiss the catalog now that the bottom bar stays tappable"
        )
    }

    func testCoverShellHasNoBackButton() throws {
        let shell = try source("Lumina/Features/Reader/ReaderChromeClickPolicy.swift")
        guard let start = shell.range(of: "struct ReaderCoverPageShell"),
              let end = shell.range(of: "enum LuminaBodyTextClickOutcome")
        else {
            return XCTFail("could not isolate ReaderCoverPageShell")
        }
        let body = String(shell[start.lowerBound..<end.lowerBound])
        XCTAssertFalse(body.contains("返回"), "the catalog must close from the bottom bar, not a back button")
        XCTAssertFalse(body.contains("chevron.down"))
        XCTAssertFalse(body.contains("onBack"))
        XCTAssertFalse(body.contains("返回阅读"))
        XCTAssertTrue(body.contains("LuminaTheme.background"))
    }

    private func readerLayoutSource(_ reader: String) -> String {
        let after = reader.components(separatedBy: "private var readerLayout: some View").last ?? ""
        return after.components(separatedBy: ".onExitCommand { handleExitCommand() }").first ?? ""
    }

    private func coverPageBlock(_ layout: String) -> String {
        let after = layout.components(separatedBy: "if coverPage == .segments").last ?? ""
        return after.components(separatedBy: "if barsVisible").first ?? ""
    }
}

final class ReaderSegmentPanelHeightTests: XCTestCase {
    func testClampBelowMinimum() {
        XCTAssertEqual(ReaderSegmentPanelHeight.clamp(80), 160)
    }

    func testClampAboveMaximum() {
        XCTAssertEqual(ReaderSegmentPanelHeight.clamp(800), 420)
    }

    func testClampWithinRange() {
        XCTAssertEqual(ReaderSegmentPanelHeight.clamp(300), 300)
    }

    func testBoxedViewportHeightUsesLockedWhenHigherThanCappedMeasured() {
        XCTAssertEqual(
            ReaderSegmentPanelHeight.boxedViewportHeight(measured: 300, locked: 360),
            360
        )
    }

    func testBoxedViewportHeightUsesCappedMeasuredWhenLockedIsStaleLow() {
        XCTAssertEqual(
            ReaderSegmentPanelHeight.boxedViewportHeight(measured: 300, locked: 160),
            300
        )
    }

    func testBoxedViewportHeightWithoutLock() {
        XCTAssertEqual(
            ReaderSegmentPanelHeight.boxedViewportHeight(measured: 800, locked: nil),
            420
        )
    }

    func testShouldCommitMeasurementIgnoresSubPointJitter() {
        XCTAssertFalse(
            ReaderSegmentPanelHeight.shouldCommitMeasurement(current: 240, incoming: 240.4)
        )
        XCTAssertTrue(
            ReaderSegmentPanelHeight.shouldCommitMeasurement(current: 240, incoming: 242)
        )
        XCTAssertFalse(
            ReaderSegmentPanelHeight.shouldCommitMeasurement(current: 240, incoming: 0)
        )
    }
}

final class ReadingProgressTests: XCTestCase {
    func testRestoreIndex_prefersLocalWhenSegmentCountMatches() {
        XCTAssertEqual(
            ReadingProgress.restoreIndex(
                serverIndex: 1,
                localIndex: 6,
                localSegmentCount: 10,
                currentSegmentCount: 10
            ),
            6
        )
    }

    func testRestoreIndex_ignoresLocalAfterResegment() {
        XCTAssertEqual(
            ReadingProgress.restoreIndex(
                serverIndex: 0,
                localIndex: 8,
                localSegmentCount: 12,
                currentSegmentCount: 4
            ),
            0
        )
    }

    func testRestoreIndex_clampsLocalToCurrentCount() {
        XCTAssertEqual(
            ReadingProgress.restoreIndex(
                serverIndex: 0,
                localIndex: 99,
                localSegmentCount: 10,
                currentSegmentCount: 10
            ),
            9
        )
    }

    func testEndPinSpacerHeight_letsLastSegmentReachTop() {
        XCTAssertEqual(ReadingProgress.endPinSpacerHeight(viewportHeight: 800), 736)
        XCTAssertEqual(ReadingProgress.endPinSpacerHeight(viewportHeight: 0), 120)
        XCTAssertEqual(ReadingProgress.endPinSpacerHeight(viewportHeight: 80), 120)
    }

    func testPeekingLastSegmentIsNotFinished() {
        // Only the segment pinned to the top counts. Seeing the last segment at
        // the bottom of the screen must not mark the book finished.
        XCTAssertFalse(ReadingProgress.isFinished(index: 7, count: 10))
        XCTAssertEqual(
            ReadingProgress.statusLabel(opened: true, index: 7, segmentCount: 10),
            "在读 · 8/10 段"
        )
    }

    func testPercent_usesSegmentIndexOnly() {
        let percent = ReadingProgress.percent(index: 4, count: 10)
        XCTAssertEqual(percent, 0.40, accuracy: 0.0001)
        XCTAssertEqual(
            ReadingProgress.statusLabel(opened: true, index: 4, segmentCount: 10),
            "在读 · 5/10 段"
        )
    }

    func testPercent_lastSegmentIsFinished() {
        let percent = ReadingProgress.percent(index: 9, count: 10)
        XCTAssertEqual(percent, 1.0, accuracy: 0.0001)
        XCTAssertTrue(ReadingProgress.isFinished(index: 9, count: 10))
        XCTAssertEqual(
            ReadingProgress.statusLabel(opened: true, index: 9, segmentCount: 10),
            "已读完"
        )
    }

    func testPercent_singleSegmentStaysReading() {
        XCTAssertEqual(ReadingProgress.percent(index: 0, count: 1), 0, accuracy: 0.0001)
        XCTAssertFalse(ReadingProgress.isFinished(index: 0, count: 1))
        XCTAssertEqual(
            ReadingProgress.statusLabel(opened: true, index: 0, segmentCount: 1),
            "在读 · 1/1 段"
        )
    }

    func testStatusLabel_usesSegmentIndexNotPercent() {
        XCTAssertEqual(
            ReadingProgress.statusLabel(opened: false, index: 4, segmentCount: 10),
            "未读"
        )
        XCTAssertEqual(
            ReadingProgress.statusLabel(opened: true, index: 0, segmentCount: 10),
            "在读 · 1/10 段"
        )
        XCTAssertEqual(
            ReadingProgress.statusLabel(opened: true, index: 4, segmentCount: 10),
            "在读 · 5/10 段"
        )
        XCTAssertEqual(
            ReadingProgress.statusLabel(opened: true, index: 8, segmentCount: 10),
            "在读 · 9/10 段"
        )
        XCTAssertEqual(
            ReadingProgress.statusLabel(opened: true, index: 9, segmentCount: 10),
            "已读完"
        )
    }

    func testRestorePinsSegmentStart_notPixelOffset() {
        // The persisted position is a segment index and nothing else, so a
        // resume can never land mid-segment or drift with layout.
        let cached = ReaderPreferences.CachedProgress(index: 6, segmentCount: 10)
        let encoded = try? JSONEncoder().encode(cached)
        let json = encoded.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        XCTAssertFalse(json.contains("offsetY"))
        XCTAssertEqual(
            ReadingProgress.restoreIndex(
                serverIndex: 1,
                localIndex: 6,
                localSegmentCount: 10,
                currentSegmentCount: 10
            ),
            6
        )
    }

    func testCachedProgressDecodesLegacyPayloadWithoutOffset() throws {
        // Legacy caches carried pixel offsets and a content mode. Both are
        // ignored now; only the segment index survives.
        let legacy = Data(#"{"index":5,"segmentCount":12,"offsetY":88,"contentMode":"original"}"#.utf8)
        let decoded = try JSONDecoder().decode(ReaderPreferences.CachedProgress.self, from: legacy)
        XCTAssertEqual(decoded.index, 5)
        XCTAssertEqual(decoded.segmentCount, 12)

        let modern = Data(#"{"index":5,"segmentCount":12}"#.utf8)
        XCTAssertEqual(
            try JSONDecoder().decode(ReaderPreferences.CachedProgress.self, from: modern),
            decoded
        )
    }

    func testProgressPhase_onlyReadingRecords() {
        XCTAssertFalse(ReaderProgressPhase.restoring.recordsProgress)
        XCTAssertTrue(ReaderProgressPhase.reading.recordsProgress)
    }

    func testCommitGate_armedCommitsImmediately() {
        var gate = ReadingProgressCommitGate()
        XCTAssertTrue(gate.shouldCommit(pinned: 4))
        XCTAssertFalse(gate.isSeeking)
        XCTAssertFalse(gate.offerVisible)
    }

    /// Search / catalog / citation jumps must keep the pre-jump bookshelf
    /// position until three further distinct segments have been read through.
    func testCommitGate_seekIgnoresLandingUntilThreeDistinctPins() {
        var gate = ReadingProgressCommitGate()
        XCTAssertTrue(gate.beginSeek(at: 50, savedIndex: 10))
        XCTAssertTrue(gate.offerVisible)
        XCTAssertEqual(gate.savedIndex, 10)

        // Jump scroll may flash intermediate pins before the landing.
        XCTAssertFalse(gate.shouldCommit(pinned: 11))
        XCTAssertFalse(gate.shouldCommit(pinned: 12))
        XCTAssertFalse(gate.shouldCommit(pinned: 13))
        XCTAssertTrue(gate.offerVisible, "pre-landing flash must not clear the offer")

        XCTAssertFalse(gate.shouldCommit(pinned: 50), "landing itself does not count")
        XCTAssertFalse(gate.shouldCommit(pinned: 51))
        XCTAssertFalse(gate.shouldCommit(pinned: 52))
        XCTAssertFalse(gate.shouldCommit(pinned: 51), "duplicates do not advance the count")
        XCTAssertTrue(gate.shouldCommit(pinned: 53), "third distinct pin after landing arms")
        XCTAssertFalse(gate.isSeeking)
        XCTAssertFalse(gate.offerVisible, "auto-commit clears the offer")
        XCTAssertTrue(gate.shouldCommit(pinned: 54), "subsequent pins commit again")
    }

    func testCommitGate_reseekResetsDistinctCounter() {
        var gate = ReadingProgressCommitGate()
        XCTAssertTrue(gate.beginSeek(at: 10, savedIndex: 2))
        XCTAssertFalse(gate.shouldCommit(pinned: 10), "confirm landing first")
        XCTAssertFalse(gate.shouldCommit(pinned: 11))
        XCTAssertFalse(gate.shouldCommit(pinned: 12))

        XCTAssertTrue(gate.beginSeek(at: 40, savedIndex: 2))
        XCTAssertTrue(gate.offerVisible)
        XCTAssertFalse(gate.shouldCommit(pinned: 40))
        XCTAssertFalse(gate.shouldCommit(pinned: 41))
        XCTAssertFalse(gate.shouldCommit(pinned: 42))
        XCTAssertTrue(gate.shouldCommit(pinned: 43))
    }

    func testCommitGate_returningToLandingDoesNotCount() {
        var gate = ReadingProgressCommitGate()
        XCTAssertTrue(gate.beginSeek(at: 7, savedIndex: 1))
        XCTAssertFalse(gate.shouldCommit(pinned: 7), "confirm landing")
        XCTAssertFalse(gate.shouldCommit(pinned: 8))
        XCTAssertFalse(gate.shouldCommit(pinned: 7), "back on landing still ignored")
        XCTAssertFalse(gate.shouldCommit(pinned: 9))
        XCTAssertTrue(gate.shouldCommit(pinned: 10))
    }

    func testCommitGate_sameSegmentAsSavedDoesNotSeek() {
        var gate = ReadingProgressCommitGate()
        XCTAssertFalse(gate.beginSeek(at: 5, savedIndex: 5))
        XCTAssertFalse(gate.isSeeking)
        XCTAssertFalse(gate.offerVisible)
        XCTAssertTrue(gate.shouldCommit(pinned: 5))
    }

    func testCommitGate_adoptHereClearsSeekSoCurrentCanCommit() {
        var gate = ReadingProgressCommitGate()
        XCTAssertTrue(gate.beginSeek(at: 20, savedIndex: 3))
        XCTAssertTrue(gate.offerVisible)
        gate.adoptHere()
        XCTAssertFalse(gate.isSeeking)
        XCTAssertFalse(gate.offerVisible)
        XCTAssertTrue(gate.shouldCommit(pinned: 20), "after adopt, current pin commits immediately")
    }

    func testCommitGate_acceptReturnClearsSeekAndReturnsSaved() {
        var gate = ReadingProgressCommitGate()
        XCTAssertTrue(gate.beginSeek(at: 40, savedIndex: 8))
        XCTAssertEqual(gate.acceptReturn(), 8)
        XCTAssertFalse(gate.isSeeking)
        XCTAssertFalse(gate.offerVisible)
        XCTAssertNil(gate.savedIndex)
        XCTAssertTrue(gate.shouldCommit(pinned: 8))
    }

    func testCommitGate_jumpToSavedWhileSeekingResets() {
        var gate = ReadingProgressCommitGate()
        XCTAssertTrue(gate.beginSeek(at: 40, savedIndex: 8))
        XCTAssertFalse(gate.beginSeek(at: 8, savedIndex: 8))
        XCTAssertFalse(gate.isSeeking)
        XCTAssertFalse(gate.offerVisible)
    }

    /// Animated jumps within the scroll threshold pin many intermediate
    /// segments; those must not satisfy the three-pin gate or dismiss the offer.
    func testCommitGate_intermediateJumpPinsDoNotArmOrClearOffer() {
        var gate = ReadingProgressCommitGate()
        XCTAssertTrue(gate.beginSeek(at: 20, savedIndex: 5))
        for idx in 6..<20 {
            XCTAssertFalse(
                gate.shouldCommit(pinned: idx),
                "flash pin \(idx) before landing must not commit"
            )
        }
        XCTAssertTrue(gate.offerVisible)
        XCTAssertTrue(gate.isSeeking)
        XCTAssertFalse(gate.shouldCommit(pinned: 20))
        XCTAssertTrue(gate.offerVisible)
    }
}

@MainActor
final class ReadingProgressStoreTests: XCTestCase {
    private var bookIds: [String] = []

    private func makeBookId() -> String {
        let id = "test-book-\(UUID().uuidString)"
        bookIds.append(id)
        return id
    }

    override func tearDown() {
        let ids = bookIds
        bookIds = []
        Task { @MainActor in
            for id in ids {
                ReadingProgressStore.shared.forget(bookId: id)
            }
        }
        super.tearDown()
    }

    func testRecord_persistsSegmentIndexImmediately() {
        let book = makeBookId()
        let store = ReadingProgressStore.shared
        store.record(bookId: book, index: 5, total: 20)

        XCTAssertEqual(store.position(for: book)?.index, 5)
        XCTAssertEqual(store.position(for: book)?.total, 20)
        XCTAssertEqual(ReaderPreferences.cachedProgress(for: book)?.index, 5)
    }

    func testRecord_clampsToLastSegment() {
        let book = makeBookId()
        let store = ReadingProgressStore.shared
        store.record(bookId: book, index: 99, total: 10)
        XCTAssertEqual(store.position(for: book)?.index, 9)

        store.record(bookId: book, index: -3, total: 10)
        XCTAssertEqual(store.position(for: book)?.index, BookReadingItem.introIndex)
    }

    /// Switching books from the sidebar used to mix two books' positions
    /// because the pending write was a single scalar.
    func testRecord_keepsBooksIndependentWhenSwitching() {
        let bookA = makeBookId()
        let bookB = makeBookId()
        let store = ReadingProgressStore.shared

        store.record(bookId: bookA, index: 5, total: 20)
        store.record(bookId: bookB, index: 12, total: 40)
        store.record(bookId: bookB, index: 13, total: 40)

        XCTAssertEqual(store.position(for: bookA)?.index, 5)
        XCTAssertEqual(store.position(for: bookB)?.index, 13)
        XCTAssertEqual(ReaderPreferences.cachedProgress(for: bookA)?.index, 5)
        XCTAssertEqual(ReaderPreferences.cachedProgress(for: bookB)?.index, 13)
    }

    /// Reading further in a second book must not roll the first one back when
    /// the reader returns to it.
    func testResumeIndex_returnsEachBookToItsOwnSegment() {
        let bookA = makeBookId()
        let bookB = makeBookId()
        let store = ReadingProgressStore.shared

        store.record(bookId: bookA, index: 5, total: 20)
        store.record(bookId: bookB, index: 13, total: 40)

        XCTAssertEqual(
            store.resumeIndex(bookId: bookA, serverIndex: 0, segmentCount: 20),
            5
        )
        XCTAssertEqual(
            store.resumeIndex(bookId: bookB, serverIndex: 0, segmentCount: 40),
            13
        )
    }

    func testResumeIndex_fallsBackToServerAfterResegment() {
        let book = makeBookId()
        let store = ReadingProgressStore.shared
        store.record(bookId: book, index: 30, total: 40)

        XCTAssertEqual(
            store.resumeIndex(bookId: book, serverIndex: 2, segmentCount: 8),
            2
        )
    }

    func testForget_dropsLocalRecordSoResegmentStartsClean() {
        let book = makeBookId()
        let store = ReadingProgressStore.shared
        store.record(bookId: book, index: 7, total: 20)
        store.forget(bookId: book)

        XCTAssertNil(store.position(for: book))
        XCTAssertNil(ReaderPreferences.cachedProgress(for: book))
    }

    func testHydrate_adoptsServerPositionWithoutLosingIt() {
        let book = makeBookId()
        let store = ReadingProgressStore.shared
        store.hydrate(bookId: book, index: 4, total: 12)

        XCTAssertEqual(store.position(for: book)?.index, 4)
        XCTAssertEqual(store.position(for: book)?.total, 12)
    }
}

/// Locks the architecture that fixed progress drift: SwiftUI's `scrollPosition`
/// is the only thing allowed to anchor the feed, and the pinned segment is the
/// only source of progress. A second anchor writer (AppKit nudging the scroll
/// origin) or geometry-derived progress is what made this break repeatedly.
final class ReaderProgressArchitectureTests: XCTestCase {
    private func readerSource() throws -> String {
        let macosRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // Unit
            .deletingLastPathComponent()  // LuminaTests
            .deletingLastPathComponent()  // macos
        let reader = macosRoot
            .appendingPathComponent("Lumina/Features/Reader/ReaderView.swift")
        return try String(contentsOf: reader, encoding: .utf8)
    }

    func testReaderHasNoViewportGeometryFallback() throws {
        let source = try readerSource()
        for banned in [
            "viewportAnchor",
            "SegmentFeedFrameKey",
            "FeedVisibleTopKey",
            "onFeedVisibleTopChange",
            "visibleTopInFeed",
            "heightGrowthAboveVisibleTop",
        ] {
            XCTAssertFalse(
                source.contains(banned),
                "\(banned) reintroduces geometry-derived reading progress"
            )
        }
    }

    func testReaderHasSingleScrollAnchorOwner() throws {
        let source = try readerSource()
        for banned in ["adjustOrigin", "applyScrollOriginOnce", "applyFeedVisibleTop"] {
            XCTAssertFalse(
                source.contains(banned),
                "\(banned) makes AppKit a second scroll anchor owner"
            )
        }
        XCTAssertEqual(
            source.components(separatedBy: ".scrollPosition(id:").count - 1,
            1,
            "the reader feed must have exactly one scrollPosition binding"
        )
    }
}

final class ReaderKeyboardScrollTests: XCTestCase {
    func testClampedOriginYStopsAtTopAndBottom() {
        XCTAssertEqual(
            ReaderKeyboardScroll.clampedOriginY(
                currentY: 10,
                deltaY: -80,
                viewportHeight: 400,
                contentHeight: 1200
            ),
            0
        )
        XCTAssertEqual(
            ReaderKeyboardScroll.clampedOriginY(
                currentY: 790,
                deltaY: 80,
                viewportHeight: 400,
                contentHeight: 1200
            ),
            800
        )
    }

    func testClampedOriginYMovesByLineDelta() {
        XCTAssertEqual(
            ReaderKeyboardScroll.clampedOriginY(
                currentY: 200,
                deltaY: ReaderKeyboardScroll.lineDelta,
                viewportHeight: 400,
                contentHeight: 1200
            ),
            280
        )
    }

    func testPageDeltaUsesNinetyPercentOfViewport() {
        XCTAssertEqual(ReaderKeyboardScroll.pageDelta(viewportHeight: 400, page: 1), 360)
        XCTAssertEqual(ReaderKeyboardScroll.pageDelta(viewportHeight: 400, page: -1), -360)
        XCTAssertEqual(ReaderKeyboardScroll.pageDelta(viewportHeight: 80, page: 1), 120)
    }

    func testCanMoveRespectsEdges() {
        XCTAssertTrue(ReaderKeyboardScroll.canMove(originY: 0, deltaY: 80, maxY: 800))
        XCTAssertFalse(ReaderKeyboardScroll.canMove(originY: 0, deltaY: -80, maxY: 800))
        XCTAssertTrue(ReaderKeyboardScroll.canMove(originY: 800, deltaY: -80, maxY: 800))
        XCTAssertFalse(ReaderKeyboardScroll.canMove(originY: 800, deltaY: 80, maxY: 800))
        XCTAssertFalse(ReaderKeyboardScroll.canMove(originY: 100, deltaY: 0, maxY: 800))
    }

    func testRoutingPrefersNestedWhenItCanMove() {
        XCTAssertEqual(
            ReaderKeyboardScrollRouting.target(nestedCanMove: true),
            .nested
        )
    }

    func testRoutingFallsBackToMainAtNestedEdge() {
        XCTAssertEqual(
            ReaderKeyboardScrollRouting.target(nestedCanMove: false),
            .main
        )
    }
}

final class ReaderKeyboardScrollWireupTests: XCTestCase {
    private func readerSource() throws -> String {
        let macosRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(
            contentsOf: macosRoot.appendingPathComponent("Lumina/Features/Reader/ReaderView.swift"),
            encoding: .utf8
        )
    }

    func testUpDownArrowsScrollContentNotTurnSegment() throws {
        let reader = try readerSource()
        XCTAssertTrue(
            reader.contains("case .scrollUp:") || reader.contains("defaultChord(for: .scrollUp)"),
            "↑ must be wired as scrollUp"
        )
        XCTAssertTrue(
            reader.contains("case .scrollDown:") || reader.contains("defaultChord(for: .scrollDown)"),
            "↓ must be wired as scrollDown"
        )
        XCTAssertTrue(
            reader.contains("ReaderFeedScrollAnchor"),
            "feed ScrollView must register enclosing NSScrollView from inside content"
        )
        XCTAssertTrue(
            reader.contains("feedScrollView"),
            "↑/↓ must prefer the in-feed registered NSScrollView"
        )
        XCTAssertTrue(
            reader.contains("freeKeyboardScroll"),
            "↑/↓ must detach scrollPosition pin without clearing the segment idx"
        )
        XCTAssertTrue(
            reader.contains("performReaderKeyboardScroll")
                || reader.contains("performKeyboardScroll"),
            "scroll shortcuts must invoke continuous reading scroll"
        )
        // handleShortcut must not no-op scroll actions
        XCTAssertFalse(
            reader.contains(
                "case .globalSearch, .importBooks, .scrollUp, .scrollDown, .pageUp, .pageDown, .dismissOverlay:\n            break"
            ),
            "scrollUp/Down must not be a no-op in handleShortcut"
        )
    }
}

final class SegmentTurnNavigationTests: XCTestCase {
    func testMiddleGoesPrevAndNext() {
        XCTAssertEqual(
            SegmentTurnNavigation.targetIdx(current: 2, delta: -1, sortedIdxs: [0, 2, 5]),
            0
        )
        XCTAssertEqual(
            SegmentTurnNavigation.targetIdx(current: 2, delta: 1, sortedIdxs: [0, 2, 5]),
            5
        )
    }

    func testFirstHasNoPrev() {
        XCTAssertNil(
            SegmentTurnNavigation.targetIdx(current: 0, delta: -1, sortedIdxs: [0, 2, 5])
        )
    }

    func testLastHasNoNext() {
        XCTAssertNil(
            SegmentTurnNavigation.targetIdx(current: 5, delta: 1, sortedIdxs: [0, 2, 5])
        )
    }

    func testEndOfBookNoticeOnlyOnNextFromLast() {
        XCTAssertEqual(
            SegmentTurnNavigation.endOfBookNotice(current: 5, delta: 1, sortedIdxs: [0, 2, 5]),
            SegmentTurnNavigation.finishedBookNotice
        )
        XCTAssertNil(
            SegmentTurnNavigation.endOfBookNotice(current: 5, delta: -1, sortedIdxs: [0, 2, 5])
        )
        XCTAssertNil(
            SegmentTurnNavigation.endOfBookNotice(current: 2, delta: 1, sortedIdxs: [0, 2, 5])
        )
        XCTAssertNil(
            SegmentTurnNavigation.endOfBookNotice(current: 0, delta: 1, sortedIdxs: [])
        )
    }

    func testEmptyAndMissingCurrentReturnNil() {
        XCTAssertNil(SegmentTurnNavigation.targetIdx(current: 0, delta: 1, sortedIdxs: []))
        XCTAssertNil(
            SegmentTurnNavigation.targetIdx(current: 9, delta: 1, sortedIdxs: [0, 2, 5])
        )
    }
}

final class SegmentTurnKeyPolicyTests: XCTestCase {
    func testUnshiftedArrowsTurnEveryPress() {
        XCTAssertEqual(
            SegmentTurnKeyPolicy.delta(
                keyCode: SegmentTurnKeyPolicy.leftArrowKeyCode,
                characters: "",
                shift: false,
                isRepeat: false
            ),
            -1
        )
        XCTAssertEqual(
            SegmentTurnKeyPolicy.delta(
                keyCode: SegmentTurnKeyPolicy.rightArrowKeyCode,
                characters: "",
                shift: false,
                isRepeat: false
            ),
            1
        )
    }

    func testShiftAndRepeatDoNotTurn() {
        XCTAssertNil(
            SegmentTurnKeyPolicy.delta(
                keyCode: SegmentTurnKeyPolicy.leftArrowKeyCode,
                characters: "",
                shift: true,
                isRepeat: false
            )
        )
        XCTAssertNil(
            SegmentTurnKeyPolicy.delta(
                keyCode: SegmentTurnKeyPolicy.rightArrowKeyCode,
                characters: "",
                shift: false,
                isRepeat: true
            )
        )
    }

    func testArrowFunctionKeyUnicodeFallback() {
        let leftUnicode = String(UnicodeScalar(0xF702)!)
        let rightUnicode = String(UnicodeScalar(0xF703)!)
        XCTAssertEqual(
            SegmentTurnKeyPolicy.delta(
                keyCode: 0,
                characters: leftUnicode,
                shift: false,
                isRepeat: false
            ),
            -1
        )
        XCTAssertEqual(
            SegmentTurnKeyPolicy.delta(
                keyCode: 0,
                characters: rightUnicode,
                shift: false,
                isRepeat: false
            ),
            1
        )
    }

    func testBracketsNoLongerTurn() {
        XCTAssertNil(
            SegmentTurnKeyPolicy.delta(
                keyCode: 33,
                characters: "[",
                shift: false,
                isRepeat: false
            )
        )
        XCTAssertNil(
            SegmentTurnKeyPolicy.delta(
                keyCode: 30,
                characters: "]",
                shift: false,
                isRepeat: false
            )
        )
        XCTAssertNil(
            SegmentTurnKeyPolicy.delta(
                keyCode: 0,
                characters: "【",
                shift: false,
                isRepeat: false
            )
        )
    }

    func testReaderTurnsSegmentsFromKeyMonitorNotFocusState() throws {
        let macosRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let reader = try String(
            contentsOf: macosRoot.appendingPathComponent("Lumina/Features/Reader/ReaderView.swift"),
            encoding: .utf8
        )
        XCTAssertFalse(
            reader.contains(".onKeyPress(.leftArrow)") || reader.contains(".onKeyPress(.rightArrow)"),
            "character onKeyPress dies after selectable body text steals first responder"
        )
        XCTAssertTrue(
            reader.contains("SegmentTurnKeyPolicy.delta"),
            "hardware ← → must be handled in the existing keyDown monitor so every press turns"
        )
        XCTAssertTrue(
            reader.contains("onTurnSegment"),
            "the key monitor must call back into navigateSegment"
        )
        XCTAssertTrue(
            reader.contains("LuminaSelectableTextView { return false }"),
            "selectable body text must not be treated as an editor or ← → would be ignored"
        )
    }
}

final class LuminaTextLayoutSizingTests: XCTestCase {
    func testLayoutGenerationBumpAdvancesToken() {
        let before = LuminaTextLayoutGeneration.current
        LuminaTextLayoutGeneration.bump()
        XCTAssertNotEqual(before, LuminaTextLayoutGeneration.current)
    }

    func testNarrowWidthDoesNotEnsureLayout() {
        XCTAssertFalse(LuminaTextLayoutSizing.shouldEnsureLayout(containerWidth: 0))
        XCTAssertFalse(LuminaTextLayoutSizing.shouldEnsureLayout(containerWidth: 7))
        XCTAssertTrue(LuminaTextLayoutSizing.shouldEnsureLayout(containerWidth: 8))
        XCTAssertNil(LuminaTextLayoutSizing.layoutWidth(for: 0))
        XCTAssertEqual(LuminaTextLayoutSizing.layoutWidth(for: 640), 640)
    }

    func testNarrowWidthUsesPlaceholderHeightNotGlyphCount() {
        XCTAssertEqual(
            LuminaTextLayoutSizing.intrinsicHeight(usedRectHeight: 12_000, containerWidth: 0),
            LuminaTextLayoutSizing.placeholderHeight
        )
        XCTAssertEqual(
            LuminaTextLayoutSizing.intrinsicHeight(usedRectHeight: 120.2, containerWidth: 400),
            121
        )
    }

    func testWidthDidChangeIgnoresSubPointJitter() {
        XCTAssertFalse(LuminaTextLayoutSizing.widthDidChange(from: 400, to: 400.2))
        XCTAssertTrue(LuminaTextLayoutSizing.widthDidChange(from: 400, to: 401))
    }

    func testContainerLayoutDoesNotUnconditionallyInvalidate() throws {
        let macosRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(
            contentsOf: macosRoot.appendingPathComponent(
                "Lumina/Features/Shared/SelectableTextView.swift"
            ),
            encoding: .utf8
        )
        guard let start = source.range(of: "final class IntrinsicSizingTextContainer"),
              let layoutRange = source.range(of: "override func layout()", range: start.lowerBound..<source.endIndex)
        else {
            return XCTFail("could not isolate IntrinsicSizingTextContainer.layout()")
        }
        let layout = String(source[layoutRange.lowerBound...])
            .components(separatedBy: "override var intrinsicContentSize").first ?? ""
        XCTAssertTrue(layout.contains("widthDidChange"))
        XCTAssertTrue(layout.contains("invalidate: widthChanged"))
        XCTAssertFalse(
            layout.contains("invalidate: true"),
            "layout() must not invalidate CJK intrinsic height unless width actually changed"
        )
    }

    func testViewDidMoveToWindowDoesNotUnconditionallyInvalidate() throws {
        let macosRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(
            contentsOf: macosRoot.appendingPathComponent(
                "Lumina/Features/Shared/SelectableTextView.swift"
            ),
            encoding: .utf8
        )
        guard let start = source.range(of: "override func viewDidMoveToWindow()"),
              let end = source.range(
                of: "private var currentSelectedText",
                range: start.lowerBound..<source.endIndex
              )
        else {
            return XCTFail("missing viewDidMoveToWindow")
        }
        let body = String(source[start.lowerBound..<end.lowerBound])
        XCTAssertTrue(body.contains("widthDidChange"))
        XCTAssertTrue(body.contains("invalidate: widthChanged"))
        XCTAssertFalse(
            body.contains("invalidate: true"),
            "fullscreen space switch must not force full CJK ensureLayout"
        )
    }

    func testWidthSettleDebouncesSubsequentInvalidation() {
        XCTAssertTrue(
            LuminaTextLayoutSizing.shouldInvalidateIntrinsicsImmediately(isFirstLayout: true)
        )
        XCTAssertFalse(
            LuminaTextLayoutSizing.shouldInvalidateIntrinsicsImmediately(isFirstLayout: false)
        )
        XCTAssertGreaterThan(LuminaTextLayoutSizing.widthSettleNanoseconds, 0)
        XCTAssertGreaterThan(LuminaTextLayoutSizing.widthSettleSeconds, 0)
    }

    func testReaderFeedDoesNotAnimateContentMode() throws {
        let macosRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let reader = try String(
            contentsOf: macosRoot.appendingPathComponent("Lumina/Features/Reader/ReaderView.swift"),
            encoding: .utf8
        )
        XCTAssertFalse(
            reader.contains(".animation(.easeOut(duration: 0.2), value: contentMode)"),
            "feed-wide contentMode animation freezes search→original and mode toggles"
        )
        XCTAssertTrue(reader.contains("if evicted"))
        XCTAssertTrue(reader.contains("suppressContentModeSourcePrefetch"))
        XCTAssertTrue(reader.contains("scheduleSettledViewportHeight"))
        XCTAssertTrue(
            reader.contains("LuminaLayoutPerf.noteViewportSettle"),
            "viewport settle must emit layout diagnostics for fullscreen freezes"
        )
        XCTAssertTrue(reader.contains("LuminaLayoutPerf.trace(.viewportSettle)"))
    }

    func testLayoutPerfInstrumentationIsPresentAndSideEffectFree() throws {
        let macosRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let perf = try String(
            contentsOf: macosRoot.appendingPathComponent(
                "Lumina/Features/Shared/LuminaLayoutPerf.swift"
            ),
            encoding: .utf8
        )
        let textView = try String(
            contentsOf: macosRoot.appendingPathComponent(
                "Lumina/Features/Shared/SelectableTextView.swift"
            ),
            encoding: .utf8
        )
        let app = try String(
            contentsOf: macosRoot.appendingPathComponent("Lumina/LuminaApp.swift"),
            encoding: .utf8
        )

        XCTAssertTrue(perf.contains("subsystem: \"app.lumina\""))
        XCTAssertTrue(perf.contains("category: \"layout\""))
        XCTAssertTrue(perf.contains("willEnterFullScreenNotification"))
        XCTAssertTrue(perf.contains("didEnterFullScreenNotification"))
        XCTAssertTrue(perf.contains("willExitFullScreenNotification"))
        XCTAssertTrue(perf.contains("didExitFullScreenNotification"))
        XCTAssertFalse(
            perf.contains("didResizeNotification"),
            "didResize would spam main-thread logs during fullscreen animation"
        )
        XCTAssertFalse(
            perf.contains("invalidateIntrinsicContentSize"),
            "layout perf must not trigger layout itself"
        )
        XCTAssertFalse(
            perf.contains("DispatchQueue.global"),
            "layout perf must stay MainActor-only (no cross-thread sync)"
        )
        XCTAssertFalse(
            perf.contains("FileManager") || perf.contains("write(to:"),
            "layout perf must not do file I/O on the ensureLayout path"
        )
        XCTAssertTrue(perf.contains("mainStall"))
        XCTAssertTrue(perf.contains("unaccounted_ms"))
        XCTAssertTrue(perf.contains("CFRunLoopObserverCreateWithHandler"))
        XCTAssertTrue(perf.contains("readerSegmentBlock"))
        XCTAssertTrue(perf.contains("readerFeedLayout"))
        XCTAssertTrue(perf.contains("LuminaReaderLayoutProbe"))
        XCTAssertTrue(perf.contains("seg_block="))
        XCTAssertGreaterThan(LuminaLayoutPerf.ensureInfoThresholdMs, 0)
        XCTAssertGreaterThan(
            LuminaLayoutPerf.ensureErrorThresholdMs,
            LuminaLayoutPerf.ensureInfoThresholdMs
        )
        XCTAssertGreaterThan(LuminaLayoutPerf.maxEnsureDetailLogsPerSession, 0)
        XCTAssertGreaterThan(LuminaLayoutPerf.stallThresholdMs, 0)

        XCTAssertTrue(textView.contains("LuminaLayoutPerf.traceEnsureLayout"))
        XCTAssertTrue(textView.contains("LuminaLayoutPerf.noteWidthSettle"))
        XCTAssertTrue(textView.contains("LuminaLayoutPerf.noteViewDidMoveToWindow"))
        XCTAssertTrue(textView.contains("LuminaLayoutPerf.trace(.makeNSView)"))
        XCTAssertTrue(textView.contains("LuminaLayoutPerf.trace(.setFrameSize)"))
        XCTAssertTrue(textView.contains("LuminaLayoutPerf.trace(.viewDidMove)"))
        XCTAssertTrue(app.contains("LuminaLayoutPerf.installWindowObserversIfNeeded"))

        let reader = try String(
            contentsOf: macosRoot.appendingPathComponent("Lumina/Features/Reader/ReaderView.swift"),
            encoding: .utf8
        )
        let segmentBlock = try String(
            contentsOf: macosRoot.appendingPathComponent(
                "Lumina/Features/Reader/SegmentReadingBlock.swift"
            ),
            encoding: .utf8
        )
        XCTAssertTrue(reader.contains("LuminaReaderLayoutProbe"))
        XCTAssertTrue(reader.contains("LuminaLayoutPerf.noteReaderSegmentBlock"))
        XCTAssertTrue(reader.contains("LuminaLayoutPerf.trace(.readerPreference)"))
        XCTAssertTrue(segmentBlock.contains("LuminaLayoutPerf.noteReaderSegmentBody"))
    }
}

final class SegmentSummaryPlaceholderHeightTests: XCTestCase {
    func testReserved_usesFloorWhenCharCountMissing() {
        XCTAssertEqual(SegmentSummaryPlaceholderHeight.reserved(charCount: nil), 200)
        XCTAssertEqual(SegmentSummaryPlaceholderHeight.reserved(charCount: 0), 200)
        XCTAssertEqual(SegmentSummaryPlaceholderHeight.reserved(charCount: 100), 200)
    }

    func testReserved_scalesThenCaps() {
        XCTAssertEqual(SegmentSummaryPlaceholderHeight.reserved(charCount: 1_200), 200)
        XCTAssertEqual(SegmentSummaryPlaceholderHeight.reserved(charCount: 2_400), 400)
        XCTAssertEqual(SegmentSummaryPlaceholderHeight.reserved(charCount: 10_000), 600)
    }

    func testLoadingAndRunningShareReservedHeight() {
        let count = 3_000
        let reserved = SegmentSummaryPlaceholderHeight.reserved(charCount: count)
        XCTAssertEqual(reserved, 500)
        XCTAssertGreaterThan(reserved, 1, "running must not collapse to EmptyView height")
    }

    func testSegmentBlock_runningUsesReservedSkeletonNotEmptyView() throws {
        let macosRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(
            contentsOf: macosRoot.appendingPathComponent(
                "Lumina/Features/Reader/SegmentReadingBlock.swift"
            ),
            encoding: .utf8
        )
        XCTAssertTrue(source.contains("SegmentSummaryPlaceholderHeight.reserved"))
        XCTAssertTrue(source.contains("isSummaryLoading || segment.summary_status == \"running\""))
        XCTAssertFalse(
            source.contains("case \"running\":"),
            "running must share the loading skeleton, not a collapsing placeholder branch"
        )
        XCTAssertFalse(source.contains("EmptyView()"))
        XCTAssertTrue(source.contains("progressLabel("))
        XCTAssertTrue(source.contains(".minimumScaleFactor(0.8)"))
    }
}

final class IntroReadingPositionTests: XCTestCase {
    func testOpeningStartsWithIntroAndPreservesExplicitOrSavedBodyPosition() {
        XCTAssertEqual(BookReadingItem.openingIndex(saved: 0, hasLocalProgress: false, explicit: nil), -1)
        XCTAssertEqual(BookReadingItem.openingIndex(saved: -1, hasLocalProgress: true, explicit: nil), -1)
        XCTAssertEqual(BookReadingItem.openingIndex(saved: 0, hasLocalProgress: true, explicit: nil), 0)
        XCTAssertEqual(BookReadingItem.openingIndex(saved: 12, hasLocalProgress: false, explicit: nil), 12)
        XCTAssertEqual(BookReadingItem.openingIndex(saved: -1, hasLocalProgress: true, explicit: 7), 7)
    }

    func testIntroProgressHasItsOwnRestoreAndStatus() {
        XCTAssertEqual(ReadingProgress.restoreIndex(serverIndex: 8, localIndex: -1,
            localSegmentCount: 10, currentSegmentCount: 10), -1)
        XCTAssertEqual(ReadingProgress.restoreIndex(serverIndex: -1, localIndex: nil,
            localSegmentCount: nil, currentSegmentCount: 10), -1)
        XCTAssertEqual(ReadingProgress.statusLabel(opened: true, index: -1, segmentCount: 10), "在读 · AI 导读")
        XCTAssertEqual(ReadingProgress.percent(index: -1, count: 10), 0)
        XCTAssertFalse(ReadingProgress.isFinished(index: -1, count: 10))
    }

    func testTurnNavigationCrossesIntroBodyBoundary() {
        XCTAssertEqual(SegmentTurnNavigation.targetIdx(current: -1, delta: 1, sortedIdxs: [-1, 0, 1]), 0)
        XCTAssertEqual(SegmentTurnNavigation.targetIdx(current: 0, delta: -1, sortedIdxs: [-1, 0, 1]), -1)
        XCTAssertNil(SegmentTurnNavigation.targetIdx(current: -1, delta: -1, sortedIdxs: [-1, 0, 1]))
    }

    @MainActor
    func testIntroProgressPersistsWithoutBeingClampedToBody() {
        let bookId = "intro-progress-\(UUID().uuidString)"
        defer { ReadingProgressStore.shared.forget(bookId: bookId) }
        ReadingProgressStore.shared.record(bookId: bookId, index: -1, total: 10)
        XCTAssertEqual(ReaderPreferences.cachedProgress(for: bookId)?.index, -1)
        XCTAssertEqual(ReadingProgressStore.shared.resumeIndex(bookId: bookId, serverIndex: 0, segmentCount: 10), -1)
    }
}
