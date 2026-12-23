import Testing
import Foundation
import CoreGraphics
import CoreImage
import AppKit
import ScreenCaptureKit
@testable import WeSnapCore

@Suite("WeSnapCore End-to-End Tests")
struct WeSnapCoreTests {
    // MARK: - Helpers

    private static func makeSyntheticChatImage() -> CGImage {
        let W = 900, H = 720
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        // Flip to top-left origin for easy layout
        ctx.translateBy(x: 0, y: CGFloat(H))
        ctx.scaleBy(x: 1, y: -1)

        ctx.setFillColor(NSColor(srgbRed: 0.96, green: 0.96, blue: 0.96, alpha: 1).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))

        // Header bar
        ctx.setFillColor(NSColor(srgbRed: 0.93, green: 0.93, blue: 0.93, alpha: 1).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: 56))

        func drawAvatar(x: CGFloat, y: CGFloat, bg: NSColor) {
            ctx.setFillColor(bg.cgColor)
            let r = CGRect(x: x, y: y, width: 48, height: 48)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: 6, cornerHeight: 6, transform: nil))
            ctx.fillPath()
            ctx.setFillColor(NSColor(srgbRed: 0.96, green: 0.83, blue: 0.72, alpha: 1).cgColor)
            ctx.fillEllipse(in: CGRect(x: x + 12, y: y + 8, width: 24, height: 24))
            ctx.setFillColor(NSColor(srgbRed: 0.25, green: 0.35, blue: 0.50, alpha: 1).cgColor)
            ctx.fillEllipse(in: CGRect(x: x + 8, y: y + 30, width: 32, height: 22))
        }

        func drawText(_ str: String, x: CGFloat, y: CGFloat, size: CGFloat, color: NSColor) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: size, weight: .regular),
                .foregroundColor: color,
            ]
            (str as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()
        }

        drawText("产品研发交流群 (18)", x: 24, y: 15, size: 22, color: .black)

        drawAvatar(x: 24, y: 80, bg: NSColor(srgbRed: 0.47, green: 0.67, blue: 0.86, alpha: 1))
        drawText("张伟-技术总监", x: 84, y: 78, size: 16, color: .gray)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 84, y: 102, width: 480, height: 74))
        drawText("我的手机号是 13812345678，随时联系", x: 100, y: 112, size: 20, color: .black)
        drawText("邮箱 zhangwei@company.com", x: 100, y: 142, size: 20, color: .black)

        drawAvatar(x: 24, y: 204, bg: NSColor(srgbRed: 0.86, green: 0.55, blue: 0.47, alpha: 1))
        drawText("李娜_PM", x: 84, y: 202, size: 16, color: .gray)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 84, y: 226, width: 540, height: 74))
        drawText("身份证号 110101199003071234 已登记", x: 100, y: 236, size: 20, color: .black)
        drawText("收货地址：北京市朝阳区建国路88号", x: 100, y: 266, size: 20, color: .black)

        drawAvatar(x: CGFloat(W - 72), y: 330, bg: NSColor(srgbRed: 0.55, green: 0.78, blue: 0.59, alpha: 1))
        ctx.setFillColor(NSColor(srgbRed: 0.58, green: 0.93, blue: 0.41, alpha: 1).cgColor)
        ctx.fill(CGRect(x: 320, y: 334, width: 496, height: 76))
        drawText("收到！我微信号 wxid_abc123456", x: 338, y: 344, size: 20, color: .black)
        drawText("转账卡号 6222 0210 0111 2233", x: 338, y: 374, size: 20, color: .black)

        drawAvatar(x: 24, y: 445, bg: NSColor(srgbRed: 0.70, green: 0.59, blue: 0.82, alpha: 1))
        drawText("王强", x: 84, y: 443, size: 16, color: .gray)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 84, y: 467, width: 440, height: 58))
        drawText("明早 10 点会议室见，别迟到", x: 100, y: 483, size: 20, color: .black)

        return ctx.makeImage()!
    }

    private static func makeQRTestImage(payload: String, qrPixelSize: Int = 180) -> CGImage {
        let filter = CIFilter(name: "CIQRCodeGenerator")!
        filter.setValue(payload.data(using: .utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        let qrCI = filter.outputImage!
        let scale = CGFloat(qrPixelSize) / qrCI.extent.width
        let scaled = qrCI.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let qrCG = CIContext().createCGImage(scaled, from: scaled.extent)!

        let W = 600, H = 400
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(NSColor(srgbRed: 0.94, green: 0.94, blue: 0.94, alpha: 1).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        ctx.interpolationQuality = .none
        ctx.draw(qrCG, in: CGRect(x: 210, y: 110, width: qrPixelSize, height: qrPixelSize))
        return ctx.makeImage()!
    }

    // MARK: - Tests

    @Test("AnnotationRenderer composites vector shapes, text, and pixel redactions")
    func testAnnotationRenderer() {
        let base = Self.makeSyntheticChatImage()
        let items: [AnnotationItem] = [
            AnnotationItem(tool: .rectangle, color: .inkRed, lineWidth: 4.5, startPoint: CGPoint(x: 50, y: 50), endPoint: CGPoint(x: 200, y: 150)),
            AnnotationItem(tool: .ellipse, color: .inkBlue, lineWidth: 4.5, startPoint: CGPoint(x: 220, y: 60), endPoint: CGPoint(x: 340, y: 140)),
            AnnotationItem(tool: .arrow, color: .inkGreen, lineWidth: 4.5, startPoint: CGPoint(x: 100, y: 200), endPoint: CGPoint(x: 300, y: 260)),
            AnnotationItem(tool: .pen, color: .inkOrange, lineWidth: 2.5, points: [CGPoint(x: 400, y: 100), CGPoint(x: 450, y: 130), CGPoint(x: 500, y: 110)]),
            AnnotationItem(tool: .highlighter, color: .inkYellow, lineWidth: 21, points: [CGPoint(x: 100, y: 300), CGPoint(x: 350, y: 300)]),
            AnnotationItem(tool: .counter, color: .inkRed, lineWidth: 28, startPoint: CGPoint(x: 600, y: 120), counterNumber: 1),
            AnnotationItem(tool: .text, color: .inkRed, lineWidth: 20, startPoint: CGPoint(x: 620, y: 200), text: "Check"),
            AnnotationItem(tool: .mosaic, startPoint: CGPoint(x: 24, y: 80), endPoint: CGPoint(x: 72, y: 128)),
            AnnotationItem(tool: .blur, startPoint: CGPoint(x: 24, y: 204), endPoint: CGPoint(x: 72, y: 252)),
            AnnotationItem(tool: .solidMask, color: .inkBlack, startPoint: CGPoint(x: 24, y: 445), endPoint: CGPoint(x: 72, y: 493)),
        ]
        let out = AnnotationRenderer.render(baseImage: base, annotations: items)
        #expect(out.width == base.width)
        #expect(out.height == base.height)
    }

    @Test("LongScreenshotStitcher stitches overlapping frames while skipping fixed header/footer")
    func testLongScreenshotStitcher() {
        let W = 400, totalContentH = 1200, viewH = 420, hdrH = 48, ftrH = 40
        let scrollZoneH = viewH - hdrH - ftrH // 332

        // Build a tall synthetic content strip with unique non-repeating rows
        let cs = CGColorSpaceCreateDeviceRGB()
        let fullCtx = CGContext(
            data: nil, width: W, height: totalContentH, bitsPerComponent: 8, bytesPerRow: W * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        fullCtx.translateBy(x: 0, y: CGFloat(totalContentH))
        fullCtx.scaleBy(x: 1, y: -1)
        fullCtx.setFillColor(NSColor.white.cgColor)
        fullCtx.fill(CGRect(x: 0, y: 0, width: W, height: totalContentH))

        for i in 0..<24 {
            let y = CGFloat(i * 50)
            let hue = CGFloat(i) / 24.0
            fullCtx.setFillColor(NSColor(calibratedHue: hue, saturation: 0.65, brightness: 0.85, alpha: 1).cgColor)
            fullCtx.fill(CGRect(x: 20 + CGFloat((i * 37) % 160), y: y + 8, width: 120 + CGFloat((i * 23) % 80), height: 32))
            fullCtx.setFillColor(NSColor.black.cgColor)
            fullCtx.fill(CGRect(x: 16, y: y + 44, width: CGFloat(60 + i * 12), height: 3))
        }
        let tallContent = fullCtx.makeImage()!

        func makeViewportFrame(scrollOffset: Int) -> CGImage {
            let ctx = CGContext(
                data: nil, width: W, height: viewH, bitsPerComponent: 8, bytesPerRow: W * 4,
                space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            // Draw scrolled slice into middle [ftrH ..< viewH - hdrH] (CG bottom-left)
            let crop = tallContent.cropping(to: CGRect(x: 0, y: scrollOffset, width: W, height: scrollZoneH))!
            ctx.draw(crop, in: CGRect(x: 0, y: ftrH, width: W, height: scrollZoneH))
            // Fixed top header
            ctx.setFillColor(NSColor(srgbRed: 0.15, green: 0.18, blue: 0.22, alpha: 1).cgColor)
            ctx.fill(CGRect(x: 0, y: viewH - hdrH, width: W, height: hdrH))
            // Fixed bottom footer
            ctx.setFillColor(NSColor(srgbRed: 0.88, green: 0.88, blue: 0.90, alpha: 1).cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: W, height: ftrH))
            return ctx.makeImage()!
        }

        let stitcher = LongScreenshotStitcher()
        let offsets = [0, 140, 280, 420]
        for off in offsets {
            let res = stitcher.append(frame: makeViewportFrame(scrollOffset: off))
            #expect(res.accepted)
        }
        // Duplicate frame should be reported as .noChange
        let dup = stitcher.append(frame: makeViewportFrame(scrollOffset: 420))
        #expect(dup.status == .noChange)

        let expectedH = viewH + 420 // 840 px
        #expect(abs(stitcher.height - expectedH) <= 4, "Expected ~\(expectedH), got \(stitcher.height)")

        // Trim top and bottom rows cleanly
        let trimmed = stitcher.makeImage(trimTopPx: 40, trimBottomPx: 60)
        #expect(trimmed != nil)
        #expect(trimmed!.height == stitcher.height - 100)

        // Undo last scroll step restores height by ~140px
        #expect(stitcher.canUndo)
        let beforeUndoH = stitcher.height
        #expect(stitcher.undoLastStep())
        #expect(abs(stitcher.height - (beforeUndoH - 140)) <= 4)
    }

    @Test("OCREngine handles extra-wide text lines via overlapping chunk tiling without boundary corruption")
    func testOCREngineWideLineTiling() throws {
        // Unit-test edge-tolerant overlap merging (e.g. a bisected glyph at chunk boundary)
        let mergedCorrupt = OCREngine.mergeOverlappingText("太棒了！贴图窗口支持滚斩", "窗口支持滚轮缩放和透明度调节吗？")
        #expect(mergedCorrupt == "太棒了！贴图窗口支持滚轮缩放和透明度调节吗？")
        let mergedBothEdges = OCREngine.mergeOverlappingText("测试分块识别拼X", "Y识别拼接效果13812345678")
        #expect(mergedBothEdges == "测试分块识别拼接效果13812345678")

        guard ModelRegistry.shared.availableModels()[.textRec] == true else { return }
        let W = 1200, H = 44
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.translateBy(x: 0, y: CGFloat(H)); ctx.scaleBy(x: 1, y: -1)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        let wideText = "太棒了！贴图窗口支持滚轮缩放和透明度调节吗？ 13812345678 zhangwei@company.com 结束标记XYZ"
        (wideText as NSString).draw(
            at: CGPoint(x: 12, y: 8),
            withAttributes: [.font: NSFont.systemFont(ofSize: 22), .foregroundColor: NSColor.black]
        )
        NSGraphicsContext.restoreGraphicsState()
        let lineCG = ctx.makeImage()!

        let engine = OCREngine()
        let (recognized, _) = try engine.recognizeLine(lineCG)
        #expect(recognized.contains("支持滚轮缩放"), "Wide line had boundary corruption: \(recognized)")
        #expect(recognized.contains("13812345678"), "Wide line missing phone number: \(recognized)")
        #expect(recognized.contains("zhangwei@company.com"), "Wide line missing email: \(recognized)")
        #expect(recognized.contains("结束标记") && recognized.uppercased().contains("XYZ"), "Wide line truncated tail: \(recognized)")
    }

    @Test("PrivacyDetector CoreML detects avatars, nicknames, and sensitive codes with clean default categories")
    func testPrivacyDetectorCoreML() throws {
        guard ModelRegistry.shared.availableModels()[.privacyDetect] == true else {
            return // Skip cleanly if models have not been converted yet
        }
        let chat = Self.makeSyntheticChatImage()
        let detector = PrivacyDetector()
        let regions = try detector.detect(in: chat)
        let avatars = regions.filter { $0.category == .avatar }
        let nicknames = regions.filter { $0.category == .nickname }
        #expect(avatars.count >= 3, "Expected at least 3 avatars, got \(avatars.count)")
        #expect(nicknames.count >= 2, "Expected at least 2 nicknames, got \(nicknames.count)")
        #expect(avatars.allSatisfy { $0.enabled })
        #expect(nicknames.allSatisfy { $0.enabled })
        // General chatText stays disabled by default, while sensitive Code/ID regions are enabled by default.
        #expect(regions.filter { $0.category == .chatText }.allSatisfy { !$0.enabled })
        #expect(regions.filter { $0.category == .codeOrID }.allSatisfy { $0.enabled })
    }

    @Test("OCREngine CoreML recognizes Chinese & digits end-to-end")
    func testOCREngineCoreML() throws {
        let avail = ModelRegistry.shared.availableModels()
        guard avail[.textDet] == true, avail[.textRec] == true, avail[.paragraphDet] == true else {
            return
        }
        let chat = Self.makeSyntheticChatImage()
        let engine = OCREngine()
        let result = try engine.recognize(in: chat, detectParagraphs: true)
        #expect(!result.lines.isEmpty)
        #expect(result.fullText.contains("13812345678"), "OCR output missing phone number: \(result.fullText)")
        #expect(result.fullText.contains("zhangwei@company.com"), "OCR output missing email: \(result.fullText)")
    }

    @Test("WeSnapSettings persists custom hotkeys, default save folder, and quickSave")
    func testSettingsAndQuickSave() throws {
        let suiteName = "com.moooyo.wesnap.test.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suiteName)!
        defer { ud.removePersistentDomain(forName: suiteName) }

        let settings = WeSnapSettings(defaults: ud)
        #expect(settings.captureHotKey == .defaultCapture)
        #expect(settings.longScreenshotHotKey == .defaultLongScreenshot)

        let customMods = HotKeyDescriptor.carbonModifiers(from: [.control, .option])
        let customHK = HotKeyDescriptor(keyCode: 1, modifiers: customMods) // S
        #expect(customHK.displayString == "⌃⌥S")
        settings.captureHotKey = customHK
        #expect(settings.captureHotKey == customHK)

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("wesnap_save_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        settings.defaultSaveDirectory = tmpDir
        settings.saveFormat = .png
        settings.autoSaveWithoutDialog = true
        #expect(settings.defaultSaveDirectory.path == tmpDir.path)

        let img = Self.makeQRTestImage(payload: "test", qrPixelSize: 80)
        let saved1 = try settings.quickSave(img, prefix: "QA")
        let saved2 = try settings.quickSave(img, prefix: "QA")
        #expect(FileManager.default.fileExists(atPath: saved1.path))
        #expect(FileManager.default.fileExists(atPath: saved2.path))
        #expect(saved1.path != saved2.path)
        #expect(saved1.pathExtension == "png")

        settings.saveFormat = .jpg
        let savedJpg = try settings.quickSave(img, prefix: "QA")
        #expect(savedJpg.pathExtension == "jpg")
        #expect(FileManager.default.fileExists(atPath: savedJpg.path))
    }

    @Test("CaptureHistoryStore records, persists, evicts old items, deletes, and clears")
    func testCaptureHistoryStore() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wesnap_history_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = CaptureHistoryStore(directory: tmpDir, maxItems: 3)
        let img = Self.makeQRTestImage(payload: "history", qrPixelSize: 80)

        let item1 = try store.record(image: img, kind: .screenshot)
        let item2 = try store.record(image: img, kind: .longScreenshot)
        let item3 = try store.record(image: img, kind: .screenshot)
        let item4 = try store.record(image: img, kind: .longScreenshot)

        // Eviction: maxItems = 3 -> item1 evicted, newest first [item4, item3, item2]
        let list = store.allItems()
        #expect(list.count == 3)
        #expect(list.map(\.id) == [item4.id, item3.id, item2.id])
        #expect(!FileManager.default.fileExists(atPath: store.imageURL(for: item1).path))
        #expect(store.loadCGImage(for: item4)?.width == img.width)
        #expect(store.loadThumbnailNSImage(for: item4) != nil)

        // Reload from disk
        let reloaded = CaptureHistoryStore(directory: tmpDir, maxItems: 3)
        #expect(reloaded.allItems().map(\.id) == [item4.id, item3.id, item2.id])

        // Delete single item & clear all
        reloaded.delete(id: item3.id)
        #expect(reloaded.allItems().count == 2)
        #expect(!FileManager.default.fileExists(atPath: reloaded.imageURL(for: item3).path))

        reloaded.clearAll()
        #expect(reloaded.allItems().isEmpty)
    }

    @Test("QBarEngine CoreML + DeepSR decodes QR codes")
    func testQBarEngineCoreML() throws {
        let avail = ModelRegistry.shared.availableModels()
        guard avail[.qbarDet] == true, avail[.deepSR] == true else {
            return
        }
        let payload = "https://github.com/moooyo/screenshot-tool"
        let qrImg = Self.makeQRTestImage(payload: payload, qrPixelSize: 160)
        let engine = QBarEngine()
        let hits = try engine.scan(in: qrImg)
        #expect(hits.contains(where: { $0.payload == payload }), "Expected QR payload '\(payload)', got \(hits)")
    }

    @Test("Localization provides complete en and zh-Hans parity and resolves AppLanguage")
    func testLocalizationParityAndResolution() throws {
        let enBundle = L10n.bundle(for: .en)
        let zhBundle = L10n.bundle(for: .zhHans)
        let enURL = try #require(enBundle.url(forResource: "Localizable", withExtension: "strings"))
        let zhURL = try #require(zhBundle.url(forResource: "Localizable", withExtension: "strings"))

        let enDict = try #require(NSDictionary(contentsOf: enURL) as? [String: String])
        let zhDict = try #require(NSDictionary(contentsOf: zhURL) as? [String: String])

        #expect(!enDict.isEmpty)
        #expect(Set(enDict.keys) == Set(zhDict.keys))
        for (key, value) in zhDict {
            #expect(!value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty zh-Hans translation for \(key)")
        }

        #expect(L10n.effectiveLanguageCode(for: .en, preferredLanguages: ["zh-Hans-CN"]) == "en")
        #expect(L10n.effectiveLanguageCode(for: .zhHans, preferredLanguages: ["en-US"]) == "zh-Hans")
        #expect(L10n.effectiveLanguageCode(for: .system, preferredLanguages: ["zh-Hans-CN", "en-US"]) == "zh-Hans")
        #expect(L10n.effectiveLanguageCode(for: .system, preferredLanguages: ["en-US"]) == "en")

        #expect(L10n.tr("prefs.tab.general", language: .zhHans) == "通用")
        #expect(L10n.tr("prefs.tab.general", language: .en) == "General")
        #expect(L10n.tr("menu.capture", language: .zhHans) == "截图")

        let suiteName = "com.moooyo.wesnap.test.lang.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = WeSnapSettings(defaults: defaults)
        #expect(settings.appLanguage == .system)
        settings.appLanguage = .zhHans
        #expect(settings.appLanguage == .zhHans)
        #expect(!settings.hasRequestedScreenRecordingPermission)
        settings.hasRequestedScreenRecordingPermission = true
        #expect(settings.hasRequestedScreenRecordingPermission)
        #expect(!settings.hasRequestedAccessibilityPermission)
        settings.hasRequestedAccessibilityPermission = true
        #expect(settings.hasRequestedAccessibilityPermission)
    }

    @Test("ScreenCaptureService classifies Screen Recording TCC denial errors")
    func testPermissionErrorClassification() {
        #expect(ScreenCaptureService.isPermissionDeniedError(ScreenCaptureError.permissionDenied))
        let scDenied = NSError(domain: SCStreamErrorDomain, code: SCStreamError.userDeclined.rawValue)
        #expect(ScreenCaptureService.isPermissionDeniedError(scDenied))
        #expect(!ScreenCaptureService.isPermissionDeniedError(ScreenCaptureError.noDisplayFound))
        let other = NSError(domain: NSCocoaErrorDomain, code: 1)
        #expect(!ScreenCaptureService.isPermissionDeniedError(other))
    }

    @Test("CaptureToolbarLayout places toolbar below, above, or inside and clamps horizontal edges")
    func testCaptureToolbarLayout() {
        let screen = CGSize(width: 1440, height: 900)
        // Below placement
        let selCenter = CGRect(x: 400, y: 200, width: 500, height: 300)
        let below = CaptureToolbarLayout.compute(selection: selCenter, screenSize: screen, safeTop: 32, safeBottom: 60)
        #expect(below.placement == .below)
        #expect(below.toolbarOrigin.x == CGFloat(900 - CaptureToolbarLayout.toolbarWidth))
        #expect(below.toolbarOrigin.y == 514.0)
        #expect(below.stripY == 564.0)

        // Above placement (selection reaches near bottom)
        let selBottom = CGRect(x: 400, y: 300, width: 500, height: 550)
        let above = CaptureToolbarLayout.compute(selection: selBottom, screenSize: screen, safeTop: 32, safeBottom: 60)
        #expect(above.placement == .above)
        #expect(above.toolbarOrigin.y == CGFloat(300 - 56))
        #expect(above.stripY == above.toolbarOrigin.y - 46.0)

        // Inside placement (selection spans nearly full screen height)
        let selFull = CGRect(x: 100, y: 40, width: 1200, height: 830)
        let inside = CaptureToolbarLayout.compute(selection: selFull, screenSize: screen, safeTop: 32, safeBottom: 60)
        #expect(inside.placement == .inside)
        #expect(inside.toolbarOrigin.y == min(CGFloat(900 - 60 - 86), CGFloat(870 - 92)))
        #expect(inside.stripY == inside.toolbarOrigin.y - 46.0)

        // Left clamping when selection is narrow on the left edge
        let selLeft = CGRect(x: 20, y: 200, width: 100, height: 100)
        let clampedLeft = CaptureToolbarLayout.compute(selection: selLeft, screenSize: screen, safeTop: 32, safeBottom: 60)
        #expect(clampedLeft.toolbarOrigin.x == 12.0)

        // Right clamping when selection exceeds right margin
        let selRight = CGRect(x: 1400, y: 200, width: 40, height: 100)
        let clampedRight = CaptureToolbarLayout.compute(selection: selRight, screenSize: screen, safeTop: 32, safeBottom: 60)
        #expect(clampedRight.toolbarOrigin.x == CGFloat(1440 - CaptureToolbarLayout.toolbarWidth - 12))
    }

    @Test("HistoryGridLayout computes justified full rows, unfilled last rows, and clamped extreme ratios")
    func testHistoryGridLayout() {
        let items = [
            HistoryLayoutItem(id: UUID(), aspectRatio: 1.5),
            HistoryLayoutItem(id: UUID(), aspectRatio: 1.5),
            HistoryLayoutItem(id: UUID(), aspectRatio: 1.5),
            HistoryLayoutItem(id: UUID(), aspectRatio: 1.5),
            HistoryLayoutItem(id: UUID(), aspectRatio: 1.0),
        ]
        // W = 1000, gap = 16, maxH = 172 -> first 4 items sum ratio 6.0 -> h = (1000 - 48)/6 = 158.67 <= 172 (full row)
        // 5th item alone -> unfilled last row with h = 172
        let rows = HistoryGridLayout.layoutRows(items: items, availableWidth: 1000)
        #expect(rows.count == 2)
        #expect(rows[0].isFullRow)
        #expect(rows[0].cells.count == 4)
        #expect(rows[0].height <= 172)
        let row0Width = rows[0].cells.map(\.width).reduce(0, +) + 16 * 3
        #expect(abs(row0Width - 1000) < 0.01)

        #expect(!rows[1].isFullRow)
        #expect(rows[1].cells.count == 1)
        #expect(rows[1].height == 172)
        #expect(abs(rows[1].cells[0].width - 172) < 0.01)

        // Extreme wide (10.0 -> clamped to 4.0) and extreme narrow (0.1 -> clamped to 0.5)
        let extremes = [
            HistoryLayoutItem(id: UUID(), aspectRatio: 10.0),
            HistoryLayoutItem(id: UUID(), aspectRatio: 0.1),
        ]
        let extRows = HistoryGridLayout.layoutRows(items: extremes, availableWidth: 1000)
        #expect(extRows.count == 1)
        #expect(abs(extRows[0].cells[0].width / extRows[0].cells[0].height - 4.0) < 0.01)
        #expect(abs(extRows[0].cells[1].width / extRows[0].cells[1].height - 0.5) < 0.01)
    }

    @Test("OCRTextFormatter joins CJK, Latin, mixed, and multi-paragraph lines accurately")
    func testOCRTextFormatter() {
        let lines = [
            OCRLine(text: "你好世界", confidence: 0.99, rect: .zero, paragraphIndex: 0),
            OCRLine(text: "欢迎使用", confidence: 0.99, rect: .zero, paragraphIndex: 0),
            OCRLine(text: "Hello", confidence: 0.99, rect: .zero, paragraphIndex: 1),
            OCRLine(text: "World", confidence: 0.99, rect: .zero, paragraphIndex: 1),
            OCRLine(text: "使用WeSnap", confidence: 0.99, rect: .zero, paragraphIndex: 2),
            OCRLine(text: "截图工具", confidence: 0.99, rect: .zero, paragraphIndex: 2),
            OCRLine(text: "中文结尾", confidence: 0.99, rect: .zero, paragraphIndex: 3),
            OCRLine(text: "English", confidence: 0.99, rect: .zero, paragraphIndex: 3),
        ]
        let byPara = OCRTextFormatter.format(lines: lines, byParagraph: true)
        #expect(byPara == "你好世界欢迎使用\n\nHello World\n\n使用WeSnap 截图工具\n\n中文结尾 English")

        let byLine = OCRTextFormatter.format(lines: lines, byParagraph: false)
        #expect(byLine.split(separator: "\n").count == 8)
    }

    @Test("PrivacySensitivity maps 12 levels <-> thresholds losslessly with default 0.55 at level 5")
    func testPrivacySensitivityRoundTrip() {
        #expect(PrivacySensitivity.level(forThreshold: 0.55) == 5)
        #expect(PrivacySensitivity.threshold(forLevel: 5) == 0.55)
        for lvl in 0..<PrivacySensitivity.levelCount {
            let thr = PrivacySensitivity.threshold(forLevel: lvl)
            #expect(PrivacySensitivity.level(forThreshold: thr) == lvl)
        }
    }

    @Test("AnnotationCoordinateShift translates annotations and privacy regions when selection origin moves")
    func testAnnotationCoordinateShift() {
        let rectItem = AnnotationItem(tool: .rectangle, startPoint: CGPoint(x: 100, y: 200), endPoint: CGPoint(x: 300, y: 400))
        let penItem = AnnotationItem(tool: .pen, points: [CGPoint(x: 50, y: 60), CGPoint(x: 80, y: 90)])
        let reg = PrivacyRegion(category: .avatar, score: 0.9, rect: CGRect(x: 40, y: 50, width: 20, height: 20))

        // Selection top-left moves right by +10pt and down by +15pt at 2x scale -> subtract (20, 30) px
        let shifted = AnnotationCoordinateShift.translate(
            annotations: [rectItem, penItem],
            privacyRegions: [reg],
            selectionOriginDeltaPoints: CGPoint(x: 10, y: 15),
            scaleFactor: 2.0
        )
        #expect(shifted.annotations[0].startPoint == CGPoint(x: 80, y: 170))
        #expect(shifted.annotations[0].endPoint == CGPoint(x: 280, y: 370))
        #expect(shifted.annotations[1].points == [CGPoint(x: 30, y: 30), CGPoint(x: 60, y: 60)])
        #expect(shifted.privacyRegions[0].rect == CGRect(x: 20, y: 20, width: 20, height: 20))
    }

    @Test("AnnotationUndoStack supports draw, move, restyle, and delete with full undo/redo")
    func testAnnotationUndoStack() {
        var stack = AnnotationUndoStack()
        #expect(!stack.canUndo && !stack.canRedo)
        #expect(stack.nextCounter == 1)

        // 1. Draw
        let item = AnnotationItem(tool: .rectangle, color: .inkRed, lineWidth: 4.5, startPoint: CGPoint(x: 10, y: 10), endPoint: CGPoint(x: 50, y: 50))
        stack.commit { $0.append(item) }
        #expect(stack.items.count == 1)

        // 2. Move
        let beforeMove = stack.items
        stack.replaceInPlace { $0[0] = $0[0].translated(by: CGPoint(x: 20, y: 30)) }
        stack.commit(fromSnapshot: beforeMove)
        #expect(stack.items[0].startPoint == CGPoint(x: 30, y: 40))

        // 3. Restyle (color)
        stack.commit { $0[0].color = .inkBlue }
        #expect(stack.items[0].color == .inkBlue)

        // 4. Delete
        stack.commit { $0.removeAll() }
        #expect(stack.items.isEmpty)

        // Undo 4 steps
        let u1 = stack.undo(); #expect(u1) // undo delete
        #expect(stack.items.count == 1 && stack.items[0].color == .inkBlue)
        let u2 = stack.undo(); #expect(u2) // undo color
        #expect(stack.items[0].color == .inkRed)
        let u3 = stack.undo(); #expect(u3) // undo move
        #expect(stack.items[0].startPoint == CGPoint(x: 10, y: 10))
        let u4 = stack.undo(); #expect(u4) // undo draw
        #expect(stack.items.isEmpty)
        #expect(!stack.canUndo)

        // Redo 4 steps
        let r1 = stack.redo(); #expect(r1) // draw
        let r2 = stack.redo(); #expect(r2) // move
        let r3 = stack.redo(); #expect(r3) // color
        #expect(stack.items[0].color == .inkBlue && stack.items[0].startPoint == CGPoint(x: 30, y: 40))
        let r4 = stack.redo(); #expect(r4) // delete
        #expect(stack.items.isEmpty)
    }

    @Test("WeSnapSettings distinguishes unset privacyCategories from explicitly empty array")
    func testPrivacyCategoriesUnsetVsEmpty() {
        let suite = "com.moooyo.wesnap.test.privcat.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suite)!
        defer { ud.removePersistentDomain(forName: suite) }

        let settings = WeSnapSettings(defaults: ud)
        #expect(settings.privacyCategories == PrivacyCategory.defaultEnabled)
        #expect(settings.redactionStyle == .mosaic)

        settings.privacyCategories = []
        #expect(settings.privacyCategories.isEmpty)

        settings.privacyCategories = [.avatar, .chatText]
        #expect(settings.privacyCategories == [.avatar, .chatText])

        settings.redactionStyle = .blur
        #expect(settings.redactionStyle == .blur)

        #expect(!settings.showMagnifier)
        settings.showMagnifier = true
        #expect(settings.showMagnifier)
    }

    @Test("RedactionPreviewSpec loads localized Chinese and English previews with valid regions")
    func testLocalizedRedactionPreviewSpec() throws {
        let zh = try #require(RedactionPreviewSpec.load(language: .zhHans))
        #expect(zh.image.width == 1272 && zh.image.height == 412)
        #expect(zh.spec.regions.count == 8)

        let en = try #require(RedactionPreviewSpec.load(language: .en))
        #expect(en.image.width == 1272 && en.image.height == 412)
        #expect(en.spec.regions.count == 8)
        for r in en.spec.regions {
            #expect(r.x >= 0 && r.y >= 0 && r.width > 0 && r.height > 0)
            #expect(r.x + r.width <= 1.01 && r.y + r.height <= 1.01)
            #expect(r.privacyCategory != nil)
        }
    }

    @Test("PrivacyDetector.paddedRect expands boxes proportionally and clamps to image bounds")
    func testPrivacyDetectorPaddedRect() {
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
        let avatar = CGRect(x: 40, y: 40, width: 80, height: 80)
        let paddedAvatar = PrivacyDetector.paddedRect(avatar, category: .avatar, imageBounds: bounds)
        #expect(paddedAvatar.minX < avatar.minX && paddedAvatar.maxX > avatar.maxX)
        #expect(paddedAvatar.minY < avatar.minY && paddedAvatar.maxY > avatar.maxY)
        #expect(paddedAvatar.width - avatar.width >= 4)

        // Text-like box near top-left edge clamps cleanly to (0, 0)
        let edgeNick = CGRect(x: 2, y: 1, width: 120, height: 32)
        let paddedNick = PrivacyDetector.paddedRect(edgeNick, category: .nickname, imageBounds: bounds)
        #expect(paddedNick.minX == 0 && paddedNick.minY == 0)
        #expect(paddedNick.maxX > edgeNick.maxX && paddedNick.maxY > edgeNick.maxY)
    }
}
