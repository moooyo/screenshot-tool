import SwiftUI
import AppKit
import Observation
import WeSnapCore

enum PreferencesTab: String, CaseIterable, Identifiable {
    case general
    case models
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return L10n.tr("prefs.tab.general")
        case .models:  return L10n.tr("prefs.tab.models")
        }
    }
}

@MainActor
@Observable
final class PreferencesModel {
    private let settings = WeSnapSettings.shared

    var selectedTab: PreferencesTab = .general

    var appLanguage: AppLanguage {
        didSet { settings.appLanguage = appLanguage }
    }
    var captureHotKey: HotKeyDescriptor {
        didSet { settings.captureHotKey = captureHotKey }
    }
    var longScreenshotHotKey: HotKeyDescriptor {
        didSet { settings.longScreenshotHotKey = longScreenshotHotKey }
    }
    var saveDirectoryURL: URL {
        didSet { settings.defaultSaveDirectory = saveDirectoryURL }
    }
    var autoSaveWithoutDialog: Bool {
        didSet { settings.autoSaveWithoutDialog = autoSaveWithoutDialog }
    }
    var saveFormat: SaveImageFormat {
        didSet { settings.saveFormat = saveFormat }
    }
    var privacyThreshold: Double {
        didSet { settings.privacyConfidenceThreshold = privacyThreshold }
    }

    var launchAtLogin: Bool
    var launchAtLoginError: String?
    var hotKeyConflictWarning: String?
    var modelStatus: [WeSnapModelKind: Bool]
    var hasPermission: Bool
    var hasRequestedPermission: Bool
    var hasAccessibilityPermission: Bool
    var hasRequestedAccessibility: Bool

    init() {
        self.appLanguage = settings.appLanguage
        self.launchAtLogin = LaunchAtLoginManager.isEnabled
        self.captureHotKey = settings.captureHotKey
        self.longScreenshotHotKey = settings.longScreenshotHotKey
        self.saveDirectoryURL = settings.defaultSaveDirectory
        self.autoSaveWithoutDialog = settings.autoSaveWithoutDialog
        self.saveFormat = settings.saveFormat
        self.privacyThreshold = settings.privacyConfidenceThreshold
        self.modelStatus = ModelRegistry.shared.availableModels()
        let granted = ScreenCaptureService.hasScreenRecordingPermission()
        self.hasPermission = granted
        if granted && settings.hasRequestedScreenRecordingPermission {
            settings.hasRequestedScreenRecordingPermission = false
        }
        self.hasRequestedPermission = settings.hasRequestedScreenRecordingPermission

        let axGranted = ScreenCaptureService.hasAccessibilityPermission()
        self.hasAccessibilityPermission = axGranted
        if axGranted && settings.hasRequestedAccessibilityPermission {
            settings.hasRequestedAccessibilityPermission = false
        }
        self.hasRequestedAccessibility = settings.hasRequestedAccessibilityPermission
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try LaunchAtLoginManager.setEnabled(enabled)
            launchAtLogin = LaunchAtLoginManager.isEnabled
            launchAtLoginError = nil
        } catch {
            launchAtLogin = LaunchAtLoginManager.isEnabled
            launchAtLoginError = L10n.tr("prefs.launch_at_login.error")
        }
    }

    func updateCaptureHotKey(_ hk: HotKeyDescriptor) {
        if hk == longScreenshotHotKey {
            hotKeyConflictWarning = L10n.tr("prefs.shortcut.conflict.long", hk.displayString)
            return
        }
        hotKeyConflictWarning = nil
        captureHotKey = hk
    }

    func updateLongScreenshotHotKey(_ hk: HotKeyDescriptor) {
        if hk == captureHotKey {
            hotKeyConflictWarning = L10n.tr("prefs.shortcut.conflict.capture", hk.displayString)
            return
        }
        hotKeyConflictWarning = nil
        longScreenshotHotKey = hk
    }

    func resetHotKeys() {
        hotKeyConflictWarning = nil
        settings.resetHotKeysToDefault()
        captureHotKey = settings.captureHotKey
        longScreenshotHotKey = settings.longScreenshotHotKey
    }

    func chooseSaveDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = saveDirectoryURL
        panel.prompt = L10n.tr("prefs.saving.choose_folder_prompt")
        if panel.runModal() == .OK, let url = panel.url {
            saveDirectoryURL = url
        }
    }

    func resetSaveDirectory() {
        settings.resetSaveDirectoryToDefault()
        saveDirectoryURL = settings.defaultSaveDirectory
    }

    func revealSaveDirectory() {
        NSWorkspace.shared.activateFileViewerSelecting([saveDirectoryURL])
    }

    func requestScreenRecordingPermission() {
        settings.hasRequestedScreenRecordingPermission = true
        hasRequestedPermission = true
        ScreenCaptureService.requestScreenRecordingPermission()
    }

    func openScreenRecordingSettings() {
        ScreenCaptureService.openScreenRecordingSettings()
    }

    func requestAccessibilityPermission() {
        settings.hasRequestedAccessibilityPermission = true
        hasRequestedAccessibility = true
        ScreenCaptureService.requestAccessibilityPermission()
    }

    func openAccessibilitySettings() {
        ScreenCaptureService.openAccessibilitySettings()
    }

    var preferredContentHeight: CGFloat {
        switch selectedTab {
        case .general:
            var h: CGFloat = 544
            if launchAtLoginError != nil { h += 24 }
            if hotKeyConflictWarning != nil { h += 24 }
            return h
        case .models:
            var h: CGFloat = 656
            if !hasPermission { h += 58 }
            if !hasAccessibilityPermission { h += 46 }
            return h
        }
    }

    func refresh() {
        modelStatus = ModelRegistry.shared.availableModels()
        let granted = ScreenCaptureService.hasScreenRecordingPermission()
        hasPermission = granted
        if granted && settings.hasRequestedScreenRecordingPermission {
            settings.hasRequestedScreenRecordingPermission = false
        }
        hasRequestedPermission = settings.hasRequestedScreenRecordingPermission

        let axGranted = ScreenCaptureService.hasAccessibilityPermission()
        hasAccessibilityPermission = axGranted
        if axGranted && settings.hasRequestedAccessibilityPermission {
            settings.hasRequestedAccessibilityPermission = false
        }
        hasRequestedAccessibility = settings.hasRequestedAccessibilityPermission
    }
}

