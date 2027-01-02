import SwiftUI
import AppKit
import UniformTypeIdentifiers

private enum ReaderOverlay: Equatable {
    case none, chat, notes
}

private enum ReaderChromeMode: Equatable {
    case hidden, revealed
}

enum ReaderChatScope: String, CaseIterable, Identifiable {
    case segment
    case book
    var id: String { rawValue }
}

struct ReaderView: View {
    let bookId: String
    var initialSegmentIndex: Int? = nil
    var opensForLookup = false
    var initialReadingPlace: ReadingPlace?
    @Binding var readerOverlayActive: Bool
    var onReturnToBookshelf: () -> Void = {}
    var onImport: () -> Void = {}
    var lookupRequest: ReaderLookupRequest?
    var readingOrigin: ReadingPlace?
    var onBeginLookup: (ReadingPlace) -> Void = { _ in }
    var onHandleLookup: (ReaderLookupRequest) -> Void = { _ in }
    var onFinishLookup: () -> Void = {}
    var onReturnToOtherBook: (ReadingPlace) -> Void = { _ in }
    var onConsumeEntry: () -> Void = {}
    var onUnavailableReturn: () -> Void = {}
    @EnvironmentObject private var core: CoreClient
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var tour: OnboardingTourController
    @Environment(\.scenePhase) private var scenePhase

    @ObservedObject var libraryViewModel: LibraryViewModel
    @StateObject private var viewModel = ReaderViewModel()
    @StateObject private var listenSession = ListenSession()

    init(
        bookId: String,
        initialSegmentIndex: Int? = nil,
        opensForLookup: Bool = false,
        initialReadingPlace: ReadingPlace? = nil,
        readerOverlayActive: Binding<Bool> = .constant(false),
        libraryViewModel: LibraryViewModel,
        onReturnToBookshelf: @escaping () -> Void = {},
        onImport: @escaping () -> Void = {},
        lookupRequest: ReaderLookupRequest? = nil,
        readingOrigin: ReadingPlace? = nil,
        onBeginLookup: @escaping (ReadingPlace) -> Void = { _ in },
        onHandleLookup: @escaping (ReaderLookupRequest) -> Void = { _ in },
        onFinishLookup: @escaping () -> Void = {},
        onReturnToOtherBook: @escaping (ReadingPlace) -> Void = { _ in },
        onConsumeEntry: @escaping () -> Void = {},
        onUnavailableReturn: @escaping () -> Void = {}
    ) {
        self.bookId = bookId
        self.initialSegmentIndex = initialSegmentIndex
        self.opensForLookup = opensForLookup
        self.initialReadingPlace = initialReadingPlace
        _readerOverlayActive = readerOverlayActive
        _libraryViewModel = ObservedObject(wrappedValue: libraryViewModel)
        self.onReturnToBookshelf = onReturnToBookshelf
        self.onImport = onImport
        self.lookupRequest = lookupRequest
        self.readingOrigin = readingOrigin
        self.onBeginLookup = onBeginLookup
        self.onHandleLookup = onHandleLookup
        self.onFinishLookup = onFinishLookup
        self.onReturnToOtherBook = onReturnToOtherBook
        self.onConsumeEntry = onConsumeEntry
        self.onUnavailableReturn = onUnavailableReturn
    }
    @State private var expandedSourceSegments: Set<Int> = []
    @State private var expandedSummarySegments: Set<Int> = []
    @State private var contentMode: ReaderContentMode = .summary
    /// The segment pinned to the top of the viewport. Single source of truth for
    /// reading progress while the seek gate is armed: SwiftUI writes it while
    /// scrolling; intentional jumps freeze commits until three further pins.
    /// Every segment jump assigns here before any explicit offset restoration.
    @State private var topSegmentIdx: Int?
    /// While true, `scrollPosition` does not force the pinned segment to `.top`,
    /// so ↑/↓ can pixel-scroll mid-segment; SwiftUI may still write the binding.
    @State private var freeKeyboardScroll = false
    @State private var readingViewport = ReadingViewport()
    @State private var pendingReadingReturn: ReadingPlace?
    @State private var originalSearchDeparture: ReadingPlace?
    @State private var readerGlobalFrame: CGRect = .null
    @State private var overlay: ReaderOverlay = .none
    @State private var overlayEngaged = false
    @State private var coverPage: ReaderCoverPage = .none
    @State private var chatInput = ""
    @State private var highlightSegment: Int?
    @State private var showExport = false
    @State private var exportIncludeNotes = false
    @State private var exportMode = MarkdownExportMode.full
    @State private var exportDocument = MarkdownExportDocument(text: "")
    @State private var showFileExporter = false
    @State private var exportDefaultFilename = "summary.md"
    @State private var exportFallbackBookTitle = ""
    @State private var shouldPresentFileExporter = false
    @State private var exportFeedback: ExportFeedback?
    @State private var notesRefreshToken = 0
    @State private var noteError: String?
    @State private var actionError: String?
    /// Transient “书籍已读完” after next-turn on the last segment. Generation refreshes the 2s timer.
    @State private var segmentEndNotice: String?
    @State private var segmentEndNoticeGeneration = 0
    @State private var showRegenerateConfirm = false
    @State private var showAdvancedStartConfirm = false
    @State private var regenerateSummaryTier: SummaryTier = .normal
    @State private var showResegmentSheet = false
    @State private var showBoundarySheet = false
    @State private var boundaryLeftIdx = 0
    @State private var resegmentTargetChars = 4000
    @State private var resegmentTier: SegmentTier = .normal
    @State private var isResegmentSubmitting = false
    @State private var chromeMode: ReaderChromeMode = .revealed
    @State private var showAppearancePopover = false
    @State private var showSummarizePopover = false
    @State private var showSegmentPopover = false
    @State private var summarizeActionInFlight = false
    @State private var originalSearchQuery = ""
    @State private var originalSearchExpanded = false
    @State private var originalSearchPhase: OriginalSearchPhase = .list
    @State private var originalSearchHits: [OriginalSearchHit] = []
    @State private var originalSearchIndex = 0
    @State private var originalSearching = false
    @State private var originalSearchTruncated = false
    @State private var originalSearchLastQuery = ""
    @State private var originalSearchTask: Task<Void, Never>?
    @State private var originalSearchLocateTask: Task<Void, Never>?
    /// Search locate flips to original; skip the onChange radius-5 fan-out
    /// (target is fetched in locate; neighbours via debounced visible prefetch).
    @State private var suppressContentModeSourcePrefetch = false
    /// While set, only this segment may fetch original (search far-jumps).
    @State private var originalSearchSeekTarget: Int? = nil
    @State private var originalSearchSeekReleaseTask: Task<Void, Never>?
    @State private var settledReaderViewportHeight: CGFloat = 0
    @State private var viewportHeightSettleTask: Task<Void, Never>?
    /// System fullscreen will/did: thin feed slice so 万段 ForEach does not freeze.
    @State private var fullscreenFeedGated = false
    @State private var fullscreenFeedPin: Int? = nil
    @State private var fullscreenFeedReleaseTask: Task<Void, Never>?
    @FocusState private var chatFocused: Bool
    @FocusState private var readerContentFocused: Bool
    @FocusState private var originalSearchFocused: Bool

    private let notesWidth: CGFloat = 220
    private let chatHeight: CGFloat = 300
    private let segmentSwitchDuration: TimeInterval = 0.05
    private let segmentFeedGap: CGFloat = 0

    /// Chat / notes / catalog sit above the function bar and the listen mini-bar.
    private var overlayBottomPadding: CGFloat {
        ReaderBottomStackPolicy.overlayBottomPadding(
            listenActive: listenSession.isActive,
            listenHasNotice: listenSession.skipNotice != nil || listenSession.statusMessage != nil
        )
    }

    private var barsVisible: Bool {
        viewModel.bookStatus == "processing"
            || chromeMode == .revealed
            || overlay != .none
            || coverPage != .none
            || (originalSearchExpanded && originalSearchPhase == .reading)
    }

    private var librarySummarizeOverviewActive: Bool {
        guard let overview = libraryViewModel.summarizeOverview else { return false }
        return SummarizeActivityChip.shouldShow(activeCount: overview.activeCount)
    }

    private var shouldShowContentSummaryProgress: Bool {
        ReaderSummaryProgressPolicy.shouldShowContentBanner(
            readyCount: viewModel.summaryReadyCount,
            totalCount: viewModel.summaryTotalCount,
            segmentListVisible: coverPage.showsSegments
        )
    }

    private var shouldReserveContentSummaryProgressInset: Bool {
        ReaderSummaryProgressPolicy.shouldReserveContentBannerInset(
            readyCount: viewModel.summaryReadyCount,
            totalCount: viewModel.summaryTotalCount
        )
    }

    private var readerKeyboardScrollEnabled: Bool {
        overlay == .none
            && !chatFocused
            && !showBoundarySheet
            && !showExport
            && !showResegmentSheet
            && !showRegenerateConfirm
            && !showAdvancedStartConfirm
            && !showSummarizePopover
            && !showSegmentPopover
            && !originalSearchFocused
    }

    private var regenerateConfirmMessage: String {
        let count = viewModel.segments.count
        let tier = regenerateSummaryTier.label
        return "将用「\(tier)」重新生成全书 \(count) 个段的摘要。已有摘要会被全部覆盖，会消耗大量计算和 API 资源，且无法撤销。若只想用该档位补齐未摘要段落，请改用「开始摘要」。"
    }

    private var boundarySheet: some View {
        SegmentBoundarySheet(
            bookId: bookId,
            leftIdx: boundaryLeftIdx,
            core: core,
            onApplied: { result, leftText, rightText in
                viewModel.applyBoundaryMove(
                    result: result,
                    leftText: leftText,
                    rightText: rightText
                )
                showBoundarySheet = false
            },
            onCancel: { showBoundarySheet = false }
        )
    }

    var body: some View {
        readerLayout
            .toolbar(removing: .sidebarToggle)
            .confirmationDialog(
                "全书重新摘要",
                isPresented: $showRegenerateConfirm,
                titleVisibility: .visible
            ) {
                Button("确认覆盖全书", role: .destructive) {
                    Task {
                        do {
                            try await viewModel.regenerateAllSummaries(
                                core: core, summaryTier: regenerateSummaryTier
                            )
                        }
                        catch { actionError = error.localizedDescription }
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text(regenerateConfirmMessage)
            }
            .confirmationDialog(
                "高级摘要",
                isPresented: $showAdvancedStartConfirm,
                titleVisibility: .visible
            ) {
                Button("开始高级摘要") {
                    startReaderSummarize(.advanced)
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将用高级模型补齐尚未摘要的段落，消耗更多计算与 API。已有摘要不会被覆盖。")
            }
            .sheet(isPresented: $showResegmentSheet) {
                ResegmentBookSheet(
                    bookTitle: viewModel.exportBookTitle,
                    targetChars: $resegmentTargetChars,
                    segmentTier: $resegmentTier,
                    isPresented: $showResegmentSheet,
                    isSubmitting: isResegmentSubmitting,
                    onSubmit: submitResegment
                )
            }
            .sheet(isPresented: $showBoundarySheet) {
                boundarySheet
            }
            .sheet(isPresented: $showExport, onDismiss: presentFileExporterIfNeeded) {
                ExportSheet(
                    isPresented: $showExport,
                    includeNotes: $exportIncludeNotes,
                    mode: $exportMode,
                    summaryReadyCount: viewModel.summaryReadyCount,
                    introReady: viewModel.bookIntro?.status == "ready",
                    summaryTotalCount: viewModel.summaryTotalCount,
                    onFetchMarkdown: {
                        try await viewModel.fetchExportMarkdown(
                            core: core,
                            includeNotes: exportIncludeNotes,
                            mode: exportMode
                        )
                    },
                    onMarkdownReady: { markdown in
                        exportDocument = MarkdownExportDocument(text: markdown)
                        exportDefaultFilename = BookMarkdownExporter.defaultFilename(
                            for: viewModel.exportBookTitle,
                            mode: exportMode
                        )
                        exportFallbackBookTitle = viewModel.exportBookTitle
                        shouldPresentFileExporter = true
                        showExport = false
                    },
                    onError: { actionError = $0 }
                )
            }
            .fileExporter(
                isPresented: $showFileExporter,
                document: exportDocument,
                contentType: .plainText,
                defaultFilename: exportDefaultFilename
            ) { result in
                handleFileExportCompletion(result)
            }
            .exportFeedbackAlert($exportFeedback)
            .alert("笔记错误", isPresented: noteErrorPresented) {
                Button("好") { noteError = nil }
            } message: {
                Text(noteError ?? "")
            }
            .alert("操作失败", isPresented: actionErrorPresented) {
                Button("好") { actionError = nil }
            } message: {
                Text(actionError ?? "")
            }
    }

    private func presentFileExporterIfNeeded() {
        guard shouldPresentFileExporter else { return }
        shouldPresentFileExporter = false
        showFileExporter = true
    }

    private func prepareResegment() {
        resegmentTargetChars = ResegmentTarget.normalized(
            currentTarget: viewModel.chunkTargetChars,
            totalChars: viewModel.totalCharCount,
            segmentCount: viewModel.segments.count,
            suggestedTarget: viewModel.suggestedChunkTarget
        )
        resegmentTier = .normal
        showResegmentSheet = true
    }

    private func openBoundaryEditor(at idx: Int? = nil) {
        let resolved = idx ?? viewModel.selectedIdx ?? 0
        let lastIdx = max(0, viewModel.segments.count - 2)
        boundaryLeftIdx = min(max(0, resolved), lastIdx)
        showBoundarySheet = true
    }

    private func submitResegment() {
        guard !isResegmentSubmitting else { return }
        isResegmentSubmitting = true
        Task {
            do {
                try await viewModel.resegmentBook(
                    core: core,
                    chunkTargetChars: resegmentTargetChars,
                    segmentTier: resegmentTier
                )
                showResegmentSheet = false
                closeOverlay()
            } catch {
                actionError = error.localizedDescription
            }
            isResegmentSubmitting = false
        }
    }

    @MainActor
    private func handleFileExportCompletion(_ result: Result<URL, Error>) {
        let markdown = exportDocument.text
        let bookTitle = exportFallbackBookTitle
        exportDocument = MarkdownExportDocument(text: "")
        exportFallbackBookTitle = ""

        switch result {
        case .success:
            exportFeedback = BookMarkdownExporter.feedback(from: result)
        case .failure(let error) where BookMarkdownExporter.isUserCancellation(error):
            exportFeedback = .cancelled
        case .failure:
            exportFeedback = BookMarkdownExporter.presentSavePanelFallback(
                markdown: markdown,
                bookTitle: bookTitle,
                mode: exportMode
            )
        }
    }

    private var noteErrorPresented: Binding<Bool> {
        Binding(
            get: { noteError != nil },
            set: { if !$0 { noteError = nil } }
        )
    }

    private var actionErrorPresented: Binding<Bool> {
        Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } }
        )
    }

