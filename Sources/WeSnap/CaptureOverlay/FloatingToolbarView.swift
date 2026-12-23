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

                actionIcon(
                    icon: "eye.slash.fill",
                    tooltip: L10n.tr("toolbar.tooltip.auto_privacy"),
                    isActive: state.privacyActive,
                    isLoading: state.isRunningPrivacy,
                    tint: .green
                ) {
                    state.toggleAutoPrivacy()
                    onNeedsRedraw()
                }

                actionIcon(
                    icon: "text.viewfinder",
                    tooltip: L10n.tr("toolbar.tooltip.ocr"),
                    isActive: state.ocrResult != nil,
                    isLoading: state.isRunningOCR,
                    tint: .blue
                ) {
                    state.runOCR()
                    onNeedsRedraw()
                }

                actionIcon(
                    icon: "qrcode.viewfinder",
                    tooltip: L10n.tr("toolbar.tooltip.qbar"),
                    isActive: !state.qrDetections.isEmpty,
                    isLoading: state.isRunningQR,
                    tint: .orange
                ) {
                    state.runQBarScan()
                    onNeedsRedraw()
                }

                actionIcon(
                    icon: "arrow.up.and.down.text.horizontal",
                    tooltip: L10n.tr("toolbar.tooltip.long_screenshot"),
                    isActive: false,
                    isLoading: false,
                    tint: .purple
                ) {
                    onStartLongScreenshot()
                }

                Divider().frame(height: 18).padding(.horizontal, 2)

                Button(action: { state.undo(); onNeedsRedraw() }) {
                    Image(systemName: "arrow.uturn.backward")
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .disabled(state.annotations.isEmpty)
                .help(L10n.tr("toolbar.tooltip.undo"))

                Button(action: { state.redo(); onNeedsRedraw() }) {
                    Image(systemName: "arrow.uturn.forward")
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .disabled(state.redoStack.isEmpty)
                .help(L10n.tr("toolbar.tooltip.redo"))

                Divider().frame(height: 18).padding(.horizontal, 2)

                Button(action: onPin) {
                    Image(systemName: "pin.fill")
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .help(L10n.tr("toolbar.tooltip.pin"))

                Button(action: onSave) {
                    Image(systemName: "square.and.arrow.down")
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .help(L10n.tr("toolbar.tooltip.save"))

                Button(action: onCancel) {
                    Image(systemName: "xmark")
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .help(L10n.tr("toolbar.tooltip.cancel"))

                Button(action: onCopy) {
                    Image(systemName: "checkmark")
                        .fontWeight(.bold)
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 26)
                        .background(Color(red: 0.03, green: 0.76, blue: 0.38), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .help(L10n.tr("toolbar.tooltip.copy"))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.18), lineWidth: 1))
            .shadow(color: .black.opacity(0.28), radius: 10, y: 4)

            // Secondary contextual options bar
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
                        Picker("", selection: $state.privacyStyle) {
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

                        ForEach(PrivacyCategory.allCases, id: \.rawValue) { cat in
                            privacyCategoryPill(cat, label: cat.label)
                        }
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
                                Text(L10n.tr("toolbar.qr.sr_badge"))
                                    .font(.system(size: 10, weight: .semibold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.orange.opacity(0.2), in: Capsule())
                            }
                            Spacer(minLength: 4)
                            Button(L10n.tr("toolbar.qr.copy")) {
                                ImageUtils.copyTextToPasteboard(qr.payload)
                                state.statusMessage = L10n.tr("status.qr.copied")
                            }
                            .controlSize(.small)
                            if let url = URL(string: qr.payload), url.scheme == "http" || url.scheme == "https" {
                                Button(L10n.tr("toolbar.qr.open")) {
                                    NSWorkspace.shared.open(url)
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: 560)
                .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.orange.opacity(0.45), lineWidth: 1))
            }

            // Interactive OCR panel (Paragraphs / Lines mode + Drag Select + One-Click Mask)
            if let ocr = state.ocrResult, !ocr.lines.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(L10n.tr("toolbar.ocr.header", state.selectedOCRLineIDs.count, ocr.lines.count))
                            .font(.caption.bold())

                        Picker("", selection: $state.ocrViewMode) {
                            ForEach(OCRViewMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 145)

                        Spacer()

                        Button(L10n.tr(state.selectedOCRLineIDs.count == ocr.lines.count ? "toolbar.ocr.select_none" : "toolbar.ocr.select_all")) {
                            if state.selectedOCRLineIDs.count == ocr.lines.count {
                                state.selectedOCRLineIDs.removeAll()
                            } else {
                                state.selectedOCRLineIDs = Set(ocr.lines.map(\.id))
                            }
                            onNeedsRedraw()
                        }
                        .controlSize(.small)

                        Button(L10n.tr("toolbar.ocr.mask")) {
                            state.maskSelectedOCRLines()
                            onNeedsRedraw()
                        }
                        .controlSize(.small)
                        .disabled(state.selectedOCRLineIDs.isEmpty)
                        .help(L10n.tr("toolbar.ocr.mask_tooltip"))

                        Button(L10n.tr("toolbar.ocr.copy_text")) {
                            if let txt = state.selectedOCRText() {
                                ImageUtils.copyTextToPasteboard(txt)
                                state.statusMessage = L10n.tr("status.ocr.copied_lines", state.selectedOCRLineIDs.count)
                            }
                        }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                        .disabled(state.selectedOCRLineIDs.isEmpty)
                    }

                    ScrollView {
                        if state.ocrViewMode == .paragraphs {
                            Text(state.selectedOCRText() ?? ocr.fullText)
                                .font(.system(size: 12))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(4)
                        } else {
                            LazyVStack(alignment: .leading, spacing: 3) {
                                ForEach(ocr.lines) { line in
                                    let isSelected = state.selectedOCRLineIDs.contains(line.id)
                                    HStack(spacing: 6) {
                                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                            .font(.caption)
                                            .foregroundStyle(isSelected ? .blue : .secondary)
                                        Text(line.text)
                                            .font(.system(size: 12))
                                            .lineLimit(2)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        Button {
                                            ImageUtils.copyTextToPasteboard(line.text)
                                            state.statusMessage = L10n.tr("status.ocr.copied_line")
                                        } label: {
                                            Image(systemName: "doc.on.doc")
                                                .font(.caption2)
                                        }
                                        .buttonStyle(.plain)
                                        .foregroundStyle(.secondary)
                                    }
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .background(
                                        isSelected ? Color.blue.opacity(0.14) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 5)
                                    )
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        if isSelected { state.selectedOCRLineIDs.remove(line.id) }
                                        else { state.selectedOCRLineIDs.insert(line.id) }
                                        onNeedsRedraw()
                                    }
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 150)
                }
                .padding(10)
                .frame(width: 560)
                .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.blue.opacity(0.4), lineWidth: 1))
            }

            if let msg = state.statusMessage {
                Text(msg)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.ultraThickMaterial, in: Capsule())
            }
        }
        .environment(\.locale, L10n.currentLocale)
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