struct PreferencesView: View {
    @Bindable var model: PreferencesModel
    var onRelaunch: () -> Void
    var onPreferredHeightChange: (CGFloat) -> Void

    init(
        model: PreferencesModel = PreferencesModel(),
        onRelaunch: @escaping () -> Void = {},
        onPreferredHeightChange: @escaping (CGFloat) -> Void = { _ in }
    ) {
        self.model = model
        self.onRelaunch = onRelaunch
        self.onPreferredHeightChange = onPreferredHeightChange
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $model.selectedTab) {
                ForEach(PreferencesTab.allCases) { tab in
                    Text(tab.title).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 280)
            .padding(.top, 12)
            .padding(.bottom, 6)

            Group {
                switch model.selectedTab {
                case .general:
                    generalForm
                case .models:
                    modelsForm
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 520)
        .frame(maxHeight: .infinity, alignment: .top)
        .id(model.appLanguage)
        .environment(\.locale, L10n.currentLocale)
        .onChange(of: model.preferredContentHeight) { _, newHeight in
            onPreferredHeightChange(newHeight)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refresh()
        }
    }

    private var generalForm: some View {
        Form {
            Section(L10n.tr("prefs.section.startup")) {
                Toggle(L10n.tr("prefs.launch_at_login"), isOn: Binding(
                    get: { model.launchAtLogin },
                    set: { model.setLaunchAtLogin($0) }
                ))
                if let err = model.launchAtLoginError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Picker(L10n.tr("prefs.language"), selection: $model.appLanguage) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.displayName).tag(lang)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section(L10n.tr("prefs.section.shortcuts")) {
                LabeledContent(L10n.tr("prefs.shortcut.capture")) {
                    HotKeyRecorderView(hotKey: model.captureHotKey) { hk in
                        model.updateCaptureHotKey(hk)
                    }
                    .frame(width: 136, height: 24)
                }
                LabeledContent(L10n.tr("prefs.shortcut.long")) {
                    HotKeyRecorderView(hotKey: model.longScreenshotHotKey) { hk in
                        model.updateLongScreenshotHotKey(hk)
                    }
                    .frame(width: 136, height: 24)
                }
                if let warn = model.hotKeyConflictWarning {
                    Text(warn)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                HStack {
                    Text(L10n.tr("prefs.shortcut.hint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(L10n.tr("prefs.shortcut.reset")) {
                        model.resetHotKeys()
                    }
                    .controlSize(.small)
                }
            }

            Section(L10n.tr("prefs.section.saving")) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(L10n.tr("prefs.saving.default_folder"))
                        Spacer()
                        Button(L10n.tr("prefs.saving.reveal")) { model.revealSaveDirectory() }
                            .controlSize(.small)
                        Button(L10n.tr("prefs.saving.choose")) { model.chooseSaveDirectory() }
                            .controlSize(.small)
                    }
                    Text(model.saveDirectoryURL.path)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }

                Toggle(L10n.tr("prefs.saving.quick_save"), isOn: $model.autoSaveWithoutDialog)

                Picker(L10n.tr("prefs.saving.format"), selection: $model.saveFormat) {
                    ForEach(SaveImageFormat.allCases) { fmt in
                        Text(fmt.displayName).tag(fmt)
                    }
                }
                .pickerStyle(.segmented)
            }
        }
    }

