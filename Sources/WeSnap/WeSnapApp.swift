import AppKit
import Observation
import SwiftUI
import WeSnapCore

@main
struct WeSnapMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
@Observable
private final class RecentMenuThumbnailsModel {
    var items: [CaptureHistoryItem] = []
    var copiedItemID: UUID?
    var thumbnails: [UUID: NSImage] = [:]

    func refresh() {
        let latest = Array(CaptureHistoryStore.shared.allItems().prefix(4))
        items = latest
        var next: [UUID: NSImage] = [:]
        for item in latest {
            if let img = CaptureHistoryStore.shared.loadThumbnailNSImage(for: item) {
                next[item.id] = img
            }
        }
        thumbnails = next
        copiedItemID = nil
    }
}

private struct RecentMenuThumbnailsView: View {
    @Bindable var model: RecentMenuThumbnailsModel
    let onSelectItem: (CaptureHistoryItem) -> Void

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    var body: some View {
        HStack(spacing: 8) {
            ForEach(0..<4, id: \.self) { idx in
                if idx < model.items.count {
                    let item = model.items[idx]
                    let isCopied = (model.copiedItemID == item.id)
                    let timeStr = Self.timeFormatter.string(from: item.createdAt)
                    Button {
                        onSelectItem(item)
                    } label: {
                        ZStack {
                            if let thumb = model.thumbnails[item.id] {
                                Image(nsImage: thumb)
                                    .resizable()
                                    .scaledToFill()
                            } else {
                                Color.secondary.opacity(0.15)
                            }
                            if isCopied {
                                Color(red: 14 / 255.0, green: 143 / 255.0, blue: 76 / 255.0).opacity(0.88)
                                Image(systemName: "checkmark")
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundStyle(.white)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 51, alignment: .top)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(Color(nsColor: .separatorColor), lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("\(L10n.tr("history.card.copy")) \(timeStr)"))
                } else {
                    Color.clear
                        .frame(maxWidth: .infinity)
                        .frame(height: 51)
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.top, 2)
        .padding(.bottom, 6)
        .frame(width: 262)
        .environment(\.locale, L10n.currentLocale)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private var captureMenuItem: NSMenuItem?
    private var longCaptureMenuItem: NSMenuItem?
    private var pinClipboardMenuItem: NSMenuItem?
    private var recentHeaderItem: NSMenuItem?
    private var recentThumbnailsItem: NSMenuItem?
    private var historyMenuItem: NSMenuItem?
    private var pinsSeparatorItem: NSMenuItem?
    private var restoreClickThroughItem: NSMenuItem?
    private var closeAllPinsItem: NSMenuItem?
    private var preferencesMenuItem: NSMenuItem?
    private var quitMenuItem: NSMenuItem?

    private let recentModel = RecentMenuThumbnailsModel()
    private let hotKeyManager = GlobalHotKeyManager()
    private var hotKeyObserver: NSObjectProtocol?
    private var historyObserver: NSObjectProtocol?
    private var languageObserver: NSObjectProtocol?
    private var statusFeedbackTask: Task<Void, Never>?

    private var activeOverlay: CaptureOverlayController?
    private var activeLongScreenshot: LongScreenshotController?
    private var pinControllers: [PinWindowController] = []
    private var preferencesController: PreferencesWindowController?
    private let preferencesModel = PreferencesModel()
    private var historyWindow: NSWindow?
    private let historyViewModel = HistoryViewModel()
    private var welcomeController: WelcomeWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if ScreenCaptureService.hasScreenRecordingPermission() {
            WeSnapSettings.shared.hasRequestedScreenRecordingPermission = false
        }
        if ScreenCaptureService.hasAccessibilityPermission() {
            WeSnapSettings.shared.hasRequestedAccessibilityPermission = false
        }

        setupStatusBar()
        registerHotKeys()

        hotKeyObserver = NotificationCenter.default.addObserver(
            forName: .weSnapHotKeysDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.registerHotKeys() }
        }
        historyObserver = NotificationCenter.default.addObserver(
            forName: .weSnapHistoryDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.updateRecentMenuItems() }
        }
        languageObserver = NotificationCenter.default.addObserver(
            forName: .weSnapLanguageDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshLocalizedTitles() }
        }

        // Optional CLI flags for automation, testing, and quick launch.
        let args = CommandLine.arguments
        if args.contains("--capture") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.startCapture(initialMode: .capture)
            }
        } else if args.contains("--long-capture") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.startCapture(initialMode: .long)
            }
        } else if args.contains("--preferences") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                let tab: PreferencesTab
                if args.contains("--tab-shortcuts") { tab = .shortcuts }
                else if args.contains("--tab-recognition") { tab = .recognition }
                else if args.contains("--tab-permissions") { tab = .permissions }
                else { tab = .general }
                self?.openPreferences(selecting: tab)
            }
        } else if args.contains("--history") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                self?.openHistory()
            }
        } else if args.contains("--welcome") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                self?.showWelcomeWindow()
            }
        } else if !ScreenCaptureService.hasScreenRecordingPermission() {
            // First launch without Screen Recording permission shows the Welcome onboarding window (06-settings-welcome.md).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                self?.showWelcomeWindow()
            }
        }
    }

    // MARK: - Status Bar & Native NSMenu (05-menubar-history.md)

    private func setupStatusBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        restoreDefaultStatusIcon(on: item.button)

        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self

        let capItem = NSMenuItem(title: "", action: #selector(menuCapture), keyEquivalent: "")
        capItem.target = self
        capItem.image = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: nil)
        menu.addItem(capItem)
        captureMenuItem = capItem

        let longItem = NSMenuItem(title: "", action: #selector(menuLongCapture), keyEquivalent: "")
        longItem.target = self
        longItem.image = NSImage(systemSymbolName: "arrow.up.and.down.text.horizontal", accessibilityDescription: nil)
        menu.addItem(longItem)
        longCaptureMenuItem = longItem

        let pinClipItem = NSMenuItem(title: "", action: #selector(menuPinClipboard), keyEquivalent: "")
        pinClipItem.target = self
        pinClipItem.image = NSImage(systemSymbolName: "pin", accessibilityDescription: nil)
        menu.addItem(pinClipItem)
        pinClipboardMenuItem = pinClipItem

        menu.addItem(.separator())

        let recentHeader = NSMenuItem.sectionHeader(title: L10n.tr("menu.recent"))
        menu.addItem(recentHeader)
        recentHeaderItem = recentHeader

        let thumbMenuItem = NSMenuItem()
        let thumbView = RecentMenuThumbnailsView(model: recentModel) { [weak self] selected in
            self?.copyRecentThumbnailItem(selected)
        }
        let thumbHost = NSHostingView(rootView: thumbView)
        thumbHost.frame = CGRect(x: 0, y: 0, width: 262, height: 59)
        thumbMenuItem.view = thumbHost
        menu.addItem(thumbMenuItem)
        recentThumbnailsItem = thumbMenuItem

        let histItem = NSMenuItem(title: "", action: #selector(menuHistory), keyEquivalent: "")
        histItem.target = self
        histItem.image = NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: nil)
        menu.addItem(histItem)
        historyMenuItem = histItem

        let pinSep = NSMenuItem.separator()
        pinSep.isHidden = true
        menu.addItem(pinSep)
        pinsSeparatorItem = pinSep

        let restoreGhost = NSMenuItem(title: "", action: #selector(menuRestoreClickThrough), keyEquivalent: "")
        restoreGhost.target = self
        restoreGhost.image = NSImage(systemSymbolName: "cursorarrow", accessibilityDescription: nil)
        restoreGhost.isHidden = true
        menu.addItem(restoreGhost)
        restoreClickThroughItem = restoreGhost

        let closePins = NSMenuItem(title: "", action: #selector(menuCloseAllPins), keyEquivalent: "")
        closePins.target = self
        closePins.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)
        closePins.isHidden = true
        menu.addItem(closePins)
        closeAllPinsItem = closePins

        menu.addItem(.separator())

        let prefsItem = NSMenuItem(title: "", action: #selector(menuPreferences), keyEquivalent: ",")
        prefsItem.keyEquivalentModifierMask = [.command]
        prefsItem.target = self
        prefsItem.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        menu.addItem(prefsItem)
        preferencesMenuItem = prefsItem

        let quitItem = NSMenuItem(title: "", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.keyEquivalentModifierMask = [.command]
        quitItem.target = self
        menu.addItem(quitItem)
        quitMenuItem = quitItem

        item.menu = menu
        statusMenu = menu
        statusItem = item
        refreshLocalizedTitles()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        pinClipboardMenuItem?.isEnabled = hasClipboardImage()
        updateRecentMenuItems()
        updatePinMenuItems()
    }

    private func hasClipboardImage() -> Bool {
        let pb = NSPasteboard.general
        return pb.canReadObject(forClasses: [NSImage.self], options: nil)
    }

    private func copyRecentThumbnailItem(_ item: CaptureHistoryItem) {
        guard let cg = CaptureHistoryStore.shared.loadCGImage(for: item) else { return }
        ImageUtils.copyToPasteboard(cg)
        recentModel.copiedItemID = item.id
        flashStatusBarSuccess()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.statusMenu?.cancelTracking()
            self?.recentModel.copiedItemID = nil
        }
    }

    private func updateRecentMenuItems() {
        recentModel.refresh()
        let isEmpty = recentModel.items.isEmpty
        recentHeaderItem?.title = L10n.tr("menu.recent")
        recentHeaderItem?.isHidden = isEmpty
        recentThumbnailsItem?.isHidden = isEmpty
    }

    /// Flashes a green checkmark on the menu bar button for 1.4s after copy or save (02-capture.md).
    func flashStatusBarSuccess() {
        guard let btn = statusItem?.button else { return }
        statusFeedbackTask?.cancel()
        btn.wantsLayer = true
        btn.layer?.backgroundColor = WSTheme.menuBarSuccessGreen.cgColor
        btn.layer?.cornerRadius = 7
        let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .bold)
        let img = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Done")?.withSymbolConfiguration(cfg)
        img?.isTemplate = false
        btn.image = img
        btn.contentTintColor = .white

        statusFeedbackTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            guard !Task.isCancelled else { return }
            self?.restoreDefaultStatusIcon(on: self?.statusItem?.button)
        }
    }

    private func restoreDefaultStatusIcon(on button: NSStatusBarButton?) {
        guard let btn = button else { return }
        btn.wantsLayer = true
        btn.layer?.backgroundColor = NSColor.clear.cgColor
        btn.layer?.cornerRadius = 0
        btn.contentTintColor = nil
        let img = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "WeSnap")
        img?.isTemplate = true
        btn.image = img
    }

    private func refreshLocalizedTitles() {
        captureMenuItem?.title = L10n.tr("menu.capture")
        longCaptureMenuItem?.title = L10n.tr("menu.long_capture")
        pinClipboardMenuItem?.title = L10n.tr("menu.pin_clipboard")
        recentHeaderItem?.title = L10n.tr("menu.recent")
        historyMenuItem?.title = L10n.tr("menu.history")
        restoreClickThroughItem?.title = L10n.tr("menu.restore_click_through")
        closeAllPinsItem?.title = L10n.tr("menu.close_all_pins")
        preferencesMenuItem?.title = L10n.tr("menu.preferences")
        quitMenuItem?.title = L10n.tr("menu.quit")
        applyHotKeyEquivalentsToMenu()
        updateRecentMenuItems()
        updatePinMenuItems()
        historyWindow?.title = L10n.tr("window.history")
    }

    private func applyHotKeyEquivalentsToMenu() {
        let settings = WeSnapSettings.shared
        captureMenuItem?.keyEquivalent = settings.captureHotKey.menuKeyEquivalent
        captureMenuItem?.keyEquivalentModifierMask = settings.captureHotKey.menuModifierFlags
        longCaptureMenuItem?.keyEquivalent = settings.longScreenshotHotKey.menuKeyEquivalent
        longCaptureMenuItem?.keyEquivalentModifierMask = settings.longScreenshotHotKey.menuModifierFlags
    }

    private func registerHotKeys() {
        let settings = WeSnapSettings.shared
        hotKeyManager.unregisterAll()
        hotKeyManager.register(settings.captureHotKey) { [weak self] in
            self?.startCapture(initialMode: .capture)
        }
        hotKeyManager.register(settings.longScreenshotHotKey) { [weak self] in
            self?.startCapture(initialMode: .long)
        }
        applyHotKeyEquivalentsToMenu()
    }

    // MARK: - Capture & Long Capture

    func startCapture(initialMode: CaptureMode = .capture) {
        guard activeOverlay == nil, activeLongScreenshot == nil else { return }

        if !ScreenCaptureService.hasScreenRecordingPermission() {
            openPreferences(selecting: .permissions)
            return
        }

        if WeSnapSettings.shared.hasRequestedScreenRecordingPermission {
            WeSnapSettings.shared.hasRequestedScreenRecordingPermission = false
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let display = try await ScreenCaptureService.captureActiveDisplay(excludingOwnPID: true)
                let ctrl = CaptureOverlayController(display: display, initialMode: initialMode)
                ctrl.onFinish = { [weak self] in
                    self?.activeOverlay = nil
                }
                ctrl.onSuccessFeedback = { [weak self] in
                    self?.flashStatusBarSuccess()
                }
                ctrl.onPinImage = { [weak self] img, frame, hasRoundedAlpha in
                    self?.showPin(image: img, frame: frame, hasTransparentWindowCorners: hasRoundedAlpha)
                }
                ctrl.onStartLongScreenshot = { [weak self] disp, sel in
                    self?.startLongScreenshot(display: disp, rect: sel)
                }
                self.activeOverlay = ctrl
                ctrl.show()
            } catch {
                if ScreenCaptureService.isPermissionDeniedError(error) {
                    if !ScreenCaptureService.hasScreenRecordingPermission() {
                        self.openPreferences(selecting: .permissions)
                    }
                } else {
                    NSApp.activate(ignoringOtherApps: true)
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = L10n.tr("alert.capture_failed.title")
                    alert.informativeText = error.localizedDescription
                    alert.runModal()
                }
            }
        }
    }

    static func relaunchApp() {
        let bundlePath = Bundle.main.bundleURL.path
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", "sleep 0.4; open \"$1\"", "_", bundlePath]
        try? proc.run()
        NSApp.terminate(nil)
    }

    private func startLongScreenshot(display: CapturedDisplay, rect: CGRect) {
        let ls = LongScreenshotController(display: display, selectionRectInDisplayPoints: rect)
        ls.onFinish = { [weak self] in
            self?.activeLongScreenshot = nil
        }
        ls.onSuccessFeedback = { [weak self] in
            self?.flashStatusBarSuccess()
        }
        ls.onPinImage = { [weak self] img, frame, hasRoundedAlpha in
            self?.showPin(image: img, frame: frame, hasTransparentWindowCorners: hasRoundedAlpha)
        }
        activeLongScreenshot = ls
        ls.start()
    }

    // MARK: - Pins

    private func showPin(image: CGImage, frame: CGRect, hasTransparentWindowCorners: Bool = false) {
        let pin = PinWindowController(
            image: image,
            initialFrame: frame,
            hasTransparentWindowCorners: hasTransparentWindowCorners
        )
        pin.onClose = { [weak self] closed in
            self?.pinControllers.removeAll { $0 === closed }
            self?.updatePinMenuItems()
        }
        pin.onClickThroughChanged = { [weak self] in
            self?.updatePinMenuItems()
        }
        pinControllers.append(pin)
        updatePinMenuItems()
        pin.show()
    }

    private func updatePinMenuItems() {
        let total = pinControllers.count
        let ghostCount = pinControllers.filter(\.isClickThrough).count
        pinsSeparatorItem?.isHidden = (total == 0 && ghostCount == 0)

        restoreClickThroughItem?.isHidden = (ghostCount == 0)
        restoreClickThroughItem?.title = L10n.tr("menu.restore_click_through")
        restoreClickThroughItem?.badge = ghostCount > 0 ? NSMenuItemBadge(count: ghostCount) : nil

        closeAllPinsItem?.isHidden = (total == 0)
        closeAllPinsItem?.title = L10n.tr("menu.close_all_pins")
        closeAllPinsItem?.badge = total > 0 ? NSMenuItemBadge(count: total) : nil
    }

    @objc private func menuRestoreClickThrough() {
        for pin in pinControllers where pin.isClickThrough {
            pin.setClickThrough(false)
        }
    }

    @objc private func menuCloseAllPins() {
        let snapshot = pinControllers
        for pin in snapshot {
            pin.close()
        }
    }

    // MARK: - Windows (Welcome, Preferences, History)

    private func showWelcomeWindow() {
        if let existing = welcomeController {
            existing.show()
            return
        }
        let wc = WelcomeWindowController(onRelaunch: { Self.relaunchApp() })
        welcomeController = wc
        wc.show()
    }

    private func openPreferences(selecting tab: PreferencesTab? = nil) {
        if let existing = preferencesController {
            existing.show(selecting: tab)
            return
        }
        let pc = PreferencesWindowController(model: preferencesModel, onRelaunch: { Self.relaunchApp() })
        preferencesController = pc
        pc.show(selecting: tab)
    }

    private func openHistory() {
        historyViewModel.reload()
        if let existing = historyWindow {
            existing.title = L10n.tr("window.history")
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let win = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1080, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.minSize = NSSize(width: 760, height: 480)
        win.toolbarStyle = .unified
        win.title = L10n.tr("window.history")
        win.center()
        win.isReleasedWhenClosed = false
        let root = HistoryWindowView(model: historyViewModel) { [weak self] cg in
            self?.pinImageCentered(cg)
        }
        let host = NSHostingView(rootView: root)
        host.sceneBridgingOptions = [.toolbars, .title]
        win.contentView = host
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        historyWindow = win
    }

    private func pinImageCentered(_ cg: CGImage) {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let sf = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1200, height: 800)
        let scale = screen?.backingScaleFactor ?? 2.0
        let w = min(sf.width * 0.7, CGFloat(cg.width) / scale)
        let h = min(sf.height * 0.7, CGFloat(cg.height) / scale)
        let rect = CGRect(x: sf.midX - w / 2, y: sf.midY - h / 2, width: w, height: h)
        showPin(image: cg, frame: rect)
    }

    @objc private func menuCapture() { startCapture(initialMode: .capture) }
    @objc private func menuLongCapture() { startCapture(initialMode: .long) }
    @objc private func menuHistory() { openHistory() }
    @objc private func menuPreferences() { openPreferences() }
    @objc private func menuQuit() { NSApp.terminate(nil) }

    @objc private func menuPinClipboard() {
        let pb = NSPasteboard.general
        guard let nsImg = NSImage(pasteboard: pb),
              let cg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return
        }
        pinImageCentered(cg)
    }
}
