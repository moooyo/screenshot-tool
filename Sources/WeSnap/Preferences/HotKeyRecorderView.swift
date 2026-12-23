import SwiftUI
import AppKit
import Carbon
import WeSnapCore

/// Interactive native macOS global shortcut recorder control.
/// Click to enter recording mode; press any modifier+key combination to assign, or Esc to cancel.
struct HotKeyRecorderView: NSViewRepresentable {
    var hotKey: HotKeyDescriptor
    var onChange: (HotKeyDescriptor) -> Void

    func makeNSView(context: Context) -> HotKeyRecorderButton {
        let btn = HotKeyRecorderButton()
        btn.hotKey = hotKey
        btn.onChange = onChange
        return btn
    }

    func updateNSView(_ nsView: HotKeyRecorderButton, context: Context) {
        nsView.onChange = onChange
        if !nsView.isRecording {
            nsView.hotKey = hotKey
        }
    }
}

final class HotKeyRecorderButton: NSButton {
    var hotKey: HotKeyDescriptor = .defaultCapture {
        didSet { if !isRecording { refreshTitle() } }
    }
    var onChange: ((HotKeyDescriptor) -> Void)?
    private(set) var isRecording = false
    private var monitor: Any?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        bezelStyle = .rounded
        font = NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)
        target = self
        action = #selector(toggleRecording)
        refreshTitle()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    isolated deinit {
        if let m = monitor { NSEvent.removeMonitor(m) }
    }

    private func refreshTitle() {
        title = isRecording ? L10n.tr("prefs.shortcut.recording") : hotKey.displayString
        contentTintColor = isRecording ? .controlAccentColor : nil
    }

    @objc private func toggleRecording() {
        if isRecording {
            stopRecording()
        } else {
            startRecording()
        }
    }

    private func startRecording() {
        isRecording = true
        refreshTitle()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .leftMouseDown {
                let loc = self.convert(event.locationInWindow, from: nil)
                if !self.bounds.contains(loc) {
                    self.stopRecording()
                }
                return event
            }

            if event.keyCode == UInt16(kVK_Escape) {
                self.stopRecording()
                return nil
            }

            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
            // Require at least one primary modifier (Cmd / Ctrl / Opt) so plain typing isn't hijacked globally.
            let hasPrimaryModifier = flags.contains(.command) || flags.contains(.control) || flags.contains(.option)
            guard hasPrimaryModifier else {
                NSSound.beep()
                return nil
            }

            let carbonMods = HotKeyDescriptor.carbonModifiers(from: flags)
            let recorded = HotKeyDescriptor(keyCode: UInt32(event.keyCode), modifiers: carbonMods)
            self.hotKey = recorded
            self.stopRecording()
            self.onChange?(recorded)
            return nil
        }
    }

    private func stopRecording() {
        isRecording = false
        if let m = monitor {
            NSEvent.removeMonitor(m)
            monitor = nil
        }
        refreshTitle()
    }
}
