import SwiftUI

struct BookRow: View {
    let book: BookSummary
    let isClassifying: Bool
    var ingestProgress: IngestProgress?
    var isSelectionMode: Bool = false
    var isChecked: Bool = false
    var onToggleCheck: (() -> Void)? = nil
    let onToggleFavorite: () -> Void
    let onRename: () -> Void
    let onReclassify: () -> Void
    let onResegment: () -> Void
    let onExport: () -> Void
    let onMoveToTrash: () -> Void
    let onDelete: () -> Void
    var onRestore: (() -> Void)? = nil
    var onRate: ((Int) -> Void)? = nil
    var onPrimary: (() -> Void)? = nil
    var onStartSummarize: ((SummaryTier) -> Void)? = nil
    var onStopSummarize: (() -> Void)? = nil

    private var statusText: String {
        if book.isSegmenting {
            return ingestProgress?.label ?? book.summaryFacetLabel
        }
        if book.isIngestFailed {
            return book.statusLabel
        }
        return summarizeStatusLabel
    }

    private var summarizeStatusLabel: String {
        let total = book.summaryTotal
        if total <= 0 { return book.statusLabel }
        let ready = book.summaryReady
        if ready >= total { return book.readingStatusLabel }

        switch book.summarize_state {
        case "running":
            var label = "正在摘要 · \(ready)/\(total)"
            if let active = book.summarize_active,
               let activeLabel = SummaryMetricsFormatter.bookActiveLabel(active: active) {
                label += " · \(activeLabel)"
            }
            return label
        case "queued":
            if book.summarizeQueuedCount > 0 {
                return "排队中 · 摘要 \(ready)/\(total) · \(book.summarizeQueuedCount) 段待处理"
            }
            return "排队中 · 摘要 \(ready)/\(total)"
        case "paused":
            return "已暂停 · 摘要 \(ready)/\(total)"
        case "idle":
            return "待摘要 · \(ready)/\(total)"
        default:
            return book.progressLabel
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if isSelectionMode {
                Toggle(
                    isOn: Binding(
                        get: { isChecked },
                        set: { on in
                            if on != isChecked {
                                onToggleCheck?()
                            }
                        }
                    )
                ) {
                    EmptyView()
                }
                .toggleStyle(.checkbox)
                .labelsHidden()
            }

            Button(action: { onPrimary?() }) {
                rowBody
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let onRate {
                BookRatingStars(rating: book.starRating, onTap: onRate)
            }
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contextMenu {
            bookLibraryContextMenu(
                book: book,
                onToggleFavorite: onToggleFavorite,
                onRename: onRename,
                onReclassify: onReclassify,
                onResegment: onResegment,
                onExport: onExport,
                onMoveToTrash: onMoveToTrash,
                onDelete: onDelete,
                onRestore: onRestore,
                onStartSummarize: onStartSummarize,
                onStopSummarize: onStopSummarize
            )
        }
    }

    private var rowBody: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if book.isFavorite {
                    Image(systemName: "star.fill")
                        .font(.caption)
                        .foregroundStyle(LuminaTheme.accent)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(book.primaryTitle)
                        .font(.headline)
                        .foregroundStyle(LuminaTheme.textPrimary)
                        .lineLimit(2)
                    if let original = book.secondaryTitle {
                        Text(original)
                            .font(.caption)
                            .foregroundStyle(LuminaTheme.textSecondary)
                            .lineLimit(2)
                    }
                }
                .help(book.fullTitles)
            }
            if book.summarize_state == "running" || book.summarize_active != nil {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(liveStatusText(at: context.date))
                        .font(.caption)
                        .foregroundStyle(LuminaTheme.textSecondary)
                }
            } else {
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(LuminaTheme.textSecondary)
            }
            if book.isSegmenting {
                LibraryIngestMeter(progress: ingestProgress)
            } else if book.summaryTotal > 0, !book.hasCompletedSummary {
                LibraryIngestMeter(
                    fraction: Double(book.summaryReady) / Double(book.summaryTotal)
                )
            }
            HStack(spacing: 6) {
                summarizeStateBadge
                categoryBadge
                if let tags = book.tags, !tags.isEmpty {
                    Text(tags.prefix(3).map { "#\($0)" }.joined(separator: "  "))
                        .font(.caption2).foregroundStyle(LuminaTheme.accent).lineLimit(1)
                        .help(tags.joined(separator: "、"))
                }
                if let count = book.segment_count, count > 0 {
                    Text("\(count) 段")
                        .font(.caption2)
                        .foregroundStyle(LuminaTheme.textSecondary)
                }
            }
        }
    }

    private func liveStatusText(at now: Date) -> String {
        let total = book.summaryTotal
        guard total > 0 else { return book.statusLabel }
        let ready = book.summaryReady
        if ready >= total { return book.readingStatusLabel }
        var label = "正在摘要 · \(ready)/\(total)"
        if let active = book.summarize_active,
           let activeLabel = SummaryMetricsFormatter.bookActiveLabel(active: active, now: now) {
            label += " · \(activeLabel)"
        }
        return label
    }

    @ViewBuilder
    private var summarizeStateBadge: some View {
        BookSummaryStateBadge(book: book)
    }

    @ViewBuilder
    private var categoryBadge: some View {
        if isClassifying {
            Text("分类中…")
                .font(.caption2)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(LuminaTheme.accentMuted)
                .foregroundStyle(LuminaTheme.accent)
                .clipShape(Capsule())
        } else if let category = book.category, !category.isEmpty {
            Text(category)
                .font(.caption2)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(LuminaTheme.border.opacity(0.45))
                .foregroundStyle(LuminaTheme.textSecondary)
                .clipShape(Capsule())
        }
    }
}