    private var modelsForm: some View {
        Form {
            Section(L10n.tr("prefs.section.privacy")) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(L10n.tr("prefs.privacy.threshold"))
                        Spacer()
                        Text(String(format: "%.2f", model.privacyThreshold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $model.privacyThreshold, in: 0.25...0.80, step: 0.05)
                        .labelsHidden()
                    Text(L10n.tr("prefs.privacy.hint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section(L10n.tr("prefs.section.permissions")) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: model.hasPermission ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(model.hasPermission ? .green : .orange)
                        Text(L10n.tr(model.hasPermission ? "prefs.permissions.granted" : "prefs.permissions.required"))
                        Spacer()
                        if !model.hasPermission {
                            if !model.hasRequestedPermission {
                                Button(L10n.tr("prefs.permissions.request")) {
                                    model.requestScreenRecordingPermission()
                                }
                                .controlSize(.small)
                            } else {
                                Button(L10n.tr("prefs.permissions.open_settings")) {
                                    model.openScreenRecordingSettings()
                                }
                                .controlSize(.small)
                                Button(L10n.tr("prefs.permissions.relaunch")) {
                                    onRelaunch()
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                    if !model.hasPermission {
                        Text(L10n.tr("prefs.permissions.hint"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: model.hasAccessibilityPermission ? "checkmark.circle.fill" : "info.circle")
                            .foregroundStyle(model.hasAccessibilityPermission ? .green : .secondary)
                        Text(L10n.tr(model.hasAccessibilityPermission ? "prefs.permissions.ax.granted" : "prefs.permissions.ax.optional"))
                        Spacer()
                        if !model.hasAccessibilityPermission {
                            if !model.hasRequestedAccessibility {
                                Button(L10n.tr("prefs.permissions.request")) {
                                    model.requestAccessibilityPermission()
                                }
                                .controlSize(.small)
                            } else {
                                Button(L10n.tr("prefs.permissions.open_settings")) {
                                    model.openAccessibilitySettings()
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                    if !model.hasAccessibilityPermission {
                        Text(L10n.tr("prefs.permissions.ax.hint"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section(L10n.tr("prefs.section.models")) {
                if let dir = ModelRegistry.shared.resolveModelsDirectory() {
                    Text(dir.path)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                } else {
                    Text(L10n.tr("prefs.models.not_found"))
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                ForEach(WeSnapModelKind.allCases, id: \.rawValue) { kind in
                    HStack {
                        Image(systemName: (model.modelStatus[kind] == true) ? "checkmark.circle.fill" : "xmark.circle")
                            .foregroundStyle((model.modelStatus[kind] == true) ? .green : .red)
                        Text(kind.displayName)
                        Spacer()
                        Text(kind.rawValue)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                Button(L10n.tr("prefs.models.refresh")) {
                    model.refresh()
                }
            }
        }
    }
}
