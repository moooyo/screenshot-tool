import AppKit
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
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private var captureMenuItem: NSMenuItem?
    private var longCaptureMenuItem: NSMenuItem?
    private var pinClipboardMenuItem: NSMenuItem?
    private var historyMenuItem: NSMenuItem?
    private var restoreClickThroughItem: NSMenuItem?
    private var closeAllPinsItem: NSMenuItem?
    private var preferencesMenuItem: NSMenuItem?
    private var quitMenuItem: NSMenuItem?
    private let hotKeyManager = GlobalHotKeyManager()
    private var hotKeyObserver: NSObjectProtocol?
    private var historyObserver: NSObjectProtocol?
    private var languageObserver: NSObjectProtocol?
    private var activeOverlay: CaptureOverlayController?
    private var activeLongScreenshot: LongScreenshotController?
    private var pinControllers: [PinWindowController] = []
    private var preferencesWindow: NSWindow?
    private let preferencesModel = PreferencesModel()
    private var historyWindow: NSWindow?
    private let historyViewModel = HistoryViewModel()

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
            Task { @MainActor in
                self?.registerHotKeys()
            }
        }
        historyObserver = NotificationCenter.default.addObserver(
            forName: .weSnapHistoryDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.updateHistoryMenuItem()
            }
        }
        languageObserver = NotificationCenter.default.addObserver(
            forName: .weSnapLanguageDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshLocalizedTitles()
            }
        }

        // Optional CLI flags for automation and quick launch.
        if CommandLine.arguments.contains("--capture") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.startCapture()
            }
        } else if CommandLine.arguments.contains("--preferences") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                self?.openPreferences()
            }
        } else if CommandLine.arguments.contains("--history") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                self?.openHistory()
            }
        }
    }

    private func setupStatusBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let btn = item.button {
            btn.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "WeSnap")
            btn.image?.isTemplate = true
        }
        let menu = NSMenu()

        let capItem = NSMenuItem(title: "", action: #selector(menuCapture), keyEquivalent: "")
        capItem.target = self
        menu.addItem(capItem)
        captureMenuItem = capItem

        let longItem = NSMenuItem(title: "", action: #selector(menuLongCapture), keyEquivalent: "")
        longItem.target = self
        menu.addItem(longItem)
        longCaptureMenuItem = longItem

        let pinClipItem = NSMenuItem(title: "", action: #selector(menuPinClipboard), keyEquivalent: "")
        pinClipItem.target = self
        menu.addItem(pinClipItem)
        pinClipboardMenuItem = pinClipItem

        let histItem = NSMenuItem(title: "", action: #selector(menuHistory), keyEquivalent: "")
        histItem.target = self
        menu.addItem(histItem)
        historyMenuItem = histItem

        let restoreGhost = NSMenuItem(title: "", action: #selector(menuRestoreClickThrough), keyEquivalent: "")
        restoreGhost.target = self
        restoreGhost.isHidden = true
        menu.addItem(restoreGhost)
        restoreClickThroughItem = restoreGhost

        let closePins = NSMenuItem(title: "", action: #selector(menuCloseAllPins), keyEquivalent: "")
        closePins.target = self
        closePins.isHidden = true
        menu.addItem(closePins)
        closeAllPinsItem = closePins

        menu.addItem(.separator())
        let prefsItem = NSMenuItem(title: "", action: #selector(menuPreferences), keyEquivalent: ",")
        prefsItem.target = self
        menu.addItem(prefsItem)
        preferencesMenuItem = prefsItem

        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
        quitMenuItem = quitItem

        item.menu = menu
        statusMenu = menu
        statusItem = item
        refreshLocalizedTitles()
    }

    private func refreshLocalizedTitles() {
        let settings = WeSnapSettings.shared
        captureMenuItem?.title = L10n.tr("menu.capture", settings.captureHotKey.displayString)
        longCaptureMenuItem?.title = L10n.tr("menu.long_capture", settings.longScreenshotHotKey.displayString)
        pinClipboardMenuItem?.title = L10n.tr("menu.pin_clipboard")
        preferencesMenuItem?.title = L10n.tr("menu.preferences")
        quitMenuItem?.title = L10n.tr("menu.quit")
        updateHistoryMenuItem()
        updatePinMenuItems()
        preferencesWindow?.title = L10n.tr("window.preferences")
        historyWindow?.title = L10n.tr("window.history")
    }

    private func registerHotKeys() {
        let settings = WeSnapSettings.shared
        hotKeyManager.unregisterAll()
        hotKeyManager.register(settings.captureHotKey) { [weak self] in
            self?.startCapture()
        }
        hotKeyManager.register(settings.longScreenshotHotKey) { [weak self] in
            self?.startCapture(immediateLongScreenshotHint: true)
        }
        captureMenuItem?.title = L10n.tr("menu.capture", settings.captureHotKey.displayString)
        longCaptureMenuItem?.title = L10n.tr("menu.long_capture", settings.longScreenshotHotKey.displayString)
    }

    func startCapture(immediateLongScreenshotHint: Bool = false) {
        guard activeOverlay == nil, activeLongScreenshot == nil else { return }

        if !ScreenCaptureService.hasScreenRecordingPermission() {
            let settings = WeSnapSettings.shared
            if !settings.hasRequestedScreenRecordingPermission {
                // First-time request: let macOS show its own single native TCC dialog without stacking any custom alert.
                settings.hasRequestedScreenRecordingPermission = true
                preferencesModel.refresh()
                ScreenCaptureService.requestScreenRecordingPermission()
            } else {
                // Already requested before (macOS won't re-show the native prompt): open Preferences inline permissions UI.
                openPreferences(selecting: .models)
            }
            return
        }

        if WeSnapSettings.shared.hasRequestedScreenRecordingPermission {
            WeSnapSettings.shared.hasRequestedScreenRecordingPermission = false
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let display = try await ScreenCaptureService.captureActiveDisplay(excludingOwnPID: true)
                let thresh = Float(WeSnapSettings.shared.privacyConfidenceThreshold)
                let ctrl = CaptureOverlayController(
                    display: display,
                    privacyThreshold: thresh,
                    autoStartLongScreenshot: immediateLongScreenshotHint
                )
                ctrl.onFinish = { [weak self] in
                    self?.activeOverlay = nil
                }
                ctrl.onPinImage = { [weak self] img, frame in
                    self?.showPin(image: img, frame: frame)
                }
                ctrl.onStartLongScreenshot = { [weak self] disp, sel in
                    self?.startLongScreenshot(display: disp, rect: sel)
                }
                self.activeOverlay = ctrl
                ctrl.show()
            } catch {
                if ScreenCaptureService.isPermissionDeniedError(error) {
                    // When TCC permission is already granted, userDeclined means the user dismissed macOS's
                    // ScreenCaptureKit consent sheet; stay quiet instead of stacking another alert.
                    if !ScreenCaptureService.hasScreenRecordingPermission() {
                        self.openPreferences(selecting: .models)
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
        ls.onPinImage = { [weak self] img, frame in
            self?.showPin(image: img, frame: frame)
        }
        activeLongScreenshot = ls
        ls.start()
    }

    private func showPin(image: CGImage, frame: CGRect) {
        let pin = PinWindowController(image: image, initialFrame: frame)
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
        closeAllPinsItem?.isHidden = (total == 0)
        closeAllPinsItem?.title = total > 0
            ? L10n.tr("menu.close_all_pins_count", total)
            : L10n.tr("menu.close_all_pins")
        restoreClickThroughItem?.isHidden = (ghostCount == 0)
        restoreClickThroughItem?.title = ghostCount > 0
            ? L10n.tr("menu.restore_click_through_count", ghostCount)
            : L10n.tr("menu.restore_click_through")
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

    private func openPreferences(selecting tab: PreferencesTab? = nil) {
        if let tab {
            preferencesModel.selectedTab = tab
        }
        preferencesModel.refresh()
        if let existing = preferencesWindow {
            existing.title = L10n.tr("window.preferences")
            resizePreferencesWindow(toContentHeight: preferencesModel.preferredContentHeight, animated: true)
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let initialHeight = preferencesModel.preferredContentHeight
        let win = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 520, height: initialHeight),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = L10n.tr("window.preferences")
        win.center()
        win.isReleasedWhenClosed = false
        win.contentView = NSHostingView(
            rootView: PreferencesView(
                model: preferencesModel,
                onRelaunch: { Self.relaunchApp() },
                onPreferredHeightChange: { [weak self] newHeight in
                    self?.resizePreferencesWindow(toContentHeight: newHeight, animated: true)
                }
            )
        )
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        preferencesWindow = win
    }

    private func resizePreferencesWindow(toContentHeight contentHeight: CGFloat, animated: Bool) {
        guard let win = preferencesWindow else { return }
        let targetContentRect = CGRect(origin: .zero, size: NSSize(width: 520, height: contentHeight))
        var newFrame = win.frameRect(forContentRect: targetContentRect)
        guard abs(newFrame.height - win.frame.height) > 0.5 else { return }
        // Keep the top-left corner pinned like native macOS Preferences windows.
        newFrame.origin.x = win.frame.origin.x
        newFrame.origin.y = win.frame.maxY - newFrame.height
        if let vf = (win.screen ?? NSScreen.main)?.visibleFrame {
            if newFrame.minY < vf.minY + 8 {
                newFrame.origin.y = vf.minY + 8
            }
            if newFrame.maxY > vf.maxY - 8 {
                newFrame.origin.y = vf.maxY - newFrame.height - 8
            }
        }
        win.setFrame(newFrame, display: true, animate: animated)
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
            contentRect: CGRect(x: 0, y: 0, width: 760, height: 540),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = L10n.tr("window.history")
        win.center()
        win.isReleasedWhenClosed = false
        let root = HistoryWindowView(model: historyViewModel) { [weak self] cg in
            self?.pinImageCentered(cg)
        }
        win.contentView = NSHostingView(rootView: root)
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        historyWindow = win
    }

    private func updateHistoryMenuItem() {
        let count = CaptureHistoryStore.shared.allItems().count
        historyMenuItem?.title = count > 0
            ? L10n.tr("menu.history_count", count)
            : L10n.tr("menu.history")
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

    @objc private func menuCapture() { startCapture() }
    @objc private func menuLongCapture() { startCapture(immediateLongScreenshotHint: true) }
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