    private func startReaderSummarize(_ tier: SummaryTier) {
        Task {
            do {
                try await viewModel.startSummarize(core: core, summaryTier: tier)
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    /// Floating reader chrome — zero layout footprint. The window toolbar row
    /// used to carry these controls, and adding/removing it resized the content
    /// area, so every chrome toggle slid the reading surface. An overlay can
    /// never move a single line of text.
    ///
    /// Use a `VStack` + non-hittable `Spacer`, not `Color.clear.allowsHitTesting(false)
    /// .overlay { bar }`: the latter can mark the bar itself non-hittable, so
    /// top-of-window clicks fall through or die in the titlebar drag strip.
    private var readerChromeBarOverlay: some View {
        VStack(spacing: 0) {
            readerChromeBar
            Spacer(minLength: 0)
                .allowsHitTesting(false)
        }
    }

    private var listenStartIdx: Int {
        topSegmentIdx ?? viewModel.selectedIdx ?? 0
    }

    private var listenTargetShowsOriginal: Bool {
        ListenChromePolicy.isShowingOriginal(
            contentMode: contentMode,
            sourceExpanded: expandedSourceSegments.contains(listenStartIdx),
            summaryExpanded: expandedSummarySegments.contains(listenStartIdx)
        )
    }

    @ViewBuilder
    private var listenChromeControl: some View {
        if listenTargetShowsOriginal {
            Button {
                startListening(.original)
            } label: {
                Image(
                    systemName: listenSession.isActive && listenSession.mode == .original
                        ? "speaker.wave.2.fill"
                        : "speaker.wave.2"
                )
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .readerChromeIconAction()
            .help("听原文")
            .accessibilityLabel("听原文")
            .accessibilityIdentifier("lumina.reader.listen")
        } else {
            ReaderChromeIconChevronSplit(
                systemImage: listenSession.isActive && listenSession.mode.isSummaryLayer
                    ? "speaker.wave.2.fill"
                    : "speaker.wave.2",
                primaryHelp: "听简要摘要",
                chevronHelp: "选择听简要摘要或听完整摘要",
                primaryAccessibilityLabel: "听简要摘要",
                chevronAccessibilityLabel: "听摘要选项",
                accessibilityIdentifier: "lumina.reader.listen"
            ) {
                startListening(.summary)
            } menu: {
                Button("听简要摘要") { startListening(.summary) }
                Button("听完整摘要") { startListening(.detailed) }
            }
        }
    }

    @ViewBuilder
    private var originalSearchChromeControl: some View {
        if originalSearchExpanded {
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(LuminaTheme.textSecondary)
                TextField("搜索原文", text: $originalSearchQuery)
                    .textFieldStyle(.plain)
                    .font(ReaderChromeBarMetrics.labelFont)
                    .frame(width: 148)
                    .focused($originalSearchFocused)
                    .onSubmit { submitOriginalSearch() }
                    .accessibilityIdentifier("lumina.reader.originalSearch.field")
                if originalSearching {
                    ProgressView().controlSize(.mini)
                } else if !originalSearchStatusText.isEmpty {
                    Text(originalSearchStatusText)
                        .font(.caption2)
                        .foregroundStyle(LuminaTheme.textSecondary)
                        .monospacedDigit()
                }
                Button {
                    closeOriginalSearch()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain)
                .help("关闭搜索")
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(LuminaTheme.surface.opacity(0.7))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .accessibilityIdentifier("lumina.reader.originalSearch")
        } else {
            Button {
                openOriginalSearch()
            } label: {
                Label("搜索原文", systemImage: "magnifyingglass")
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
            }
            .labelStyle(.iconOnly)
            .readerChromeIconAction()
            .help("搜索原文（\(ShortcutStore.shared.display(for: .originalSearch))）")
            .accessibilityIdentifier("lumina.reader.originalSearch")
        }
    }

    private var originalSearchStatusText: String {
        if originalSearchLastQuery.isEmpty { return "" }
        if originalSearchPhase == .list {
            return OriginalSearchHighlight.listStatusLabel(
                count: originalSearchHits.count,
                truncated: originalSearchTruncated
            )
        }
        return OriginalSearchHighlight.statusLabel(
            index: originalSearchIndex,
            count: originalSearchHits.count,
            truncated: originalSearchTruncated
        )
    }

    /// Single-segment feed while reading a selected hit (avoids far catalog jumps).
    private var originalSearchFocusSegment: SegmentRow? {
        guard OriginalSearchHighlight.usesFocusFeed(
            expanded: originalSearchExpanded,
            hitCount: originalSearchHits.count,
            phase: originalSearchPhase
        ),
        originalSearchHits.indices.contains(originalSearchIndex)
        else { return nil }
        let idx = originalSearchHits[originalSearchIndex].segment_index
        return viewModel.segments.first(where: { $0.idx == idx })
    }

    private func startListening(_ mode: ListenMode) {
        listenSession.configure(
            bookId: bookId,
            segmentCount: viewModel.segments.count,
            firstIndex: BookReadingItem.introIndex,
            resolve: { [viewModel, core] idx, listenMode, chapterContext in
                await viewModel.listenScript(
                    idx: idx, mode: listenMode, core: core, chapterContext: chapterContext
                )
            },
            labelFor: { [viewModel] idx in
                if idx == BookReadingItem.introIndex { return "AI 导读" }
                if let seg = viewModel.segments.first(where: { $0.idx == idx }) {
                    return seg.label ?? seg.anchor_label ?? "段 \(idx + 1)"
                }
                return "段 \(idx + 1)"
            },
            chapterFor: { [viewModel] idx in
                viewModel.segments.first(where: { $0.idx == idx })?.chapter
            },
            makeEngine: {
                SystemNeuralEngine()
            }
        )
        listenSession.onHighlightSegment = { idx in
            highlightSegment = idx
            navigateToSegment(idx, suspendProgress: false)
        }
        listenSession.start(mode: mode, from: listenStartIdx)
    }

    private var readerChromeBar: some View {
        HStack(spacing: 8) {
            Button {
                Task {
                    await viewModel.flushProgressSave()
                    onReturnToBookshelf()
                }
            } label: {
                Label("返回", systemImage: "chevron.left")
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
            }
            .labelStyle(.iconOnly)
            .readerChromeIconAction()
            .help("返回书架")
            .accessibilityLabel("返回书架")

            Picker("阅读模式", selection: $contentMode) {
                ForEach(ReaderContentMode.allCases, id: \.self) { mode in
                    Text(mode.label)
                        .font(ReaderChromeBarMetrics.labelFont)
                        .tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: ReaderChromeBarMetrics.modePickerWidth)
            .help("切换摘要 / 原文阅读模式（\(ShortcutStore.shared.display(for: .toggleContentMode))）")
            .tourAnchor(.modePicker)

            listenChromeControl

            originalSearchChromeControl

            Spacer(minLength: 8)

            if !readerDisplayTitle.isEmpty {
                Button {
                    Task {
                        await viewModel.flushProgressSave()
                        onReturnToBookshelf()
                    }
                } label: {
                    Text(readerDisplayTitle)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: ReaderChromeBarMetrics.titleMaxWidth, alignment: .center)
                }
                .readerChromeTextAction()
                .layoutPriority(-1)
                .help(readerTitleHelp)
                .accessibilityLabel(readerDisplayTitle)
                .accessibilityHint("返回书架")
                .contextMenu {
                    if let original = readerOriginalTitle {
                        Button("复制原书名") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(original, forType: .string)
                        }
                    }
                }

                Spacer(minLength: 8)
            }

            if librarySummarizeOverviewActive {
                readerSummarizeActivityChip
            }

            Button {
                showSummarizePopover.toggle()
            } label: {
                Label("摘要", systemImage: "text.alignleft")
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
            }
            .labelStyle(.iconOnly)
            .readerChromeIconAction()
            .popover(isPresented: $showSummarizePopover, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    SummarizeChevronSplit(title: "开始摘要") {
                        showSummarizePopover = false
                        startReaderSummarize(.normal)
                    } advancedMenu: {
                        Button("高级摘要（仅未摘要）") {
                            showSummarizePopover = false
                            showAdvancedStartConfirm = true
                        }
                    }
                    SummarizeChevronSplit(title: "重新摘要整书") {
                        showSummarizePopover = false
                        regenerateSummaryTier = .normal
                        showRegenerateConfirm = true
                    } advancedMenu: {
                        Button("高级摘要（覆盖全书）") {
                            showSummarizePopover = false
                            regenerateSummaryTier = .advanced
                            showRegenerateConfirm = true
                        }
                    }
                    Button(viewModel.bookIntro?.status == "ready" ? "重新获取 AI 导读" : "获取 AI 导读") {
                        showSummarizePopover = false
                        Task {
                            do { try await viewModel.requestBookIntro(core: core) }
                            catch { actionError = error.localizedDescription }
                        }
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .disabled(viewModel.bookIntro?.status == "pending")
                    Button("停止摘要") {
                        showSummarizePopover = false
                        Task {
                            do { try await viewModel.stopSummarize(core: core) }
                            catch { actionError = error.localizedDescription }
                        }
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                }
                .padding(10)
            }
            .help("点「开始摘要」立即正常档；点旁边箭头才展开高级（悬停不弹出）；重新摘要整书都会再确认覆盖")
            .accessibilityLabel("摘要")
            .tourAnchor(.summarize)
            .disabled(!viewModel.canGenerateContent)
            Button {
                showSegmentPopover.toggle()
            } label: {
                Label("分段", systemImage: "rectangle.split.3x1")
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
            }
            .labelStyle(.iconOnly)
            .readerChromeIconAction()
            .popover(isPresented: $showSegmentPopover, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    Button("调整分段") {
                        showSegmentPopover = false
                        openBoundaryEditor()
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .disabled(viewModel.segments.count < 2)
                    Button("整书重新分段") {
                        showSegmentPopover = false
                        prepareResegment()
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                }
                .padding(10)
            }
            .help("点图标选择调整分段或整书重新分段")
            .accessibilityLabel("分段")
            .disabled(!viewModel.canGenerateContent)
            Button {
                exportIncludeNotes = false
                exportMode = .full
                showExport = true
            } label: {
                Label("导出", systemImage: "square.and.arrow.up")
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
            }
            .labelStyle(.iconOnly)
            .readerChromeIconAction()
            .help("导出 Markdown")
            .accessibilityLabel("导出")
            .disabled(viewModel.bookStatus == "processing")

            Button(action: onImport) {
                Label("导入", systemImage: "square.and.arrow.down")
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
            }
            .labelStyle(.iconOnly)
            .readerChromeIconAction()
            .foregroundStyle(LuminaTheme.accent)
            .help("导入书籍")
        }
        .font(ReaderChromeBarMetrics.labelFont)
        .foregroundStyle(LuminaTheme.textPrimary)
        .imageScale(.medium)
        .controlSize(ReaderChromeBarMetrics.controlSize)
        .padding(.horizontal, 12)
        .frame(height: ReaderChromeBarMetrics.height)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) { Divider() }
        // Disabled buttons are not hit-testable, so the bar must swallow the
        // clicks that fall between them instead of leaking them to the feed.
        .absorbsReaderChromeClicks()
    }

    private var currentShelfBook: BookSummary? {
        libraryViewModel.books.first { $0.id == bookId }
            ?? libraryViewModel.trashBooks.first { $0.id == bookId }
    }

    private var readerDisplayTitle: String { currentShelfBook?.primaryTitle ?? viewModel.displayBookTitle }

    private var readerOriginalTitle: String? { currentShelfBook?.original_title ?? viewModel.originalBookTitle }

    private var readerTitleHelp: String {
        if let original = readerOriginalTitle, original != readerDisplayTitle {
            return "\(readerDisplayTitle)\n\(original)\n点击返回书架"
        }
        return "\(readerDisplayTitle)\n点击返回书架"
    }

    private var readerBottomBarOverlay: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
                .allowsHitTesting(false)
            if originalSearchExpanded, originalSearchPhase == .reading {
                originalSearchReadingBottomBar
            } else {
                readerBottomBar
            }
        }
    }

    private var originalSearchReadingBottomBar: some View {
        HStack(spacing: 0) {
            Button {
                returnToOriginalSearchList()
            } label: {
                Text("返回搜索结果")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("返回搜索结果")
            .accessibilityIdentifier("lumina.reader.originalSearch.backToResults")
            Button {
                stepOriginalSearch(-1)
            } label: {
                Text("上一条")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(originalSearchHits.isEmpty)
            .help("上一条（\(ShortcutStore.shared.display(for: .searchPrev))）")
            .accessibilityIdentifier("lumina.reader.originalSearch.prev")
            Button {
                stepOriginalSearch(1)
            } label: {
                Text("下一条")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(originalSearchHits.isEmpty)
            .help("下一条（\(ShortcutStore.shared.display(for: .searchNext))）")
            .accessibilityIdentifier("lumina.reader.originalSearch.next")
        }
        .font(ReaderChromeBarMetrics.labelFont)
        .foregroundStyle(LuminaTheme.textPrimary)
        .frame(height: ReaderChromeBarMetrics.height)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) { Divider() }
        .absorbsReaderChromeClicks()
    }

    private var readerBottomBar: some View {
        HStack(spacing: 0) {
            readerBottomBarButton(
                title: "段列表",
                systemImage: "list.bullet.rectangle",
                isActive: coverPage.showsSegments
            ) {
                toggleCoverPage(.segments)
            }
            readerBottomBarButton(
                title: "深聊",
                systemImage: "bubble.left.and.bubble.right",
                isActive: overlay == .chat,
                disabled: viewModel.bookStatus == "processing"
            ) {
                toggleOverlay(.chat)
            }
            .tourAnchor(.chat)
            readerBottomBarButton(
                title: "笔记",
                systemImage: "note.text",
                isActive: overlay == .notes,
                disabled: viewModel.bookStatus == "processing"
            ) {
                toggleOverlay(.notes)
            }
            .tourAnchor(.notes)
            readerBottomBarButton(
                title: "显示",
                systemImage: "textformat.size",
                isActive: showAppearancePopover
            ) {
                showAppearancePopover = true
            }
            .popover(isPresented: $showAppearancePopover, arrowEdge: .top) {
                ReaderAppearancePanel(theme: theme)
            }
            .help("字号、行间距与纸色")
        }
        .font(ReaderChromeBarMetrics.labelFont)
        .imageScale(.medium)
        .controlSize(ReaderChromeBarMetrics.controlSize)
        .frame(height: ReaderChromeBarMetrics.height)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) { Divider() }
        .absorbsReaderChromeClicks()
    }

    private func readerBottomBarButton(
        title: String,
        systemImage: String,
        isActive: Bool,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .symbolVariant(isActive ? .fill : .none)
                .foregroundStyle(isActive ? LuminaTheme.accent : LuminaTheme.textPrimary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .labelStyle(.iconOnly)
        .help(title)
        .disabled(disabled)
        .readerChromeIconAction()
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    private var readerLayout: some View {
        readerLayoutSession(readerLayoutScroll(readerLayoutChromeControls(readerLayoutChrome)))
    }

    private var readerLayoutChrome: some View {
        readerLayoutStack
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeInOut(duration: 0.25), value: overlay)
            .animation(.easeInOut(duration: 0.25), value: chromeMode)
            .animation(.easeInOut(duration: 0.25), value: coverPage)
            .animation(.easeInOut(duration: 0.25), value: listenSession.isActive)
    }

    @ViewBuilder
    private var readerLayoutStack: some View {
        ZStack {
            segmentContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            readerDimOverlay
            readerNotesOverlay
            readerChatOverlay
            readerSegmentCoverOverlay
            readerProgressReturnOverlay
            readerChromeBarsOverlay
            readerListenMiniBarOverlay
            segmentEndNoticeOverlay
        }
    }

    @ViewBuilder
    private var segmentEndNoticeOverlay: some View {
        if segmentEndNotice != nil {
            VStack {
                Text(segmentEndNotice ?? "")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(theme.readerPaper.textPrimary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(theme.readerPaper.card, in: Capsule())
                    .padding(.top, ReaderChromeBarMetrics.height + 12)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
            .accessibilityIdentifier("lumina.reader.notice.bookFinished")
            .task(id: segmentEndNoticeGeneration) {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled else { return }
                segmentEndNotice = nil
            }
        }
    }

    @ViewBuilder
    private var readerDimOverlay: some View {
        if overlay != .none {
            Color.black.opacity(0.18)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { closeOverlay() }
                .transition(.opacity)
        }
    }

    @ViewBuilder
    private var readerNotesOverlay: some View {
        // Mount only while open. A closed-but-offset drawer still sits in
        // this ZStack's sizeThatFits tree and can peg the main thread.
        if overlay == .notes {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                notesDrawer
                    .padding(.top, ReaderChromeBarMetrics.height)
                    .padding(.bottom, overlayBottomPadding)
            }
            .transition(.move(edge: .trailing))
        }
    }

    @ViewBuilder
    private var readerChatOverlay: some View {
        if overlay == .chat {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                chatDrawer
            }
            .padding(.bottom, overlayBottomPadding)
            .transition(.move(edge: .bottom))
        }
    }

    @ViewBuilder
    private var readerSegmentCoverOverlay: some View {
        if coverPage == .segments {
            ReaderCoverPageShell {
                segmentCoverPanel
            }
            // Top chrome stays revealed while the catalog is open; without this
            // inset the cover header (导出 / 收起全部 / 多选) sits under the bar.
            .padding(.top, ReaderChromeBarMetrics.height)
            .padding(.bottom, overlayBottomPadding)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    @ViewBuilder
    private var readerProgressReturnOverlay: some View {
        // Above the segment cover so a catalog jump still shows the offer
        // while the cover is dismissing. Hugs banner height under the chrome
        // spacer; chrome is drawn after this so top-bar clicks stay live.
        if let savedIndex = readingOrigin?.index ?? viewModel.progressReturnOffer?.savedIndex {
            VStack(spacing: 0) {
                Color.clear
                    .frame(height: ReaderChromeBarMetrics.height)
                    .allowsHitTesting(false)
                ProgressReturnBanner(
                    savedIndex: savedIndex,
                    originIsOtherBook: readingOrigin.map { $0.bookID != bookId } ?? false,
                    showsReadingOrigin: readingOrigin != nil,
                    canStay: viewModel.progressPhase.recordsProgress && viewModel.selectedIdx != nil,
                    onReturn: { confirmProgressReturn() },
                    onStay: {
                        let idx = topSegmentIdx
                            ?? viewModel.selectedIdx
                            ?? savedIndex
                        onFinishLookup()
                        viewModel.dismissProgressReturnOffer(at: idx, core: core)
                    }
                )
                .readingColumn()
                .padding(.horizontal, LuminaTheme.summaryPadding)
                Spacer(minLength: 0)
                    .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private var readerChromeBarsOverlay: some View {
        if barsVisible {
            // Opacity only: `.move(edge:)` desyncs the hit-test frame from
            // the drawn bar, so the top of 分段 looks live but clicks miss.
            readerChromeBarOverlay
                .transition(.opacity)
        }
        if barsVisible {
            readerBottomBarOverlay
                .transition(.opacity)
        }
    }

    @ViewBuilder
    private var readerListenMiniBarOverlay: some View {
        if listenSession.isActive {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                    .allowsHitTesting(false)
                ListenMiniBar(session: listenSession) {
                    listenSession.stop()
                }
                .padding(
                    .bottom,
                    ReaderBottomStackPolicy.miniBarBottomPadding(barsVisible: barsVisible)
                )
            }
        }
    }

    private func readerLayoutChromeControls<Content: View>(_ content: Content) -> some View {
        content
            .onExitCommand { handleExitCommand() }
            .onChange(of: overlay) { _, newValue in
                chatFocused = newValue == .chat && overlayEngaged
                readerOverlayActive = newValue != .none
                if newValue != .none {
                    setChromeMode(.revealed)
                } else {
                    readerContentFocused = true
                    setChromeMode(.revealed)
                }
            }
            .onChange(of: coverPage) { _, newValue in
                if newValue != .none {
                    overlay = .none
                    overlayEngaged = false
                    showAppearancePopover = false
                    showSegmentPopover = false
                }
            }
            .onChange(of: chromeMode) { _, mode in
                if mode == .hidden {
                    showAppearancePopover = false
                    showSegmentPopover = false
                }
            }
            .onChange(of: overlayEngaged) { _, engaged in
                if engaged, overlay == .chat { chatFocused = true }
            }
            .onChange(of: viewModel.bookStatus) { _, status in
                if status == "processing" {
                    setChromeMode(.revealed)
                }
            }
            .onAppear {
                readerOverlayActive = overlay != .none
                revealChromeIfTouringReader()
                ShortcutKeyMonitor.isReaderActive = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .luminaReaderShortcutAction)) { note in
                guard let action = ShortcutActionUserInfo.action(from: note) else { return }
                handleShortcut(action)
            }
            .onReceive(NotificationCenter.default.publisher(for: .luminaFullscreenTransition)) { note in
                handleFullscreenFeedTransition(note)
            }
            .onChange(of: tour.step) { _, _ in
                revealChromeIfTouringReader()
            }
    }

    private func readerLayoutScroll<Content: View>(_ content: Content) -> some View {
        content
            .onChange(of: viewModel.selectedIdx) { _, idx in
                guard let idx else { return }
                viewModel.selectSegment(idx)
                // A selection that came from the pinned segment must not scroll back.
                guard !viewModel.consumeTopSegmentSelection(idx) else { return }
                jump(to: idx)
            }
            .onChange(of: topSegmentIdx) { _, idx in
                guard let idx else { return }
                if viewModel.progressPhase == .restoring {
                    // Correct a stray pin while the feed is still materializing.
                    if let target = viewModel.restoreTarget, target != idx {
                        topSegmentIdx = target
                    }
                    return
                }
                viewModel.noteTopSegment(idx)
                // Debounce: fast scroll / search-next must not fan out hydrate+source
                // on every pin tick (万段书会卡死 MainActor).
                // Search seek: far TOC hits (~300 segs apart) must not prefetch neighbours.
                if originalSearchSeekTarget != nil { return }
                if FullscreenFeedGate.shouldSuppressFeedChurn(gated: fullscreenFeedGated) {
                    return
                }
                viewModel.scheduleVisiblePrefetch(
                    around: idx,
                    core: core,
                    original: contentMode == .original,
                    radius: 3
                )
            }
            .onPreferenceChange(ReaderGlobalFrameKey.self) { frame in
                LuminaLayoutPerf.trace(.readerPreference) {
                    LuminaLayoutPerf.noteReaderPreference()
                    LuminaLayoutPerf.noteReaderContext(
                        segmentCount: viewModel.segments.count,
                        contentMode: contentMode == .original ? "original" : "summary"
                    )
                    readerGlobalFrame = frame
                    scheduleSettledViewportHeight(frame.height)
                }
            }
    }

    private func readerLayoutSession<Content: View>(_ content: Content) -> some View {
        content
            .onChange(of: contentMode) { _, mode in
                LuminaLayoutPerf.trace(.readerContentMode) {
                    LuminaLayoutPerf.noteReaderContentMode()
                    LuminaLayoutPerf.noteReaderContext(
                        segmentCount: viewModel.segments.count,
                        contentMode: mode == .original ? "original" : "summary"
                    )
                    if !originalSearchExpanded {
                        ReaderPreferences.setContentMode(mode, for: bookId)
                    }
                    viewModel.setContentMode(mode)
                    if mode == .original {
                        if suppressContentModeSourcePrefetch {
                            suppressContentModeSourcePrefetch = false
                        } else {
                            let idx = topSegmentIdx ?? viewModel.selectedIdx ?? viewModel.segments.first?.idx ?? 0
                            viewModel.prefetchSources(around: idx, core: core, radius: 5)
                        }
                    }
                }
            }
            .task(id: bookId) {
                listenSession.stop()
                overlay = .none
                overlayEngaged = false
                coverPage = .none
                chromeMode = .revealed
                expandedSourceSegments = []
                expandedSummarySegments = []
                resetOriginalSearch(clearQuery: true)
                contentMode = ReaderPreferences.contentMode(for: bookId)
                viewModel.setContentMode(contentMode)
                guard await loadReader() else { return }
                if let settings = try? await core.fetchSettings() {
                    ListenPreferences.syncFromSettings(settings.models.tts)
                }
            }
            .onChange(of: lookupRequest, initial: true) { _, request in
                guard let request else { return }
                handleLookup(request)
            }
            .task(id: pendingReadingReturn) {
                if let pendingReadingReturn {
                    await restoreReadingOffset(pendingReadingReturn)
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background {
                    Task { await viewModel.flushProgressSave() }
                }
            }
            .onDisappear {
                ShortcutKeyMonitor.isReaderActive = false
                listenSession.stop()
                LuminaSelectionActionPopover.dismiss()
                originalSearchTask?.cancel()
                originalSearchLocateTask?.cancel()
                originalSearchSeekReleaseTask?.cancel()
                viewportHeightSettleTask?.cancel()
                originalSearchSeekTarget = nil
                Task {
                    await viewModel.flushProgressSave()
                    NotificationCenter.default.post(name: .luminaLibraryRefresh, object: nil)
                    viewModel.cancelAllTasks()
                }
            }
    }

    @discardableResult
    private func loadReader() async -> Bool {
        topSegmentIdx = nil
        // Set the pin before publishing the segments to the feed.
        await viewModel.load(
            bookId: bookId,
            core: core,
            initialSegmentIndex: initialSegmentIndex,
            opensForLookup: opensForLookup ? true : nil,
            initialReadingPlace: initialReadingPlace,
            confirmsPrimaryReading: !tour.isActive
        ) { resumeIdx in
            topSegmentIdx = resumeIdx
        }
        guard !Task.isCancelled else { return false }
        if viewModel.returnBookIsUnavailable {
            onUnavailableReturn()
            return false
        }
        guard viewModel.loadError == nil else { return false }
        if let initialReadingPlace {
            restoreReadingPlace(initialReadingPlace, useOpeningPin: true)
        }
        if !viewModel.segments.isEmpty { onConsumeEntry() }
        readerContentFocused = true
        if let idx = viewModel.selectedIdx {
            if contentMode == .original { viewModel.prefetchSources(around: idx, core: core, radius: 5) }
            viewModel.prefetchSummaries(around: idx, core: core, radius: 5)
        }
        listenSession.updateSegmentCount(viewModel.segments.count)
        return true
    }

    // MARK: - Shortcuts

    private func handleShortcut(_ action: ShortcutAction) {
        switch action {
        case .toggleContentMode:
            setChromeMode(.revealed)
            toggleContentMode()
        case .toggleSegmentPanel:
            toggleCurrentSegmentPanel()
        case .originalSearch:
            openOriginalSearch()
        case .searchNext:
            guard originalSearchExpanded,
                  originalSearchPhase == .reading,
                  !originalSearchHits.isEmpty
            else { return }
            stepOriginalSearch(1)
        case .searchPrev:
            guard originalSearchExpanded,
                  originalSearchPhase == .reading,
                  !originalSearchHits.isEmpty
            else { return }
            stepOriginalSearch(-1)
        case .startSummarize:
            guard viewModel.canGenerateContent else { return }
            startReaderSummarize(.normal)
        case .stopSummarize:
            Task {
                do { try await viewModel.stopSummarize(core: core) }
                catch { actionError = error.localizedDescription }
            }
        case .openSummarizeMenu:
            guard viewModel.canGenerateContent else { return }
            setChromeMode(.revealed)
            showSummarizePopover.toggle()
        case .regenerateSegment:
            regenerateCurrentSegment()
        case .openSegmentMenu:
            guard viewModel.canGenerateContent else { return }
            setChromeMode(.revealed)
            showSegmentPopover.toggle()
        case .adjustBoundary:
            guard viewModel.canGenerateContent else { return }
            openBoundaryEditor()
        case .toggleListen:
            toggleListenShortcut()
        case .toggleSegmentList:
            setChromeMode(.revealed)
            toggleCoverPage(.segments)
        case .toggleNotes:
            guard viewModel.bookStatus != "processing" else { return }
            setChromeMode(.revealed)
            toggleOverlay(.notes)
        case .toggleChat:
            guard viewModel.bookStatus != "processing" else { return }
            setChromeMode(.revealed)
            toggleOverlay(.chat)
        case .toggleDisplay:
            setChromeMode(.revealed)
            showAppearancePopover = true
        case .exportMarkdown:
            guard viewModel.bookStatus != "processing" else { return }
            exportIncludeNotes = false
            exportMode = .full
            showExport = true
        case .backToLibrary:
            onReturnToBookshelf()
        case .prevSegment:
            navigateSegment(delta: -1)
        case .nextSegment:
            navigateSegment(delta: 1)
        case .scrollUp:
            performReaderKeyboardScroll(lineDelta: -ReaderKeyboardScroll.lineDelta, page: nil)
        case .scrollDown:
            performReaderKeyboardScroll(lineDelta: ReaderKeyboardScroll.lineDelta, page: nil)
        case .pageUp:
            performReaderKeyboardScroll(lineDelta: nil, page: -1)
        case .pageDown:
            performReaderKeyboardScroll(lineDelta: nil, page: 1)
        case .dismissOverlay:
            dismissReaderOverlayShortcut()
        case .globalSearch, .importBooks:
            break
        }
    }

    private func dismissReaderOverlayShortcut() {
        if coverPage != .none {
            coverPage = ReaderCoverPagePolicy.close()
            return
        }
        if overlay != .none {
            overlay = .none
            overlayEngaged = false
        }
    }

    /// ↑/↓ / PgUp / PgDn — posts to the feed key handler after releasing the
    /// scrollPosition pin (or turns the segment list when that cover is open).
    private func performReaderKeyboardScroll(lineDelta: CGFloat?, page: Int?) {
        if coverPage.showsSegments {
            let delta: Int
            if let lineDelta {
                delta = lineDelta < 0 ? -1 : 1
            } else if let page {
                delta = page < 0 ? -1 : 1
            } else {
                return
            }
            navigateSegment(delta: delta)
            return
        }
        freeKeyboardScroll = true
        if let lineDelta {
            NotificationCenter.default.post(
                name: .luminaScrollContent,
                object: nil,
                userInfo: ["delta": lineDelta]
            )
        } else if let page {
            NotificationCenter.default.post(
                name: .luminaScrollContent,
                object: nil,
                userInfo: ["page": page]
            )
        }
    }

    private func toggleCurrentSegmentPanel() {
        let idx = topSegmentIdx ?? viewModel.selectedIdx ?? viewModel.segments.first?.idx
        guard let idx else { return }
        switch contentMode {
        case .summary:
            toggleSource(for: idx)
        case .original:
            toggleSummary(for: idx)
        }
    }

    private func regenerateCurrentSegment() {
        let idx = topSegmentIdx ?? viewModel.selectedIdx ?? viewModel.segments.first?.idx
        guard let idx, viewModel.canGenerateContent else { return }
        Task {
            do {
                if idx == BookReadingItem.introIndex {
                    try await viewModel.requestBookIntro(core: core)
                } else {
                    try await viewModel.retrySegment(idx, summaryTier: .normal, core: core)
                }
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    private func toggleListenShortcut() {
        if listenSession.isActive {
            listenSession.stop()
            return
        }
        if listenTargetShowsOriginal {
            startListening(.original)
        } else {
            startListening(.summary)
        }
    }

    // MARK: - Content

    private var processingContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(viewModel.ingestProgress?.label ?? (viewModel.isResegmenting ? "正在重新分段…" : "正在解析文档…"))
                .font(.headline)
                .foregroundStyle(theme.readerPaper.textPrimary)
            if let progress = viewModel.ingestProgress {
                Text(progress.label)
                    .font(.caption)
                    .foregroundStyle(theme.readerPaper.textSecondary)
                if progress.total > 0 {
                    ProgressView(
                        value: Double(progress.page),
                        total: Double(progress.total)
                    )
                    .controlSize(.small)
                    .tint(LuminaTheme.accent)
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .tint(LuminaTheme.accent)
                }
            } else {
                ProgressView()
                    .controlSize(.small)
                    .tint(LuminaTheme.accent)
            }
            Text(
                viewModel.isResegmenting
                    ? "完成后会清空旧摘要、笔记和本书对话，并从第一段开始阅读。"
                    : "解析在后台进行，可能需要几分钟。你可以返回书架做别的事，也可以取消导入。"
            )
                .font(.caption)
                .foregroundStyle(theme.readerPaper.textSecondary)
            if viewModel.isResegmenting {
                Button(viewModel.isResegmentCancelling ? "正在取消…" : "取消重新分段") {
                    Task {
                        do { try await viewModel.cancelResegment(core: core) }
                        catch { actionError = error.localizedDescription }
                    }
                }
                .disabled(viewModel.isResegmentCancelling)
            } else {
                Button(viewModel.isIngestCancelling ? "正在取消…" : "取消导入") {
                    Task {
                        do { try await viewModel.cancelIngest(core: core) }
                        catch { actionError = error.localizedDescription }
                    }
                }
                .disabled(viewModel.isIngestCancelling)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(LuminaTheme.summaryPadding)
    }

    private func loadErrorContent(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("无法加载")
                .font(.headline)
                .foregroundStyle(theme.readerPaper.textPrimary)
            Text(message)
                .font(.body)
                .foregroundStyle(theme.readerPaper.textSecondary)
            Button("重试") {
                Task { await loadReader() }
            }
            .buttonStyle(.borderedProminent)
            .tint(LuminaTheme.accent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(LuminaTheme.summaryPadding)
    }

    private var segmentContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // Must live *inside* the feed ScrollView so enclosingScrollView
                // is the reading surface (the key handler sits in .background).
                ReaderFeedScrollAnchor()
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)

                LazyVStack(alignment: .leading, spacing: segmentFeedGap) {
                    if viewModel.isTrashed {
                        Text("垃圾桶中的书籍 · 恢复到书架后可继续生成摘要和分段")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, LuminaTheme.summaryPadding)
                            .padding(.vertical, 8)
                    }
                    if let error = viewModel.loadError {
                        loadErrorContent(error)
                    } else if viewModel.bookStatus == "processing" {
                        processingContent
                    } else if viewModel.segments.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("正在加载…")
                                .font(.caption)
                                .foregroundStyle(theme.readerPaper.textSecondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(LuminaTheme.summaryPadding)
                    } else if OriginalSearchHighlight.showsHitList(
                        expanded: originalSearchExpanded,
                        phase: originalSearchPhase,
                        hasSubmittedQuery: !originalSearchLastQuery.isEmpty
                    ) {
                        originalSearchHitListContent
                    } else if let focus = originalSearchFocusSegment {
                        // Reading a selected hit: one segment only. Far TOC hits
                        // (~300 segs apart) must not scrollPosition across ForEach.
                        segmentBlock(for: focus)
                            .id(
                                "search-focus-\(focus.idx)-\(originalSearchIndex)"
                            )
                    } else if fullscreenFeedGated {
                        if (fullscreenFeedPin ?? topSegmentIdx) == BookReadingItem.introIndex {
                            introReadingBlock
                        }
                        // System fullscreen transition: full ForEach re-evaluates
                        // thousands of rows and freezes MainActor — slice only.
                        ForEach(
                            FullscreenFeedGate.slice(
                                segments: viewModel.segments,
                                pinIndex: fullscreenFeedPin ?? topSegmentIdx
                            ),
                            id: \.idx
                        ) { seg in
                            segmentBlock(for: seg)
                        }
                    } else {
                        introReadingBlock
                        // Compat full slim catalog (no around) — intentional d383158.
                        ForEach(viewModel.segments, id: \.idx) { seg in
                            segmentBlock(for: seg)
                        }
                    }
                }
                .scrollTargetLayout()
                .background {
                    LuminaReaderLayoutProbe(label: "lazyFeed")
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }

                if !viewModel.segments.isEmpty {
                    Color.clear
                        .frame(
                            height: ReadingProgress.endPinSpacerHeight(
                                viewportHeight: settledReaderViewportHeight > 0
                                    ? settledReaderViewportHeight
                                    : readerGlobalFrame.height
                            )
                        )
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .readingColumn()
            .padding(.horizontal, LuminaTheme.summaryPadding)
            .padding(.vertical, LuminaTheme.summaryPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            // Controls inside the feed keep their own clicks: SwiftUI gives the
            // tap to the frontmost handler, so only reading surface lands here.
            .contentShape(Rectangle())
            .onTapGesture { toggleChromeOnBlankClick() }
            // Selectable body text swallows its own clicks, so it reports the
            // ones that turned out not to be selections back to the surface.
            .onReaderBodyTextPlainClick(toggleChromeOnBlankClick)
            .readerSelectionNoteContext(client: core, onSaved: bumpNotesRefresh)
        }
        .scrollPosition(
            id: Binding(
                get: { freeKeyboardScroll ? nil : topSegmentIdx },
                set: { topSegmentIdx = $0 }
            ),
            anchor: .top
        )
        // Nothing here may depend on the chrome: this inset steals height from
        // the feed, so a chrome-driven change would slide the text. The summary
        // banner uses a constant reserved height for the same reason — captions
        // appearing on SSE ticks must not move the reading surface.
        .safeAreaInset(edge: .top, spacing: 0) {
            Group {
                if shouldShowContentSummaryProgress {
                    SummaryProgressBanner(
                        readyCount: viewModel.summaryReadyCount,
                        totalCount: viewModel.summaryTotalCount,
                        activityLabel: viewModel.summarizeActivityLabel,
                        activeLabelProvider: viewModel.activeSummarizeLabel
                    )
                    .readingColumn()
                    .padding(.horizontal, LuminaTheme.summaryPadding)
                    .frame(height: SummaryProgressBannerMetrics.reservedHeight)
                    .background(theme.readerPaper.page)
                } else if shouldReserveContentSummaryProgressInset {
                    Color.clear
                        .frame(height: SummaryProgressBannerMetrics.reservedHeight)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .animation(nil, value: shouldShowContentSummaryProgress)
            .transaction { $0.animation = nil }
        }
        // Constant strips the floating chrome lives in, reserved whether the
        // bars are shown or hidden, so toggling chrome never slides the text.
        .safeAreaInset(edge: .top, spacing: 0) {
            Color.clear
                .frame(height: ReaderChromeBarMetrics.height)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear
                .frame(height: ReaderChromeBarMetrics.height)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .background {
            ScrollViewKeyHandler(
                enabled: readerKeyboardScrollEnabled,
                segmentListOpen: coverPage.showsSegments,
                onTurnSegment: { delta in
                    navigateSegment(delta: delta)
                },
                onReleaseMainScrollPin: {
                    // Stop forcing segment-top while ↑/↓ pixel-scroll; keep the
                    // last idx so progress / turn still have a current segment.
                    freeKeyboardScroll = true
                }
            )
        }
        // No feed-wide height animation on contentMode — search→原文 and
        // summary↔original already remeasure; animating every LazyVStack row freezes.
        .background(theme.readerPaper.page)
        .environment(\.readerPaper, theme.readerPaper)
        .background {
            GeometryReader { geo in
                Color.clear.preference(
                    key: ReaderGlobalFrameKey.self,
                    value: geo.frame(in: .global)
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .focusable()
        .focused($readerContentFocused)
        .focusEffectDisabled()
        .onAppear { readerContentFocused = true }
        .onKeyPress(.upArrow) {
            guard readerKeyboardScrollEnabled else { return .ignored }
            performReaderKeyboardScroll(lineDelta: -ReaderKeyboardScroll.lineDelta, page: nil)
            return .handled
        }
        .onKeyPress(.downArrow) {
            guard readerKeyboardScrollEnabled else { return .ignored }
            performReaderKeyboardScroll(lineDelta: ReaderKeyboardScroll.lineDelta, page: nil)
            return .handled
        }
        .onKeyPress(.pageUp) {
            guard readerKeyboardScrollEnabled else { return .ignored }
            performReaderKeyboardScroll(lineDelta: nil, page: -1)
            return .handled
        }
        .onKeyPress(.pageDown) {
            guard readerKeyboardScrollEnabled else { return .ignored }
            performReaderKeyboardScroll(lineDelta: nil, page: 1)
            return .handled
        }
    }

    @ViewBuilder
    private var introReadingBlock: some View {
        if let intro = viewModel.bookIntro {
            IntroReadingBlock(
                contentMode: listenTargetModeForIntro,
                intro: intro,
                onFollowUp: { question in
                    navigateToSegment(BookReadingItem.introIndex, suspendProgress: false)
                    viewModel.chatScope = .segment
                    openOverlay(.chat, engaged: true)
                    Task { await viewModel.sendChat(question, core: core) }
                },
                onRetry: viewModel.isTrashed ? nil : {
                    Task {
                        do { try await viewModel.requestBookIntro(core: core) }
                        catch { actionError = error.localizedDescription }
                    }
                },
                onNext: { turnSegment(from: BookReadingItem.introIndex, delta: 1) },
                listenHighlight: listenSession.isActive && listenSession.currentIdx == BookReadingItem.introIndex
                    ? listenSession.activeHighlight : nil
            )
            .readerSelectionNoteAnchor(ReaderSelectionNoteAnchor(bookId: bookId, segmentId: nil))
            .background {
                ReadingViewportMarker(index: BookReadingItem.introIndex, viewport: readingViewport)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .id(BookReadingItem.introIndex)
        }
    }

    private var listenTargetModeForIntro: ReaderContentMode {
        ListenChromePolicy.isShowingOriginal(
            contentMode: contentMode,
            sourceExpanded: expandedSourceSegments.contains(BookReadingItem.introIndex),
            summaryExpanded: expandedSummarySegments.contains(BookReadingItem.introIndex)
        ) ? .original : .summary
    }

    private func toggleSource(for idx: Int) {
        LuminaSelectionActionPopover.dismiss()
        if expandedSourceSegments.contains(idx) {
            withAnimation(.easeOut(duration: 0.2)) {
                expandedSourceSegments.remove(idx)
            }
        } else {
            withAnimation(.easeOut(duration: 0.2)) {
                expandedSourceSegments.insert(idx)
            }
            if idx != BookReadingItem.introIndex { viewModel.fetchSource(idx: idx, core: core) }
        }
    }

    private func toggleSummary(for idx: Int) {
        LuminaSelectionActionPopover.dismiss()
        withAnimation(.easeOut(duration: 0.2)) {
            if expandedSummarySegments.contains(idx) {
                expandedSummarySegments.remove(idx)
            } else {
                expandedSummarySegments.insert(idx)
            }
        }
    }

    private func toggleContentMode() {
        LuminaSelectionActionPopover.dismiss()
        contentMode = contentMode == .summary ? .original : .summary
    }

    @ViewBuilder
    private func segmentBlock(for seg: SegmentRow) -> some View {
        let _ = LuminaLayoutPerf.noteReaderSegmentBlock()
        let _ = viewModel.sourceCacheVersion
        let cachedSource = viewModel.cachedSource(for: seg.idx)
        let idx = seg.idx
        let focusFeed = originalSearchFocusSegment != nil
        let isLast = focusFeed ? true : (seg.idx == viewModel.segments.last?.idx)
        SegmentReadingBlock(
            contentMode: contentMode,
            segment: seg,
            segmentTotal: viewModel.segments.count,
            isLast: isLast,
            isHighlighted: highlightSegment == idx,
            isSourceExpanded: contentMode == .original || expandedSourceSegments.contains(idx),
            isSummaryExpanded: expandedSummarySegments.contains(idx),
            sourceBody: cachedSource,
            isSourceLoading: viewModel.isSourceLoading(idx: idx),
            isSourceRefreshing: viewModel.isSourceRefreshing(idx: idx),
            needsTranslation: viewModel.needsTranslation(for: cachedSource?.rawText),
            parsedSummary: viewModel.parsedSummary(for: idx),
            isSummaryLoading: viewModel.isSummaryLoading(for: idx),
            summaryProgressMessage: viewModel.segmentProgressMessage(for: idx),
            runningMetrics: viewModel.segmentRunningMetrics[idx],
            fontScale: theme.readingFontScale,
            lineSpacingScale: theme.readingLineSpacingScale,
            paper: theme.readerPaper,
            onToggleSource: { toggleSource(for: idx) },
            onToggleSummary: { toggleSummary(for: idx) },
            onFollowUp: { question in
                openOverlay(.chat, engaged: true)
                Task { await viewModel.sendChat(question, core: core) }
            },
            onRetrySummary: { summaryTier in
                Task {
                    do {
                        try await viewModel.retrySegment(
                            idx,
                            summaryTier: summaryTier,
                            core: core
                        )
                    }
                    catch { actionError = error.localizedDescription }
                }
            },
            canGenerateSummary: !viewModel.isTrashed,
            canGoPrev: viewModel.canNavigateSegment(from: idx, delta: -1),
            canGoNext: viewModel.canNavigateSegment(from: idx, delta: 1)
                || SegmentTurnNavigation.endOfBookNotice(
                    current: idx,
                    delta: 1,
                    sortedIdxs: viewModel.sortedSegmentIdxs
                ) != nil,
            onPrevSegment: { turnSegment(from: idx, delta: -1) },
            onNextSegment: { turnSegment(from: idx, delta: 1) },
            onAdjustBoundary: isLast || viewModel.isTrashed ? nil : { openBoundaryEditor(at: idx) },
            onSourceAppear: contentMode == .original
                ? {
                    if OriginalSearchHighlight.allowsNeighbourSourceFetch(
                        seekTarget: originalSearchSeekTarget,
                        segmentIndex: idx
                    ) {
                        viewModel.fetchSource(idx: idx, core: core)
                    }
                }
                : nil,
            originalHighlightUTF16: originalHighlightRange(for: idx, source: cachedSource),
            listenHighlight: listenSession.isActive && listenSession.currentIdx == idx
                ? listenSession.activeHighlight
                : nil,
            illustrationURL: { assetId in core.assetURL(bookId: bookId, assetId: assetId) },
            usesLightweightOriginalText: focusFeed,
            readingViewport: focusFeed ? nil : readingViewport
        )
        .equatable()
        .readerSelectionNoteAnchor(
            ReaderSelectionNoteAnchor(bookId: bookId, segmentId: seg.id)
        )
        .onAppear {
            viewModel.hydrateSummary(idx: idx, core: core)
        }
    }

    /// The one and only way to move the reader. Assigning the pinned segment is
    /// the scroll: SwiftUI owns the anchoring, nothing else touches the origin.
    private func jump(to idx: Int, animated: Bool = true) {
        LuminaSelectionActionPopover.dismiss()
        freeKeyboardScroll = false
        guard topSegmentIdx != idx else { return }
        let delta = SegmentRenderWindow.segmentIndexDelta(
            from: topSegmentIdx,
            to: idx,
            in: viewModel.segments
        )
        let useAnimation = animated && delta <= SegmentRenderWindow.scrollAnimateThreshold
        if useAnimation {
            withAnimation(.easeInOut(duration: segmentSwitchDuration)) {
                topSegmentIdx = idx
            }
        } else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                topSegmentIdx = idx
            }
        }
    }

    private func navigateSegment(delta: Int) {
        guard overlay == .none, !chatFocused else { return }
        let current = viewModel.selectedIdx ?? topSegmentIdx
        guard let current else { return }
        turnSegment(from: current, delta: delta)
    }

    private func turnSegment(from idx: Int, delta: Int) {
        if let target = viewModel.neighbourSegmentIdx(from: idx, delta: delta) {
            navigateToSegment(target, suspendProgress: false)
            return
        }
        guard let message = SegmentTurnNavigation.endOfBookNotice(
            current: idx,
            delta: delta,
            sortedIdxs: viewModel.sortedSegmentIdxs
        ) else { return }
        segmentEndNoticeGeneration += 1
        segmentEndNotice = message
    }

    private func navigateToSegment(
        _ idx: Int,
        suspendProgress: Bool = true,
        animated: Bool = true
    ) {
        pendingReadingReturn = nil
        if suspendProgress {
            if idx != topSegmentIdx { rememberReadingPlace() }
            viewModel.beginProgressSeek(at: idx)
        }
        viewModel.selectedIdx = idx
        readerContentFocused = true
        jump(to: idx, animated: animated)
    }

    private func confirmProgressReturn() {
        if let readingOrigin {
            onFinishLookup()
            if readingOrigin.bookID == bookId {
                restoreReadingPlace(readingOrigin)
            } else {
                onReturnToOtherBook(readingOrigin)
            }
            return
        }
        guard let target = viewModel.confirmProgressReturn() else { return }
        navigateToSegment(target, suspendProgress: false)
    }

    private func currentReadingPlace() -> ReadingPlace? {
        guard let index = topSegmentIdx ?? viewModel.selectedIdx, !viewModel.segments.isEmpty else { return nil }
        let segmentID = viewModel.currentSegment?.idx == index
            ? viewModel.currentSegment?.id
            : viewModel.segments.first(where: { $0.idx == index })?.id
        guard index == BookReadingItem.introIndex || segmentID != nil else { return nil }
        return ReadingPlace(
            bookID: bookId,
            index: index,
            segmentID: segmentID,
            offset: readingViewport.offset(for: index) ?? 0,
            mode: contentMode,
            sourceExpanded: expandedSourceSegments.contains(index),
            summaryExpanded: expandedSummarySegments.contains(index),
            sourceOffset: readingViewport.offset(for: index, insideSource: true)
        )
    }

    private func rememberReadingPlace(_ departure: ReadingPlace? = nil) {
        guard readingOrigin == nil, let place = departure ?? currentReadingPlace() else { return }
        onBeginLookup(place)
    }

    private func handleLookup(_ request: ReaderLookupRequest) {
        if request.bookID == bookId {
            if let index = request.index {
                rememberReadingPlace(originalSearchDeparture)
                resetOriginalSearch(clearQuery: false)
                closeOverlay()
                closeCoverPage()
                navigateToSegment(index)
            }
        } else {
            rememberReadingPlace(originalSearchDeparture)
        }
        onHandleLookup(request)
    }

    private func restoreReadingPlace(_ place: ReadingPlace, useOpeningPin: Bool = false) {
        resetOriginalSearch(clearQuery: false)
        closeOverlay()
        closeCoverPage()
        contentMode = place.mode
        let target = place.targetIndex(in: viewModel.segments)
        if !useOpeningPin, let index = target ?? viewModel.savedReadingIndex {
            viewModel.endProgressSeek()
            navigateToSegment(index, suspendProgress: false, animated: false)
        }
        guard let target else { return }
        if place.sourceExpanded { expandedSourceSegments.insert(target) }
        else { expandedSourceSegments.remove(target) }
        if place.summaryExpanded { expandedSummarySegments.insert(target) }
        else { expandedSummarySegments.remove(target) }
        if target >= 0, place.mode == .original || place.sourceExpanded {
            viewModel.fetchSource(idx: target, core: core)
        }
        pendingReadingReturn = place
    }

    private func restoreReadingOffset(_ place: ReadingPlace) async {
        guard let target = place.targetIndex(in: viewModel.segments) else { return }
        defer {
            if pendingReadingReturn == place { pendingReadingReturn = nil }
        }
        // SwiftUI first mounts the selected segment. Wait briefly for the text
        // to replace its placeholder, then release the pin for one offset move.
        let showsSource = place.mode == .original ? !place.summaryExpanded : place.sourceExpanded
        for attempt in 0..<25 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            guard !Task.isCancelled, pendingReadingReturn == place else { return }
            guard topSegmentIdx == target, viewModel.progressPhase.recordsProgress,
                  readingViewport.offset(for: target) != nil else { continue }
            if target >= 0, place.offset > 0 || place.sourceOffset != nil, attempt < 24 {
                if showsSource && viewModel.cachedSource(for: target) == nil { continue }
                if !showsSource && viewModel.isSummaryLoading(for: target) { continue }
                if place.sourceOffset != nil, readingViewport.offset(for: target, insideSource: true) == nil {
                    continue
                }
            }
            freeKeyboardScroll = true
            try? await Task.sleep(nanoseconds: 30_000_000)
            guard !Task.isCancelled, pendingReadingReturn == place else { return }
            readingViewport.restore(place.offset, at: target)
            if let sourceOffset = place.sourceOffset {
                readingViewport.restore(sourceOffset, at: target, insideSource: true)
            }
            return
        }
    }

    private func selectSidebarSegment(_ idx: Int) {
        navigateToSegment(idx)
        closeCoverPage()
    }

    // MARK: - Sidebar & drawers

    private var segmentCoverPanel: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Text("段列表")
                        .font(ReaderChromeBarMetrics.labelFont)
                        .foregroundStyle(LuminaTheme.textPrimary)

                    Button("导出摘要…") {
                        exportIncludeNotes = false
                        exportMode = .full
                        showExport = true
                    }
                    .font(.caption)
                    .buttonStyle(.plain)
                    .foregroundStyle(LuminaTheme.accent)
                    .disabled(viewModel.summaryReadyCount == 0 && viewModel.bookIntro?.status != "ready")

                    Button {
                        viewModel.toggleOutlineBulk()
                    } label: {
                        Text(viewModel.outlineBulkToggleShowsExpand ? "展开全部" : "收起全部")
                            .font(.caption)
                            .foregroundStyle(
                                viewModel.canBulkToggleOutline
                                    ? LuminaTheme.accent
                                    : LuminaTheme.textSecondary
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(!viewModel.canBulkToggleOutline)
                    .help(
                        viewModel.canBulkToggleOutline
                            ? (viewModel.outlineBulkToggleShowsExpand ? "展开全部目录" : "收起全部目录")
                            : "当前书无目录结构"
                    )

                    Spacer(minLength: 0)
                    sidebarHeaderButtons
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            if viewModel.isSegmentSelectionMode {
                HStack(spacing: 8) {
                    Button("重新摘要 (\(viewModel.checkedSegmentIndices.count))") {
                        Task {
                            do { try await viewModel.retryCheckedSegments(core: core) }
                            catch { actionError = error.localizedDescription }
                        }
                    }
                    .font(.caption)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(viewModel.checkedSegmentIndices.isEmpty || viewModel.isTrashed)

                    Spacer(minLength: 0)

                    Button("全选") {
                        viewModel.selectAllChecks()
                    }
                    .font(.caption)
                    .buttonStyle(.plain)

                    Button("完成") {
                        viewModel.exitSegmentSelectionMode()
                    }
                    .font(.caption)
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
            }

            Divider()

            segmentSidebar
                .equatable()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LuminaTheme.surface)
    }

    private var segmentSidebar: SegmentOutlineCatalogList {
        SegmentOutlineCatalogList(
            rows: viewModel.outlineRows,
            introStatus: viewModel.bookIntro?.status ?? "idle",
            selectedIdx: viewModel.selectedIdx,
            isSelectionMode: viewModel.isSegmentSelectionMode,
            checkedIndices: viewModel.checkedSegmentIndices,
            segmentSwitchDuration: segmentSwitchDuration,
            onRevealSelection: { idx in viewModel.revealOutline(for: idx) },
            onToggleOutlineKey: { key in viewModel.toggleOutlineKey(key) },
            onSelect: { idx in selectSidebarSegment(idx) },
            onToggleCheck: { idx in viewModel.toggleCheck(idx) },
            onRetrySegment: { idx in
                Task {
                    do { try await viewModel.retrySegment(idx, core: core) }
                    catch { actionError = error.localizedDescription }
                }
            },
            onRetryChecked: {
                Task {
                    do { try await viewModel.retryCheckedSegments(core: core) }
                    catch { actionError = error.localizedDescription }
                }
            },
            canGenerateSummary: !viewModel.isTrashed
        )
    }

    private var sidebarHeaderButtons: some View {
        Button {
            viewModel.toggleSegmentSelectionMode()
        } label: {
            Image(systemName: viewModel.isSegmentSelectionMode ? "checklist.checked" : "checklist")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(
                    viewModel.isSegmentSelectionMode
                        ? LuminaTheme.accent
                        : LuminaTheme.textSecondary
                )
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(viewModel.isSegmentSelectionMode ? "退出多选" : "多选")
    }

    @ViewBuilder
    private var readerSummarizeActivityChip: some View {
        if let overview = libraryViewModel.summarizeOverview,
           SummarizeActivityChip.shouldShow(activeCount: overview.activeCount) {
            SummarizeActivityChip(
                running: overview.counts.running,
                queued: overview.counts.queued,
                indexing: overview.indexingCount,
                stalledReason: overview.stalled_reason,
                isBusy: summarizeActionInFlight,
                onStatusTap: openLibrarySummarizingCollection
            ) {
                Task { await stopAllSummarize() }
            }
            .disabled(summarizeActionInFlight)
        }
    }

    private func openLibrarySummarizingCollection() {
        libraryViewModel.selectFacet(
            SummarizeActivityNavigationPolicy.destinationCollection
        )
        Task {
            await viewModel.flushProgressSave()
            onReturnToBookshelf()
        }
    }

    private func stopAllSummarize() async {
        guard !summarizeActionInFlight else { return }
        summarizeActionInFlight = true
        defer { summarizeActionInFlight = false }
        do {
            try await core.stopSummarizeAll()
            viewModel.markSummarizePaused()
            try await libraryViewModel.refresh(using: core, preserveOrder: true)
        } catch {
            actionError = error.localizedDescription
        }
    }

    private var notesDrawer: some View {
        NotesPanel(
            bookId: bookId,
            segmentId: viewModel.currentSegment?.id,
            isIntro: viewModel.selectedIdx == BookReadingItem.introIndex,
            refreshToken: notesRefreshToken,
            onSelectSegment: { idx in
                navigateToSegment(idx)
                closeOverlay()
            }
        )
        .frame(width: notesWidth)
        .frame(maxHeight: .infinity)
        .background(LuminaTheme.surface)
        .overlay(alignment: .leading) {
            Divider()
        }
        .shadow(color: .black.opacity(overlay == .notes ? 0.12 : 0), radius: 12, x: -2, y: 0)
        .simultaneousGesture(TapGesture().onEnded { overlayEngaged = true })
    }

    private var chatDrawer: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(Color.secondary.opacity(0.35))
                .frame(width: 36, height: 4)
                .padding(.top, 8)
                .padding(.bottom, 4)
            chatPanel
        }
        .frame(maxWidth: .infinity)
        .frame(height: chatHeight)
        .background(LuminaTheme.surface)
        .overlay(alignment: .top) {
            Divider()
        }
        .shadow(color: .black.opacity(overlay == .chat ? 0.12 : 0), radius: 12, x: 0, y: -2)
        .simultaneousGesture(TapGesture().onEnded { overlayEngaged = true })
    }

    private var chatPanel: some View {
        VStack(spacing: 8) {
            HStack {
                Text("深聊").font(.headline)
                Picker("范围", selection: $viewModel.chatScope) {
                    Text(viewModel.selectedIdx == BookReadingItem.introIndex ? "AI 导读" : "当前段").tag(ReaderChatScope.segment)
                    Text(viewModel.bookChatPickerLabel).tag(ReaderChatScope.book)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 220)
                .onChange(of: viewModel.chatScope) { _, newValue in
                    guard newValue == .book, !viewModel.canChatBook else { return }
                    let shouldBuild = viewModel.needsBookIndexBuild
                    viewModel.chatScope = .segment
                    guard shouldBuild else { return }
                    Task { await viewModel.buildBookIndex(core: core) }
                }
                Spacer()
                Button {
                    closeOverlay()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(viewModel.messages) { msg in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(msg.role == "user" ? "你" : "深聊")
                                        .font(.caption.bold())
                                    if msg.role == "assistant", msg.content.isEmpty, viewModel.isSending {
                                        ProgressView()
                                            .controlSize(.small)
                                        Text(viewModel.chatStatus ?? "正在响应…")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if msg.role == "assistant", !msg.content.isEmpty {
                                        Button("存为笔记") {
                                            Task { await saveChatAsNote(msg.content) }
                                        }
                                        .font(.caption)
                                    }
                                }
                                if !msg.content.isEmpty {
                                    Text(msg.content)
                                }
                                ForEach(msg.citations, id: \.segment_index) { c in
                                    Button(c.label) {
                                        navigateToSegment(c.segment_index)
                                        highlightSegment = c.segment_index
                                        closeOverlay()
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                                            highlightSegment = nil
                                        }
                                    }
                                    .buttonStyle(.link)
                                }
                                ForEach(msg.webRefs) { ref in
                                    if let url = URL(string: ref.url) {
                                        Link(ref.displayLabel, destination: url)
                                            .font(.caption)
                                    }
                                }
                                if let attribution = ChatMetricsFormatter.attribution(for: msg) {
                                    Text(attribution)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(8)
                            .background(msg.role == "user" ? Color.blue.opacity(0.08) : Color.gray.opacity(0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .id(msg.id)
                        }
                    }
                    .padding(.horizontal)
                }
                .onChange(of: viewModel.messages.count) { _, _ in
                    scrollChatToBottom(proxy: proxy)
                }
                .onChange(of: viewModel.messages.last?.content) { _, _ in
                    scrollChatToBottom(proxy: proxy)
                }
            }

            HStack {
                TextField(viewModel.chatPlaceholder, text: $chatInput)
                    .textFieldStyle(.roundedBorder)
                    .focused($chatFocused)
                    .disabled(viewModel.isSending)
                    .onChange(of: chatInput) { _, newValue in
                        if !newValue.isEmpty { overlayEngaged = true }
                    }
                    .onSubmit { submitChat() }
                Button("发送") { submitChat() }
                    .disabled(
                        chatInput.trimmingCharacters(in: .whitespaces).isEmpty || viewModel.isSending
                    )
            }
            .padding(.horizontal)
            .padding(.bottom, 8)
        }
    }

    private func submitChat() {
        let text = chatInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !viewModel.isSending else { return }
        chatInput = ""
        overlayEngaged = true
        Task { await viewModel.sendChat(text, core: core) }
    }

    private func scrollChatToBottom(proxy: ScrollViewProxy) {
        guard let last = viewModel.messages.last else { return }
        withAnimation(.easeOut(duration: 0.2)) {
            proxy.scrollTo(last.id, anchor: .bottom)
        }
    }

    // MARK: - Chrome & overlay

    private func setChromeMode(_ mode: ReaderChromeMode) {
        guard chromeMode != mode else { return }
        withAnimation(.easeInOut(duration: 0.25)) {
            chromeMode = mode
        }
    }

    private func collapseAllChrome() {
        withAnimation(.easeInOut(duration: 0.25)) {
            chromeMode = .hidden
            overlay = .none
            overlayEngaged = false
            showAppearancePopover = false
            showSegmentPopover = false
        }
    }

    private func toggleChromeOnBlankClick() {
        switch ReaderChromeClickPolicy.outcome(
            overlayOpen: overlay != .none,
            chromeHidden: chromeMode == .hidden,
            tourLocksChrome: tour.isActive && tour.surface == .reader
        ) {
        case .ignore:
            break
        case .collapse:
            collapseAllChrome()
        case .reveal:
            setChromeMode(.revealed)
        }
    }

    private func revealChromeIfTouringReader() {
        if tour.isActive, tour.surface == .reader {
            setChromeMode(.revealed)
        }
    }

    private func toggleCoverPage(_ target: ReaderCoverPage) {
        withAnimation(.easeInOut(duration: 0.25)) {
            overlay = .none
            overlayEngaged = false
            coverPage = ReaderCoverPagePolicy.toggle(coverPage, to: target)
            if coverPage != .none {
                chromeMode = .revealed
            }
            if coverPage == .segments {
                viewModel.revealOutline(for: viewModel.selectedIdx)
            }
        }
    }

    private func closeCoverPage() {
        withAnimation(.easeInOut(duration: 0.25)) {
            coverPage = ReaderCoverPagePolicy.close()
        }
    }

    private var originalSearchHitListContent: some View {
        Group {
            if originalSearching, originalSearchHits.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("搜索中…")
                        .font(.caption)
                        .foregroundStyle(theme.readerPaper.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(LuminaTheme.summaryPadding)
            } else if originalSearchHits.isEmpty {
                Text("无匹配")
                    .font(.body)
                    .foregroundStyle(theme.readerPaper.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(LuminaTheme.summaryPadding)
                    .accessibilityIdentifier("lumina.reader.originalSearch.empty")
            } else {
                ForEach(Array(originalSearchHits.enumerated()), id: \.element.id) { index, hit in
                    Button {
                        selectOriginalSearchHit(at: index)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            if let label = hit.segment_label, !label.isEmpty {
                                Text(label)
                                    .font(.caption)
                                    .foregroundStyle(theme.readerPaper.textSecondary)
                                    .lineLimit(1)
                            }
                            Text(OriginalSearchHighlight.snippetAttributed(hit.snippet))
                                .font(.body)
                                .foregroundStyle(theme.readerPaper.textPrimary)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, LuminaTheme.summaryPadding)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("lumina.reader.originalSearch.hit.\(index)")
                    .onAppear {
                        if index == originalSearchHits.count - 1, originalSearchTruncated {
                            loadMoreOriginalSearch(fromList: true)
                        }
                    }
                    if index < originalSearchHits.count - 1 {
                        Divider()
                            .padding(.leading, LuminaTheme.summaryPadding)
                    }
                }
            }
        }
    }

    private func handleExitCommand() {
        if coverPage != .none {
            closeCoverPage()
            return
        }
        if originalSearchExpanded {
            if originalSearchPhase == .reading {
                returnToOriginalSearchList()
            } else {
                closeOriginalSearch()
            }
            return
        }
        closeOverlay()
    }

    private func openOriginalSearch() {
        originalSearchDeparture = currentReadingPlace()
        setChromeMode(.revealed)
        originalSearchExpanded = true
        originalSearchPhase = .list
        DispatchQueue.main.async {
            originalSearchFocused = true
        }
    }

    private func returnToOriginalSearchList() {
        originalSearchLocateTask?.cancel()
        originalSearchLocateTask = nil
        endOriginalSearchSeek(prefetch: false)
        originalSearchPhase = .list
        originalSearchFocused = true
    }

    private func closeOriginalSearch() {
        let landing: Int? = {
            guard originalSearchPhase == .reading,
                  originalSearchHits.indices.contains(originalSearchIndex)
            else {
                return topSegmentIdx ?? viewModel.selectedIdx
            }
            return originalSearchHits[originalSearchIndex].segment_index
        }()
        originalSearchTask?.cancel()
        originalSearchTask = nil
        originalSearchLocateTask?.cancel()
        originalSearchLocateTask = nil
        endOriginalSearchSeek(prefetch: false)
        originalSearchExpanded = false
        originalSearchPhase = .list
        originalSearchFocused = false
        originalSearching = false
        originalSearchHits = []
        originalSearchIndex = 0
        originalSearchLastQuery = ""
        originalSearchTruncated = false
        originalSearchDeparture = nil
        readerContentFocused = true
        // Restore full catalog feed at the last hit (one jump, not 22 far seeks).
        if let landing {
            navigateToSegment(landing, animated: false)
            viewModel.scheduleVisiblePrefetch(
                around: landing,
                core: core,
                original: contentMode == .original,
                radius: 2
            )
        }
    }

    private func resetOriginalSearch(clearQuery: Bool) {
        originalSearchTask?.cancel()
        originalSearchTask = nil
        originalSearchLocateTask?.cancel()
        originalSearchLocateTask = nil
        endOriginalSearchSeek(prefetch: false)
        originalSearchExpanded = false
        originalSearchPhase = .list
        originalSearchFocused = false
        originalSearching = false
        originalSearchHits = []
        originalSearchIndex = 0
        originalSearchLastQuery = ""
        originalSearchTruncated = false
        originalSearchDeparture = nil
        if clearQuery {
            originalSearchQuery = ""
        }
    }

    private func submitOriginalSearch() {
        let q = OriginalSearchHighlight.normalizedQuery(originalSearchQuery)
        guard !q.isEmpty else { return }
        if q == originalSearchLastQuery, !originalSearchHits.isEmpty {
            originalSearchPhase = .list
            return
        }
        runOriginalSearch(q)
    }

    private func runOriginalSearch(_ query: String) {
        originalSearchTask?.cancel()
        originalSearching = true
        originalSearchLastQuery = query
        originalSearchPhase = .list
        let book = bookId
        originalSearchTask = Task {
            defer {
                if !Task.isCancelled { originalSearching = false }
            }
            do {
                let result = try await core.searchOriginal(bookId: book, query: query)
                guard !Task.isCancelled else { return }
                originalSearchHits = result.hits
                originalSearchTruncated = result.truncated
                originalSearchIndex = 0
                originalSearchPhase = .list
            } catch {
                guard !Task.isCancelled else { return }
                originalSearchHits = []
                originalSearchTruncated = false
                actionError = error.localizedDescription
            }
        }
    }

    private func selectOriginalSearchHit(at index: Int) {
        guard originalSearchHits.indices.contains(index) else { return }
        originalSearchIndex = index
        originalSearchPhase = .reading
        setChromeMode(.revealed)
        locateOriginalSearchHit()
    }

    private func stepOriginalSearch(_ delta: Int) {
        guard originalSearchPhase == .reading else { return }
        guard let action = OriginalSearchHighlight.navigate(
            current: originalSearchIndex,
            delta: delta,
            count: originalSearchHits.count,
            truncated: originalSearchTruncated
        ) else { return }
        switch action {
        case .loadMore:
            loadMoreOriginalSearch(fromList: false)
        case .step(let next):
            originalSearchIndex = next
            guard originalSearchHits.indices.contains(next) else { return }
            let hit = originalSearchHits[next]
            let currentIdx = topSegmentIdx ?? viewModel.selectedIdx
            let kind = OriginalSearchHighlight.locateKind(
                hitSegmentIndex: hit.segment_index,
                currentSegmentIndex: currentIdx,
                contentModeIsOriginal: contentMode == .original,
                sourceCached: viewModel.cachedSource(for: hit.segment_index) != nil
            )
            // Same-segment: @State index already refreshes highlight; skip navigate.
            if kind == .highlightOnly { return }
            scheduleLocateOriginalSearchHit()
        }
    }

    private func scheduleLocateOriginalSearchHit() {
        originalSearchLocateTask?.cancel()
        originalSearchLocateTask = Task { @MainActor in
            try? await Task.sleep(
                nanoseconds: OriginalSearchHighlight.stepCoalesceNanoseconds
            )
            guard !Task.isCancelled else { return }
            locateOriginalSearchHit()
            originalSearchLocateTask = nil
        }
    }

    private func loadMoreOriginalSearch(fromList: Bool = false) {
        let q = originalSearchLastQuery
        guard !q.isEmpty, let last = originalSearchHits.last else { return }
        if originalSearching { return }
        originalSearchTask?.cancel()
        originalSearching = true
        let book = bookId
        let afterSegment = last.segment_index
        let afterStart = last.start
        let priorCount = originalSearchHits.count
        let stayOnList = fromList || originalSearchPhase == .list
        originalSearchTask = Task {
            defer {
                if !Task.isCancelled { originalSearching = false }
            }
            do {
                let result = try await core.searchOriginal(
                    bookId: book,
                    query: q,
                    afterSegment: afterSegment,
                    afterStart: afterStart
                )
                guard !Task.isCancelled else { return }
                if result.hits.isEmpty {
                    originalSearchTruncated = false
                    if !stayOnList,
                       let next = OriginalSearchHighlight.steppedIndex(
                        current: originalSearchIndex,
                        delta: 1,
                        count: originalSearchHits.count
                       )
                    {
                        originalSearchIndex = next
                        locateOriginalSearchHit()
                    }
                    return
                }
                originalSearchHits.append(contentsOf: result.hits)
                originalSearchTruncated = result.truncated
                if !stayOnList {
                    originalSearchIndex = priorCount
                    locateOriginalSearchHit()
                }
            } catch {
                guard !Task.isCancelled else { return }
                actionError = error.localizedDescription
            }
        }
    }

    private func locateOriginalSearchHit() {
        guard originalSearchHits.indices.contains(originalSearchIndex) else { return }
        let hit = originalSearchHits[originalSearchIndex]
        pendingReadingReturn = nil
        rememberReadingPlace(originalSearchDeparture)
        let currentIdx = topSegmentIdx ?? viewModel.selectedIdx
        let kind = OriginalSearchHighlight.locateKind(
            hitSegmentIndex: hit.segment_index,
            currentSegmentIndex: currentIdx,
            contentModeIsOriginal: contentMode == .original,
            sourceCached: viewModel.cachedSource(for: hit.segment_index) != nil
        )
        if kind == .highlightOnly { return }
        if contentMode != .original {
            suppressContentModeSourcePrefetch = true
            contentMode = .original
        }
        beginOriginalSearchSeek(target: hit.segment_index)
        viewModel.retainSourceCacheOnly(idx: hit.segment_index)
        viewModel.beginProgressSeek(at: hit.segment_index)
        viewModel.selectedIdx = hit.segment_index
        readerContentFocused = true
        freeKeyboardScroll = false
        topSegmentIdx = hit.segment_index
        viewModel.fetchSource(idx: hit.segment_index, core: core)
        // Focus feed is already on: never navigateToSegment across full ForEach.
        if !OriginalSearchHighlight.usesFocusFeed(
            expanded: originalSearchExpanded,
            hitCount: originalSearchHits.count,
            phase: originalSearchPhase
        ) {
            navigateToSegment(hit.segment_index, animated: false)
        }
        scheduleEndOriginalSearchSeek()
    }

    private func beginOriginalSearchSeek(target: Int) {
        originalSearchSeekReleaseTask?.cancel()
        originalSearchSeekTarget = target
        LuminaTextLayoutGeneration.bump()
        viewModel.cancelSourceWorkExcept(idx: target)
    }

    private func scheduleEndOriginalSearchSeek() {
        originalSearchSeekReleaseTask?.cancel()
        originalSearchSeekReleaseTask = Task { @MainActor in
            try? await Task.sleep(
                nanoseconds: OriginalSearchHighlight.seekPrefetchSuppressNanoseconds
            )
            guard !Task.isCancelled else { return }
            // Stay in focus feed until search closes — do not neighbour-prefetch.
            endOriginalSearchSeek(prefetch: false)
        }
    }

    private func endOriginalSearchSeek(prefetch: Bool, around idx: Int? = nil) {
        originalSearchSeekReleaseTask?.cancel()
        originalSearchSeekReleaseTask = nil
        originalSearchSeekTarget = nil
        guard prefetch, contentMode == .original else { return }
        let center = idx ?? topSegmentIdx ?? viewModel.selectedIdx
        guard let center else { return }
        viewModel.scheduleVisiblePrefetch(
            around: center,
            core: core,
            original: true,
            radius: 2
        )
    }

    private func scheduleSettledViewportHeight(_ height: CGFloat) {
        if FullscreenFeedGate.shouldSuppressFeedChurn(gated: fullscreenFeedGated) {
            return
        }
        let previous = settledReaderViewportHeight
        if previous > 0,
           !LuminaTextLayoutSizing.widthDidChange(from: previous, to: height)
        {
            return
        }
        if previous <= 0 {
            LuminaLayoutPerf.trace(.viewportSettle) {
                LuminaLayoutPerf.noteViewportSettle(committed: true)
                settledReaderViewportHeight = height
            }
            return
        }
        LuminaLayoutPerf.noteViewportSettle(committed: false)
        viewportHeightSettleTask?.cancel()
        viewportHeightSettleTask = Task { @MainActor in
            try? await Task.sleep(
                nanoseconds: LuminaTextLayoutSizing.widthSettleNanoseconds
            )
            guard !Task.isCancelled else { return }
            if FullscreenFeedGate.shouldSuppressFeedChurn(gated: fullscreenFeedGated) {
                return
            }
            LuminaLayoutPerf.trace(.viewportSettle) {
                LuminaLayoutPerf.noteViewportSettle(committed: true)
                settledReaderViewportHeight = height
            }
            viewportHeightSettleTask = nil
        }
    }

    private func handleFullscreenFeedTransition(_ note: Notification) {
        guard let raw = note.userInfo?["kind"] as? String,
              let event = FullscreenFeedGate.Event(rawValue: raw)
        else { return }
        if event.engagesGate {
            fullscreenFeedReleaseTask?.cancel()
            fullscreenFeedReleaseTask = nil
            fullscreenFeedPin = topSegmentIdx ?? viewModel.selectedIdx
            fullscreenFeedGated = true
            viewportHeightSettleTask?.cancel()
            viewportHeightSettleTask = nil
            return
        }
        fullscreenFeedReleaseTask?.cancel()
        fullscreenFeedReleaseTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: FullscreenFeedGate.settleNanoseconds)
            guard !Task.isCancelled else { return }
            fullscreenFeedGated = false
            fullscreenFeedPin = nil
            fullscreenFeedReleaseTask = nil
            // Re-arm viewport settle with the current frame after restore.
            if readerGlobalFrame.height > 0 {
                scheduleSettledViewportHeight(readerGlobalFrame.height)
            }
        }
    }

    private func originalHighlightRange(for idx: Int, source: SegmentSourceBody?) -> NSRange? {
        guard originalSearchHits.indices.contains(originalSearchIndex) else { return nil }
        let hit = originalSearchHits[originalSearchIndex]
        guard hit.segment_index == idx, let source else { return nil }
        let utf16Length = (source.rawText as NSString).length
        return OriginalSearchHighlight.range(for: hit, utf16Length: utf16Length)
    }

    private func closeOverlay() {
        withAnimation(.easeInOut(duration: 0.25)) {
            overlay = .none
            overlayEngaged = false
        }
    }

    private func openOverlay(_ kind: ReaderOverlay, engaged: Bool) {
        // Chrome reveal happens once in onChange(of: overlay).
        withAnimation(.easeInOut(duration: 0.25)) {
            coverPage = ReaderCoverPagePolicy.close()
            overlayEngaged = engaged
            overlay = kind
        }
    }

    private func toggleOverlay(_ kind: ReaderOverlay) {
        if overlay == kind {
            closeOverlay()
        } else {
            openOverlay(kind, engaged: true)
        }
    }

    private func bumpNotesRefresh() {
        notesRefreshToken += 1
    }

    private func saveChatAsNote(_ content: String) async {
        do {
            try await viewModel.saveAsNote(content, core: core)
            notesRefreshToken += 1
        } catch {
            if let message = error.userFacingMessage {
                noteError = message
            }
        }
    }

}

struct SegmentSidebarRow: View {
    let segment: SegmentRow
    var grouped: Bool = false

    private var bulletLabelsLine: String? {
        let labels = (segment.bullet_labels ?? []).compactMap { raw -> String? in
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
        return labels.isEmpty ? nil : labels.joined(separator: " · ")
    }

    var body: some View {
        SegmentCatalogRowLines(
            idx: segment.idx,
            title: SegmentCatalogHeadlineText.title(
                chapter: grouped ? nil : segment.chapter,
                label: segment.label
            ),
            summaryPreview: SegmentCatalogPreview.line(summaryPreview: segment.summary_preview),
            bulletLabelsLine: bulletLabelsLine
        )
    }
}

private struct ReaderGlobalFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .null

    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if !next.isNull { value = next }
    }
}

/// Measured only on explicit lookup/return. Scroll progress continues to come
/// from the feed's pinned segment, never from the geometry of these markers.
@MainActor
final class ReadingViewport {
    private let rows = NSMapTable<NSNumber, NSView>.strongToWeakObjects()
    private let sourcePanels = NSMapTable<NSNumber, NSView>.strongToWeakObjects()

    func register(_ view: NSView, index: Int, insideSource: Bool) {
        let marks = insideSource ? sourcePanels : rows
        marks.setObject(view, forKey: NSNumber(value: index))
    }

    func offset(for index: Int, insideSource: Bool = false) -> CGFloat? {
        guard let (scroll, row) = position(of: index, insideSource: insideSource) else { return nil }
        return ReadingContinuity.clampedOffset(offset(in: scroll.contentView, from: row), rowHeight: row.height)
    }

    func restore(_ offset: CGFloat, at index: Int, insideSource: Bool = false) {
        guard let (scroll, row) = position(of: index, insideSource: insideSource) else { return }
        let clip = scroll.contentView
        let target = ReadingContinuity.clampedOffset(offset, rowHeight: row.height)
        let delta = target - self.offset(in: clip, from: row)
        var proposed = clip.bounds
        proposed.origin.y += clip.isFlipped ? delta : -delta
        clip.scroll(to: clip.constrainBoundsRect(proposed).origin)
        scroll.reflectScrolledClipView(clip)
    }

    private func position(of index: Int, insideSource: Bool) -> (NSScrollView, CGRect)? {
        let marks = insideSource ? sourcePanels : rows
        guard let marker = marks.object(forKey: NSNumber(value: index)), marker.window != nil,
              let scroll = marker.enclosingScrollView, marker.bounds.height > 0 else { return nil }
        return (scroll, scroll.contentView.convert(marker.bounds, from: marker))
    }

    private func offset(in clip: NSClipView, from row: CGRect) -> CGFloat {
        clip.isFlipped ? clip.bounds.minY - row.minY : row.maxY - clip.bounds.maxY
    }
}

struct ReadingViewportMarker: NSViewRepresentable {
    let index: Int
    let viewport: ReadingViewport
    var insideSource = false

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        viewport.register(view, index: index, insideSource: insideSource)
    }
}

/// Registers the reading-feed NSScrollView from *inside* the ScrollView content.
/// The key handler lives in `.background` and cannot use enclosingScrollView.
private struct ReaderFeedScrollAnchor: NSViewRepresentable {
    func makeNSView(context: Context) -> ReaderFeedScrollAnchorNSView {
        ReaderFeedScrollAnchorNSView()
    }

    func updateNSView(_ nsView: ReaderFeedScrollAnchorNSView, context: Context) {
        nsView.registerFeedScrollView()
    }
}

private final class ReaderFeedScrollAnchorNSView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        registerFeedScrollView()
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        registerFeedScrollView()
    }

    override func layout() {
        LuminaLayoutPerf.trace(.readerFeedLayout) {
            super.layout()
            registerFeedScrollView()
            if let scroll = enclosingScrollView {
                LuminaLayoutPerf.trace(.readerScrollLayout) {
                    _ = scroll.bounds
                    _ = scroll.contentSize
                }
                if let doc = scroll.documentView {
                    LuminaLayoutPerf.trace(.readerScrollDocLayout) {
                        _ = doc.bounds
                        _ = doc.subviews.count
                    }
                }
            }
        }
    }

    func registerFeedScrollView() {
        ScrollViewKeyNSView.feedScrollView = enclosingScrollView
    }
}

/// Scrolls the feed NSScrollView on keyboard scroll notifications.
/// Also turns segments on `←` / `→`. Continuous reading uses `↑` / `↓` / page keys.
private struct ScrollViewKeyHandler: NSViewRepresentable {
    var enabled: Bool
    var segmentListOpen: Bool
    var onTurnSegment: (Int) -> Void
    var onReleaseMainScrollPin: () -> Void

    func makeNSView(context: Context) -> ScrollViewKeyNSView {
        let view = ScrollViewKeyNSView()
        view.isEnabled = enabled
        view.segmentListOpen = segmentListOpen
        view.onTurnSegment = onTurnSegment
        view.onReleaseMainScrollPin = onReleaseMainScrollPin
        return view
    }

    func updateNSView(_ nsView: ScrollViewKeyNSView, context: Context) {
        nsView.isEnabled = enabled
        nsView.segmentListOpen = segmentListOpen
        nsView.onTurnSegment = onTurnSegment
        nsView.onReleaseMainScrollPin = onReleaseMainScrollPin
    }
}

/// ↑/↓ continuous reading via the feed NSScrollView registered by
/// `ReaderFeedScrollAnchor`. Segment jumps still go through SwiftUI
/// `scrollPosition` (`←` / `→`).
private final class ScrollViewKeyNSView: NSView {
    var isEnabled = true
    var segmentListOpen = false
    var onTurnSegment: ((Int) -> Void)?
    var onReleaseMainScrollPin: (() -> Void)?
    private var observer: NSObjectProtocol?
    private var revealObserver: NSObjectProtocol?
    private var keyMonitor: Any?
    private static weak var activeInstance: ScrollViewKeyNSView?
    /// Set from inside the feed ScrollView; preferred over window-wide search.
    static weak var feedScrollView: NSScrollView?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            Self.activeInstance = self
            installKeyMonitor()
        } else {
            if Self.activeInstance === self {
                Self.activeInstance = nil
            }
            removeKeyMonitor()
        }
        if observer == nil {
            observer = NotificationCenter.default.addObserver(
                forName: .luminaScrollContent,
                object: nil,
                queue: .main
            ) { [weak self] note in
                self?.handleScroll(note)
            }
        }
        if revealObserver == nil {
            revealObserver = NotificationCenter.default.addObserver(
                forName: .luminaRevealTextRect,
                object: nil,
                queue: .main
            ) { [weak self] note in
                self?.handleReveal(note)
            }
        }
    }

    deinit {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        if let revealObserver {
            NotificationCenter.default.removeObserver(revealObserver)
        }
        removeKeyMonitor()
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyDown(event)
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        guard isEnabled else { return event }
        if let window, event.window != window { return event }
        if event.window == nil { return event }
        if event.window?.attachedSheet != nil { return event }
        guard !Self.isTextInputResponder(event.window?.firstResponder) else { return event }

        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if !mods.intersection([.command, .option, .control]).isEmpty { return event }

        if !event.isARepeat {
            let currentPrev = ShortcutStore.shared.chord(for: .prevSegment)
            let currentNext = ShortcutStore.shared.chord(for: .nextSegment)
            if currentPrev.matches(event) {
                onTurnSegment?(-1)
                return nil
            }
            if currentNext.matches(event) {
                onTurnSegment?(1)
                return nil
            }
        }

        // Fixed scroll chords (not in customizableActions) — must handle here
        // because this monitor runs before ShortcutKeyMonitor.
        if ShortcutCatalog.defaultChord(for: .scrollUp).matches(event) {
            if segmentListOpen {
                if !event.isARepeat { onTurnSegment?(-1) }
            } else {
                performKeyboardScroll(lineDelta: -ReaderKeyboardScroll.lineDelta, page: nil)
            }
            return nil
        }
        if ShortcutCatalog.defaultChord(for: .scrollDown).matches(event) {
            if segmentListOpen {
                if !event.isARepeat { onTurnSegment?(1) }
            } else {
                performKeyboardScroll(lineDelta: ReaderKeyboardScroll.lineDelta, page: nil)
            }
            return nil
        }
        if ShortcutCatalog.defaultChord(for: .pageUp).matches(event) {
            if segmentListOpen {
                if !event.isARepeat { onTurnSegment?(-1) }
            } else {
                performKeyboardScroll(lineDelta: nil, page: -1)
            }
            return nil
        }
        if ShortcutCatalog.defaultChord(for: .pageDown).matches(event) {
            if segmentListOpen {
                if !event.isARepeat { onTurnSegment?(1) }
            } else {
                performKeyboardScroll(lineDelta: nil, page: 1)
            }
            return nil
        }

        return event
    }

    private func handleReveal(_ note: Notification) {
        guard let value = note.userInfo?["rect"] as? NSValue,
              let scrollView = Self.resolvedScrollView
        else { return }
        let windowRect = value.rectValue
        let inClip = scrollView.contentView.convert(windowRect, from: nil)
        let visible = scrollView.contentView.bounds
        let pad: CGFloat = 28
        var origin = visible.origin
        if inClip.minY < visible.minY + pad {
            origin.y = inClip.minY - pad
        } else if inClip.maxY > visible.maxY - pad {
            origin.y = inClip.maxY - visible.height + pad
        } else {
            return
        }
        onReleaseMainScrollPin?()
        DispatchQueue.main.async {
            Self.applyScrollOrigin(origin, to: scrollView)
        }
    }

    private func handleScroll(_ note: Notification) {
        guard isEnabled, !segmentListOpen else { return }
        if let delta = note.userInfo?["delta"] as? CGFloat {
            performKeyboardScroll(lineDelta: delta, page: nil)
        } else if let page = note.userInfo?["page"] as? Int {
            performKeyboardScroll(lineDelta: nil, page: page)
        }
    }

    private func performKeyboardScroll(lineDelta: CGFloat?, page: Int?) {
        let probeDelta: CGFloat
        if let lineDelta {
            probeDelta = lineDelta
        } else if let page {
            probeDelta = CGFloat(page)
        } else {
            return
        }
        guard let main = Self.resolvedScrollView else { return }
        let nested = Self.preferredNestedScrollView(in: main, deltaY: probeDelta)
        let route = ReaderKeyboardScrollRouting.target(nestedCanMove: nested != nil)
        let scrollView: NSScrollView = {
            switch route {
            case .nested: return nested ?? main
            case .main: return main
            }
        }()

        let deltaY: CGFloat
        if let lineDelta {
            deltaY = lineDelta
        } else if let page {
            deltaY = ReaderKeyboardScroll.pageDelta(
                viewportHeight: scrollView.contentView.bounds.height,
                page: page
            )
        } else {
            return
        }

        let isMainFeed = scrollView === main
        if isMainFeed {
            onReleaseMainScrollPin?()
            // Wait for scrollPosition binding to stop forcing .top, then nudge.
            DispatchQueue.main.async {
                DispatchQueue.main.async {
                    Self.applyOriginDelta(deltaY, to: scrollView)
                }
            }
        } else {
            Self.applyOriginDelta(deltaY, to: scrollView)
        }
    }

    private static func applyOriginDelta(_ deltaY: CGFloat, to scrollView: NSScrollView) {
        let clipView = scrollView.contentView
        let contentHeight = documentContentHeight(of: scrollView)
        var origin = clipView.bounds.origin
        let nextY = ReaderKeyboardScroll.clampedOriginY(
            currentY: origin.y,
            deltaY: deltaY,
            viewportHeight: clipView.bounds.height,
            contentHeight: contentHeight
        )
        if abs(nextY - origin.y) > 0.5 {
            origin.y = nextY
            applyScrollOrigin(origin, to: scrollView)
            return
        }
        // SwiftUI LazyVStack feeds often report no AppKit overflow; fall back to
        // NSResponder actions after making the scroll view first responder.
        scrollView.window?.makeFirstResponder(scrollView)
        if deltaY < 0 {
            scrollView.scrollLineUp(nil)
        } else if deltaY > 0 {
            scrollView.scrollLineDown(nil)
        }
    }

    private static func documentContentHeight(of scrollView: NSScrollView) -> CGFloat {
        let clip = scrollView.contentView
        let fromDocRect = clip.documentRect.height
        let fromFrame = scrollView.documentView?.frame.height ?? 0
        let fromBounds = scrollView.documentView?.bounds.height ?? 0
        return max(fromDocRect, fromFrame, fromBounds, clip.bounds.height)
    }

    private static func preferredNestedScrollView(in main: NSScrollView, deltaY: CGFloat) -> NSScrollView? {
        let clip = main.contentView
        let visible = clip.bounds
        var best: NSScrollView?
        var bestDistance = CGFloat.greatestFiniteMagnitude

        for nested in nestedScrollViews(in: main.documentView) {
            let frameInClip = nested.convert(nested.bounds, to: clip)
            guard visible.intersects(frameInClip) else { continue }
            guard canScroll(nested, by: deltaY) else { continue }
            let distance = abs(frameInClip.minY - visible.minY)
            if distance < bestDistance {
                bestDistance = distance
                best = nested
            }
        }
        return best
    }

    private static func nestedScrollViews(in root: NSView?) -> [NSScrollView] {
        guard let root else { return [] }
        var result: [NSScrollView] = []
        func walk(_ view: NSView) {
            if let sv = view as? NSScrollView {
                result.append(sv)
                return
            }
            for subview in view.subviews {
                walk(subview)
            }
        }
        walk(root)
        return result
    }

    private static func canScroll(_ scrollView: NSScrollView, by deltaY: CGFloat) -> Bool {
        let clip = scrollView.contentView
        let maxY = max(0, documentContentHeight(of: scrollView) - clip.bounds.height)
        return ReaderKeyboardScroll.canMove(
            originY: clip.bounds.origin.y,
            deltaY: deltaY,
            maxY: maxY
        )
    }

    private static func isTextInputResponder(_ responder: NSResponder?) -> Bool {
        var current = responder
        while let node = current {
            if let textView = node as? NSTextView {
                if textView is LuminaSelectableTextView { return false }
                return textView.isEditable
            }
            if let field = node as? NSTextField {
                return field.isEditable
            }
            current = node.nextResponder
        }
        return false
    }

    private static var resolvedScrollView: NSScrollView? {
        if let feed = feedScrollView, feed.window != nil {
            return feed
        }
        guard let active = activeInstance else { return nil }
        if let enclosed = feedScrollView ?? active.enclosingScrollView {
            return enclosed
        }
        return findPreferredScrollView(in: active.window?.contentView)
    }

    private static func findPreferredScrollView(in view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        var best: NSScrollView?
        var bestScore: CGFloat = -1
        func walk(_ node: NSView) {
            if let scrollView = node as? NSScrollView {
                let area = scrollView.bounds.width * scrollView.bounds.height
                let docH = max(
                    scrollView.documentView?.frame.height ?? 0,
                    scrollView.documentView?.bounds.height ?? 0
                )
                let overflow = max(0, docH - scrollView.contentView.bounds.height)
                let score = overflow * 1_000_000 + area
                if score > bestScore {
                    bestScore = score
                    best = scrollView
                }
            }
            for sub in node.subviews { walk(sub) }
        }
        walk(view)
        return best
    }

    private static func applyScrollOrigin(_ origin: NSPoint, to scrollView: NSScrollView) {
        let clipView = scrollView.contentView
        var clamped = origin
        let maxY = max(0, documentContentHeight(of: scrollView) - clipView.bounds.height)
        clamped.y = min(max(0, clamped.y), maxY)
        clipView.scroll(to: clamped)
        scrollView.reflectScrolledClipView(clipView)
    }
}

extension Notification.Name {
    fileprivate static let luminaScrollContent = Notification.Name("luminaScrollContent")
}

struct SegmentSourceBody: Equatable {
    let idx: Int
    let rawText: String
    let translation: String
    var illustrations: [SegmentIllustration] = []
}

enum BookLanguageMatcher {
    static func normalize(_ code: String?) -> String? {
        guard let code, !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let primary = code
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
            .lowercased()
            .split(separator: "-")
            .first
            .map(String.init)
        switch primary {
        case "zh", "cmn": return "zh"
        case "en": return "en"
        case "ja": return "ja"
        case "ko": return "ko"
        case "fr": return "fr"
        case "de": return "de"
        case "es": return "es"
        default: return primary
        }
    }

    static func languagesMatch(_ a: String?, _ b: String?) -> Bool {
        guard let na = normalize(a), let nb = normalize(b) else { return false }
        return na == nb
    }

    static func inferLanguage(from text: String) -> String? {
        let sample = String(text.prefix(4000))
        guard !sample.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

        var cjk = 0
        var kana = 0
        var latin = 0
        for scalar in sample.unicodeScalars {
            switch scalar.value {
            case 0x4E00...0x9FFF: cjk += 1
            case 0x3040...0x309F, 0x30A0...0x30FF: kana += 1
            case 0x41...0x5A, 0x61...0x7A: latin += 1
            default: break
            }
        }
        let total = cjk + kana + latin
        guard total >= 20 else { return nil }
        if kana > cjk && kana >= latin { return "ja" }
        if cjk >= latin && Double(cjk) / Double(total) >= 0.15 { return "zh" }
        if Double(latin) / Double(total) >= 0.5 { return "en" }
        if cjk > 0 { return "zh" }
        if latin > 0 { return "en" }
        return nil
    }

    static func needsTranslation(
        bookLanguage: String?,
        bookTargetLanguage: String?,
        globalTargetLanguage: String,
        textSample: String?
    ) -> Bool {
        let effectiveTarget = bookTargetLanguage ?? globalTargetLanguage
        var effectiveBookLang = bookLanguage
        if effectiveBookLang == nil, let textSample {
            effectiveBookLang = inferLanguage(from: textSample)
        }
        guard effectiveBookLang != nil, !effectiveTarget.isEmpty else { return false }
        return !languagesMatch(effectiveBookLang, effectiveTarget)
    }
}

@MainActor
final class ReaderViewModel: ObservableObject {
    @Published var segments: [SegmentRow] = []
    @Published var selectedIdx: Int?
    @Published var checkedSegmentIndices: Set<Int> = []
    @Published var isSegmentSelectionMode = false
    @Published var collapsedOutlineKeys: Set<String> = []
    /// Cached catalog outline. Never rebuild in SwiftUI `body` — summarize SSE
    /// would otherwise re-run O(n) `SegmentOutlinePolicy.build` on every tick.
    @Published private(set) var outlineRows: [SegmentOutlinePolicy.Row] = []
    /// Test hook: full chapter-tree rebuilds (load / collapse / structure change).
    private(set) var outlineRebuildCount = 0
    /// Test hook: single-row patches from status/ready (not progress metrics).
    private(set) var outlinePatchCount = 0
    private var collapsedOutlineByBook: [String: Set<String>] = [:]
    @Published var currentSegment: SegmentRow?
    @Published private(set) var sourceCacheVersion = 0
    /// Not @Published — each getSegment start/finish must not repaint the whole
    /// LazyVStack feed. UI observes `sourceCacheVersion` (coalesced) instead.
    private var loadingSourceIndices: Set<Int> = []
    private var refreshingSourceIndices: Set<Int> = []
    @Published var messages: [ChatMessage] = []
    @Published var isSending = false
    @Published var chatStatus: String?
    @Published var chatScope: ReaderChatScope = .segment
    @Published var indexStatus = "idle"
    @Published private(set) var bookSummariesComplete = false
    @Published var summaryReadyCount = 0
    @Published var summaryTotalCount = 0
    @Published var summarizeState: String?
    @Published var segmentRunningMetrics: [Int: SegmentRunningMetrics] = [:]
    @Published private(set) var parsedSummaryCache: [Int: ParsedSummary] = [:]
    @Published private(set) var bookIntro: BookIntro?
    @Published var totalCharCount: Int?
    @Published var chunkTargetChars: Int?
    @Published var suggestedChunkTarget: Int?
    @Published private(set) var bookStatus = "unread"
    @Published private(set) var isTrashed = false
    var canGenerateContent: Bool { !isTrashed && bookStatus != "processing" }
    @Published private(set) var isResegmenting = false
    @Published private(set) var isResegmentCancelling = false
    @Published private(set) var isIngestCancelling = false
    @Published var loadError: String?
    @Published var ingestProgress: IngestProgress?
    /// `restoring` until the feed settles on the resumed segment; `reading`
    /// afterwards, when the pinned segment is the progress (subject to the
    /// seek gate after intentional jumps).
    @Published private(set) var progressPhase: ReaderProgressPhase = .reading
    /// Non-blocking "return to last progress" offer while seeking after a jump.
    @Published private(set) var progressReturnOffer: ProgressReturnOffer?
    private var progressCommitGate = ReadingProgressCommitGate()
    private var openingForLookup = false
    private var lookupSavedIndex: Int?
    private(set) var returnBookIsUnavailable = false
    private(set) var restoreTarget: Int?
    private var restoreSettleTask: Task<Void, Never>?
    private var bookLanguage: String?
    private var bookTargetLanguage: String?
    @Published private(set) var bookTitle: String?
    @Published private(set) var chineseBookTitle: String?
    @Published private(set) var originalBookTitle: String?
    private var globalTargetLanguage = "zh-CN"
    private var bookId = ""
    private var eventTask: Task<Void, Never>?
    private var detailTasks: [Int: Task<Void, Never>] = [:]
    private var summaryHydrateTasks: [Int: Task<Void, Never>] = [:]
    private var summaryPrefetchTask: Task<Void, Never>?
    private var summaryPrefetchGeneration = 0
    private var sourcePrefetchTask: Task<Void, Never>?
    private var sourcePrefetchGeneration = 0
    private var visiblePrefetchTask: Task<Void, Never>?
    private var sourceUIRefreshTask: Task<Void, Never>?
    private var summaryParseTasks: [Int: Task<Void, Never>] = [:]
    private var chatTask: Task<Void, Never>?
    private var hydratingSummaryIndices: Set<Int> = []
    private var parsingSummaryIndices: Set<Int> = []
    private var parsedSummarySourceJSON: [Int: String] = [:]
    private var parsingSummaryJSON: [Int: String] = [:]
    private var summaryParseGeneration: [Int: Int] = [:]
    private var sourceCache: [Int: SegmentSourceBody] = [:]
    private var sourceCacheOrder: [Int] = []
    /// Cached once per catalog replace — never `map+sorted` inside segment rows.
    private(set) var sortedSegmentIdxs: [Int] = []
    private var contentMode: ReaderContentMode = .summary
    private let summaryModeCacheLimit = 5
    private let originalModeCacheLimit = 12

    private var effectiveCacheLimit: Int {
        contentMode == .original ? originalModeCacheLimit : summaryModeCacheLimit
    }

    static let resegmentMinTargetChars = ResegmentTarget.minChars
    static let resegmentMaxTargetChars = ResegmentTarget.maxChars
    static let resegmentTargetRange = ResegmentTarget.range

    static func normalizedResegmentTarget(
        currentTarget: Int?,
        totalChars: Int?,
        segmentCount: Int
    ) -> Int {
        ResegmentTarget.normalized(
            currentTarget: currentTarget,
            totalChars: totalChars,
            segmentCount: segmentCount
        )
    }

    func setContentMode(_ mode: ReaderContentMode) {
        guard contentMode != mode else { return }
        contentMode = mode
        var evicted = false
        while sourceCacheOrder.count > effectiveCacheLimit {
            let evict = sourceCacheOrder.removeFirst()
            sourceCache.removeValue(forKey: evict)
            evicted = true
        }
        // Avoid empty sourceCacheVersion bumps — they repaint every visible row.
        if evicted {
            bumpSourceCacheVersion()
        }
    }

    /// Debounced summary + original prefetch after the pinned segment moves.
    func scheduleVisiblePrefetch(
        around idx: Int,
        core: CoreClient,
        original: Bool,
        radius: Int
    ) {
        visiblePrefetchTask?.cancel()
        visiblePrefetchTask = Task { @MainActor [weak self] in
            try? await Task.sleep(
                nanoseconds: ReaderSourcePrefetchPolicy.debounceNanoseconds
            )
            guard !Task.isCancelled, let self else { return }
            self.prefetchSummaries(around: idx, core: core, radius: radius)
            if original {
                self.prefetchSources(around: idx, core: core, radius: radius)
            }
            self.visiblePrefetchTask = nil
        }
    }

    /// Search far-jumps: drop neighbour hydrate so only the hit segment loads.
    func cancelSourceWorkExcept(idx: Int) {
        visiblePrefetchTask?.cancel()
        visiblePrefetchTask = nil
        sourcePrefetchTask?.cancel()
        sourcePrefetchTask = nil
        sourcePrefetchGeneration += 1
        let obsolete = detailTasks.keys.filter { $0 != idx }
        for taskIdx in obsolete {
            detailTasks.removeValue(forKey: taskIdx)?.cancel()
            loadingSourceIndices.remove(taskIdx)
            refreshingSourceIndices.remove(taskIdx)
        }
        if !obsolete.isEmpty {
            scheduleSourceUIRefresh()
        }
    }

    /// Drop cached originals for other segments so focus-feed cannot paint them.
    func retainSourceCacheOnly(idx: Int) {
        cancelSourceWorkExcept(idx: idx)
        let remove = sourceCache.keys.filter { $0 != idx }
        guard !remove.isEmpty else { return }
        for key in remove {
            sourceCache.removeValue(forKey: key)
        }
        sourceCacheOrder.removeAll { remove.contains($0) }
        scheduleSourceUIRefresh()
    }

    func prefetchSources(around idx: Int, core: CoreClient, radius: Int) {
        let ordered = ReaderSourcePrefetchPolicy.neighbourOrder(
            center: idx,
            radius: radius,
            sortedIdxs: sortedSegmentIdxs
        )
        guard !ordered.isEmpty else { return }
        let desired = Set(ordered)

        let obsoleteTaskIndices = detailTasks.keys.filter { !desired.contains($0) }
        for taskIdx in obsoleteTaskIndices {
            detailTasks.removeValue(forKey: taskIdx)?.cancel()
            loadingSourceIndices.remove(taskIdx)
            refreshingSourceIndices.remove(taskIdx)
        }

        // Visible segment loads eagerly; neighbours run serially at utility
        // priority so search-next / fast scroll cannot fan out seven DB reads.
        let center = ordered[0]
        fetchSource(idx: center, core: core)
        let neighbours = Array(ordered.dropFirst())
        sourcePrefetchTask?.cancel()
        sourcePrefetchGeneration += 1
        let generation = sourcePrefetchGeneration
        let bookId = self.bookId
        sourcePrefetchTask = Task(priority: .utility) { @MainActor [weak self] in
            guard let self else { return }
            for neighbour in neighbours {
                guard !Task.isCancelled else { return }
                guard self.sourcePrefetchGeneration == generation,
                      self.bookId == bookId
                else { return }
                if self.sourceCache[neighbour] != nil { continue }
                if self.loadingSourceIndices.contains(neighbour) { continue }
                await self.fetchSourceAwaiting(idx: neighbour, core: core)
            }
            if self.sourcePrefetchGeneration == generation {
                self.sourcePrefetchTask = nil
            }
        }
    }

    func canNavigateSegment(from idx: Int, delta: Int) -> Bool {
        neighbourSegmentIdx(from: idx, delta: delta) != nil
    }

    func neighbourSegmentIdx(from idx: Int, delta: Int) -> Int? {
        if idx == BookReadingItem.introIndex {
            let position = delta - 1
            return sortedSegmentIdxs.indices.contains(position) ? sortedSegmentIdxs[position] : nil
        }
        if delta == -1, idx == sortedSegmentIdxs.first {
            return BookReadingItem.introIndex
        }
        return SegmentTurnNavigation.targetIdx(
            current: idx,
            delta: delta,
            sortedIdxs: sortedSegmentIdxs
        )
    }

    private func rebuildSortedSegmentIdxs() {
        sortedSegmentIdxs = segments.map(\.idx).sorted()
    }

    private func scheduleSourceUIRefresh() {
        sourceUIRefreshTask?.cancel()
        sourceUIRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(
                nanoseconds: ReaderSourcePrefetchPolicy.publishCoalesceNanoseconds
            )
            guard !Task.isCancelled, let self else { return }
            self.bumpSourceCacheVersion()
            self.sourceUIRefreshTask = nil
        }
    }

    private func bumpSourceCacheVersion() {
        sourceCacheVersion += 1
    }

    func needsTranslation(for textSample: String? = nil) -> Bool {
        BookLanguageMatcher.needsTranslation(
            bookLanguage: bookLanguage,
            bookTargetLanguage: bookTargetLanguage,
            globalTargetLanguage: globalTargetLanguage,
            textSample: textSample
        )
    }

    var canChatBook: Bool {
        bookSummariesComplete && indexStatus == "ready"
    }

    var bookChatPickerLabel: String {
        if canChatBook { return "全书" }
        guard bookSummariesComplete else { return "全书" }
        return indexStatus == "building" ? "全书（索引生成中）" : "全书（点此建索引）"
    }

    /// True when picking 全书 should kick off the on-demand index build.
    var needsBookIndexBuild: Bool {
        bookSummariesComplete && indexStatus != "ready" && indexStatus != "building"
    }

    var chatPlaceholder: String {
        chatScope == .book ? "问全书…" : (selectedIdx == BookReadingItem.introIndex ? "针对 AI 导读提问…" : "针对本段提问…")
    }

    func parsedSummary(for idx: Int) -> ParsedSummary? {
        parsedSummaryCache[idx]
    }

    func listenScript(
        idx: Int,
        mode: ListenMode,
        core: CoreClient,
        chapterContext: ListenChapterSpeakContext = .sessionStart
    ) async -> ListenScript {
        if idx == BookReadingItem.introIndex {
            // Wait for the intro being generated, with cancellation on stop/jump.
            while bookIntro?.status == "pending" {
                do { try await Task.sleep(nanoseconds: 1_000_000_000) }
                catch { return .notReady(mode, reason: "intro_not_ready") }
                await refreshBookIntro(core: core)
                if Task.isCancelled { return .notReady(mode, reason: "intro_not_ready") }
            }
            guard let intro = bookIntro, intro.status == "ready" else {
                return .notReady(mode, reason: "intro_not_ready")
            }
            return ListenScript.build(
                mode: mode,
                summary: intro.summaryJSONString.flatMap { ParsedSummary(json: $0) },
                rawText: intro.source_text,
                segmentLabel: "AI 导读"
            )
        }
        let seg = segments.first(where: { $0.idx == idx })
        let segmentLabel = seg?.label
        let chapter = seg?.chapter
        switch mode {
        case .summary, .detailed:
            if let parsed = parsedSummary(for: idx), parsed.hasContent {
                return ListenScript.build(
                    mode: mode, summary: parsed, rawText: nil,
                    segmentLabel: segmentLabel, chapter: chapter, chapterContext: chapterContext
                )
            }
            if let json = seg?.summary_json,
               !json.isEmpty,
               let parsed = ParsedSummary(json: json),
               parsed.hasContent
            {
                return ListenScript.build(
                    mode: mode, summary: parsed, rawText: nil,
                    segmentLabel: segmentLabel, chapter: chapter, chapterContext: chapterContext
                )
            }
            let status = seg?.summary_status ?? ""
            if status != "ready" && status != "done" {
                return .notReady(mode, reason: "summary_not_ready")
            }
            guard let detail = try? await core.fetchSegmentSummary(bookId: bookId, idx: idx) else {
                return .notReady(mode, reason: "summary_not_ready")
            }
            mergeSummaryDetail(detail, at: idx)
            let label = segments.first(where: { $0.idx == idx })?.label ?? segmentLabel
            let ch = segments.first(where: { $0.idx == idx })?.chapter ?? chapter
            if let json = detail.summary_json, let parsed = ParsedSummary(json: json), parsed.hasContent {
                return ListenScript.build(
                    mode: mode, summary: parsed, rawText: nil,
                    segmentLabel: label, chapter: ch, chapterContext: chapterContext
                )
            }
            return .notReady(mode, reason: "summary_not_ready")
        case .original:
            if let cached = cachedSource(for: idx), !cached.rawText.isEmpty {
                return ListenScript.build(
                    mode: .original, summary: nil, rawText: cached.rawText,
                    segmentLabel: segmentLabel, chapter: chapter, chapterContext: chapterContext
                )
            }
            guard let fresh = try? await core.getSegment(bookId: bookId, idx: idx) else {
                return .notReady(.original, reason: "empty_text")
            }
            let raw = fresh.raw_text ?? ""
            storeSourceCache(
                SegmentSourceBody(
                    idx: idx,
                    rawText: raw,
                    translation: fresh.translation ?? "",
                    illustrations: fresh.illustrations ?? []
                )
            )
            if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .notReady(.original, reason: "empty_text")
            }
            let label = fresh.label ?? segmentLabel
            let ch = fresh.chapter ?? chapter
            return ListenScript.build(
                mode: .original, summary: nil, rawText: raw,
                segmentLabel: label, chapter: ch, chapterContext: chapterContext
            )
        }
    }

    func isSummaryLoading(for idx: Int) -> Bool {
        hydratingSummaryIndices.contains(idx) || parsingSummaryIndices.contains(idx)
    }

    func cancelAllTasks() {
        eventTask?.cancel()
        eventTask = nil
        restoreSettleTask?.cancel()
        restoreSettleTask = nil
        visiblePrefetchTask?.cancel()
        visiblePrefetchTask = nil
        sourcePrefetchTask?.cancel()
        sourcePrefetchTask = nil
        sourcePrefetchGeneration += 1
        sourceUIRefreshTask?.cancel()
        sourceUIRefreshTask = nil
        for task in detailTasks.values {
            task.cancel()
        }
        detailTasks.removeAll()
        for task in summaryHydrateTasks.values {
            task.cancel()
        }
        summaryHydrateTasks.removeAll()
        summaryPrefetchTask?.cancel()
        summaryPrefetchTask = nil
        summaryPrefetchGeneration += 1
        clearSummaryCache()
        hydratingSummaryIndices.removeAll()
        chatTask?.cancel()
        chatTask = nil
        isSending = false
        loadingSourceIndices.removeAll()
        refreshingSourceIndices.removeAll()
    }

    /// `onResume` is called with the segment to open at, before the segments are
    /// published, so the feed's first layout already renders there and no
    /// scroll-restore retry loop is needed.
    func load(
        bookId: String,
        core: CoreClient,
        initialSegmentIndex: Int? = nil,
        opensForLookup: Bool? = nil,
        initialReadingPlace: ReadingPlace? = nil,
        confirmsPrimaryReading: Bool = false,
        onResume: (Int?) -> Void = { _ in }
    ) async {
        await flushProgressSave()
        cancelAllTasks()
        clearAllSourceCache()
        if !self.bookId.isEmpty {
            collapsedOutlineByBook[self.bookId] = collapsedOutlineKeys
        }
        segments = []
        bookIntro = BookIntro(status: "idle")
        sortedSegmentIdxs = []
        outlineRows = []
        outlineRebuildCount = 0
        outlinePatchCount = 0
        selectedIdx = nil
        checkedSegmentIndices = []
        isSegmentSelectionMode = false
        collapsedOutlineKeys = collapsedOutlineByBook[bookId] ?? []
        currentSegment = nil
        messages = []
        summaryReadyCount = 0
        summaryTotalCount = 0
        summarizeState = nil
        segmentRunningMetrics = [:]
        totalCharCount = nil
        chunkTargetChars = nil
        suggestedChunkTarget = nil
        bookLanguage = nil
        bookTargetLanguage = nil
        bookTitle = nil
        chineseBookTitle = nil
        originalBookTitle = nil
        globalTargetLanguage = "zh-CN"
        bookStatus = "unread"
        isTrashed = false
        isResegmenting = false
        isResegmentCancelling = false
        isIngestCancelling = false
        indexStatus = "idle"
        bookSummariesComplete = false
        chatScope = .segment
        loadError = nil
        ingestProgress = nil
        progressPhase = .restoring
        progressCommitGate.reset()
        progressReturnOffer = nil
        restoreTarget = nil
        openingForLookup = opensForLookup ?? openingForLookup
        lookupSavedIndex = nil
        returnBookIsUnavailable = false
        self.bookId = bookId
        ReadingProgressStore.shared.attach(core: core)
        do {
            try Task.checkCancellation()
            async let bookTask = core.fetchBook(id: bookId)
            async let settingsTask = core.fetchSettings()
            let book = try await bookTask
            let settings = try await settingsTask
            try Task.checkCancellation()
            bookStatus = book.status
            isTrashed = book.isTrashed
            if initialReadingPlace != nil, book.isTrashed || book.isSegmenting || book.isIngestFailed {
                returnBookIsUnavailable = true
                progressPhase = .reading
                return
            }
            isResegmenting = book.processing_kind == "resegment"
            indexStatus = book.index_status ?? "idle"
            bookSummariesComplete = book.hasCompletedSummary
            if chatScope == .book, !canChatBook {
                chatScope = .segment
            }
            bookTitle = book.title
            chineseBookTitle = book.chinese_title
            originalBookTitle = book.original_title
            globalTargetLanguage = settings.target_language
            eventTask = core.subscribeEvents(bookId: bookId) { [weak self] event in
                Task { @MainActor in
                    self?.handleEvent(event, core: core)
                }
            }
            guard book.status != "processing" else {
                progressPhase = .reading
                return
            }

            async let introTask: Void = refreshBookIntro(core: core)
            // Compat full slim catalog (no around) — intentional d383158 rollback.
            async let listTask = core.listSegments(bookId: bookId)
            let serverIndex: Int
            if openingForLookup {
                serverIndex = book.current_segment_index ?? 0
            } else {
                serverIndex = try await core.openBook(id: bookId).current_segment_index
            }
            try Task.checkCancellation()
            let page = try await listTask
            try Task.checkCancellation()
            await introTask
            try Task.checkCancellation()
            if bookIntro?.status == "idle" { await refreshBookIntro(core: core) }
            let list = page.segments

            let saved = ReadingProgressStore.shared.resumeIndex(
                bookId: bookId,
                serverIndex: serverIndex,
                segmentCount: page.total ?? list.count
            )
            let jumpedIn = openingForLookup || initialSegmentIndex != nil
            let opening = BookReadingItem.openingIndex(
                saved: saved,
                hasLocalProgress: ReadingProgressStore.shared.position(for: bookId) != nil || book.last_opened_at != nil,
                explicit: initialReadingPlace?.targetIndex(in: list) ?? initialSegmentIndex
            )
            let idx: Int? = list.isEmpty ? nil : (
                opening == BookReadingItem.introIndex ? opening
                    : list.first(where: { $0.idx == opening })?.idx ?? list.first?.idx
            )
            restoreTarget = idx
            // Pin before publishing the feed: the first layout lands on `idx`.
            onResume(idx)

            segments = list
            rebuildSortedSegmentIdxs()
            rebuildOutline()
            warmSummaryCache(from: list)
            summaryReadyCount = book.summary_ready_count ?? list.filter { $0.summary_status == "ready" }.count
            summaryTotalCount = book.summary_total_count ?? list.count
            summarizeState = book.summarize_state
            totalCharCount = book.total_char_count
            chunkTargetChars = book.chunk_target_chars
            suggestedChunkTarget = book.suggested_chunk_target
            bookLanguage = book.language
            bookTargetLanguage = book.target_language
            if let idx {
                // ⌘K / note / citation open: keep the pre-jump progress on the
                // bookshelf; only the feed scrolls to the jump target.
                let progressIdx = jumpedIn ? saved : idx
                if !openingForLookup || book.last_opened_at != nil {
                    ReadingProgressStore.shared.hydrate(bookId: bookId, index: progressIdx, total: list.count)
                }
                if jumpedIn {
                    lookupSavedIndex = saved
                    beginProgressSeek(at: idx, keepGateAtSavedIndex: openingForLookup)
                } else if confirmsPrimaryReading && !isTrashed {
                    ReaderPreferences.confirmReading(bookID: bookId)
                }
                topSegmentSelection = idx
                selectedIdx = idx
                selectSegment(idx)
                prefetchSummaries(around: idx, core: core, radius: 3)
                scheduleReadingHandoff()
            } else {
                progressPhase = .reading
                selectedIdx = nil
            }
        } catch is CancellationError {
            progressPhase = .reading
            return
        } catch {
            progressPhase = .reading
            let nsError = error as NSError
            if initialReadingPlace != nil, nsError.domain == "CoreClient", nsError.code == 404 {
                returnBookIsUnavailable = true
            }
            loadError = ConnectionError.userMessage(for: error, fallback: "加载失败，请重试。")
        }
    }

    func reload(
        core: CoreClient,
        initialSegmentIndex: Int? = nil,
        onResume: (Int?) -> Void = { _ in }
    ) async {
        await load(
            bookId: bookId,
            core: core,
            initialSegmentIndex: initialSegmentIndex,
            onResume: onResume
        )
    }

    /// Set when the pinned segment drives the selection, so the resulting
    /// `selectedIdx` change is not mistaken for a jump request.
    private var topSegmentSelection: Int?

    /// Hand the feed over from restoring to reading once it has settled on the
    /// resumed segment. Until then a stray pin from a still-materializing
    /// LazyVStack gets corrected rather than recorded.
    private func scheduleReadingHandoff() {
        restoreSettleTask?.cancel()
        restoreSettleTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled, progressPhase == .restoring else { return }
            let target = restoreTarget
            progressPhase = .reading
            restoreTarget = nil
            if let target { noteTopSegment(target) }
        }
    }

    /// Record the segment pinned to the top of the viewport. This is the only
    /// place reading progress is written — and only when the seek gate allows.
    func noteTopSegment(_ idx: Int) {
        guard progressPhase.recordsProgress else { return }
        guard !bookId.isEmpty, !segments.isEmpty else { return }
        if selectedIdx != idx {
            topSegmentSelection = idx
            selectedIdx = idx
        }
        guard progressCommitGate.shouldCommit(pinned: idx) else { return }
        progressReturnOffer = nil
        ReadingProgressStore.shared.record(
            bookId: bookId,
            index: idx,
            total: segments.count
        )
    }

    /// Intentional jump (search / catalog / citation / notes). Freezes progress
    /// commits until three further distinct pins have been read through, and
    /// may show the return-progress offer when leaving the saved position.
    var savedReadingIndex: Int? {
        ReadingProgressStore.shared.position(for: bookId)?.index ?? lookupSavedIndex
    }

    func beginProgressSeek(at landing: Int, keepGateAtSavedIndex: Bool = false) {
        let saved = savedReadingIndex
            ?? selectedIdx
            ?? landing
        progressCommitGate.beginSeek(at: landing, savedIndex: saved, keepGateAtSavedIndex: keepGateAtSavedIndex)
        syncProgressReturnOffer()
    }

    func endProgressSeek() {
        progressCommitGate.reset()
        progressReturnOffer = nil
    }

    /// User chose "返回": clear seek and report the saved index to scroll to.
    func confirmProgressReturn() -> Int? {
        guard let target = progressCommitGate.acceptReturn() else { return nil }
        progressReturnOffer = nil
        return target
    }

    /// User chose "留在此处": adopt the current pin as progress and resume
    /// normal recording.
    func dismissProgressReturnOffer(at currentIdx: Int, core: CoreClient? = nil) {
        progressCommitGate.adoptHere()
        progressReturnOffer = nil
        guard !bookId.isEmpty, !segments.isEmpty else { return }
        if !isTrashed {
            ReaderPreferences.confirmReading(bookID: bookId)
        }
        if openingForLookup, let core, !isTrashed {
            openingForLookup = false
            let confirmedBookId = bookId
            Task {
                guard (try? await core.openBook(id: confirmedBookId)) != nil,
                      let progress = ReadingProgressStore.shared.position(for: confirmedBookId) else { return }
                ReadingProgressStore.shared.record(
                    bookId: confirmedBookId, index: progress.index, total: progress.total, forceSync: true
                )
            }
        }
        ReadingProgressStore.shared.record(
            bookId: bookId,
            index: currentIdx,
            total: segments.count
        )
        if selectedIdx != currentIdx {
            topSegmentSelection = currentIdx
            selectedIdx = currentIdx
        }
    }

    private func syncProgressReturnOffer() {
        if progressCommitGate.offerVisible, let saved = progressCommitGate.savedIndex {
            progressReturnOffer = ProgressReturnOffer(savedIndex: saved)
        } else {
            progressReturnOffer = nil
        }
    }

    /// True when this selection came from the pinned segment, so the reader
    /// must not scroll in response to it.
    func consumeTopSegmentSelection(_ idx: Int) -> Bool {
        if topSegmentSelection == idx {
            topSegmentSelection = nil
            return true
        }
        return false
    }

    func flushProgressSave() async {
        await ReadingProgressStore.shared.flush(bookId: bookId)
    }

    func prefetchSummaries(around idx: Int, core: CoreClient, radius: Int = 3) {
        let sorted = segments.map(\.idx).sorted()
        guard let pos = sorted.firstIndex(of: idx) else { return }
        let start = max(0, pos - radius)
        let end = min(sorted.count - 1, pos + radius)
        let window = Array(sorted[start...end])
        let desired = Set(window)

        let obsoleteTaskIndices = summaryHydrateTasks.keys.filter { $0 != idx }
        for taskIdx in obsoleteTaskIndices {
            summaryHydrateTasks.removeValue(forKey: taskIdx)?.cancel()
            hydratingSummaryIndices.remove(taskIdx)
        }
        let obsoleteLoadingIndices = hydratingSummaryIndices.filter {
            !desired.contains($0)
        }
        for taskIdx in obsoleteLoadingIndices {
            hydratingSummaryIndices.remove(taskIdx)
        }

        // The visible segment wins the only eager request. Neighbours hydrate
        // serially at utility priority so a far jump cannot fan out seven DB reads.
        hydrateSummary(idx: idx, core: core)
        summaryPrefetchTask?.cancel()
        summaryPrefetchGeneration += 1
        let generation = summaryPrefetchGeneration
        let bookId = self.bookId
        let neighbours = window
            .filter { $0 != idx }
            .sorted { abs($0 - idx) < abs($1 - idx) }
        summaryPrefetchTask = Task(priority: .utility) { @MainActor [weak self] in
            guard let self else { return }
            for neighbour in neighbours {
                guard !Task.isCancelled else { return }
                guard self.summaryPrefetchGeneration == generation,
                      self.bookId == bookId,
                      let segment = self.segments.first(where: { $0.idx == neighbour }),
                      self.needsSummaryHydration(segment)
                else { continue }
                self.hydratingSummaryIndices.insert(neighbour)
                let detail = try? await core.fetchSegmentSummary(
                    bookId: bookId,
                    idx: neighbour
                )
                guard !Task.isCancelled,
                      self.summaryPrefetchGeneration == generation,
                      self.bookId == bookId
                else { return }
                self.hydratingSummaryIndices.remove(neighbour)
                if let detail {
                    self.mergeSummaryDetail(detail, at: neighbour)
                }
            }
            if self.summaryPrefetchGeneration == generation {
                self.summaryPrefetchTask = nil
            }
        }
    }

    func hydrateSummary(idx: Int, core: CoreClient) {
        guard let seg = segments.first(where: { $0.idx == idx }) else { return }
        if let json = seg.summary_json, !json.isEmpty {
            ensureSummaryParsed(idx: idx, json: json)
        }
        guard needsSummaryHydration(seg) else { return }
        guard !hydratingSummaryIndices.contains(idx) else { return }

        summaryHydrateTasks[idx]?.cancel()
        hydratingSummaryIndices.insert(idx)
        let bookId = self.bookId

        summaryHydrateTasks[idx] = Task.detached { [bookId] in
            let detail = try? await core.fetchSegmentSummary(bookId: bookId, idx: idx)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.summaryHydrateTasks.removeValue(forKey: idx)
                self.hydratingSummaryIndices.remove(idx)
                guard let detail else { return }
                self.mergeSummaryDetail(detail, at: idx)
            }
        }
    }

    private func needsSummaryHydration(_ seg: SegmentRow) -> Bool {
        seg.summary_status == "ready"
            && (seg.summary_json == nil || seg.summary_json?.isEmpty == true)
    }

    private func mergeSummaryDetail(_ detail: SegmentSummaryDetail, at idx: Int) {
        guard let i = segments.firstIndex(where: { $0.idx == idx }) else { return }
        var updated = segments[i]
        if let value = detail.summary_json, !value.isEmpty { updated.summary_json = value }
        if let value = detail.label { updated.label = value }
        if let value = detail.anchor_label { updated.anchor_label = value }
        if let value = detail.summary_provider { updated.summary_provider = value }
        if let value = detail.summary_model { updated.summary_model = value }
        if let value = detail.summary_tier { updated.summary_tier = value }
        if let value = detail.summary_duration_s { updated.summary_duration_s = value }
        if let value = detail.summary_llm_attempts { updated.summary_llm_attempts = value }
        if let value = detail.summary_failure_total { updated.summary_failure_total = value }
        if let value = detail.summary_quality_relaxed { updated.summary_quality_relaxed = value }
        if let status = detail.summary_status { updated.summary_status = status }
        fillCatalogPreviewIfNeeded(&updated)
        segments[i] = updated
        syncCurrentSegment(from: updated)
        patchOutlineSegment(updated)
        if let json = updated.summary_json, !json.isEmpty {
            ensureSummaryParsed(idx: idx, json: json)
        }
    }

    private func fillCatalogPreviewIfNeeded(_ segment: inout SegmentRow) {
        if segment.summary_preview == nil || segment.summary_preview?.isEmpty == true {
            segment.summary_preview = SegmentCatalogPreview.fromSummaryJSON(segment.summary_json)
        }
        if segment.bullet_labels == nil || segment.bullet_labels?.isEmpty == true {
            let labels = SegmentReadyEventParser.parseBulletLabels(segment.summary_json)
            if !labels.isEmpty {
                segment.bullet_labels = labels
            }
        }
    }

    private func clearSummaryCache() {
        for task in summaryParseTasks.values {
            task.cancel()
        }
        summaryParseTasks.removeAll()
        parsedSummaryCache = [:]
        parsedSummarySourceJSON.removeAll()
        parsingSummaryJSON.removeAll()
        parsingSummaryIndices.removeAll()
        summaryParseGeneration.removeAll()
    }

    private func invalidateParsedSummary(idx: Int) {
        summaryParseTasks[idx]?.cancel()
        summaryParseTasks.removeValue(forKey: idx)
        parsedSummaryCache.removeValue(forKey: idx)
        parsedSummarySourceJSON.removeValue(forKey: idx)
        parsingSummaryJSON.removeValue(forKey: idx)
        parsingSummaryIndices.remove(idx)
        summaryParseGeneration[idx] = (summaryParseGeneration[idx] ?? 0) + 1
    }

    private func ensureSummaryParsed(idx: Int, json: String) {
        scheduleSummaryParse(idx: idx, json: json)
    }

    private func nextSummaryParseGeneration(idx: Int) -> Int {
        let generation = (summaryParseGeneration[idx] ?? 0) + 1
        summaryParseGeneration[idx] = generation
        return generation
    }

    private func scheduleSummaryParse(idx: Int, json: String) {
        if parsedSummaryCache[idx] != nil, parsedSummarySourceJSON[idx] == json {
            return
        }
        if parsingSummaryJSON[idx] == json {
            return
        }

        summaryParseTasks[idx]?.cancel()
        let generation = nextSummaryParseGeneration(idx: idx)
        parsingSummaryIndices.insert(idx)
        parsingSummaryJSON[idx] = json
        summaryParseTasks[idx] = Task.detached { [weak self] in
            let parsed = ParsedSummary(json: json)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.applyParsedSummary(
                    idx: idx,
                    json: json,
                    parsed: parsed,
                    generation: generation
                )
            }
        }
    }

    private func applyParsedSummary(
        idx: Int,
        json: String,
        parsed: ParsedSummary?,
        generation: Int
    ) {
        guard summaryParseGeneration[idx] == generation else { return }
        if parsingSummaryJSON[idx] == json {
            parsingSummaryJSON.removeValue(forKey: idx)
            summaryParseTasks.removeValue(forKey: idx)
        }
        parsingSummaryIndices.remove(idx)
        guard let parsed else { return }
        var cache = parsedSummaryCache
        cache[idx] = parsed
        parsedSummaryCache = cache
        parsedSummarySourceJSON[idx] = json
    }

    private func warmSummaryCache(from list: [SegmentRow]) {
        let items = list.compactMap { segment -> (idx: Int, json: String)? in
            guard let json = segment.summary_json, !json.isEmpty else { return nil }
            return (segment.idx, json)
        }
        guard !items.isEmpty else { return }

        var generations: [Int: Int] = [:]
        parsingSummaryIndices.formUnion(items.map(\.idx))
        for item in items {
            parsingSummaryJSON[item.idx] = item.json
            generations[item.idx] = nextSummaryParseGeneration(idx: item.idx)
        }
        Task.detached { [weak self] in
            let parsed = ParsedSummary.parseBatch(items)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self else { return }
                for item in items {
                    self.applyParsedSummary(
                        idx: item.idx,
                        json: item.json,
                        parsed: parsed[item.idx],
                        generation: generations[item.idx] ?? 0
                    )
                }
            }
        }
    }

    /// Apply list meta only — never fetch or cache raw_text / translation in `segments[]`.
    func selectSegment(_ idx: Int) {
        currentSegment = segments.first(where: { $0.idx == idx })
    }

    /// Peek only — must not mutate LRU order during SwiftUI `body` evaluation.
    func cachedSource(for idx: Int) -> SegmentSourceBody? {
        sourceCache[idx]
    }

    func isSourceLoading(idx: Int) -> Bool {
        loadingSourceIndices.contains(idx)
    }

    func isSourceRefreshing(idx: Int) -> Bool {
        refreshingSourceIndices.contains(idx)
    }

    private func clearAllSourceCache() {
        sourcePrefetchTask?.cancel()
        sourcePrefetchTask = nil
        sourcePrefetchGeneration += 1
        sourceUIRefreshTask?.cancel()
        sourceUIRefreshTask = nil
        for task in detailTasks.values {
            task.cancel()
        }
        detailTasks.removeAll()
        sourceCache.removeAll()
        sourceCacheOrder.removeAll()
        loadingSourceIndices.removeAll()
        refreshingSourceIndices.removeAll()
        bumpSourceCacheVersion()
    }

    private func storeSourceCache(_ body: SegmentSourceBody) {
        sourceCache[body.idx] = body
        sourceCacheOrder.removeAll { $0 == body.idx }
        sourceCacheOrder.append(body.idx)
        while sourceCacheOrder.count > effectiveCacheLimit {
            let evict = sourceCacheOrder.removeFirst()
            sourceCache.removeValue(forKey: evict)
        }
        scheduleSourceUIRefresh()
    }

    /// On-demand original text; results stay in per-segment cache (not `segments[]`).
    func fetchSource(idx: Int, core: CoreClient, force: Bool = false, translationOnly: Bool = false) {
        guard idx >= 0 else { return }
        if !force, cachedSource(for: idx) != nil { return }

        detailTasks[idx]?.cancel()

        let existing = sourceCache[idx]
        let keepExistingRaw = existing != nil && !(existing?.rawText.isEmpty ?? true)

        if translationOnly && keepExistingRaw {
            refreshingSourceIndices.insert(idx)
        } else if force && keepExistingRaw {
            refreshingSourceIndices.insert(idx)
        } else {
            loadingSourceIndices.insert(idx)
        }
        // Coalesce with in-flight neighbour completions — do not @Publish here.
        scheduleSourceUIRefresh()

        let bookId = self.bookId
        detailTasks[idx] = Task.detached { [bookId] in
            let fresh = try? await core.getSegment(bookId: bookId, idx: idx)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.detailTasks.removeValue(forKey: idx)
                self.loadingSourceIndices.remove(idx)
                self.refreshingSourceIndices.remove(idx)
                guard let fresh else {
                    self.scheduleSourceUIRefresh()
                    return
                }
                let rawText = fresh.raw_text ?? ""
                let translation = fresh.translation ?? ""
                let body: SegmentSourceBody
                if translationOnly, let existing, existing.idx == idx {
                    body = SegmentSourceBody(
                        idx: idx,
                        rawText: existing.rawText,
                        translation: translation,
                        illustrations: existing.illustrations
                    )
                } else {
                    body = SegmentSourceBody(
                        idx: idx,
                        rawText: rawText,
                        translation: translation,
                        illustrations: fresh.illustrations ?? []
                    )
                }
                self.storeSourceCache(body)
            }
        }
    }

    /// Serial neighbour prefetch awaits one segment before starting the next.
    private func fetchSourceAwaiting(idx: Int, core: CoreClient) async {
        if cachedSource(for: idx) != nil { return }
        if loadingSourceIndices.contains(idx), let existing = detailTasks[idx] {
            await existing.value
            return
        }
        fetchSource(idx: idx, core: core)
        if let task = detailTasks[idx] {
            await task.value
        }
    }

    func startSummarize(
        core: CoreClient, summaryTier: SummaryTier = .normal
    ) async throws {
        try await core.startSummarize(
            bookId: bookId, summaryTier: summaryTier
        )
        summarizeState = "queued"
        for seg in segments where seg.summary_status == "failed" || seg.summary_status == "error" {
            applySegmentStatus(idx: seg.idx, status: "pending")
        }
        NotificationCenter.default.post(name: .luminaLibraryRefresh, object: nil)
    }

    func stopSummarize(core: CoreClient) async throws {
        try await core.stopSummarize(bookId: bookId)
        markSummarizePaused()
        NotificationCenter.default.post(name: .luminaLibraryRefresh, object: nil)
    }

    func markSummarizePaused() {
        if summarizeState == "running" || summarizeState == "queued" {
            summarizeState = "paused"
        }
    }

    /// Whole-book index is built on demand only; nothing queues it in the background.
    func buildBookIndex(core: CoreClient) async {
        guard bookSummariesComplete, indexStatus != "building" else { return }
        indexStatus = "building"
        do {
            try await core.buildBookIndex(bookId: bookId)
        } catch {
            guard let message = error.userFacingMessage else { return }
            indexStatus = "error"
            chatStatus = "建全书索引失败：\(message)"
        }
    }

    func retrySegment(
        _ idx: Int,
        summaryTier: SummaryTier? = nil,
        core: CoreClient
    ) async throws {
        guard !isTrashed else {
            throw NSError(domain: "Lumina.Trash", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "请先从垃圾桶恢复这本书，再进行此操作"])
        }
        try await core.retrySegment(
            bookId: bookId,
            idx: idx,
            summaryTier: summaryTier
        )
        applySegmentStatus(idx: idx, status: "pending")
        summarizeState = "queued"
        NotificationCenter.default.post(name: .luminaLibraryRefresh, object: nil)
    }

