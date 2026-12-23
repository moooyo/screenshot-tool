import SwiftUI
import AppKit
import Carbon
import WeSnapCore

/// Native global shortcut recorder button (06-settings-welcome.md):
/// min-width 116, recording shows "Press Shortcut" with 3pt accent ring, Esc cancels.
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
        didSet { if !isRecording { refreshAppearance() } }
    }
    var onChange: ((HotKeyDescriptor) -> Void)?
    private(set) var isRecording = false
    private var monitor: Any?

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: max(116, base.width + 16), height: max(28, base.height))
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        bezelStyle = .rounded
        font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        wantsLayer = true
        layer?.cornerRadius = 14
        target = self
        action = #selector(toggleRecording)
        refreshAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    isolated deinit {
        if let m = monitor { NSEvent.removeMonitor(m) }
    }

    private func refreshAppearance() {
        title = isRecording ? L10n.tr("prefs.shortcut.recording") : hotKey.displayString
        if isRecording {
            contentTintColor = WSTheme.accentTextNS
            layer?.borderWidth = 3
            layer?.borderColor = WSTheme.accentTextNS.withAlphaComponent(0.55).cgColor
        } else {
            contentTintColor = nil
            layer?.borderWidth = 0
            layer?.borderColor = nil
        }
        invalidateIntrinsicContentSize()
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
        refreshAppearance()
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
            let hasPrimaryModifier = flags.contains(.command) || flags.contains(.control) || flags.contains(.option)
            guard hasPrimaryModifier else {
                NSSound.beep()
                return nil
            }

            let carbonMods = HotKeyDescriptor.carbonModifiers(from: flags)
            let recorded = HotKeyDescriptor(keyCode: UInt32(event.keyCode), modifiers: carbonMods)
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
        refreshAppearance()
    }
}
