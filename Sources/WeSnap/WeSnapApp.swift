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
    private var historyMenuItem: NSMenuItem?
    private var restoreClickThroughItem: NSMenuItem?
    private var closeAllPinsItem: NSMenuItem?
    private let hotKeyManager = GlobalHotKeyManager()
    private var hotKeyObserver: NSObjectProtocol?
    private var historyObserver: NSObjectProtocol?
    private var activeOverlay: CaptureOverlayController?
    private var activeLongScreenshot: LongScreenshotController?
    private var pinControllers: [PinWindowController] = []
    private var preferencesWindow: NSWindow?
    private var historyWindow: NSWindow?
    private let historyViewModel = HistoryViewModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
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

        // Optional CLI flag `--capture` to open capture overlay immediately (handy for automation/testing).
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
        let settings = WeSnapSettings.shared
        let menu = NSMenu()
        let capItem = NSMenuItem(
            title: "Capture Screenshot (\(settings.captureHotKey.displayString))",
            action: #selector(menuCapture),
            keyEquivalent: ""
        )
        capItem.target = self
        menu.addItem(capItem)
        captureMenuItem = capItem

        let longItem = NSMenuItem(
            title: "Scrolling Long Screenshot (\(settings.longScreenshotHotKey.displayString))",
            action: #selector(menuLongCapture),
            keyEquivalent: ""
        )
        longItem.target = self
        menu.addItem(longItem)
        longCaptureMenuItem = longItem

        menu.addItem(withTitle: "Pin Clipboard Image", action: #selector(menuPinClipboard), keyEquivalent: "").target = self

        let histItem = NSMenuItem(title: "Capture History…", action: #selector(menuHistory), keyEquivalent: "")
        histItem.target = self
        menu.addItem(histItem)
        historyMenuItem = histItem
        updateHistoryMenuItem()

        let restoreGhost = NSMenuItem(title: "Restore Click-Through Pins", action: #selector(menuRestoreClickThrough), keyEquivalent: "")
        restoreGhost.target = self
        restoreGhost.isHidden = true
        menu.addItem(restoreGhost)
        restoreClickThroughItem = restoreGhost

        let closePins = NSMenuItem(title: "Close All Pins", action: #selector(menuCloseAllPins), keyEquivalent: "")
        closePins.target = self
        closePins.isHidden = true
        menu.addItem(closePins)
        closeAllPinsItem = closePins

        menu.addItem(.separator())
        menu.addItem(withTitle: "Preferences...", action: #selector(menuPreferences), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit WeSnap", action: #selector(menuQuit), keyEquivalent: "q").target = self
        item.menu = menu
        statusMenu = menu
        statusItem = item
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
        captureMenuItem?.title = "Capture Screenshot (\(settings.captureHotKey.displayString))"
        longCaptureMenuItem?.title = "Scrolling Long Screenshot (\(settings.longScreenshotHotKey.displayString))"
    }

    func startCapture(immediateLongScreenshotHint: Bool = false) {
        guard activeOverlay == nil, activeLongScreenshot == nil else { return }

        if !ScreenCaptureService.hasScreenRecordingPermission() {
            ScreenCaptureService.requestScreenRecordingPermission()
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
                let alert = NSAlert()
                alert.messageText = "Screen Capture Failed"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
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
        closeAllPinsItem?.title = "Close All Pins (\(total))"
        restoreClickThroughItem?.isHidden = (ghostCount == 0)
        restoreClickThroughItem?.title = "Restore Click-Through Pins (\(ghostCount))"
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

    private func openPreferences() {
        if let existing = preferencesWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let win = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 520, height: 675),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = "WeSnap Preferences"
        win.center()
        win.isReleasedWhenClosed = false
        win.contentView = NSHostingView(rootView: PreferencesView())
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        preferencesWindow = win
    }

    private func openHistory() {
        historyViewModel.reload()
        if let existing = historyWindow {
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
        win.title = "WeSnap Capture History"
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
        historyMenuItem?.title = count > 0 ? "Capture History (\(count))…" : "Capture History…"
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