    func clearChecks() {
        checkedSegmentIndices = []
    }

    func selectAllChecks() {
        checkedSegmentIndices = Set(segments.map(\.idx))
    }

    func toggleCheck(_ idx: Int) {
        if checkedSegmentIndices.contains(idx) {
            checkedSegmentIndices.remove(idx)
        } else {
            checkedSegmentIndices.insert(idx)
        }
    }

    func toggleOutlineKey(_ key: String) {
        if collapsedOutlineKeys.contains(key) {
            collapsedOutlineKeys.remove(key)
        } else {
            collapsedOutlineKeys.insert(key)
        }
        rebuildOutline()
    }

    var canBulkToggleOutline: Bool {
        outlineRows.contains(where: \.isHeader)
    }

    /// Affordance label: expand when every foldable header is collapsed.
    var outlineBulkToggleShowsExpand: Bool {
        let keys = SegmentOutlinePolicy.allFoldableKeys(in: segments)
        return SegmentOutlinePolicy.isFullyCollapsed(
            collapsed: collapsedOutlineKeys,
            foldableKeys: keys
        )
    }

    func toggleOutlineBulk() {
        let keys = SegmentOutlinePolicy.allFoldableKeys(in: segments)
        guard !keys.isEmpty else { return }
        collapsedOutlineKeys = SegmentOutlinePolicy.applyingBulkToggle(
            collapsed: collapsedOutlineKeys,
            foldableKeys: keys
        )
        rebuildOutline()
    }

