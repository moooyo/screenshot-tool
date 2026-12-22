import SwiftUI
import AppKit
import WeSnapCore

struct FloatingToolbarView: View {
    @Bindable var state: CaptureSessionState
    let onCopy: () -> Void
    let onSave: () -> Void
    let onPin: () -> Void
    let onStartLongScreenshot: () -> Void
    let onCancel: () -> Void
    let onNeedsRedraw: () -> Void

    private let drawingTools: [AnnotationTool] = [
        .rectangle, .ellipse, .arrow, .pen, .highlighter, .text, .counter, .mosaic, .blur, .solidMask
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Main WeChat-style action bar
            HStack(spacing: 4) {
                ForEach(drawingTools) { tool in
                    toolButton(tool)
                }

                Divider().frame(height: 18).padding(.horizontal, 2)

                // Smart AI capabilities (WeChat CoreML models)
                actionIcon(
                    icon: "eye.slash.fill",
                    tooltip: "Auto Privacy Mosaic (PrivacyDetectV8)",
                    isActive: state.privacyActive,
                    isLoading: state.isRunningPrivacy,
                    tint: .green
                ) {
                    state.toggleAutoPrivacy()
                    onNeedsRedraw()
                }

                actionIcon(
                    icon: "text.viewfinder",
                    tooltip: "Offline Chinese/English OCR",
                    isActive: state.ocrResult != nil,
                    isLoading: state.isRunningOCR,
                    tint: .blue
                ) {
                    state.runOCR()
                    onNeedsRedraw()
                }

                actionIcon(
                    icon: "qrcode.viewfinder",
                    tooltip: "QBar QR & Barcode Scan",
                    isActive: !state.qrDetections.isEmpty,
                    isLoading: state.isRunningQR,
                    tint: .orange
                ) {
                    state.runQBarScan()
                    onNeedsRedraw()
                }

                actionIcon(
                    icon: "arrow.up.and.down.text.horizontal",
                    tooltip: "Scrolling Long Screenshot",
                    isActive: false,
                    isLoading: false,
                    tint: .purple
                ) {
                    onStartLongScreenshot()
                }

                Divider().frame(height: 18).padding(.horizontal, 2)

                // Undo / Redo
                Button(action: { state.undo(); onNeedsRedraw() }) {
                    Image(systemName: "arrow.uturn.backward")
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .disabled(state.annotations.isEmpty)
                .help("Undo (⌘Z)")

                Button(action: { state.redo(); onNeedsRedraw() }) {
                    Image(systemName: "arrow.uturn.forward")
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .disabled(state.redoStack.isEmpty)
                .help("Redo (⌘⇧Z)")

                Divider().frame(height: 18).padding(.horizontal, 2)

                // Pin / Save / Cancel / Copy
                Button(action: onPin) {
                    Image(systemName: "pin.fill")
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .help("Pin to Desktop (P)")

                Button(action: onSave) {
                    Image(systemName: "square.and.arrow.down")
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .help("Save PNG (⌘S)")

                Button(action: onCancel) {
                    Image(systemName: "xmark")
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .help("Cancel (Esc)")

                Button(action: onCopy) {
                    Image(systemName: "checkmark")
                        .fontWeight(.bold)
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 26)
                        .background(Color(red: 0.03, green: 0.76, blue: 0.38), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .help("Copy to Clipboard (Enter)")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.18), lineWidth: 1))
            .shadow(color: .black.opacity(0.28), radius: 10, y: 4)

            // Secondary contextual options bar (Stroke/Color or Privacy options)
            if state.activeTool != .none || state.privacyActive {
                HStack(spacing: 10) {
                    if state.activeTool != .none {
                        HStack(spacing: 5) {
                            ForEach([2.0, 4.0, 7.0], id: \.self) { w in
                                Button {
                                    state.lineWidth = w
                                } label: {
                                    Circle()
                                        .fill(state.lineWidth == w ? Color.accentColor : Color.secondary.opacity(0.5))
                                        .frame(width: 5 + w, height: 5 + w)
                                        .frame(width: 20, height: 20)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        if !state.activeTool.isRedactionTool || state.activeTool == .solidMask {
                            Divider().frame(height: 14)
                            HStack(spacing: 5) {
                                ForEach(RGBAColor.palette, id: \.self) { col in
                                    Button {
                                        state.strokeColor = col
                                    } label: {
                                        Circle()
                                            .fill(Color(nsColor: col.nsColor))
                                            .frame(width: 15, height: 15)
                                            .overlay(
                                                Circle().stroke(
                                                    state.strokeColor == col ? Color.white : Color.black.opacity(0.25),
                                                    lineWidth: state.strokeColor == col ? 2 : 0.8
                                                )
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    if state.privacyActive {
                        if state.activeTool != .none { Divider().frame(height: 14) }
                        Picker("Style", selection: $state.privacyStyle) {
                            ForEach(RedactionStyle.allCases) { st in
                                Text(st.title).tag(st)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 155)
                        .onChange(of: state.privacyStyle) { _, _ in
                            state.refreshPreview()
                            onNeedsRedraw()
                        }

                        // Quick category toggles
                        privacyCategoryPill(.avatar, label: "Avatar")
                        privacyCategoryPill(.nickname, label: "Nickname")
                        privacyCategoryPill(.chatText, label: "Text")
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.15), lineWidth: 1))
            }

            // QBar QR result banner
            if !state.qrDetections.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(state.qrDetections) { qr in
                        HStack(spacing: 8) {
                            Image(systemName: "qrcode")
                                .foregroundStyle(.orange)
                            Text(qr.payload)
                                .font(.system(size: 12, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if qr.usedSuperResolution {
                                Text("2x SR")
                                    .font(.system(size: 10, weight: .semibold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.orange.opacity(0.2), in: Capsule())
                            }
                            Spacer(minLength: 4)
                            Button("Copy") {
                                ImageUtils.copyTextToPasteboard(qr.payload)
                                state.statusMessage = "Copied QR content"
                            }
                            .controlSize(.small)
                            if let url = URL(string: qr.payload), url.scheme == "http" || url.scheme == "https" {
                                Button("Open") {
                                    NSWorkspace.shared.open(url)
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: 520)
                .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.orange.opacity(0.45), lineWidth: 1))
            }

            // OCR selectable text panel
            if let ocr = state.ocrResult, !ocr.lines.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Offline OCR (\(state.selectedOCRLineIDs.count)/\(ocr.lines.count) lines selected)")
                            .font(.caption.bold())
                        Spacer()
                        Button("Select All") {
                            state.selectedOCRLineIDs = Set(ocr.lines.map(\.id))
                            onNeedsRedraw()
                        }
                        .controlSize(.small)
                        Button("Copy Selected") {
                            let selected = ocr.lines.filter { state.selectedOCRLineIDs.contains($0.id) }
                            let text = selected.map(\.text).joined(separator: "\n")
                            ImageUtils.copyTextToPasteboard(text)
                            state.statusMessage = "Copied \(selected.count) OCR lines"
                        }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                        Button("Copy Paragraphs") {
                            ImageUtils.copyTextToPasteboard(ocr.fullText)
                            state.statusMessage = "Copied full OCR paragraphs"
                        }
                        .controlSize(.small)
                    }
                    ScrollView {
                        Text(ocr.fullText)
                            .font(.system(size: 12))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 130)
                }
                .padding(10)
                .frame(width: 520)
                .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.blue.opacity(0.4), lineWidth: 1))
            }

            // Status toast
            if let msg = state.statusMessage {
                Text(msg)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.ultraThickMaterial, in: Capsule())
            }
        }
    }

    @ViewBuilder
    private func toolButton(_ tool: AnnotationTool) -> some View {
        let selected = state.activeTool == tool
        Button {
            state.activeTool = selected ? .none : tool
        } label: {
            Image(systemName: tool.systemImage)
                .font(.system(size: 13.5))
                .foregroundStyle(selected ? .white : .primary)
                .frame(width: 26, height: 26)
                .background(selected ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .help(tool.title)
    }

    @ViewBuilder
    private func actionIcon(
        icon: String,
        tooltip: String,
        isActive: Bool,
        isLoading: Bool,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Group {
                if isLoading {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 13.5))
                        .foregroundStyle(isActive ? .white : tint)
                }
            }
            .frame(width: 26, height: 26)
            .background(isActive ? tint : Color.clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .help(tooltip)
    }

    @ViewBuilder
    private func privacyCategoryPill(_ cat: PrivacyCategory, label: String) -> some View {
        let matching = state.privacyRegions.filter { $0.category == cat }
        if !matching.isEmpty {
            let anyEnabled = matching.contains(where: \.enabled)
            Button {
                state.setPrivacyCategory(cat, enabled: !anyEnabled)
                onNeedsRedraw()
            } label: {
                Text("\(label) (\(matching.count))")
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(anyEnabled ? Color.green.opacity(0.25) : Color.secondary.opacity(0.15), in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }
}
