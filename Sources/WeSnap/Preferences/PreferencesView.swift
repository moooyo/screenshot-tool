import SwiftUI
import AppKit
import Observation
import WeSnapCore

enum PreferencesTab: String, CaseIterable, Identifiable {
    case general = "General"
    case models = "Models & Privacy"
    var id: String { rawValue }
}

@MainActor
@Observable
final class PreferencesModel {
    private let settings = WeSnapSettings.shared

    var selectedTab: PreferencesTab = .general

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

    init() {
        self.launchAtLogin = LaunchAtLoginManager.isEnabled
        self.captureHotKey = settings.captureHotKey
        self.longScreenshotHotKey = settings.longScreenshotHotKey
        self.saveDirectoryURL = settings.defaultSaveDirectory
        self.autoSaveWithoutDialog = settings.autoSaveWithoutDialog
        self.saveFormat = settings.saveFormat
        self.privacyThreshold = settings.privacyConfidenceThreshold
        self.modelStatus = ModelRegistry.shared.availableModels()
        self.hasPermission = ScreenCaptureService.hasScreenRecordingPermission()
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try LaunchAtLoginManager.setEnabled(enabled)
            launchAtLogin = LaunchAtLoginManager.isEnabled
            launchAtLoginError = nil
        } catch {
            launchAtLogin = LaunchAtLoginManager.isEnabled
            launchAtLoginError = "Move WeSnap.app into /Applications to enable Launch at Login."
        }
    }

    func updateCaptureHotKey(_ hk: HotKeyDescriptor) {
        if hk == longScreenshotHotKey {
            hotKeyConflictWarning = "Shortcut \(hk.displayString) is already used by Long Screenshot."
            return
        }
        hotKeyConflictWarning = nil
        captureHotKey = hk
    }

    func updateLongScreenshotHotKey(_ hk: HotKeyDescriptor) {
        if hk == captureHotKey {
            hotKeyConflictWarning = "Shortcut \(hk.displayString) is already used by Capture Screenshot."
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
        panel.prompt = "Choose Folder"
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

    func refresh() {
        modelStatus = ModelRegistry.shared.availableModels()
        hasPermission = ScreenCaptureService.hasScreenRecordingPermission()
    }
}

struct PreferencesView: View {
    @Bindable var model: PreferencesModel

    init(model: PreferencesModel = PreferencesModel()) {
        self.model = model
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Tab", selection: $model.selectedTab) {
                ForEach(PreferencesTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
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
        .frame(width: 520, height: 675)
    }

    private var generalForm: some View {
        Form {
            Section("Startup") {
                Toggle("Launch WeSnap at Login", isOn: Binding(
                    get: { model.launchAtLogin },
                    set: { model.setLaunchAtLogin($0) }
                ))
                if let err = model.launchAtLoginError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            Section("Global Shortcuts") {
                LabeledContent("Capture Screenshot") {
                    HotKeyRecorderView(hotKey: model.captureHotKey) { hk in
                        model.updateCaptureHotKey(hk)
                    }
                    .frame(width: 136, height: 24)
                }
                LabeledContent("Scrolling Long Screenshot") {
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
                    Text("Click a shortcut to record (Esc cancels)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset Defaults") {
                        model.resetHotKeys()
                    }
                    .controlSize(.small)
                }
            }

            Section("Saving") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Default Folder")
                        Spacer()
                        Button("Reveal") { model.revealSaveDirectory() }
                            .controlSize(.small)
                        Button("Choose…") { model.chooseSaveDirectory() }
                            .controlSize(.small)
                    }
                    Text(model.saveDirectoryURL.path)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }

                Toggle("Quick Save directly to folder (skip Save dialog)", isOn: $model.autoSaveWithoutDialog)

                Picker("Image Format", selection: $model.saveFormat) {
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
            Section("Auto Privacy Redaction (PrivacyDetectV8)") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Detection Confidence Threshold")
                        Spacer()
                        Text(String(format: "%.2f", model.privacyThreshold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $model.privacyThreshold, in: 0.25...0.80, step: 0.05)
                        .labelsHidden()
                    Text("Higher values reduce false hits on regular message text (recommended: 0.55).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Permissions") {
                HStack {
                    Image(systemName: model.hasPermission ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(model.hasPermission ? .green : .orange)
                    Text(model.hasPermission ? "Screen Recording granted" : "Screen Recording permission required")
                    Spacer()
                    if !model.hasPermission {
                        Button("Request") {
                            ScreenCaptureService.requestScreenRecordingPermission()
                            model.refresh()
                        }
                    }
                }
            }

            Section("Offline CoreML Models") {
                if let dir = ModelRegistry.shared.resolveModelsDirectory() {
                    Text(dir.path)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                } else {
                    Text("Models directory not found — run scripts/prepare_models.sh")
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
                Button("Refresh Model Status") {
                    model.refresh()
                }
            }
        }
    }
}