    func revealOutline(for idx: Int?) {
        guard let idx else { return }
        let keys = SegmentOutlinePolicy.keysToReveal(for: idx, in: segments)
        guard !keys.isEmpty else { return }
        var changed = false
        for key in keys where collapsedOutlineKeys.contains(key) {
            collapsedOutlineKeys.remove(key)
            changed = true
        }
        if changed {
            rebuildOutline()
        }
    }

    func rebuildOutline() {
        outlineRows = SegmentOutlinePolicy.build(
            segments: segments,
            collapsed: collapsedOutlineKeys
        )
        outlineRebuildCount += 1
    }

    /// Update one visible leaf without rebuilding the chapter tree.
    /// Falls back to full rebuild when chapter/heading identity changed.
    func patchOutlineSegment(_ segment: SegmentRow) {
        if let existing = outlineRows.first(where: { $0.segment?.idx == segment.idx })?.segment,
           SegmentOutlinePolicy.structureChanged(from: existing, to: segment) {
            rebuildOutline()
            return
        }
        var rows = outlineRows
        if SegmentOutlinePolicy.replaceSegment(segment, in: &rows) {
            outlineRows = rows
            outlinePatchCount += 1
        }
        // Collapsed-away leaves stay stale until expand → rebuildOutline.
    }

