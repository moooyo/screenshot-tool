import AppKit
import Observation
import SwiftUI
import WeSnapCore

enum PreferencesTab: Int, CaseIterable, Identifiable {
    case general = 0
    case shortcuts = 1
    case recognition = 2
    case permissions = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .general: return L10n.tr("prefs.tab.general")
        case .shortcuts: return L10n.tr("prefs.tab.shortcuts")
        case .recognition: return L10n.tr("prefs.tab.recognition")
        case .permissions: return L10n.tr("prefs.tab.permissions")
        }
    }

    var symbolName: String {
        switch self {
        case .general: return "gearshape"
        case .shortcuts: return "keyboard"
        case .recognition: return "text.viewfinder"
        case .permissions: return "checkmark.shield"
        }
    }
}

enum HotKeyConflictTarget {
    case capture
    case longScreenshot
}

@MainActor
@Observable
final class PreferencesModel {
    private let settings = WeSnapSettings.shared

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
    var privacyLevel: Int {
        didSet {
            settings.privacyConfidenceThreshold = PrivacySensitivity.threshold(forLevel: privacyLevel)
        }
    }
    var privacyCategories: Set<PrivacyCategory> {
        didSet { settings.privacyCategories = privacyCategories }
    }
    var redactionStyle: RedactionStyle {
        didSet { settings.redactionStyle = redactionStyle }
    }
    var showMagnifier: Bool {
        didSet { settings.showMagnifier = showMagnifier }
    }

    var launchAtLogin: Bool
    var launchAtLoginError: String?
    var hotKeyConflictMessage: String?
    var hotKeyConflictTarget: HotKeyConflictTarget?
    var modelStatus: [WeSnapModelKind: Bool]
    var hasModelsDirectory: Bool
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
        self.privacyLevel = PrivacySensitivity.level(forThreshold: settings.privacyConfidenceThreshold)
        self.privacyCategories = settings.privacyCategories
        self.redactionStyle = settings.redactionStyle
        self.showMagnifier = settings.showMagnifier
        self.modelStatus = ModelRegistry.shared.availableModels()
        self.hasModelsDirectory = ModelRegistry.shared.resolveModelsDirectory() != nil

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

