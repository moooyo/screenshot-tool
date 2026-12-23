import AppKit
import Observation
import SwiftUI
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

struct HistoryDayGroup: Identifiable {
    let id: String
    let title: String
    let items: [CaptureHistoryItem]
}

@MainActor
@Observable
final class HistoryViewModel {
    var items: [CaptureHistoryItem] = []
    var filter: HistoryFilter = .all
    var selectedID: UUID?
    var previewItem: CaptureHistoryItem?
    var previewNSImage: NSImage?
    var isLoadingPreview: Bool = false
    var showClearAllAlert: Bool = false
    var toastMessage: String?
    var languageRevision: Int = 0

    private let store = CaptureHistoryStore.shared
    private let ocrEngine = OCREngine()
    private var historyObserver: NSObjectProtocol?
    private var languageObserver: NSObjectProtocol?
    private var toastTask: Task<Void, Never>?
    private var previewDecodeTask: Task<Void, Never>?
    private var thumbnailCache: [UUID: NSImage] = [:]

    init() {
        reload()
        historyObserver = NotificationCenter.default.addObserver(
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
        if let obs = historyObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = languageObserver { NotificationCenter.default.removeObserver(obs) }
    }

    var filteredItems: [CaptureHistoryItem] {
        switch filter {
        case .all: return items
        case .screenshot: return items.filter { $0.kind == .screenshot }
        case .longScreenshot: return items.filter { $0.kind == .longScreenshot }
        }
    }

    var activeItem: CaptureHistoryItem? {
        if let p = previewItem { return p }
        guard let id = selectedID else { return nil }
        return filteredItems.first(where: { $0.id == id })
    }

    var dayGroups: [HistoryDayGroup] {
        let cal = Calendar.current
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .none
        df.doesRelativeDateFormatting = true
        df.locale = L10n.currentLocale

        var order: [Date] = []
        var grouped: [Date: [CaptureHistoryItem]] = [:]
        for item in filteredItems {
            let day = cal.startOfDay(for: item.createdAt)
            if grouped[day] == nil {
                order.append(day)
                grouped[day] = []
            }
            grouped[day]?.append(item)
        }

        return order.map { day in
            let title = df.string(from: day)
            return HistoryDayGroup(id: "\(day.timeIntervalSince1970)-\(languageRevision)", title: title, items: grouped[day] ?? [])
        }
    }

    func dayTimeLabel(for item: CaptureHistoryItem) -> String {
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .none
        df.doesRelativeDateFormatting = true
        df.locale = L10n.currentLocale
        let tf = DateFormatter()
        tf.dateFormat = "HH:mm"
        return "\(df.string(from: item.createdAt)) \(tf.string(from: item.createdAt))"
    }

    func timeOnlyLabel(for item: CaptureHistoryItem) -> String {
        let tf = DateFormatter()
        tf.dateFormat = "HH:mm"
        return tf.string(from: item.createdAt)
    }

    func reload() {
        items = store.allItems()
        let validIDs = Set(items.map(\.id))
        thumbnailCache = thumbnailCache.filter { validIDs.contains($0.key) }
        if let id = selectedID, !validIDs.contains(id) {
            selectedID = nil
        }
        if let p = previewItem, !validIDs.contains(p.id) {
            closePreview()
        }
    }

    func thumbnail(for item: CaptureHistoryItem) -> NSImage? {
        if let cached = thumbnailCache[item.id] {
            return cached
        }
        if let img = store.loadThumbnailNSImage(for: item) {
            thumbnailCache[item.id] = img
            return img
        }
        return nil
    }

    func openPreview(_ item: CaptureHistoryItem) {
        selectedID = item.id
        previewItem = item
        previewNSImage = nil
        isLoadingPreview = true
        previewDecodeTask?.cancel()
        let url = store.imageURL(for: item)
        previewDecodeTask = Task.detached(priority: .userInitiated) {
            let decoded: NSImage?
            if let ns = NSImage(contentsOf: url),
               let cg = ns.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                // Force decode on background thread
                decoded = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            } else {
                decoded = nil
            }
            await MainActor.run {
                guard self.previewItem?.id == item.id else { return }
                self.previewNSImage = decoded
                self.isLoadingPreview = false
            }
        }
    }

