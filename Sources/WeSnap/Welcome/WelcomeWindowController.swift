import AppKit
import Observation
import SwiftUI
import WeSnapCore

@MainActor
@Observable
final class WelcomeModel {
    var hasScreenRecording: Bool
    var hasAccessibility: Bool
    var showRelaunchStep: Bool
    var didClickOpenSettings: Bool = false

    init() {
        let granted = ScreenCaptureService.hasScreenRecordingPermission()
        self.hasScreenRecording = granted
        self.hasAccessibility = ScreenCaptureService.hasAccessibilityPermission()
        self.showRelaunchStep = WeSnapSettings.shared.hasRequestedScreenRecordingPermission && !granted
    }

    func refreshOnAppActive() {
        hasScreenRecording = ScreenCaptureService.hasScreenRecordingPermission()
        hasAccessibility = ScreenCaptureService.hasAccessibilityPermission()
        if didClickOpenSettings {
            showRelaunchStep = true
        }
    }

    func openScreenRecordingSettings() {
        let settings = WeSnapSettings.shared
        didClickOpenSettings = true
        if !settings.hasRequestedScreenRecordingPermission {
            settings.hasRequestedScreenRecordingPermission = true
            ScreenCaptureService.requestScreenRecordingPermission()
        } else {
            ScreenCaptureService.openScreenRecordingSettings()
        }
    }

    func requestAccessibility() {
        let settings = WeSnapSettings.shared
        settings.hasRequestedAccessibilityPermission = true
        ScreenCaptureService.requestAccessibilityPermission()
    }
}

/// First-launch onboarding window shown when Screen Recording permission is not yet granted (06-settings-welcome.md).
@MainActor
final class WelcomeWindowController: NSWindowController {
    private let model = WelcomeModel()
    private var activeObserver: NSObjectProtocol?

    init(onRelaunch: @escaping () -> Void) {
        let hc = NSHostingController(rootView: WelcomeView(model: model, onRelaunch: onRelaunch))
        hc.sizingOptions = .preferredContentSize

        let win = NSWindow(contentViewController: hc)
        win.styleMask = [.titled, .closable, .fullSizeContentView]
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        win.isMovableByWindowBackground = true
        win.isReleasedWhenClosed = false
        win.center()

        super.init(window: win)

        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.model.refreshOnAppActive()
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    isolated deinit {
        if let obs = activeObserver { NotificationCenter.default.removeObserver(obs) }
    }

    func show() {
        model.refreshOnAppActive()
        showWindow(nil)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

private struct WelcomeView: View {
    @Bindable var model: WelcomeModel
    let onRelaunch: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .scaledToFit()
                .frame(width: 132, height: 132)

            Text(L10n.tr(model.showRelaunchStep ? "welcome.relaunch.title" : "welcome.title"))
                .font(.system(size: 24, weight: .bold))
                .multilineTextAlignment(.center)
                .padding(.top, 6)

            Text(L10n.tr(model.showRelaunchStep ? "welcome.relaunch.message" : "welcome.message"))
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, 6)
                .padding(.bottom, 24)

            // Two-row permissions card
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    iconBadge(symbol: "viewfinder", background: WSTheme.accentFill)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr("prefs.permissions.screen"))
                            .font(.system(size: 13.5))
                        Text(L10n.tr("welcome.required"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    // Only show green checkmark when preflight genuinely returns true (06-settings-welcome.md).
                    if model.hasScreenRecording {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(WSTheme.accentFill)
                            .accessibilityLabel(Text(L10n.tr("prefs.permissions.granted")))
                    }
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 60)

                Divider()
                    .padding(.horizontal, 14)

                HStack(spacing: 12) {
                    iconBadge(symbol: "arrow.up.and.down", background: WSTheme.accessibilityBlue)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr("prefs.permissions.ax"))
                            .font(.system(size: 13.5))
                        Text(L10n.tr(model.hasAccessibility ? "prefs.permissions.ax.granted" : "prefs.permissions.ax.optional"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if model.hasAccessibility {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(WSTheme.accentFill)
                    } else {
                        Button(L10n.tr("welcome.allow")) {
                            model.requestAccessibility()
                        }
                    }
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 60)
            }
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color(nsColor: .separatorColor), lineWidth: 0.5)
            )

            // Primary full-width 40pt button
            Group {
                if #available(macOS 26, *) {
                    Button {
                        if model.showRelaunchStep {
                            onRelaunch()
                        } else {
                            model.openScreenRecordingSettings()
                        }
                    } label: {
                        Text(L10n.tr(model.showRelaunchStep ? "welcome.relaunch.action" : "prefs.permissions.open_settings"))
                            .font(.system(size: 14, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 22)
                    }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.extraLarge)
                    .tint(WSTheme.accentFill)
                } else {
                    Button {
                        if model.showRelaunchStep {
                            onRelaunch()
                        } else {
                            model.openScreenRecordingSettings()
                        }
                    } label: {
                        Text(L10n.tr(model.showRelaunchStep ? "welcome.relaunch.action" : "prefs.permissions.open_settings"))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                    }
                    .buttonStyle(WSProminentCapsuleButtonStyle(height: 40, horizontalPadding: 0))
                }
            }
            .padding(.top, 24)

            // Step 2 secondary text button for users who returned without enabling yet
            if model.showRelaunchStep {
                Button(L10n.tr("prefs.permissions.open_settings")) {
                    model.openScreenRecordingSettings()
                }
                .buttonStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .padding(.top, 12)
            }
        }
        .padding(.top, 44)
        .padding(.horizontal, 36)
        .padding(.bottom, 32)
        .frame(width: 500)
        .tint(WSTheme.accentFill)
        .environment(\.locale, L10n.currentLocale)
    }

    private func iconBadge(symbol: String, background: Color) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(background)
                .frame(width: 30, height: 30)
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
        }
    }
}