    var askLocationEachTime: Bool {
        get { !autoSaveWithoutDialog }
        set { autoSaveWithoutDialog = !newValue }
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
            hotKeyConflictTarget = .capture
            hotKeyConflictMessage = L10n.tr("prefs.shortcut.conflict.long", hk.displayString)
            return
        }
        hotKeyConflictTarget = nil
        hotKeyConflictMessage = nil
        captureHotKey = hk
    }

    func updateLongScreenshotHotKey(_ hk: HotKeyDescriptor) {
        if hk == captureHotKey {
            hotKeyConflictTarget = .longScreenshot
            hotKeyConflictMessage = L10n.tr("prefs.shortcut.conflict.capture", hk.displayString)
            return
        }
        hotKeyConflictTarget = nil
        hotKeyConflictMessage = nil
        longScreenshotHotKey = hk
    }

    func resetHotKeys() {
        hotKeyConflictTarget = nil
        hotKeyConflictMessage = nil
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

    func openScreenRecordingSettingsAction() {
        if !hasRequestedPermission {
            settings.hasRequestedScreenRecordingPermission = true
            hasRequestedPermission = true
            ScreenCaptureService.requestScreenRecordingPermission()
        } else {
            ScreenCaptureService.openScreenRecordingSettings()
        }
    }

    func openAccessibilitySettingsAction() {
        if !hasRequestedAccessibility {
            settings.hasRequestedAccessibilityPermission = true
            hasRequestedAccessibility = true
            ScreenCaptureService.requestAccessibilityPermission()
        } else {
            ScreenCaptureService.openAccessibilitySettings()
        }
    }

    func togglePrivacyCategory(_ cat: PrivacyCategory) {
        if privacyCategories.contains(cat) {
            privacyCategories.remove(cat)
        } else {
            privacyCategories.insert(cat)
        }
    }

    func refresh() {
        modelStatus = ModelRegistry.shared.availableModels()
        hasModelsDirectory = ModelRegistry.shared.resolveModelsDirectory() != nil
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

// MARK: - NSTabViewController Preferences Window (06-settings-welcome.md)

@MainActor
final class PreferencesWindowController: NSWindowController {
    let model: PreferencesModel
    private let tabController: PreferencesTabViewController
    private var languageObserver: NSObjectProtocol?
    private var activeObserver: NSObjectProtocol?

    init(model: PreferencesModel, onRelaunch: @escaping () -> Void) {
        self.model = model
        self.tabController = PreferencesTabViewController(model: model, onRelaunch: onRelaunch)

        let win = NSWindow(contentViewController: tabController)
        win.styleMask = [.titled, .closable]
        win.toolbarStyle = .preference
        win.isReleasedWhenClosed = false
        win.title = PreferencesTab.general.title
        win.center()

        super.init(window: win)

        languageObserver = NotificationCenter.default.addObserver(
            forName: .weSnapLanguageDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.tabController.refreshLocalizedTitles()
            }
        }
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.model.refresh()
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    isolated deinit {
        if let o = languageObserver { NotificationCenter.default.removeObserver(o) }
        if let o = activeObserver { NotificationCenter.default.removeObserver(o) }
    }

    func show(selecting tab: PreferencesTab? = nil) {
        model.refresh()
        if let tab {
            tabController.selectedTabViewItemIndex = tab.rawValue
            window?.title = tab.title
        }
        tabController.refreshLocalizedTitles()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

@MainActor
private final class PreferencesTabViewController: NSTabViewController {
    private let model: PreferencesModel
    private let onRelaunch: () -> Void

    init(model: PreferencesModel, onRelaunch: @escaping () -> Void) {
        self.model = model
        self.onRelaunch = onRelaunch
        super.init(nibName: nil, bundle: nil)
        self.tabStyle = .toolbar
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()

        let generalHC = makeHostingController(GeneralPreferencesView(model: model))
        let shortcutsHC = makeHostingController(ShortcutsPreferencesView(model: model))
        let recognitionHC = makeHostingController(RecognitionPreferencesView(model: model))
        let permissionsHC = makeHostingController(PermissionsPreferencesView(model: model, onRelaunch: onRelaunch))

        let controllers: [(PreferencesTab, NSViewController)] = [
            (.general, generalHC),
            (.shortcuts, shortcutsHC),
            (.recognition, recognitionHC),
            (.permissions, permissionsHC),
        ]

        for (tab, vc) in controllers {
            let item = NSTabViewItem(viewController: vc)
            item.label = tab.title
            item.image = NSImage(systemSymbolName: tab.symbolName, accessibilityDescription: tab.title)
            addTabViewItem(item)
        }
    }

    private func makeHostingController<V: View>(_ root: V) -> NSHostingController<AnyView> {
        let adaptiveAccent = Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0x24 / 255.0, green: 0xB8 / 255.0, blue: 0x5C / 255.0, alpha: 1)
                : NSColor(srgbRed: 0x0E / 255.0, green: 0x8F / 255.0, blue: 0x4C / 255.0, alpha: 1)
        })
        let hc = NSHostingController(rootView: AnyView(
            root
                .frame(width: 600)
                .tint(adaptiveAccent)
        ))
        hc.sizingOptions = .preferredContentSize
        return hc
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        if let tab = PreferencesTab(rawValue: selectedTabViewItemIndex) {
            view.window?.title = tab.title
        }
        DispatchQueue.main.async { [weak self] in
            self?.view.window?.makeFirstResponder(nil)
        }
    }

    func refreshLocalizedTitles() {
        for tab in PreferencesTab.allCases where tab.rawValue < tabViewItems.count {
            tabViewItems[tab.rawValue].label = tab.title
        }
        if let tab = PreferencesTab(rawValue: selectedTabViewItemIndex) {
            view.window?.title = tab.title
        }
    }
}

// MARK: - Tab 1: General (06-settings-welcome.md)

private struct GeneralPreferencesView: View {
    @Bindable var model: PreferencesModel

    private enum SaveFolderOption: Hashable {
        case desktop
        case pictures
        case downloads
        case custom(URL)
        case chooseOther
    }

    private var currentFolderOption: SaveFolderOption {
        let std = model.saveDirectoryURL.standardizedFileURL.path
        if std == WeSnapSettings.desktopDirectory.standardizedFileURL.path { return .desktop }
        if std == WeSnapSettings.picturesDirectory.standardizedFileURL.path { return .pictures }
        if std == WeSnapSettings.downloadsDirectory.standardizedFileURL.path { return .downloads }
        return .custom(model.saveDirectoryURL)
    }

    private var customFolderURL: URL? {
        if case .custom(let url) = currentFolderOption { return url }
        return nil
    }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(L10n.tr("prefs.launch_at_login"), isOn: Binding(
                        get: { model.launchAtLogin },
                        set: { model.setLaunchAtLogin($0) }
                    ))
                    if let err = model.launchAtLoginError {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(WSTheme.warning)
                    }
                }

                Picker(L10n.tr("prefs.language"), selection: $model.appLanguage) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.displayName).tag(lang)
                    }
                }
                .pickerStyle(.menu)

                Toggle(L10n.tr("prefs.show_magnifier"), isOn: $model.showMagnifier)
            }

            Section(L10n.tr("prefs.section.saving")) {
                Picker(L10n.tr("prefs.saving.default_folder"), selection: Binding<SaveFolderOption>(
                    get: { currentFolderOption },
                    set: { choice in
                        switch choice {
                        case .desktop: model.saveDirectoryURL = WeSnapSettings.desktopDirectory
                        case .pictures: model.saveDirectoryURL = WeSnapSettings.picturesDirectory
                        case .downloads: model.saveDirectoryURL = WeSnapSettings.downloadsDirectory
                        case .custom(let url): model.saveDirectoryURL = url
                        case .chooseOther: model.chooseSaveDirectory()
                        }
                    }
                )) {
                    Label(L10n.tr("prefs.saving.desktop"), systemImage: "folder")
                        .tag(SaveFolderOption.desktop)
                    Label(L10n.tr("prefs.saving.pictures"), systemImage: "folder")
                        .tag(SaveFolderOption.pictures)
                    Label(L10n.tr("prefs.saving.downloads"), systemImage: "folder")
                        .tag(SaveFolderOption.downloads)
                    if let custom = customFolderURL {
                        Label(WeSnapSettings.displayName(forFolder: custom), systemImage: "folder")
                            .tag(SaveFolderOption.custom(custom))
                    }
                    Divider()
                    Text(L10n.tr("prefs.saving.choose"))
                        .tag(SaveFolderOption.chooseOther)
                }
                .pickerStyle(.menu)

                Toggle(L10n.tr("prefs.saving.ask"), isOn: $model.askLocationEachTime)

                LabeledContent(L10n.tr("prefs.saving.format")) {
                    Picker("", selection: $model.saveFormat) {
                        ForEach(SaveImageFormat.allCases) { fmt in
                            Text(fmt.displayName).tag(fmt)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
        .id(model.appLanguage)
        .environment(\.locale, L10n.currentLocale)
    }
}

// MARK: - Tab 2: Shortcuts (06-settings-welcome.md)

private struct ShortcutsPreferencesView: View {
    @Bindable var model: PreferencesModel

    private var captureSheetRows: [(String, String)] {
        [
            (L10n.tr("tool.shape"), "1"),
            (L10n.tr("tool.arrow"), "2"),
            (L10n.tr("tool.pen"), "3"),
            (L10n.tr("tool.highlighter"), "4"),
            (L10n.tr("tool.text"), "5"),
            (L10n.tr("tool.counter"), "6"),
            (L10n.tr("tool.redact"), "7"),
            (L10n.tr("prefs.sheet.recognize"), "O"),
            (L10n.tr("toolbar.tooltip.long_screenshot"), "L"),
            (L10n.tr("toolbar.tooltip.pin"), "P"),
            (L10n.tr("prefs.sheet.copy_color"), "C"),
            (L10n.tr("prefs.sheet.switch_mode"), "⇥"),
            (L10n.tr("toolbar.tooltip.save"), "⌘S"),
            (L10n.tr("toolbar.tooltip.undo"), "⌘Z"),
            (L10n.tr("toolbar.tooltip.cancel"), "esc"),
            (L10n.tr("toolbar.tooltip.copy"), "↩"),
        ]
    }

    var body: some View {
        Form {
            Section {
                shortcutRow(
                    title: L10n.tr("prefs.shortcut.capture"),
                    hotKey: model.captureHotKey,
                    conflictMessage: model.hotKeyConflictTarget == .capture ? model.hotKeyConflictMessage : nil
                ) { hk in
                    model.updateCaptureHotKey(hk)
                }

                shortcutRow(
                    title: L10n.tr("prefs.shortcut.long"),
                    hotKey: model.longScreenshotHotKey,
                    conflictMessage: model.hotKeyConflictTarget == .longScreenshot ? model.hotKeyConflictMessage : nil
                ) { hk in
                    model.updateLongScreenshotHotKey(hk)
                }
            } header: {
                HStack {
                    Text(L10n.tr("prefs.section.shortcuts"))
                    Spacer()
                    Button(L10n.tr("prefs.shortcut.reset")) {
                        model.resetHotKeys()
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(WSTheme.accentText)
                }
            }

            Section(L10n.tr("prefs.section.in_capture")) {
                let pairs = captureSheetRows
                let columns = [
                    GridItem(.flexible(), spacing: 32),
                    GridItem(.flexible(), spacing: 32),
                ]
                LazyVGrid(columns: columns, spacing: 0) {
                    ForEach(Array(pairs.enumerated()), id: \.offset) { _, entry in
                        HStack {
                            Text(entry.0)
                                .font(.system(size: 13))
                            Spacer(minLength: 8)
                            Text(entry.1)
                                .font(.system(size: 12.5, weight: .medium))
                                .padding(.horizontal, 7)
                                .frame(minWidth: 24, minHeight: 24, maxHeight: 24)
                                .background(WSTheme.controlFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .frame(height: 34)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
        .id(model.appLanguage)
        .environment(\.locale, L10n.currentLocale)
    }

    private func shortcutRow(
        title: String,
        hotKey: HotKeyDescriptor,
        conflictMessage: String?,
        onChange: @escaping (HotKeyDescriptor) -> Void
    ) -> some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                if let msg = conflictMessage {
                    HStack(spacing: 5) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                        Text(msg)
                            .font(.system(size: 12))
                    }
                    .foregroundStyle(WSTheme.warning)
                }
            }
            Spacer()
            HotKeyRecorderView(hotKey: hotKey, onChange: onChange)
                .frame(minWidth: 116, maxWidth: 150, minHeight: 28, maxHeight: 28)
        }
    }
}

// MARK: - Tab 3: Recognition (06-settings-welcome.md)

private struct RecognitionPreferencesView: View {
    @Bindable var model: PreferencesModel
    @State private var expandedGroupIndex: Int?
    @State private var previewImage: NSImage?
    @State private var cachedPreviewAsset: (lang: String, image: CGImage, spec: RedactionPreviewSpec)?

    private var modelGroups: [(title: String, kinds: [WeSnapModelKind])] {
        [
            (L10n.tr("prefs.models.group.privacy"), [.privacyDetect]),
            (L10n.tr("prefs.models.group.text"), [.textDet, .textRec, .paragraphDet]),
            (L10n.tr("prefs.models.group.code"), [.qbarDet, .qbarSeg, .deepSR]),
        ]
    }

    var body: some View {
        Form {
            Section(L10n.tr("prefs.section.privacy")) {
                VStack(spacing: 14) {
                    // 532 × 172 live preview
                    Group {
                        if let img = previewImage {
                            Image(nsImage: img)
                                .resizable()
                                .scaledToFit()
                        } else {
                            Color.secondary.opacity(0.12)
                                .frame(height: 172)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color(nsColor: .separatorColor), lineWidth: 0.5)
                    )
                    .accessibilityLabel(Text(L10n.tr("prefs.privacy.preview")))

                    // 12-level smooth slider (snaps to 0...11 without AppKit tick marks)
                    HStack(spacing: 12) {
                        Text(L10n.tr("prefs.privacy.precise"))
                            .font(.system(size: 13))
                        Slider(
                            value: Binding(
                                get: { Double(model.privacyLevel) },
                                set: {
                                    let snapped = Int($0.rounded())
                                    if snapped != model.privacyLevel {
                                        model.privacyLevel = snapped
                                    }
                                }
                            ),
                            in: 0...Double(PrivacySensitivity.maxLevel)
                        )
                        .labelsHidden()
                        .accessibilityLabel(Text(L10n.tr("prefs.privacy.range")))
                        Text(L10n.tr("prefs.privacy.broad"))
                            .font(.system(size: 13))
                    }
                }
                .padding(.vertical, 4)

                // Redact categories multi-select chips
                LabeledContent(L10n.tr("prefs.privacy.cover")) {
                    HStack(spacing: 5) {
                        ForEach(PrivacyCategory.allCases, id: \.rawValue) { cat in
                            WSChipButton(
                                title: cat.label,
                                showCheckmark: true,
                                isSelected: model.privacyCategories.contains(cat)
                            ) {
                                model.togglePrivacyCategory(cat)
                            }
                        }
                    }
                }

                // Style segmented control
                LabeledContent(L10n.tr("prefs.privacy.style")) {
                    Picker("", selection: $model.redactionStyle) {
                        ForEach(RedactionStyle.allCases) { st in
                            Text(st.title).tag(st)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
            }

            Section {
                if !model.hasModelsDirectory {
                    Text(L10n.tr("prefs.models.not_found"))
                        .font(.caption)
                        .foregroundStyle(WSTheme.danger)
                }

                ForEach(Array(modelGroups.enumerated()), id: \.offset) { idx, group in
                    let allAvailable = group.kinds.allSatisfy { model.modelStatus[$0] == true }
                    let isExpanded = (expandedGroupIndex == idx)

                    VStack(alignment: .leading, spacing: 6) {
                        Button {
                            withAnimation(.easeOut(duration: 0.16)) {
                                expandedGroupIndex = isExpanded ? nil : idx
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                                    .frame(width: 12)
                                Text(group.title)
                                    .foregroundStyle(.primary)
                                Spacer()
                                HStack(spacing: 6) {
                                    Image(systemName: allAvailable ? "checkmark.circle.fill" : "xmark.circle.fill")
                                        .foregroundStyle(allAvailable ? WSTheme.accentFill : WSTheme.danger)
                                    Text(L10n.tr(allAvailable ? "prefs.models.available" : "prefs.models.missing"))
                                        .foregroundStyle(allAvailable ? Color.secondary : WSTheme.danger)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if isExpanded {
                            VStack(alignment: .leading, spacing: 3) {
                                ForEach(group.kinds, id: \.rawValue) { kind in
                                    let ok = (model.modelStatus[kind] == true)
                                    Text(kind.rawValue)
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(ok ? Color.secondary : WSTheme.danger)
                                }
                            }
                            .padding(.leading, 22)
                        }
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text(L10n.tr("prefs.section.models"))
            } footer: {
                Text(L10n.tr("prefs.models.local"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
        .id(model.appLanguage)
        .environment(\.locale, L10n.currentLocale)
        .onAppear { regeneratePreview() }
        .onChange(of: model.appLanguage) { _, _ in regeneratePreview() }
        .onChange(of: model.privacyLevel) { _, _ in regeneratePreview() }
        .onChange(of: model.privacyCategories) { _, _ in regeneratePreview() }
        .onChange(of: model.redactionStyle) { _, _ in regeneratePreview() }
    }

    private func regeneratePreview() {
        let langCode = L10n.effectiveLanguageCode(for: model.appLanguage)
        let baseCG: CGImage
        let spec: RedactionPreviewSpec
        if let cached = cachedPreviewAsset, cached.lang == langCode {
            baseCG = cached.image
            spec = cached.spec
        } else if let loaded = RedactionPreviewSpec.load(language: model.appLanguage) {
            cachedPreviewAsset = (langCode, loaded.image, loaded.spec)
            baseCG = loaded.image
            spec = loaded.spec
        } else {
            return
        }
        let threshold = PrivacySensitivity.threshold(forLevel: model.privacyLevel)
        let w = CGFloat(baseCG.width)
        let h = CGFloat(baseCG.height)

        var regions: [PrivacyRegion] = []
        for r in spec.regions {
            guard let cat = r.privacyCategory else { continue }
            let roundedScore = (r.score * 100.0).rounded() / 100.0
            let enabled = (roundedScore >= threshold) && model.privacyCategories.contains(cat)
            guard enabled else { continue }
            let rect = CGRect(
                x: CGFloat(r.x) * w,
                y: CGFloat(r.y) * h,
                width: CGFloat(r.width) * w,
                height: CGFloat(r.height) * h
            )
            regions.append(PrivacyRegion(category: cat, score: Float(r.score), rect: rect, enabled: true))
        }

        let rendered: CGImage
        if regions.isEmpty {
            rendered = baseCG
        } else {
            rendered = AnnotationRenderer.render(
                baseImage: baseCG,
                annotations: [],
                privacyRegions: regions,
                privacyStyle: model.redactionStyle,
                mosaicScale: 16.0,
                blurRadius: 16.0
            )
        }
        previewImage = NSImage(cgImage: rendered, size: NSSize(width: rendered.width, height: rendered.height))
    }
}

// MARK: - Tab 4: Permissions (06-settings-welcome.md)

private struct PermissionsPreferencesView: View {
    @Bindable var model: PreferencesModel
    let onRelaunch: () -> Void

    var body: some View {
        Form {
            Section {
                // Screen Recording row
                HStack(spacing: 12) {
                    permissionIcon(symbol: "viewfinder", background: WSTheme.accentFill)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr("prefs.permissions.screen"))
                        if model.hasPermission {
                            Text(L10n.tr("prefs.permissions.granted"))
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        } else if model.hasRequestedPermission {
                            Text(L10n.tr("prefs.permissions.relaunch_needed"))
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        } else {
                            Text(L10n.tr("prefs.permissions.required"))
                                .font(.system(size: 12))
                                .foregroundStyle(WSTheme.danger)
                        }
                    }
                    Spacer()
                    if !model.hasPermission {
                        if model.hasRequestedPermission {
                            Button(L10n.tr("prefs.permissions.open_settings")) {
                                model.openScreenRecordingSettingsAction()
                            }
                            Button(L10n.tr("prefs.permissions.relaunch")) {
                                onRelaunch()
                            }
                            .buttonStyle(.borderedProminent)
                        } else {
                            Button(L10n.tr("prefs.permissions.open_settings")) {
                                model.openScreenRecordingSettingsAction()
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                }
                .padding(.vertical, 4)

                // Accessibility row
                HStack(spacing: 12) {
                    permissionIcon(symbol: "arrow.up.and.down", background: WSTheme.accessibilityBlue)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr("prefs.permissions.ax"))
                        Text(L10n.tr(model.hasAccessibilityPermission ? "prefs.permissions.ax.granted" : "prefs.permissions.ax.optional"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !model.hasAccessibilityPermission {
                        Button(L10n.tr("prefs.permissions.open_settings")) {
                            model.openAccessibilitySettingsAction()
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
        .id(model.appLanguage)
        .environment(\.locale, L10n.currentLocale)
    }

    private func permissionIcon(symbol: String, background: Color) -> some View {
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