    func closePreview() {
        previewDecodeTask?.cancel()
        previewDecodeTask = nil
        previewItem = nil
        previewNSImage = nil
        isLoadingPreview = false
    }

    func copy(_ item: CaptureHistoryItem) {
        guard let cg = store.loadCGImage(for: item) else { return }
        ImageUtils.copyToPasteboard(cg)
        flash(L10n.tr("history.toast.copied"))
    }

    func pin(_ item: CaptureHistoryItem, handler: (CGImage) -> Void) {
        guard let cg = store.loadCGImage(for: item) else { return }
        handler(cg)
        flash(L10n.tr("history.toast.pinned"))
    }

    func save(_ item: CaptureHistoryItem) {
        guard let cg = store.loadCGImage(for: item) else { return }
        let settings = WeSnapSettings.shared
        if settings.autoSaveWithoutDialog {
            if let url = try? settings.quickSave(cg, prefix: "WeSnap") {
                let folderName = WeSnapSettings.displayName(forFolder: url.deletingLastPathComponent())
                flash(L10n.tr("history.toast.saved", folderName))
                return
            }
        }
        let sp = NSSavePanel()
        sp.allowedContentTypes = settings.saveFormat == .png ? [.png, .jpeg] : [.jpeg, .png]
        sp.directoryURL = settings.defaultSaveDirectory
        sp.nameFieldStringValue = settings.suggestedFilename(prefix: "WeSnap")
        if sp.runModal() == .OK, let url = sp.url {
            try? ImageUtils.save(cg, to: url)
            let folderName = WeSnapSettings.displayName(forFolder: url.deletingLastPathComponent())
            flash(L10n.tr("history.toast.saved", folderName))
        }
    }

    func runOCR(_ item: CaptureHistoryItem) {
        guard let cg = store.loadCGImage(for: item) else { return }
        let engine = ocrEngine
        Task.detached(priority: .userInitiated) {
            guard let res = try? engine.recognize(in: cg), !res.lines.isEmpty else {
                await MainActor.run { self.flash(L10n.tr("history.toast.ocr_none")) }
                return
            }
            let formatted = OCRTextFormatter.format(lines: res.lines, byParagraph: true)
            await MainActor.run {
                ImageUtils.copyTextToPasteboard(formatted)
                self.flash(L10n.tr("history.toast.ocr_copied", res.lines.count))
            }
        }
    }

    func delete(_ item: CaptureHistoryItem) {
        if previewItem?.id == item.id {
            closePreview()
        }
        if selectedID == item.id {
            selectedID = nil
        }
        store.delete(id: item.id)
    }

    func clearAll() {
        closePreview()
        selectedID = nil
        store.clearAll()
    }

    func revealInFinder() {
        if let current = activeItem {
            let url = store.imageURL(for: current)
            if FileManager.default.fileExists(atPath: url.path) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
                return
            }
        }
        try? FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([store.directory])
    }

    func flash(_ msg: String) {
        toastMessage = msg
        toastTask?.cancel()
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }
}

struct HistoryWindowView: View {
    @Bindable var model: HistoryViewModel
    let onPinImage: (CGImage) -> Void

