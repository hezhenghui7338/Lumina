import SwiftUI
import UniformTypeIdentifiers
import AppKit

struct BookshelfView: View {
    @EnvironmentObject private var core: CoreClient
    @ObservedObject var viewModel: LibraryViewModel
    @Binding var selectedBookId: String?

    var onImport: () -> Void
    var onImportPaths: ([String]) -> Void
    var onImportURLs: () -> Void
    var onImportText: () -> Void
    var onSearch: () -> Void
    var onShowAllNotes: () -> Void
    var onStartSummarize: (SummaryTier) -> Void
    var onStopSummarize: () -> Void

    @State private var bookPendingDelete: BookSummary?
    @State private var bookPendingTitleEdit: BookSummary?
    @State private var showFillTitlesConfirm = false
    @State private var requestingTitleFill = false
    @State private var actionError: String?
    @State private var isSelectionMode = false
    @State private var checkedBookIds: Set<String> = []
    @State private var batchDeleteCount: Int?
    @State private var batchDeleteIds: [String] = []
    @State private var lifecycleBusy = false
    @State private var bookPendingExport: BookSummary?
    @State private var bookPendingResegment: BookSummary?
    @State private var resegmentTargetChars = 4000
    @State private var resegmentTier: SegmentTier = .normal
    @State private var isResegmentSubmitting = false
    @State private var exportIncludeNotes = false
    @State private var exportMode = MarkdownExportMode.full
    @State private var exportDocument = MarkdownExportDocument(text: "")
    @State private var showFileExporter = false
    @State private var exportDefaultFilename = "summary.md"
    @State private var exportFallbackBookTitle = ""
    @State private var shouldPresentFileExporter = false
    @State private var exportFeedback: ExportFeedback?
    @State private var summarizeActionInFlight = false
    @State private var showAdvancedStartConfirm = false
    @State private var showSummarizePopover = false
    @State private var dropTargeted = false
    @State private var isEditingPageNumber = false
    @State private var pageNumberDraft = ""
    @State private var showAskLibrary = false
    @FocusState private var titleFilterFocused: Bool
    @FocusState private var pageNumberFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            bookshelfControls
            if canShowResume, let book = ReadingContinuity.resumeBook(
                in: viewModel.books,
                preferredID: ReaderPreferences.resumeBookID
            ) {
                resumeReadingButton(for: book)
            }
            if isSelectionMode {
                selectionToolbar
                Divider()
            }
            Group {
                if viewModel.showsTrash && viewModel.trashLoading && viewModel.trashBooks.isEmpty {
                    ProgressView("加载垃圾桶…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if viewModel.showsTrash, let error = viewModel.trashError {
                    ContentUnavailableView {
                        Label("垃圾桶加载失败", systemImage: "exclamationmark.triangle")
                    } description: { Text(error) } actions: {
                        Button("重试") { Task { await viewModel.loadTrash(using: core) } }
                    }
                } else if viewModel.matchedBooks.isEmpty {
                    emptyState
                } else if viewModel.viewMode == .grid {
                    bookGrid
                } else {
                    bookList
                }
            }
            .tourAnchor(.bookshelf)
            .background(dropTargeted ? LuminaTheme.accentMuted.opacity(0.45) : Color.clear)
            if viewModel.showsPagination {
                paginationBar
            }
        }
        .navigationTitle(viewModel.showsTrash ? "垃圾桶" : viewModel.query.title)
        .toolbar { toolbarContent }
        .sheet(isPresented: $showAskLibrary) {
            AskLibraryView { bookId in selectedBookId = bookId }
        }
        .onAppear {
            // macOS often autofocuses the first TextField; clear so ←/→ page.
            titleFilterFocused = false
        }
        .onChange(of: viewModel.pagedBooks.map(\.id)) { _, _ in
            syncCheckedBooks()
        }
        .onChange(of: viewModel.showsTrash) { _, _ in
            exitSelectionMode()
            showAskLibrary = false
            showSummarizePopover = false
        }
        .onChange(of: viewModel.titleQuery) { _, _ in
            viewModel.resetPage()
        }
        .onChange(of: viewModel.query) { _, _ in
            titleFilterFocused = false
        }
        .confirmationDialog(
            "确定彻底删除这本书？",
            isPresented: Binding(
                get: { bookPendingDelete != nil },
                set: { if !$0 { bookPendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let book = bookPendingDelete {
                Button("彻底删除《\(book.primaryTitle)》", role: .destructive) {
                    Task { await confirmDelete(book) }
                }
            }
            Button("取消", role: .cancel) { bookPendingDelete = nil }
        } message: {
            Text("将删除本地副本、摘要、笔记和聊天记录，且不可恢复。")
        }
        .confirmationDialog(
            batchDeleteTitle,
            isPresented: Binding(
                get: { batchDeleteCount != nil },
                set: { if !$0 { batchDeleteCount = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let count = batchDeleteCount {
                Button("彻底删除 \(count) 本书", role: .destructive) {
                    let ids = batchDeleteIds
                    batchDeleteCount = nil
                    Task { await confirmBatchDelete(ids) }
                }
            }
            Button("取消", role: .cancel) { batchDeleteCount = nil }
        } message: {
            Text("将删除本地副本、摘要、笔记和聊天记录，且不可恢复。")
        }
        .sheet(item: $bookPendingTitleEdit) { book in
            BookTitleEditor(book: book) { original, chinese in
                try await viewModel.updateBookTitles(book, originalTitle: original, chineseTitle: chinese, using: core)
            }
        }
        .confirmationDialog("补齐中文书名", isPresented: $showFillTitlesConfirm, titleVisibility: .visible) {
            Button("开始补齐") { Task { await fillChineseTitles() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将为书库中 \(booksEligibleForTitleFill) 本英文书补齐中文书名。")
        }
        .alert("出错了", isPresented: Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } }
        )) {
            Button("好") { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
        .confirmationDialog(
            "高级摘要",
            isPresented: $showAdvancedStartConfirm,
            titleVisibility: .visible
        ) {
            Button("开始高级摘要") { onStartSummarize(.advanced) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将用高级模型补齐尚未摘要的段落，消耗更多计算与 API。已有摘要不会被覆盖。")
        }
        .exportFeedbackAlert($exportFeedback)
        .sheet(item: $bookPendingExport, onDismiss: presentFileExporterIfNeeded) { book in
            ExportSheet(
                isPresented: Binding(
                    get: { bookPendingExport != nil },
                    set: { if !$0 { bookPendingExport = nil } }
                ),
                includeNotes: $exportIncludeNotes,
                mode: $exportMode,
                summaryReadyCount: book.summaryReady,
                summaryTotalCount: book.summaryTotal,
                onFetchMarkdown: {
                    try await BookMarkdownExporter.fetchMarkdown(
                        core: core,
                        bookId: book.id,
                        summaryReadyCount: book.summaryReady,
                        includeNotes: exportIncludeNotes,
                        mode: exportMode
                    )
                },
                onMarkdownReady: { markdown in
                    exportDocument = MarkdownExportDocument(text: markdown)
                    exportDefaultFilename = BookMarkdownExporter.defaultFilename(
                        for: book.title,
                        mode: exportMode
                    )
                    exportFallbackBookTitle = book.title
                    shouldPresentFileExporter = true
                    bookPendingExport = nil
                },
                onError: { actionError = $0 }
            )
        }
        .sheet(item: $bookPendingResegment) { book in
            ResegmentBookSheet(
                bookTitle: book.title,
                targetChars: $resegmentTargetChars,
                segmentTier: $resegmentTier,
                isPresented: Binding(
                    get: { bookPendingResegment != nil },
                    set: { if !$0 { bookPendingResegment = nil } }
                ),
                isSubmitting: isResegmentSubmitting,
                onSubmit: { submitResegment(book) }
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
        .background(
            BookshelfKeyMonitorBridge { delta in
                if delta < 0 {
                    viewModel.previousPage()
                } else if delta > 0 {
                    viewModel.nextPage()
                }
            }
        )
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if viewModel.showsTrash {
            ToolbarItemGroup(placement: .primaryAction) {
                if !viewModel.matchedBooks.isEmpty {
                    Button { toggleSelectionMode() } label: {
                        Label(isSelectionMode ? "退出多选" : "多选", systemImage: "checklist")
                    }
                }
                Button("清空垃圾桶…", role: .destructive) {
                    preparePermanentDelete(viewModel.trashBooks.map(\.id))
                }
                .disabled(viewModel.trashBooks.isEmpty || lifecycleBusy || viewModel.trashLoading)
            }
        } else {
            ordinaryToolbarContent
        }
    }

    @ToolbarContentBuilder
    private var ordinaryToolbarContent: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Button("导入书籍…", action: onImport)
                Button("从网址导入…", action: onImportURLs)
                Button("粘贴文本…", action: onImportText)
            } label: {
                Label("导入", systemImage: "square.and.arrow.down")
            }
            .help("导入书籍")
            .menuIndicator(.hidden)
            .labelStyle(.iconOnly)
            .foregroundStyle(LuminaTheme.accent)
        }
        ToolbarItemGroup(placement: .automatic) {
            Button { showAskLibrary = true } label: {
                Label("问书库", systemImage: "books.vertical.circle")
            }
            .help("统计、找书与整理标签")
            if let overview = viewModel.summarizeOverview,
               SummarizeActivityChip.shouldShow(activeCount: overview.activeCount) {
                SummarizeActivityChip(
                    running: overview.counts.running,
                    queued: overview.counts.queued,
                    indexing: overview.indexingCount,
                    stalledReason: overview.stalled_reason,
                    isBusy: summarizeActionInFlight,
                    onStatusTap: {
                        viewModel.selectFacet(
                            SummarizeActivityNavigationPolicy.destinationCollection
                        )
                    }
                ) {
                    Task { await stopAllSummarize() }
                }
                .disabled(summarizeActionInFlight)
            }

            if !viewModel.matchedBooks.isEmpty {
                Button { toggleSelectionMode() } label: {
                    Image(systemName: isSelectionMode ? "checklist.checked" : "checklist")
                }
                .help(isSelectionMode ? "退出多选" : "多选")
            }

            Button(action: onSearch) {
                Label("搜索", systemImage: "magnifyingglass")
            }
            .help("跨书搜索（\(ShortcutStore.shared.display(for: .globalSearch))）")

            Button { showFillTitlesConfirm = true } label: {
                Label("补齐中文书名…", systemImage: "character.bubble")
            }
            .help("为书库中缺少中文名的英文书补译书名")
            .disabled(requestingTitleFill || booksEligibleForTitleFill == 0)

            Button(action: onShowAllNotes) {
                Label("全部笔记", systemImage: "note.text")
            }

            Button {
                showSummarizePopover.toggle()
            } label: {
                Label("摘要", systemImage: "text.alignleft")
            }
            .popover(isPresented: $showSummarizePopover, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    SummarizeChevronSplit(title: "全部开始摘要") {
                        showSummarizePopover = false
                        onStartSummarize(.normal)
                    } advancedMenu: {
                        Button("高级摘要（仅未摘要）") {
                            showSummarizePopover = false
                            showAdvancedStartConfirm = true
                        }
                    }
                    Button("全部停止摘要", action: {
                        showSummarizePopover = false
                        onStopSummarize()
                    })
                    .buttonStyle(.plain)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                }
                .padding(10)
            }
            .help("点「全部开始摘要」立即正常档；点旁边箭头才展开高级（悬停不弹出）")
        }
    }

    private var bookshelfControls: some View {
        HStack(spacing: 10) {
            TextField("筛选书名", text: $viewModel.titleQuery)
                .textFieldStyle(.roundedBorder)
                .focused($titleFilterFocused)
                .frame(maxWidth: 240)
            if viewModel.showsTrash {
                Text("按移入时间倒序").font(.caption).foregroundStyle(.secondary)
            } else {
            Picker("排序", selection: sortBinding) {
                ForEach(LibrarySort.allCases) { item in
                    Text(item.label).tag(item)
                }
            }
            .pickerStyle(.menu)
            .frame(maxWidth: 140)
            Picker("顺序", selection: orderBinding) {
                ForEach(LibrarySortOrder.allCases) { item in
                    Text(item.label).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 140)
            .help("升序：旧→新、A→Z、少→多、未收藏在前；降序相反")
            }
            Picker("视图", selection: viewModeBinding) {
                ForEach(BookshelfViewMode.allCases) { mode in
                    Label(mode.label, systemImage: mode.systemImage).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 140)
            Spacer()
            if !viewModel.showsTrash {
                if viewModel.pendingTitleCount > 0 {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel("正在补齐中文书名")
                    Text("正在补译 \(viewModel.pendingTitleCount) 本")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if viewModel.failedTitleCount > 0 {
                    Text("\(viewModel.failedTitleCount) 本补译失败")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .help("可再次选择「补齐中文书名」重试")
                }
            }
            Text("\(viewModel.matchedBooks.count) 本")
                .font(.caption)
                .foregroundStyle(LuminaTheme.textSecondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var sortBinding: Binding<LibrarySort> {
        Binding(
            get: { viewModel.sort },
            set: { viewModel.setSort($0) }
        )
    }

    private var orderBinding: Binding<LibrarySortOrder> {
        Binding(
            get: { viewModel.sortOrder },
            set: { viewModel.setSortOrder($0) }
        )
    }

    private var viewModeBinding: Binding<BookshelfViewMode> {
        Binding(
            get: { viewModel.viewMode },
            set: { viewModel.setViewMode($0) }
        )
    }

    private var paginationBar: some View {
        HStack(spacing: 12) {
            Button {
                viewModel.previousPage()
            } label: {
                Label("上一页", systemImage: "chevron.left")
            }
            .disabled(!viewModel.canGoPreviousPage)
            .help("上一页（←）")

            pagePickerControls

            Button {
                viewModel.nextPage()
            } label: {
                Label("下一页", systemImage: "chevron.right")
            }
            .disabled(!viewModel.canGoNextPage)
            .help("下一页（→）")

            Spacer(minLength: 8)

            Picker("每页", selection: pageSizeBinding) {
                ForEach(BookshelfPaging.allowedPageSizes, id: \.self) { size in
                    Text("\(size)").tag(size)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .frame(maxWidth: 72)
            .help("每页显示数量")
            Text("本/页")
                .font(.caption)
                .foregroundStyle(LuminaTheme.textSecondary)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .onChange(of: viewModel.pageIndex) { _, _ in
            if isEditingPageNumber {
                cancelPageNumberEdit()
            }
        }
        .onChange(of: viewModel.pageCount) { _, _ in
            if isEditingPageNumber {
                cancelPageNumberEdit()
            }
        }
    }

    @ViewBuilder
    private var pagePickerControls: some View {
        HStack(spacing: 6) {
            if viewModel.pageCount > 1 {
                ForEach(Array(viewModel.pagePickerTokens.enumerated()), id: \.offset) { _, token in
                    switch token {
                    case .page(let index):
                        pageNumberButton(index)
                    case .ellipsis:
                        Text("…")
                            .font(.caption)
                            .foregroundStyle(LuminaTheme.textSecondary)
                            .padding(.horizontal, 2)
                    }
                }
            }

            if isEditingPageNumber {
                HStack(spacing: 4) {
                    Text("第")
                        .font(.caption)
                        .foregroundStyle(LuminaTheme.textSecondary)
                    TextField("页码", text: $pageNumberDraft)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 48)
                        .focused($pageNumberFocused)
                        .onSubmit { commitPageNumberEdit() }
                        .onExitCommand { cancelPageNumberEdit() }
                    Text("/ \(max(viewModel.pageCount, 1)) 页")
                        .font(.caption)
                        .foregroundStyle(LuminaTheme.textSecondary)
                        .monospacedDigit()
                }
                .onAppear {
                    pageNumberDraft = "\(viewModel.pageIndex + 1)"
                    pageNumberFocused = true
                }
                .onChange(of: pageNumberFocused) { _, focused in
                    if !focused && isEditingPageNumber {
                        commitPageNumberEdit()
                    }
                }
            } else {
                Button {
                    beginPageNumberEdit()
                } label: {
                    Text("第 \(viewModel.pageIndex + 1) / \(max(viewModel.pageCount, 1)) 页")
                        .font(.caption)
                        .foregroundStyle(LuminaTheme.textSecondary)
                        .monospacedDigit()
                }
                .buttonStyle(.plain)
                .help("点击输入页码跳转")
            }
        }
    }

    private func pageNumberButton(_ index: Int) -> some View {
        let isCurrent = index == viewModel.pageIndex
        return Button {
            viewModel.setPage(index)
        } label: {
            Text("\(index + 1)")
                .font(.caption.weight(isCurrent ? .semibold : .regular))
                .monospacedDigit()
                .frame(minWidth: 22, minHeight: 22)
                .padding(.horizontal, 4)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(isCurrent ? LuminaTheme.accentMuted : Color.clear)
                )
                .foregroundStyle(isCurrent ? LuminaTheme.accent : LuminaTheme.textSecondary)
        }
        .buttonStyle(.plain)
        .disabled(isCurrent)
        .help("第 \(index + 1) 页")
    }

    private func beginPageNumberEdit() {
        pageNumberDraft = "\(viewModel.pageIndex + 1)"
        isEditingPageNumber = true
    }

    private func commitPageNumberEdit() {
        guard isEditingPageNumber else { return }
        _ = viewModel.setPage(fromUserInput: pageNumberDraft)
        finishPageNumberEdit()
    }

    private func cancelPageNumberEdit() {
        guard isEditingPageNumber else { return }
        finishPageNumberEdit()
    }

    private func finishPageNumberEdit() {
        isEditingPageNumber = false
        pageNumberFocused = false
        pageNumberDraft = ""
    }

    private var pageSizeBinding: Binding<Int> {
        Binding(
            get: { viewModel.pageSize },
            set: { viewModel.setPageSize($0) }
        )
    }

    @ViewBuilder
    private var emptyState: some View {
        if viewModel.showsTrash {
            ContentUnavailableView(
                viewModel.trashBooks.isEmpty ? "垃圾桶是空的" : "没有符合筛选的书",
                systemImage: "trash",
                description: Text(viewModel.trashBooks.isEmpty ? "移入这里的书只会在垃圾桶中显示，可随时恢复。" : "试试其他书名。")
            )
        } else {
            ContentUnavailableView {
                Label(
                    viewModel.books.isEmpty ? "书架是空的" : "没有符合筛选的书",
                    systemImage: "books.vertical"
                )
            } description: {
                Text(viewModel.books.isEmpty
                     ? "导入电子书，或把文件拖到这里"
                     : "试试其他筛选，或导入新书")
            } actions: {
                Button(action: onImport) {
                    Label("导入书籍", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.borderedProminent)
                .tint(LuminaTheme.accent)
                .tourAnchor(.importButton)
                Button("从网址导入…", action: onImportURLs)
                Button("粘贴文本…", action: onImportText)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var bookGrid: some View {
        // Pin grid width to outer container minus a permanent scroller gutter.
        // Cover aspect-ratio height then cannot oscillate with scroller show/hide.
        GeometryReader { geo in
            let layoutWidth = BookshelfGridScrollPolicy.layoutWidth(
                forContainerWidth: geo.size.width
            )
            let columnCount = BookshelfGridScrollPolicy.columnCount(
                forLayoutWidth: layoutWidth,
                bookCount: viewModel.pagedBooks.count
            )
            let rows = BookshelfGridScrollPolicy.rows(
                books: viewModel.pagedBooks,
                columnCount: columnCount
            )
            ScrollView {
                VStack(alignment: .leading, spacing: BookshelfGridScrollPolicy.rowSpacing) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        HStack(alignment: .top, spacing: BookshelfGridScrollPolicy.columnSpacing) {
                            ForEach(row) { book in
                                BookCard(
                                    book: book,
                                    isClassifying: viewModel.classifyingIds.contains(book.id),
                                    ingestProgress: viewModel.ingestProgress[book.id],
                                    isSelectionMode: isSelectionMode,
                                    isChecked: checkedBookIds.contains(book.id),
                                    coverURL: core.coverURL(for: book),
                                    onToggleCheck: { toggleCheck(book.id) },
                                    onOpen: { openBook(book) },
                                    onToggleFavorite: { Task { await toggleFavorite(book) } },
                                    onRename: { bookPendingTitleEdit = book },
                                    onReclassify: { Task { await reclassify(book.id) } },
                                    onResegment: { presentResegment(for: book) },
                                    onExport: { presentExport(for: book) },
                                    onMoveToTrash: { Task { await performLifecycle([book.id], action: .trash) } },
                                    onDelete: { preparePermanentDelete(book) },
                                    onRestore: { Task { await performLifecycle([book.id], action: .restore) } },
                                    onRate: { stars in
                                        Task { await setRating(book, stars: stars) }
                                    },
                                    onStartSummarize: { tier in
                                        Task { await startSummarize(for: book.id, summaryTier: tier) }
                                    },
                                    onStopSummarize: {
                                        Task { await stopSummarize(for: book.id) }
                                    }
                                )
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                            }
                            if row.count < columnCount {
                                ForEach(0..<(columnCount - row.count), id: \.self) { _ in
                                    Color.clear
                                        .frame(maxWidth: .infinity)
                                }
                            }
                        }
                    }
                }
                .frame(width: layoutWidth, alignment: .topLeading)
                // Total content width = layoutWidth + 2×padding = container − gutter.
                // Trailing gutter stays empty until a legacy scroller claims it —
                // cover width/height never change with scroller show/hide.
                .padding(BookshelfGridScrollPolicy.contentPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private var bookList: some View {
        List {
            ForEach(viewModel.pagedBooks) { book in
                listRow(book)
            }
        }
        .listStyle(.plain)
    }

    @ViewBuilder
    private func listRow(_ book: BookSummary) -> some View {
        BookRow(
            book: book,
            isClassifying: viewModel.classifyingIds.contains(book.id),
            ingestProgress: viewModel.ingestProgress[book.id],
            isSelectionMode: isSelectionMode,
            isChecked: checkedBookIds.contains(book.id),
            onToggleCheck: { toggleCheck(book.id) },
            onToggleFavorite: { Task { await toggleFavorite(book) } },
            onRename: { bookPendingTitleEdit = book },
            onReclassify: { Task { await reclassify(book.id) } },
            onResegment: { presentResegment(for: book) },
            onExport: { presentExport(for: book) },
            onMoveToTrash: { Task { await performLifecycle([book.id], action: .trash) } },
            onDelete: { preparePermanentDelete(book) },
            onRestore: { Task { await performLifecycle([book.id], action: .restore) } },
            onRate: { stars in
                Task { await setRating(book, stars: stars) }
            },
            onPrimary: {
                if isSelectionMode {
                    toggleCheck(book.id)
                } else {
                    openBook(book)
                }
            },
            onStartSummarize: { tier in
                Task { await startSummarize(for: book.id, summaryTier: tier) }
            },
            onStopSummarize: {
                Task { await stopSummarize(for: book.id) }
            }
        )
        .listRowInsets(EdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10))
    }

    private var selectionToolbar: some View {
        LibrarySelectionToolbar(
            showsTrash: viewModel.showsTrash,
            onRestore: { Task { await performLifecycle(Array(checkedBookIds), action: .restore) } },
            selectedCount: checkedBookIds.count,
            startableCount: startableCheckedCount,
            stoppableCount: stoppableCheckedCount,
            summarizeActionInFlight: summarizeActionInFlight,
            onStartSummarize: { tier in
                Task { await batchStartSummarize(summaryTier: tier) }
            },
            onStopSummarize: { Task { await batchStopSummarize() } },
            onDelete: {
                let ids = Array(checkedBookIds)
                if viewModel.showsTrash { preparePermanentDelete(ids) }
                else { Task { await performLifecycle(ids, action: .trash) } }
            },
            onFavorite: { Task { await batchSetFavorite(isFavorite: true) } },
            onUnfavorite: { Task { await batchSetFavorite(isFavorite: false) } },
            onSelectActive: { selectActiveSummarizeBooks() },
            onSelectStartable: { selectStartableBooks() },
            onSelectAll: { checkedBookIds = Set(viewModel.pagedBooks.map(\.id)) },
            onDone: { exitSelectionMode() }
        )
        .disabled(lifecycleBusy)
    }

    private var canShowResume: Bool {
        viewModel.query.isDefault && viewModel.titleQuery.isEmpty && !viewModel.showsTrash && !isSelectionMode
    }

    private func resumeReadingButton(for book: BookSummary) -> some View {
        Button {
            openBook(book)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "book")
                    .foregroundStyle(LuminaTheme.accent)
                VStack(alignment: .leading, spacing: 4) {
                    Text("继续阅读")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text(book.primaryTitle)
                        .font(.headline)
                        .lineLimit(1)
                        .help(book.fullTitles)
                }
                Spacer(minLength: 12)
                Text(ReadingContinuity.resumeLabel(for: book))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(LuminaTheme.accentMuted.opacity(0.35), in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("continue-reading")
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    private func openBook(_ book: BookSummary) {
        if !book.canOpenInReader {
            actionError = book.statusLabel
            return
        }
        selectedBookId = book.id
    }

    private func presentExport(for book: BookSummary) {
        exportIncludeNotes = false
        exportMode = .full
        bookPendingExport = book
    }

    private func presentResegment(for book: BookSummary) {
        guard book.canResegment else { return }
        resegmentTargetChars = ResegmentTarget.normalized(
            currentTarget: book.chunk_target_chars,
            totalChars: book.total_char_count,
            segmentCount: book.segment_count ?? 0,
            suggestedTarget: book.suggested_chunk_target
        )
        resegmentTier = .normal
        bookPendingResegment = book
    }

    private func submitResegment(_ book: BookSummary) {
        guard !isResegmentSubmitting else { return }
        isResegmentSubmitting = true
        Task {
            do {
                try await viewModel.resegmentBook(
                    book,
                    chunkTargetChars: resegmentTargetChars,
                    segmentTier: resegmentTier,
                    using: core
                )
                bookPendingResegment = nil
            } catch {
                actionError = ConnectionError.userMessage(for: error)
            }
            isResegmentSubmitting = false
        }
    }

    private func presentFileExporterIfNeeded() {
        guard shouldPresentFileExporter else { return }
        shouldPresentFileExporter = false
        showFileExporter = true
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

    private var batchDeleteTitle: String {
        if let count = batchDeleteCount {
            return "确定彻底删除 \(count) 本书？"
        }
        return "确定彻底删除书籍？"
    }

    private func syncCheckedBooks() {
        let validIds = Set(viewModel.matchedBooks.map(\.id))
        checkedBookIds = checkedBookIds.intersection(validIds)
        if viewModel.matchedBooks.isEmpty {
            exitSelectionMode()
        }
    }

    private var startableCheckedCount: Int { checkedStartableBookIds.count }
    private var stoppableCheckedCount: Int { checkedStoppableBookIds.count }

    private var checkedStartableBookIds: [String] {
        viewModel.matchedBooks
            .filter { checkedBookIds.contains($0.id) && $0.canStartSummarize }
            .map(\.id)
    }

    private var checkedStoppableBookIds: [String] {
        viewModel.matchedBooks
            .filter { checkedBookIds.contains($0.id) && $0.canStopSummarize }
            .map(\.id)
    }

    private func stopAllSummarize() async {
        guard !summarizeActionInFlight else { return }
        summarizeActionInFlight = true
        defer { summarizeActionInFlight = false }
        do {
            try await core.stopSummarizeAll()
            try await viewModel.refresh(using: core, preserveOrder: true)
        } catch {
            actionError = ConnectionError.userMessage(for: error)
        }
    }

    private func batchStartSummarize(summaryTier: SummaryTier = .normal) async {
        let ids = checkedStartableBookIds
        guard !ids.isEmpty else { return }
        await runSummarizeBatch(ids: ids, start: true, summaryTier: summaryTier)
    }

    private func batchStopSummarize() async {
        let ids = checkedStoppableBookIds
        guard !ids.isEmpty else { return }
        await runSummarizeBatch(ids: ids, start: false)
    }

    private func startSummarize(for bookId: String, summaryTier: SummaryTier = .normal) async {
        await runSummarizeBatch(ids: [bookId], start: true, summaryTier: summaryTier)
    }

    private func stopSummarize(for bookId: String) async {
        await runSummarizeBatch(ids: [bookId], start: false)
    }

    private func runSummarizeBatch(
        ids: [String], start: Bool, summaryTier: SummaryTier = .normal
    ) async {
        guard !summarizeActionInFlight else { return }
        summarizeActionInFlight = true
        defer { summarizeActionInFlight = false }
        do {
            if start {
                try await core.startSummarize(bookIds: ids, summaryTier: summaryTier)
            } else {
                try await core.stopSummarize(bookIds: ids)
            }
            try await viewModel.refresh(using: core, preserveOrder: true)
        } catch {
            actionError = ConnectionError.userMessage(for: error)
        }
    }

    private func selectActiveSummarizeBooks() {
        checkedBookIds.formUnion(viewModel.pagedBooks.filter(\.canStopSummarize).map(\.id))
    }

    private func selectStartableBooks() {
        checkedBookIds.formUnion(viewModel.pagedBooks.filter(\.canStartSummarize).map(\.id))
    }

    private func preparePermanentDelete(_ book: BookSummary) {
        guard !lifecycleBusy else { return }
        bookPendingDelete = book
    }

    private func preparePermanentDelete(_ ids: [String]) {
        guard !ids.isEmpty, !lifecycleBusy else { return }
        batchDeleteIds = ids
        batchDeleteCount = ids.count
    }

    private func performLifecycle(_ ids: [String], action: LibraryViewModel.BookLifecycleAction) async {
        guard !ids.isEmpty, !lifecycleBusy else { return }
        lifecycleBusy = true
        defer { lifecycleBusy = false; syncCheckedBooks() }
        do {
            try await viewModel.performBookLifecycle(ids: ids, using: core, action: action)
            if let selected = selectedBookId, ids.contains(selected) { selectedBookId = nil }
            checkedBookIds.subtract(ids)
            if checkedBookIds.isEmpty { exitSelectionMode() }
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func confirmDelete(_ book: BookSummary) async {
        bookPendingDelete = nil
        await performLifecycle([book.id], action: .delete(onlyTrashed: book.isTrashed))
    }

    private var booksEligibleForTitleFill: Int {
        viewModel.books.filter { $0.can_translate_title == true && $0.title_translation_status != "pending" }.count
    }

    private func fillChineseTitles() async {
        guard !requestingTitleFill else { return }
        requestingTitleFill = true
        defer { requestingTitleFill = false }
        do {
            _ = try await core.fillChineseTitles()
            try await viewModel.refresh(using: core, preserveOrder: true)
        } catch {
            actionError = ConnectionError.userMessage(for: error)
        }
    }

    private func confirmBatchDelete(_ ids: [String]) async {
        await performLifecycle(ids, action: .delete(onlyTrashed: true))
    }

    private func batchSetFavorite(isFavorite: Bool) async {
        let ids = Array(checkedBookIds)
        guard !ids.isEmpty else { return }
        do {
            try await viewModel.setFavorite(ids: ids, isFavorite: isFavorite, using: core)
        } catch {
            actionError = ConnectionError.userMessage(for: error)
        }
    }

    private func toggleFavorite(_ book: BookSummary) async {
        do {
            try await viewModel.toggleFavorite(book, using: core)
        } catch {
            actionError = ConnectionError.userMessage(for: error)
        }
    }

    private func setRating(_ book: BookSummary, stars: Int) async {
        do {
            try await viewModel.setRating(book, stars: stars, using: core)
        } catch {
            actionError = ConnectionError.userMessage(for: error)
        }
    }

    private func reclassify(_ id: String) async {
        do {
            try await viewModel.reclassify(id: id, using: core)
        } catch {
            actionError = ConnectionError.userMessage(for: error)
        }
    }

    private func toggleSelectionMode() {
        if isSelectionMode { exitSelectionMode() } else { isSelectionMode = true }
    }

    private func exitSelectionMode() {
        isSelectionMode = false
        checkedBookIds = []
    }

    private func toggleCheck(_ id: String) {
        if checkedBookIds.contains(id) {
            checkedBookIds.remove(id)
        } else {
            checkedBookIds.insert(id)
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        for provider in providers {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else {
                    url = item as? URL
                }
                guard let url, LibraryImportPolicy.isSupported(pathExtension: url.pathExtension) else {
                    return
                }
                DispatchQueue.main.async {
                    onImportPaths([url.path])
                }
            }
        }
        return true
    }
}

private struct BookTitleEditor: View {
    let book: BookSummary
    let onSave: (String?, String?) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var originalDraft: String
    @State private var chineseDraft: String
    @State private var saving = false
    @State private var errorMessage: String?

    init(book: BookSummary, onSave: @escaping (String?, String?) async throws -> Void) {
        self.book = book
        self.onSave = onSave
        _originalDraft = State(initialValue: book.original_title ?? "")
        _chineseDraft = State(initialValue: book.chinese_title ?? "")
    }

    private var originalTitle: String? { BookDisplayTitle.normalized(originalDraft) }
    private var chineseTitle: String? { BookDisplayTitle.normalized(chineseDraft) }
    private var hasChanges: Bool { originalTitle != book.original_title || chineseTitle != book.chinese_title }
    private var canSave: Bool {
        hasChanges && !saving && (book.original_title == nil || originalTitle != nil)
            && originalDraft.unicodeScalars.count <= 500 && chineseDraft.unicodeScalars.count <= 500
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("编辑书名").font(.headline)
            if book.original_title == nil, book.chinese_title == nil {
                LabeledContent("当前书名", value: book.title)
                    .font(.callout)
            }
            TextField("中文书名", text: $chineseDraft, prompt: Text("可留空"))
            if chineseTitle == book.chinese_title, book.chinese_title != nil {
                if book.chinese_title_source == "ai" {
                    Text("AI 译名").font(.caption).foregroundStyle(.secondary)
                } else if let url = book.chinese_title_url {
                    Link("出版译名 · Open Library", destination: url).font(.caption)
                }
            }
            TextField("原书名", text: $originalDraft, prompt: Text("输入封面或原文件上的书名"))
            if let errorMessage {
                Text(errorMessage).font(.callout).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(saving)
                Button("保存") { Task { await save() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
        }
        .padding(20)
        .frame(width: 460)
        .interactiveDismissDisabled(saving)
    }

    private func save() async {
        guard canSave else { return }
        saving = true
        defer { saving = false }
        errorMessage = nil
        do {
            try await onSave(
                originalTitle == book.original_title ? nil : originalTitle,
                chineseTitle == book.chinese_title ? nil : (chineseTitle ?? "")
            )
            dismiss()
        } catch {
            errorMessage = ConnectionError.userMessage(for: error)
        }
    }
}

struct BookshelfKeyMonitorBridge: NSViewRepresentable {
    var onTurnPage: (Int) -> Void

    func makeNSView(context: Context) -> BookshelfKeyNSView {
        let view = BookshelfKeyNSView()
        view.onTurnPage = onTurnPage
        return view
    }

    func updateNSView(_ nsView: BookshelfKeyNSView, context: Context) {
        nsView.onTurnPage = onTurnPage
    }
}

final class BookshelfKeyNSView: NSView {
    var onTurnPage: ((Int) -> Void)?
    private var keyMonitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installKeyMonitor()
        } else {
            removeKeyMonitor()
        }
    }

    deinit {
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
        guard event.window == window else { return event }
        if window?.attachedSheet != nil { return event }
        guard !Self.blocksPageTurn(window?.firstResponder) else { return event }

        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let hasModifiers = !mods.intersection([.command, .option, .control, .shift]).isEmpty

        guard let delta = BookshelfPageTurnKeyPolicy.delta(
            keyCode: event.keyCode,
            characters: event.characters,
            hasModifiers: hasModifiers,
            isRepeat: event.isARepeat
        ) else {
            return event
        }

        onTurnPage?(delta)
        return nil
    }

    /// True when an editable field with content owns focus (caret navigation).
    /// Empty「筛选书名」autofocus must not swallow ←/→.
    static func blocksPageTurn(_ responder: NSResponder?) -> Bool {
        var current = responder
        while let node = current {
            if let textView = node as? NSTextView {
                if textView is LuminaSelectableTextView { return false }
                return BookshelfPageTurnKeyPolicy.blocksPageTurn(
                    isEditableTextInput: textView.isEditable,
                    contentIsEmpty: textView.string.isEmpty
                )
            }
            if let field = node as? NSTextField {
                return BookshelfPageTurnKeyPolicy.blocksPageTurn(
                    isEditableTextInput: field.isEditable,
                    contentIsEmpty: field.stringValue.isEmpty
                )
            }
            current = node.nextResponder
        }
        return false
    }
}