    func enterSegmentSelectionMode() {
        isSegmentSelectionMode = true
    }

    func exitSegmentSelectionMode() {
        isSegmentSelectionMode = false
        clearChecks()
    }

    func toggleSegmentSelectionMode() {
        if isSegmentSelectionMode {
            exitSegmentSelectionMode()
        } else {
            enterSegmentSelectionMode()
        }
    }

    func retryCheckedSegments(core: CoreClient) async throws {
        guard !isTrashed else {
            throw NSError(domain: "Lumina.Trash", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "请先从垃圾桶恢复这本书，再进行此操作"])
        }
        let indices = Array(checkedSegmentIndices).sorted()
        guard !indices.isEmpty else { return }
        try await core.retrySegments(bookId: bookId, indices: indices)
        for idx in indices {
            applySegmentStatus(idx: idx, status: "pending")
        }
        summarizeState = "queued"
        exitSegmentSelectionMode()
        NotificationCenter.default.post(name: .luminaLibraryRefresh, object: nil)
    }

    func refreshBookIntro(core: CoreClient) async {
        guard !bookId.isEmpty else { return }
        let requestedBookId = bookId
        do {
            let intro = try await core.fetchBookIntro(bookId: requestedBookId)
            guard bookId == requestedBookId, !Task.isCancelled else { return }
            applyBookIntro(intro)
        } catch {
            // Keep a visible retry entry when loading the intro fails.
            guard bookId == requestedBookId, !Task.isCancelled else { return }
            if bookIntro?.status != "ready" {
                applyBookIntro(BookIntro(status: "failed", error: "AI 导读加载失败，请重试"))
            }
        }
    }

    func requestBookIntro(core: CoreClient) async throws {
        guard !isTrashed else {
            throw NSError(domain: "Lumina.Trash", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "请先从垃圾桶恢复这本书，再进行此操作"])
        }
        let requestedBookId = bookId
        let intro = try await core.generateBookIntro(bookId: requestedBookId)
        guard bookId == requestedBookId, !Task.isCancelled else { return }
        applyBookIntro(intro)
    }

    func applyBookIntro(_ intro: BookIntro) {
        guard intro.book_id == nil || intro.book_id == bookId else { return }
        // A GET started before generation must not overwrite a newer SSE state.
        if let current = bookIntro, current.status != "idle", intro.status == "idle" { return }
        if let currentDate = bookIntro?.updated_at, let incomingDate = intro.updated_at,
           incomingDate < currentDate { return }
        bookIntro = intro
    }

    func applyBookIntroEvent(_ event: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: event),
              let intro = try? JSONDecoder().decode(BookIntro.self, from: data) else {
            if let status = event["status"] as? String {
                var current = bookIntro ?? BookIntro(status: status)
                current.status = status
                current.source_text = event["source_text"] as? String ?? current.source_text
                current.error = event["error"] as? String
                applyBookIntro(current)
            }
            return
        }
        applyBookIntro(intro)
    }

    func regenerateAllSummaries(
        core: CoreClient, summaryTier: SummaryTier = .normal
    ) async throws {
        guard !isTrashed else {
            throw NSError(domain: "Lumina.Trash", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "请先从垃圾桶恢复这本书，再进行此操作"])
        }
        try await core.regenerateBookSummaries(
            bookId: bookId, summaryTier: summaryTier
        )
        for seg in segments {
            applySegmentStatus(idx: seg.idx, status: "pending")
        }
        summarizeState = "queued"
        bookSummariesComplete = false
        exitSegmentSelectionMode()
        NotificationCenter.default.post(name: .luminaLibraryRefresh, object: nil)
    }

    func resegmentBook(
        core: CoreClient,
        chunkTargetChars: Int,
        segmentTier: SegmentTier = .normal
    ) async throws {
        // Segment indices are about to change, so the recorded position is void.
        ReadingProgressStore.shared.forget(bookId: bookId)
        try await core.resegmentBook(
            bookId: bookId,
            chunkTargetChars: chunkTargetChars,
            segmentTier: segmentTier
        )
        bookStatus = "processing"
        isResegmenting = true
        isResegmentCancelling = false
        loadError = nil
        ingestProgress = IngestProgress(
            page: 0,
            total: 0,
            message: "正在重新分段…"
        )
        exitSegmentSelectionMode()
        NotificationCenter.default.post(name: .luminaLibraryRefresh, object: nil)
    }

    func applyBoundaryMove(
        result: SegmentBoundaryMoveResult,
        leftText: String,
        rightText: String
    ) {
        applyBoundarySide(
            idx: result.left_idx,
            charCount: result.left_char_count,
            anchor: result.left_anchor_label,
            chapter: result.left_chapter,
            status: result.left_status ?? "pending",
            rawText: leftText
        )
        applyBoundarySide(
            idx: result.right_idx,
            charCount: result.right_char_count,
            anchor: result.right_anchor_label,
            chapter: result.right_chapter,
            status: result.right_status ?? "pending",
            rawText: rightText
        )
    }

    private func applyBoundarySide(
        idx: Int,
        charCount: Int,
        anchor: String?,
        chapter: String?,
        status: String,
        rawText: String?
    ) {
        guard let i = segments.firstIndex(where: { $0.idx == idx }) else { return }
        var updated = segments[i]
        updated.summary_status = status
        updated.summary_json = nil
        updated.label = nil
        updated.translation = nil
        updated.char_count = charCount
        if let anchor { updated.anchor_label = anchor }
        updated.chapter = chapter
        segments[i] = updated
        syncCurrentSegment(from: updated)
        patchOutlineSegment(updated)
        invalidateParsedSummary(idx: idx)
        segmentRunningMetrics.removeValue(forKey: idx)
        if let rawText {
            storeSourceCache(
                SegmentSourceBody(idx: idx, rawText: rawText, translation: "")
            )
        }
    }

    func cancelResegment(core: CoreClient) async throws {
        guard isResegmenting, !isResegmentCancelling else { return }
        isResegmentCancelling = true
        do {
            try await core.cancelResegmentBook(bookId: bookId)
            ingestProgress = IngestProgress(page: 0, total: 0, message: "正在取消重新分段…")
        } catch {
            isResegmentCancelling = false
            throw error
        }
    }

    func cancelIngest(core: CoreClient) async throws {
        guard bookStatus == "processing", !isResegmenting, !isIngestCancelling else { return }
        isIngestCancelling = true
        do {
            try await core.cancelIngestBook(bookId: bookId)
            ingestProgress = IngestProgress(page: 0, total: 0, message: "正在取消导入…")
        } catch {
            isIngestCancelling = false
            throw error
        }
    }

    func sendChat(_ text: String, quote: String? = nil, core: CoreClient) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSending else { return }
        guard let idx = selectedIdx else { return }

        chatTask?.cancel()
        let task = Task { await performSendChat(trimmed, quote: quote, segmentIndex: idx, core: core) }
        chatTask = task
        await task.value
        if chatTask == task {
            chatTask = nil
        }
    }

    private func performSendChat(
        _ text: String,
        quote: String?,
        segmentIndex: Int,
        core: CoreClient
    ) async {
        isSending = true
        chatStatus = nil
        defer {
            isSending = false
            chatStatus = nil
        }

        messages.append(ChatMessage(role: "user", content: text))
        messages.append(ChatMessage(role: "assistant", content: ""))
        let assistantIndex = messages.count - 1

        do {
            let resp = try await core.chatStream(
                bookId: bookId,
                message: text,
                segmentIndex: segmentIndex,
                quote: quote,
                scope: chatScope.rawValue,
                onStatus: { status in
                    Task { @MainActor in
                        self.chatStatus = status
                    }
                }
            ) { token in
                Task { @MainActor in
                    guard assistantIndex < self.messages.count else { return }
                    self.messages[assistantIndex].content += token
                }
            }
            try Task.checkCancellation()
            guard assistantIndex < messages.count else { return }
            messages[assistantIndex].content = resp.answer
            messages[assistantIndex].citations = resp.citations
            messages[assistantIndex].applyMetrics(from: resp)
        } catch is CancellationError {
            if assistantIndex < messages.count, messages[assistantIndex].content.isEmpty {
                messages[assistantIndex].content = "已取消"
            }
        } catch let error as URLError where error.code == .cancelled {
            if assistantIndex < messages.count, messages[assistantIndex].content.isEmpty {
                messages[assistantIndex].content = "已取消"
            }
        } catch {
            guard assistantIndex < messages.count else { return }
            messages[assistantIndex].content = "深聊失败：\(error.localizedDescription)"
        }
    }

    func saveAsNote(_ content: String, core: CoreClient) async throws {
        let segmentId = selectedIdx == BookReadingItem.introIndex ? nil : currentSegment?.id
        guard selectedIdx == BookReadingItem.introIndex || segmentId != nil else {
            throw NSError(
                domain: "Lumina",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "请先选择段落"]
            )
        }
        _ = try await core.createNote(
            bookId: bookId,
            content: content,
            segmentId: segmentId,
            type: "ai"
        )
    }

    var exportBookTitle: String {
        bookTitle ?? "summary"
    }

    /// Current book title for the reader chrome; empty until the book loads.
    var displayBookTitle: String {
        (chineseBookTitle ?? bookTitle)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    func fetchExportMarkdown(
        core: CoreClient,
        includeNotes: Bool,
        mode: MarkdownExportMode = .full
    ) async throws -> String {
        try await BookMarkdownExporter.fetchMarkdown(
            core: core,
            bookId: bookId,
            summaryReadyCount: summaryReadyCount,
            includeNotes: includeNotes,
            mode: mode
        )
    }

    func segmentProgressMessage(for idx: Int, at now: Date = Date()) -> String? {
        guard let segment = segments.first(where: { $0.idx == idx }) else { return nil }
        switch segment.summary_status {
        case "running":
            if let metrics = segmentRunningMetrics[idx] {
                return SummaryMetricsFormatter.inProgressLabel(
                    startedAt: metrics.startedAt,
                    llmAttempt: metrics.llmAttempt,
                    maxLlmAttempts: metrics.maxLlmAttempts,
                    now: now
                )
            }
            return "摘要生成中…"
        case "failed", "error":
            return SummaryMetricsFormatter.failureLabel(
                durationS: segment.summary_duration_s,
                retryCount: segment.retry_count
            )
        default:
            return nil
        }
    }

    func activeSummarizeLabel(at now: Date = Date()) -> String? {
        guard let running = segments.first(where: { $0.summary_status == "running" }) else { return nil }
        let idx = running.idx
        guard let metrics = segmentRunningMetrics[idx] else {
            return "段 \(idx + 1) · 摘要生成中…"
        }
        let elapsed = max(0, now.timeIntervalSince(metrics.startedAt))
        var parts = ["段 \(idx + 1)", SummaryMetricsFormatter.duration(seconds: elapsed)]
        parts.append(
            SummaryMetricsFormatter.attemptLabel(
                attempt: metrics.llmAttempt,
                maxAttempts: metrics.maxLlmAttempts
            )
        )
        return parts.joined(separator: " · ")
    }

    var summarizeActivityLabel: String? {
        ReaderSummaryProgressPolicy.activityLabel(
            running: ReaderSummaryProgressPolicy.runningCount(in: segments),
            queued: ReaderSummaryProgressPolicy.queuedCount(
                in: segments, summarizeState: summarizeState
            )
        )
    }

    private func applySegmentStatus(idx: Int, status: String, label: String? = nil, event: [String: Any]? = nil) {
        guard let i = segments.firstIndex(where: { $0.idx == idx }) else { return }
        var updated = segments[i]
        updated.summary_status = status
        if let label { updated.label = label }
        if let retry = event?["retry_count"] as? Int {
            updated.retry_count = retry
        }
        if let duration = event?["summary_duration_s"] as? Double {
            updated.summary_duration_s = duration
        } else if let duration = event?["summary_duration_s"] as? Int {
            updated.summary_duration_s = Double(duration)
        }
        segments[i] = updated
        syncCurrentSegment(from: updated)
        patchOutlineSegment(updated)
        if status == "running" {
            let startedAt: Date
            if let startedAtStr = event?["started_at"] as? String,
               let parsed = SummaryMetricsFormatter.parseISO8601(startedAtStr) {
                startedAt = parsed
            } else {
                startedAt = Date()
            }
            segmentRunningMetrics[idx] = SegmentRunningMetrics(
                startedAt: startedAt,
                llmAttempt: 1,
                maxLlmAttempts: nil
            )
        } else if status == "ready" {
            segmentRunningMetrics.removeValue(forKey: idx)
        } else if status == "pending" {
            segmentRunningMetrics.removeValue(forKey: idx)
        } else if status == "failed" || status == "error" {
            segmentRunningMetrics.removeValue(forKey: idx)
        }
    }

    private func applySegmentReady(idx: Int, event: [String: Any]) {
        guard let i = segments.firstIndex(where: { $0.idx == idx }) else { return }
        var updated = segments[i]
        updated.summary_status = (event["summary_status"] as? String) ?? "ready"
        if let label = event["label"] as? String { updated.label = label }
        if let summaryJSON = SegmentReadyEventParser.extractSummaryJSON(from: event) {
            updated.summary_json = summaryJSON
        }
        if let anchor = (event["anchor_label"] as? String) ?? (event["anchor"] as? String) {
            updated.anchor_label = anchor
        }
        if let provider = event["summary_provider"] as? String { updated.summary_provider = provider }
        if let model = event["summary_model"] as? String { updated.summary_model = model }
        if let tier = event["summary_tier"] as? String { updated.summary_tier = tier }
        if let duration = event["summary_duration_s"] as? Double {
            updated.summary_duration_s = duration
        } else if let duration = event["summary_duration_s"] as? Int {
            updated.summary_duration_s = Double(duration)
        }
        if let attempts = event["summary_llm_attempts"] as? Int {
            updated.summary_llm_attempts = attempts
        }
        if let relaxed = event["summary_quality_relaxed"] as? Bool {
            updated.summary_quality_relaxed = relaxed
        } else if let relaxed = event["summary_quality_relaxed"] as? Int {
            updated.summary_quality_relaxed = relaxed != 0
        }
        fillCatalogPreviewIfNeeded(&updated)
        segments[i] = updated
        syncCurrentSegment(from: updated)
        patchOutlineSegment(updated)
        segmentRunningMetrics.removeValue(forKey: idx)
        if let json = updated.summary_json, !json.isEmpty {
            ensureSummaryParsed(idx: idx, json: json)
        }
    }

    private func syncCurrentSegment(from segment: SegmentRow) {
        guard selectedIdx == segment.idx else { return }
        currentSegment = segment
    }

    func handleEvent(_ event: [String: Any], core: CoreClient) {
        if let ready = event["summary_ready_count"] as? Int {
            summaryReadyCount = ready
        }
        if let total = event["summary_total_count"] as? Int {
            summaryTotalCount = total
        }
        if summaryTotalCount > 0 {
            bookSummariesComplete = summaryReadyCount >= summaryTotalCount
            if bookSummariesComplete {
                summarizeState = "summarized"
            }
            if !bookSummariesComplete, chatScope == .book {
                chatScope = .segment
            }
        }

        if let state = event["summarize_state"] as? String {
            summarizeState = state
        }

        let type = event["type"] as? String
        switch type {
        case "summarize_resumed":
            if summarizeState != "running" {
                summarizeState = "queued"
            }
        case "resegment_started":
            isResegmenting = true
            isResegmentCancelling = false
            if let target = event["chunk_target_chars"] as? Int {
                chunkTargetChars = target
            }
            ingestProgress = IngestProgress(page: 0, total: 0, message: "正在重新分段…")
        case "ingest_progress":
            let page = event["page"] as? Int ?? 0
            let total = event["total"] as? Int ?? 0
            let message = event["message"] as? String ?? ""
            ingestProgress = IngestProgress(page: page, total: total, message: message)
        case "ingest_complete":
            ingestProgress = nil
            isIngestCancelling = false
            let wasResegmented = event["resegmented"] as? Bool == true
            if wasResegmented {
                messages = []
                selectedIdx = 0
                isResegmenting = false
                isResegmentCancelling = false
                indexStatus = "idle"
                bookSummariesComplete = false
                chatScope = .segment
                NotificationCenter.default.post(name: .luminaLibraryRefresh, object: nil)
            }
            Task {
                await reload(
                    core: core,
                    initialSegmentIndex: wasResegmented ? 0 : selectedIdx
                )
            }
        case "ingest_failed":
            ingestProgress = nil
            isIngestCancelling = false
            bookStatus = "error"
            loadError = event["message"] as? String ?? "文档解析失败"
        case "ingest_cancelled":
            ingestProgress = nil
            isIngestCancelling = false
            bookStatus = "error"
            loadError = event["message"] as? String ?? "已取消导入"
            NotificationCenter.default.post(name: .luminaLibraryRefresh, object: nil)
        case "resegment_failed":
            ingestProgress = nil
            isResegmenting = false
            isResegmentCancelling = false
            bookStatus = event["status"] as? String ?? "reading"
            loadError = event["message"] as? String ?? "重新分段失败"
            NotificationCenter.default.post(name: .luminaLibraryRefresh, object: nil)
        case "resegment_cancelled":
            ingestProgress = nil
            isResegmenting = false
            isResegmentCancelling = false
            bookStatus = event["status"] as? String ?? "reading"
            loadError = nil
            NotificationCenter.default.post(name: .luminaLibraryRefresh, object: nil)
            Task { await reload(core: core, initialSegmentIndex: selectedIdx) }
        case "segment_status":
            guard let idx = SegmentReadyEventParser.eventIndex(from: event),
                  let status = event["status"] as? String else { return }
            applySegmentStatus(idx: idx, status: status, event: event)
            if status == "running" {
                summarizeState = "running"
            }
        case "segment_summarize_progress", "segment_summary_progress":
            guard let idx = SegmentReadyEventParser.eventIndex(from: event) else { return }
            var metrics = segmentRunningMetrics[idx] ?? SegmentRunningMetrics(
                startedAt: Date(),
                llmAttempt: 1,
                maxLlmAttempts: nil
            )
            if let attempt = event["llm_attempt"] as? Int {
                metrics.llmAttempt = attempt
            } else if let attempt = event["attempt"] as? Int {
                metrics.llmAttempt = attempt
            }
            if let maxAttempts = event["max_llm_attempts"] as? Int {
                metrics.maxLlmAttempts = maxAttempts
            } else if let maxAttempts = event["max_attempts"] as? Int {
                metrics.maxLlmAttempts = maxAttempts
            }
            segmentRunningMetrics[idx] = metrics
        case "segment_ready":
            guard let idx = SegmentReadyEventParser.eventIndex(from: event) else { return }
            applySegmentReady(idx: idx, event: event)
            if let seg = segments.first(where: { $0.idx == idx }), needsSummaryHydration(seg) {
                hydrateSummary(idx: idx, core: core)
            }
        case "intro_progress", "intro_ready", "intro_skipped", "intro_failed":
            applyBookIntroEvent(event)
        case "segment_boundary_moved":
            let leftIdx = event["left_idx"] as? Int ?? SegmentReadyEventParser.eventIndex(from: event)
            guard let leftIdx else { return }
            let rightIdx = event["right_idx"] as? Int ?? leftIdx + 1
            applyBoundarySide(
                idx: leftIdx,
                charCount: event["left_char_count"] as? Int ?? 0,
                anchor: event["left_anchor_label"] as? String,
                chapter: event["left_chapter"] as? String,
                status: (event["left_status"] as? String) ?? "pending",
                rawText: nil
            )
            applyBoundarySide(
                idx: rightIdx,
                charCount: event["right_char_count"] as? Int ?? 0,
                anchor: event["right_anchor_label"] as? String,
                chapter: event["right_chapter"] as? String,
                status: (event["right_status"] as? String) ?? "pending",
                rawText: nil
            )
            fetchSource(idx: leftIdx, core: core, force: true)
            fetchSource(idx: rightIdx, core: core, force: true)
        case "book_index_ready", "book_index_progress":
            if let status = event["index_status"] as? String {
                indexStatus = status
                bookSummariesComplete = bookSummariesComplete || status == "ready"
                if chatScope == .book, !canChatBook {
                    chatScope = .segment
                }
            }
        case "translation_ready":
            guard let idx = SegmentReadyEventParser.eventIndex(from: event) else { return }
            if let translation = event["translation"] as? String {
                let rawText = sourceCache[idx]?.rawText ?? ""
                let body = SegmentSourceBody(
                    idx: idx,
                    rawText: rawText,
                    translation: translation,
                    illustrations: sourceCache[idx]?.illustrations ?? []
                )
                storeSourceCache(body)
                refreshingSourceIndices.remove(idx)
            } else if loadingSourceIndices.contains(idx) || sourceCache[idx] != nil {
                fetchSource(idx: idx, core: core, force: true, translationOnly: true)
            }
        default:
            break
        }
    }
}