    @State private var hoveredID: UUID?

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                if let item = model.previewItem {
                    previewView(for: item)
                } else if model.filteredItems.isEmpty {
                    emptyView
                } else {
                    gridView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let toast = model.toastMessage {
                Text(toast)
                    .font(.system(size: 13.5, weight: .semibold))
                    .padding(.horizontal, 18)
                    .frame(height: 36)
                    .wsGlass(in: Capsule())
                    .padding(.bottom, 22)
                    .allowsHitTesting(false)
                    .transition(WSTheme.popTransition)
            }
        }
        .animation(WSTheme.springAnimation, value: model.toastMessage)
        .frame(minWidth: 760, minHeight: 480)
        .navigationTitle(windowTitle)
        .navigationSubtitle(windowSubtitle)
        .toolbar {
            if model.previewItem != nil {
                ToolbarItem(placement: .navigation) {
                    Button {
                        model.closePreview()
                    } label: {
                        Label(L10n.tr("history.back"), systemImage: "chevron.left")
                    }
                    .help("\(L10n.tr("history.back")) (Esc)")
                }
            }

            if model.previewItem == nil && !model.items.isEmpty {
                ToolbarItem(placement: .principal) {
                    Picker("", selection: $model.filter) {
                        ForEach(HistoryFilter.allCases) { f in
                            Text(f.title).tag(f)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 220)
                    .onChange(of: model.filter) { _, _ in
                        model.selectedID = nil
                    }
                }
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    if let item = model.activeItem { model.copy(item) }
                } label: {
                    Label(L10n.tr("history.card.copy"), systemImage: "doc.on.doc")
                }
                .disabled(model.activeItem == nil)
                .help("\(L10n.tr("history.card.copy")) (⌘C)")
                .keyboardShortcut("c", modifiers: .command)

                Button {
                    if let item = model.activeItem { model.pin(item, handler: onPinImage) }
                } label: {
                    Label(L10n.tr("history.card.tooltip.pin"), systemImage: "pin")
                }
                .disabled(model.activeItem == nil)
                .help("\(L10n.tr("history.card.tooltip.pin")) (P)")

                Button {
                    if let item = model.activeItem { model.runOCR(item) }
                } label: {
                    Label(L10n.tr("history.card.tooltip.ocr"), systemImage: "text.viewfinder")
                }
                .disabled(model.activeItem == nil)
                .help("\(L10n.tr("history.card.tooltip.ocr")) (O)")

                Button {
                    if let item = model.activeItem { model.save(item) }
                } label: {
                    Label(L10n.tr("history.card.tooltip.save"), systemImage: "square.and.arrow.down")
                }
                .disabled(model.activeItem == nil)
                .help("\(L10n.tr("history.card.tooltip.save")) (⌘S)")
                .keyboardShortcut("s", modifiers: .command)
            }

            if #available(macOS 26, *) {
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }

            ToolbarItem(placement: .primaryAction) {
                Button {
                    if let item = model.activeItem { model.delete(item) }
                } label: {
                    Label(L10n.tr("history.card.tooltip.delete"), systemImage: "trash")
                }
                .disabled(model.activeItem == nil)
                .help("\(L10n.tr("history.card.tooltip.delete")) (⌫)")
            }

