import SwiftUI
import AppKit
import Observation
import WeSnapCore

@MainActor
@Observable
final class PreferencesModel {
    var privacyThreshold: Double {
        didSet { UserDefaults.standard.set(privacyThreshold, forKey: "privacyConfidenceThreshold") }
    }
    var modelStatus: [WeSnapModelKind: Bool]
    var hasPermission: Bool

    init() {
        let saved = UserDefaults.standard.double(forKey: "privacyConfidenceThreshold")
        self.privacyThreshold = saved > 0 ? saved : 0.45
        self.modelStatus = ModelRegistry.shared.availableModels()
        self.hasPermission = ScreenCaptureService.hasScreenRecordingPermission()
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
        Form {
            Section("Shortcuts") {
                LabeledContent("Capture Screenshot", value: HotKeyDescriptor.defaultCapture.displayString)
                LabeledContent("Long Screenshot", value: HotKeyDescriptor.defaultLongScreenshot.displayString)
            }

            Section("Auto Privacy Redaction (PrivacyDetectV8)") {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Detection Confidence Threshold")
                        Spacer()
                        Text(String(format: "%.2f", model.privacyThreshold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $model.privacyThreshold, in: 0.25...0.75, step: 0.05)
                    Text("Higher values reduce false hits on regular message text (recommended: 0.45).")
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
        .formStyle(.grouped)
        .frame(width: 500, height: 660)
    }
}