@ViewBuilder
func bookLibraryContextMenu(
    book: BookSummary,
    onToggleFavorite: @escaping () -> Void,
    onRename: @escaping () -> Void,
    onReclassify: @escaping () -> Void,
    onResegment: @escaping () -> Void,
    onExport: @escaping () -> Void,
    onMoveToTrash: @escaping () -> Void,
    onDelete: @escaping () -> Void,
    onRestore: (() -> Void)? = nil,
    onStartSummarize: ((SummaryTier) -> Void)? = nil,
    onStopSummarize: (() -> Void)? = nil
) -> some View {
    if book.isTrashed {
        if let onRestore { Button("恢复到书架", action: onRestore) }
    } else {
        Button(book.isFavorite ? "取消收藏" : "收藏", action: onToggleFavorite)
        Button("编辑书名…", action: onRename)
        Button("重新分类", action: onReclassify)
            .disabled(!LibraryBookContextMenuPolicy.isEnabled(.reclassify, for: book))
        if book.canStartSummarize, let onStartSummarize {
            Button("开始摘要") { onStartSummarize(.normal) }
            Button(SummaryTier.advanced.startMenuLabel) { onStartSummarize(.advanced) }
        }
        if book.canStopSummarize, let onStopSummarize {
            Button("停止摘要", action: onStopSummarize)
        }
        Button("整书重新分段", action: onResegment)
            .disabled(!LibraryBookContextMenuPolicy.isEnabled(.resegment, for: book))
    }
    Button("导出 Markdown 摘要…", action: onExport)
        .disabled(!LibraryBookContextMenuPolicy.isEnabled(.exportMarkdown, for: book))
    Divider()
    if LibraryBookContextMenuPolicy.isEnabled(.moveToTrash, for: book) {
        Button("移入垃圾桶", role: .destructive, action: onMoveToTrash)
    }
    Button("彻底删除…", role: .destructive, action: onDelete)
}

struct BookSummaryStateBadge: View {
    let book: BookSummary

    var body: some View {
        Text(book.summaryFacetLabel)
            .font(.caption2)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(background)
            .foregroundStyle(foreground)
            .clipShape(Capsule())
    }

    private var background: Color {
        if book.isIngestFailed { return Color.orange.opacity(0.15) }
        if book.isSegmenting { return LuminaTheme.accentMuted }
        switch book.summarize_state {
        case "running": return LuminaTheme.accentMuted
        case "paused": return Color.orange.opacity(0.15)
        default: return LuminaTheme.border.opacity(book.hasCompletedSummary ? 0.45 : 0.35)
        }
    }

    private var foreground: Color {
        if book.isIngestFailed { return .orange }
        if book.isSegmenting { return LuminaTheme.accent }
        switch book.summarize_state {
        case "running": return LuminaTheme.accent
        case "paused": return .orange
        default: return LuminaTheme.textSecondary
        }
    }
}