            if #available(macOS 26, *) {
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }

            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button {
                        model.revealInFinder()
                    } label: {
                        Label(L10n.tr("history.folder"), systemImage: "folder")
                    }
                    Divider()
                    Button(role: .destructive) {
                        model.showClearAllAlert = true
                    } label: {
                        Label(L10n.tr("history.clear_all"), systemImage: "trash")
                    }
                    .disabled(model.items.isEmpty)
                } label: {
                    Label(L10n.tr("history.more"), systemImage: "ellipsis")
                }
                .menuIndicator(.hidden)
                .help(L10n.tr("history.more"))
            }
        }
        .alert(L10n.tr("history.clear.title"), isPresented: $model.showClearAllAlert) {
            Button(L10n.tr("history.clear.cancel"), role: .cancel) {}
            Button(L10n.tr("history.clear.confirm"), role: .destructive) {
                model.clearAll()
            }
        } message: {
            Text(L10n.tr("history.clear.message", model.items.count))
        }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.escape) {
            if model.previewItem != nil {
                model.closePreview()
                return .handled
            }
            return .ignored
        }
        .onKeyPress(.space) {
            if model.previewItem != nil {
                model.closePreview()
                return .handled
            }
            if let item = model.activeItem {
                model.openPreview(item)
                return .handled
            }
            return .ignored
        }
        .onKeyPress(.delete) {
            if let item = model.activeItem {
                model.delete(item)
                return .handled
            }
            return .ignored
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "pPoO")) { press in
            guard press.modifiers.isEmpty, let item = model.activeItem else { return .ignored }
            switch press.characters.lowercased() {
            case "p":
                model.pin(item, handler: onPinImage)
                return .handled
            case "o":
                model.runOCR(item)
                return .handled
            default:
                return .ignored
            }
        }
        .tint(WSTheme.accentFill)
        .id(model.languageRevision)
        .environment(\.locale, L10n.currentLocale)
    }

    private var windowTitle: String {
        if let p = model.previewItem {
            return L10n.tr(p.kind == .longScreenshot ? "capture.mode.long" : "capture.mode.capture")
        }
        return L10n.tr("window.history")
    }

    private var windowSubtitle: String {
        if let p = model.previewItem {
            return "\(model.dayTimeLabel(for: p)) · \(p.width) × \(p.height)"
        }
        if let sel = model.activeItem {
            return L10n.tr("history.selected", "\(sel.width) × \(sel.height)")
        }
        guard !model.items.isEmpty else { return "" }
        return L10n.tr("history.count", model.filteredItems.count)
    }

    // MARK: - Day-Grouped Justified Grid

    private var gridView: some View {
        GeometryReader { geo in
            let availW = max(200, geo.size.width - 48)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(model.dayGroups) { group in
                        Text(group.title)
                            .font(.system(size: 15, weight: .bold))
                            .padding(.top, 16)
                            .padding(.bottom, 10)

                        let layoutItems = group.items.map(HistoryLayoutItem.init(historyItem:))
                        let rows = HistoryGridLayout.layoutRows(items: layoutItems, availableWidth: availW)
                        let itemByID = Dictionary(uniqueKeysWithValues: group.items.map { ($0.id, $0) })

                        VStack(alignment: .leading, spacing: 16) {
                            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                                HStack(alignment: .top, spacing: 16) {
                                    ForEach(row.cells, id: \.id) { cell in
                                        if let item = itemByID[cell.id] {
                                            historyGridCell(item: item, width: cell.width, height: cell.height)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 6)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(WSTheme.contentBackground)
            .contentShape(Rectangle())
            .onTapGesture {
                model.selectedID = nil
            }
        }
    }

    private func historyGridCell(item: CaptureHistoryItem, width: CGFloat, height: CGFloat) -> some View {
        let isSelected = (model.selectedID == item.id)
        let isHovered = (hoveredID == item.id)

        return VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if let thumb = model.thumbnail(for: item) {
                        Image(nsImage: thumb)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Color.secondary.opacity(0.12)
                    }
                }
                .frame(width: width, height: height, alignment: .top)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay {
                    if item.kind == .longScreenshot {
                        VStack {
                            Spacer()
                            LinearGradient(
                                colors: [Color(red: 20 / 255.0, green: 30 / 255.0, blue: 34 / 255.0).opacity(0), Color(red: 20 / 255.0, green: 30 / 255.0, blue: 34 / 255.0).opacity(0.72)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .frame(height: 44)
                            .overlay(alignment: .bottom) {
                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.up.and.down")
                                        .font(.system(size: 11, weight: .semibold))
                                    Text(L10n.tr("history.badge.long"))
                                        .font(.system(size: 12, weight: .semibold))
                                }
                                .foregroundStyle(.white)
                                .padding(.bottom, 7)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .allowsHitTesting(false)
                    }
                }
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(WSTheme.accentText, lineWidth: 3)
                            .padding(-4.5)
                    } else {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .stroke(Color(nsColor: .separatorColor), lineWidth: 0.75)
                    }
                }
                .shadow(color: isSelected ? .clear : .black.opacity(0.10), radius: 5, y: 2)

                if isHovered {
                    HStack(spacing: 6) {
                        historyHoverCircleButton(icon: "doc.on.doc", help: L10n.tr("history.card.copy")) {
                            model.copy(item)
                        }
                        historyHoverCircleButton(icon: "pin", help: L10n.tr("history.card.tooltip.pin")) {
                            model.pin(item, handler: onPinImage)
                        }
                    }
                    .padding(7)
                    .transition(.opacity)
                }
            }
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                model.openPreview(item)
            }
            .onTapGesture {
                model.selectedID = item.id
            }
            .onHover { hovering in
                if hovering {
                    hoveredID = item.id
                } else if hoveredID == item.id {
                    hoveredID = nil
                }
            }

            Text(model.timeOnlyLabel(for: item))
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.top, 7)
                .padding(.leading, 1)
        }
        .frame(width: width, alignment: .leading)
        .animation(.easeOut(duration: 0.14), value: isHovered)
    }

    private func historyHoverCircleButton(icon: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                Color.clear
                    .frame(width: 32, height: 32)
                    .wsGlass(in: Circle(), interactive: true, isDarkOverlay: true)
                    .overlay(
                        Circle()
                            .stroke(Color.white.opacity(0.22), lineWidth: 0.5)
                    )
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.white)
            }
            .frame(width: 32, height: 32)
            .contentShape(Circle())
        }
        .buttonStyle(WSScalePressButtonStyle())
        .environment(\.colorScheme, .dark)
        .help(help)
    }

    // MARK: - Inline Preview

    private func previewView(for item: CaptureHistoryItem) -> some View {
        GeometryReader { geo in
            ZStack {
                Color(nsColor: .windowBackgroundColor)

                if model.isLoadingPreview {
                    ProgressView()
                } else if let img = model.previewNSImage {
                    if item.kind == .longScreenshot {
                        let targetW = min(680, max(200, geo.size.width - 56))
                        ScrollView {
                            Image(nsImage: img)
                                .resizable()
                                .scaledToFit()
                                .frame(width: targetW)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(Color.black.opacity(0.25), lineWidth: 0.5)
                                )
                                .shadow(color: .black.opacity(0.16), radius: 14, y: 8)
                                .padding(.vertical, 28)
                                .frame(maxWidth: .infinity)
                        }
                    } else {
                        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
                        let naturalW = CGFloat(item.width) / scale
                        let naturalH = CGFloat(item.height) / scale
                        let maxW = max(120, geo.size.width - 56)
                        let maxH = max(120, geo.size.height - 56)
                        let fitScale = min(1.0, min(maxW / max(1, naturalW), maxH / max(1, naturalH)))
                        Image(nsImage: img)
                            .resizable()
                            .scaledToFit()
                            .frame(width: naturalW * fitScale, height: naturalH * fitScale)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(Color.black.opacity(0.25), lineWidth: 0.5)
                            )
                            .shadow(color: .black.opacity(0.16), radius: 14, y: 8)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Empty State

    private var emptyView: some View {
        let template = L10n.tr("history.empty.subtitle")
        let parts = template.components(separatedBy: "%@")
        let shortcut = WeSnapSettings.shared.captureHotKey.displayString

        return VStack(spacing: 12) {
            Image(systemName: "viewfinder")
                .font(.system(size: 52, weight: .ultraLight))
                .foregroundStyle(.tertiary)
            Text(L10n.tr("history.empty.title"))
                .font(.system(size: 17, weight: .semibold))
            if model.items.isEmpty {
                HStack(spacing: 6) {
                    if let prefix = parts.first?.trimmingCharacters(in: .whitespaces), !prefix.isEmpty {
                        Text(prefix)
                    }
                    Text(shortcut)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 7)
                        .frame(minWidth: 24, minHeight: 24, maxHeight: 24)
                        .background(WSTheme.controlFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    if parts.count > 1 {
                        let suffix = parts[1].trimmingCharacters(in: .whitespaces)
                        if !suffix.isEmpty {
                            Text(suffix)
                        }
                    }
                }
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WSTheme.contentBackground)
    }
}
