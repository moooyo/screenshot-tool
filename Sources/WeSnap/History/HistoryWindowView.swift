import SwiftUI
import AppKit
import Observation
import WeSnapCore

enum HistoryFilter: String, CaseIterable, Identifiable {
    case all
    case screenshot
    case longScreenshot
    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return L10n.tr("history.filter.all")
        case .screenshot: return L10n.tr("history.filter.screenshot")
        case .longScreenshot: return L10n.tr("history.filter.long")
        }
    }
}

@MainActor
@Observable
final class HistoryViewModel {
    var items: [CaptureHistoryItem] = []
    var filter: HistoryFilter = .all
    var toastMessage: String?
    var languageRevision: Int = 0

    private let store = CaptureHistoryStore.shared
    private let ocrEngine = OCREngine()
    private var observer: NSObjectProtocol?
    private var languageObserver: NSObjectProtocol?
    private var toastTask: Task<Void, Never>?

    init() {
        reload()
        observer = NotificationCenter.default.addObserver(
            forName: .weSnapHistoryDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.reload()
            }
        }
        languageObserver = NotificationCenter.default.addObserver(
            forName: .weSnapLanguageDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.languageRevision &+= 1
            }
        }
    }

    isolated deinit {
        if let obs = observer { NotificationCenter.default.removeObserver(obs) }
        if let obs = languageObserver { NotificationCenter.default.removeObserver(obs) }
    }

    var filteredItems: [CaptureHistoryItem] {
        switch filter {
        case .all: return items
        case .screenshot: return items.filter { $0.kind == .screenshot }
        case .longScreenshot: return items.filter { $0.kind == .longScreenshot }
        }
    }

    func reload() {
        items = store.allItems()
    }

    func thumbnail(for item: CaptureHistoryItem) -> NSImage? {
        store.loadThumbnailNSImage(for: item)
    }

    func copy(_ item: CaptureHistoryItem) {
        guard let cg = store.loadCGImage(for: item) else { return }
        ImageUtils.copyToPasteboard(cg)
        flash(L10n.tr("history.toast.copied"))
    }

    func save(_ item: CaptureHistoryItem) {
        guard let cg = store.loadCGImage(for: item) else { return }
        let settings = WeSnapSettings.shared
        if settings.autoSaveWithoutDialog {
            if let url = try? settings.quickSave(cg, prefix: "WeSnap") {
                flash(L10n.tr("history.toast.saved", url.lastPathComponent))
                return
            }
        }
        let sp = NSSavePanel()
        sp.allowedContentTypes = settings.saveFormat == .png ? [.png, .jpeg] : [.jpeg, .png]
        sp.directoryURL = settings.defaultSaveDirectory
        sp.nameFieldStringValue = settings.suggestedFilename(prefix: "WeSnap")
        if sp.runModal() == .OK, let url = sp.url {
            try? ImageUtils.save(cg, to: url)
            flash(L10n.tr("history.toast.saved", url.lastPathComponent))
        }
    }

    func runOCR(_ item: CaptureHistoryItem) {
        guard let cg = store.loadCGImage(for: item) else { return }
        flash(L10n.tr("history.toast.ocr_running"))
        let engine = ocrEngine
        Task.detached(priority: .userInitiated) {
            guard let res = try? engine.recognize(in: cg), !res.fullText.isEmpty else {
                await MainActor.run { self.flash(L10n.tr("history.toast.ocr_none")) }
                return
            }
            await MainActor.run {
                ImageUtils.copyTextToPasteboard(res.fullText)
                self.flash(L10n.tr("history.toast.ocr_copied", res.lines.count))
            }
        }
    }

    func delete(_ item: CaptureHistoryItem) {
        store.delete(id: item.id)
    }

    func clearAll() {
        store.clearAll()
        flash(L10n.tr("history.toast.cleared"))
    }

    func openHistoryFolder() {
        try? FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([store.directory])
    }

    func loadCGImage(for item: CaptureHistoryItem) -> CGImage? {
        store.loadCGImage(for: item)
    }

    private func flash(_ msg: String) {
        toastMessage = msg
        toastTask?.cancel()
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }
}

struct HistoryWindowView: View {
    @Bindable var model: HistoryViewModel
    let onPinImage: (CGImage) -> Void

    private let columns = [
        GridItem(.adaptive(minimum: 220, maximum: 280), spacing: 12)
    ]

    var body: some View {
        VStack(spacing: 0) {
            // Top bar
            HStack(spacing: 10) {
                Picker("", selection: $model.filter) {
                    ForEach(HistoryFilter.allCases) { f in
                        Text(f.title).tag(f)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 220)

                Text(L10n.tr("history.count", model.filteredItems.count))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()

                if let toast = model.toastMessage {
                    Text(toast)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.green)
                        .lineLimit(1)
                }

                Button(L10n.tr("history.folder")) { model.openHistoryFolder() }
                    .controlSize(.small)

                Button(L10n.tr("history.clear_all")) { model.clearAll() }
                    .controlSize(.small)
                    .disabled(model.items.isEmpty)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            if model.filteredItems.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 34))
                        .foregroundStyle(.secondary)
                    Text(L10n.tr("history.empty.title"))
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    Text(L10n.tr("history.empty.subtitle"))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(model.filteredItems) { item in
                            historyCard(item)
                        }
                    }
                    .padding(14)
                }
            }
        }
        .frame(minWidth: 560, minHeight: 420)
        .id(model.languageRevision)
        .environment(\.locale, L10n.currentLocale)
    }

    @ViewBuilder
    private func historyCard(_ item: CaptureHistoryItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let thumb = model.thumbnail(for: item) {
                        Image(nsImage: thumb)
                            .resizable()
                            .scaledToFit()
                    } else {
                        Color.secondary.opacity(0.12)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 132)
                .background(Color.black.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 6))

                if item.kind == .longScreenshot {
                    Text(L10n.tr("history.badge.long"))
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.purple.opacity(0.85), in: Capsule())
                        .padding(6)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { model.copy(item) }

            HStack {
                Text("\(item.width) × \(item.height)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Text(item.createdAt, style: .relative)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 6) {
                Button(L10n.tr("history.card.copy")) { model.copy(item) }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red: 0.03, green: 0.76, blue: 0.38))

                Button {
                    if let cg = model.loadCGImage(for: item) {
                        onPinImage(cg)
                    }
                } label: {
                    Image(systemName: "pin.fill")
                }
                .controlSize(.small)
                .help(L10n.tr("history.card.tooltip.pin"))

                Button {
                    model.runOCR(item)
                } label: {
                    Image(systemName: "text.viewfinder")
                }
                .controlSize(.small)
                .help(L10n.tr("history.card.tooltip.ocr"))

                Button {
                    model.save(item)
                } label: {
                    Image(systemName: "square.and.arrow.down")
                }
                .controlSize(.small)
                .help(L10n.tr("history.card.tooltip.save"))

                Spacer(minLength: 0)

                Button(role: .destructive) {
                    model.delete(item)
                } label: {
                    Image(systemName: "trash")
                }
                .controlSize(.small)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(L10n.tr("history.card.tooltip.delete"))
            }
        }
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.primary.opacity(0.08), lineWidth: 1))
    }
}
