import Foundation
import CoreGraphics
import AppKit
import ApplicationServices
import ScreenCaptureKit

public struct WindowCandidate: Sendable, Equatable {
    public let windowID: CGWindowID
    public let ownerName: String
    public let title: String
    /// Frame in display-local top-left points.
    public let frame: CGRect
    /// True when the window extends past the display bounds (corners are clipped, treat as square).
    public let isClippedByDisplay: Bool

    public init(windowID: CGWindowID, ownerName: String, title: String, frame: CGRect, isClippedByDisplay: Bool = false) {
        self.windowID = windowID
        self.ownerName = ownerName
        self.title = title
        self.frame = frame
        self.isClippedByDisplay = isClippedByDisplay
    }
}

public struct CapturedDisplay: @unchecked Sendable {
    public let displayID: CGDirectDisplayID
    public let screenFrame: CGRect     // AppKit global coordinates (bottom-left origin)
    public let displayBounds: CGRect   // CG global coordinates (top-left origin, points)
    public let scaleFactor: CGFloat
    public let image: CGImage
    public let windows: [WindowCandidate]
}

public enum ScreenCaptureError: Error, LocalizedError, Equatable {
    case noDisplayFound
    case permissionDenied
    case captureFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noDisplayFound:
            return L10n.tr("error.capture.no_display")
        case .permissionDenied:
            return L10n.tr("error.capture.permission_denied")
        case .captureFailed(let msg):
            return L10n.tr("error.capture.failed", msg)
        }
    }
}

/// Captures macOS displays via ScreenCaptureKit and enumerates on-screen windows for smart snapping.
public enum ScreenCaptureService {
    /// Checks whether the app currently has Screen Recording permission.
    public static func hasScreenRecordingPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    /// Prompts for Screen Recording permission if not yet granted and registers the app in TCC.
    @discardableResult
    public static func requestScreenRecordingPermission() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    /// Opens macOS System Settings directly to Privacy & Security → Screen & System Audio Recording.
    @MainActor
    public static func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Checks whether Accessibility permission is granted (used for synthetic Auto-Scroll events).
    public static func hasAccessibilityPermission() -> Bool {
        AXIsProcessTrusted()
    }

    /// Prompts for Accessibility permission and registers the app in System Settings → Accessibility.
    @discardableResult
    public static func requestAccessibilityPermission() -> Bool {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// Opens macOS System Settings directly to Privacy & Security → Accessibility.
    @MainActor
    public static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Returns `true` when `error` represents a Screen Recording / ScreenCaptureKit TCC denial.
    public static func isPermissionDeniedError(_ error: Error) -> Bool {
        if let captureError = error as? ScreenCaptureError, captureError == .permissionDenied {
            return true
        }
        let nsError = error as NSError
        return nsError.domain == SCStreamErrorDomain && nsError.code == SCStreamError.userDeclined.rawValue
    }

    private struct ActiveScreenSnapshot: Sendable {
        let displayID: CGDirectDisplayID
        let frame: CGRect
        let scaleFactor: CGFloat
        let supportsDisplayP3: Bool
    }

    @MainActor
    private static func activeScreenSnapshot() -> ActiveScreenSnapshot? {
        let mouseLoc = NSEvent.mouseLocation
        let targetScreen = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let screen = targetScreen,
              let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        return ActiveScreenSnapshot(
            displayID: CGDirectDisplayID(screenNumber.uint32Value),
            frame: screen.frame,
            scaleFactor: screen.backingScaleFactor,
            supportsDisplayP3: screen.canRepresent(.p3)
        )
    }

    /// Captures the display containing the current mouse cursor (or primary display).
    public static func captureActiveDisplay(excludingOwnPID: Bool = true) async throws -> CapturedDisplay {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            if isPermissionDeniedError(error) {
                throw ScreenCaptureError.permissionDenied
            }
            throw error
        }

        guard let screenSnap = await activeScreenSnapshot() else {
            throw ScreenCaptureError.noDisplayFound
        }
        guard let scDisplay = content.displays.first(where: { $0.displayID == screenSnap.displayID }) ?? content.displays.first else {
            throw ScreenCaptureError.noDisplayFound
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let excludedApps = excludingOwnPID ? content.applications.filter { $0.processID == ownPID } : []
        let filter = SCContentFilter(display: scDisplay, excludingApplications: excludedApps, exceptingWindows: [])

        let scale = screenSnap.scaleFactor
        let displayMode = CGDisplayCopyDisplayMode(scDisplay.displayID)
        let config = SCStreamConfiguration()
        config.width = displayMode?.pixelWidth ?? Int((CGFloat(scDisplay.width) * scale).rounded())
        config.height = displayMode?.pixelHeight ?? Int((CGFloat(scDisplay.height) * scale).rounded())
        config.scalesToFit = false
        config.captureResolution = .best
        config.colorSpaceName = screenSnap.supportsDisplayP3 ? CGColorSpace.displayP3 : CGColorSpace.sRGB
        config.showsCursor = false
        config.capturesAudio = false
        config.pixelFormat = kCVPixelFormatType_32BGRA

        let cgImage: CGImage
        do {
            cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            if isPermissionDeniedError(error) {
                throw ScreenCaptureError.permissionDenied
            }
            throw error
        }
        let displayBounds = CGDisplayBounds(scDisplay.displayID)
        let windows = enumerateVisibleWindows(on: displayBounds, excludingPID: excludingOwnPID ? ownPID : nil)

        return CapturedDisplay(
            displayID: scDisplay.displayID,
            screenFrame: screenSnap.frame,
            displayBounds: displayBounds,
            scaleFactor: scale,
            image: cgImage,
            windows: windows
        )
    }

    /// Captures a specific screen region (in CG top-left global points) — used for scrolling long screenshots.
    public static func captureRegion(
        displayID: CGDirectDisplayID,
        sourceRectInDisplayPoints: CGRect,
        scaleFactor: CGFloat,
        excludingOwnPID: Bool = true
    ) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
            throw ScreenCaptureError.noDisplayFound
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let excludedApps = excludingOwnPID ? content.applications.filter { $0.processID == ownPID } : []
        let filter = SCContentFilter(display: scDisplay, excludingApplications: excludedApps, exceptingWindows: [])

        let config = SCStreamConfiguration()
        config.sourceRect = sourceRectInDisplayPoints
        config.width = max(2, Int((sourceRectInDisplayPoints.width * scaleFactor).rounded()))
        config.height = max(2, Int((sourceRectInDisplayPoints.height * scaleFactor).rounded()))
        config.showsCursor = false
        config.capturesAudio = false
        config.pixelFormat = kCVPixelFormatType_32BGRA

        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    /// Default hover corner radius before single-window alpha capture resolves.
    /// Measured on macOS 27.3 (Finder, Safari, TextEdit, System Settings, unified/preference toolbars):
    /// continuous squircle contour best-fits circular radius 16pt (`row0 = 17.5pt`, `diag = 5.0pt`).
    public static var defaultWindowCornerRadius: CGFloat {
        if #available(macOS 26, *) {
            return 16
        }
        return 10
    }

    /// Captures a single window image with `ignoreShadowsSingleWindow = true` so callers can extract
    /// its exact alpha channel for transparent rounded window corners.
    public static func captureWindowAlphaSource(windowID: CGWindowID, scaleFactor: CGFloat) async -> CGImage? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let scWindow = content.windows.first(where: { $0.windowID == windowID }) else {
            return nil
        }
        let filter = SCContentFilter(desktopIndependentWindow: scWindow)
        let config = SCStreamConfiguration()
        config.width = max(2, Int((scWindow.frame.width * scaleFactor).rounded()))
        config.height = max(2, Int((scWindow.frame.height * scaleFactor).rounded()))
        config.scalesToFit = false
        config.captureResolution = .best
        config.ignoreShadowsSingleWindow = true
        config.showsCursor = false
        config.capturesAudio = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    /// Estimates the best-fit circular corner radius in points from a single-window alpha image
    /// by fitting the top-left alpha contour across multiple scanlines. Returns 0 if square or unreadable.
    public static func estimateCornerRadius(fromAlphaImage image: CGImage, scaleFactor: CGFloat) -> CGFloat {
        let s = max(1, scaleFactor)
        let w = image.width
        let h = image.height
        let probe = min(w / 2, h / 2, Int((40 * s).rounded()))
        guard probe >= 4 else { return 0 }

        var alpha = [UInt8](repeating: 0, count: probe * probe)
        let grayCS = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &alpha,
            width: probe,
            height: probe,
            bitsPerComponent: 8,
            bytesPerRow: probe,
            space: grayCS,
            bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
        ) else { return 0 }

        guard let topLeft = image.cropping(to: CGRect(x: 0, y: 0, width: probe, height: probe)) else { return 0 }
        ctx.draw(topLeft, in: CGRect(x: 0, y: 0, width: probe, height: probe))

        var row0 = 0
        while row0 < probe && alpha[row0] < 128 { row0 += 1 }
        guard row0 >= Int((2 * s).rounded()) else { return 0 }

        let maxY = min(probe - 1, row0)
        let step = max(1, Int((2 * s).rounded()))
        var samples: [(yPt: Double, xPt: Double)] = []
        var yPx = 0
        while yPx <= maxY {
            var xPx = 0
            while xPx < probe && alpha[yPx * probe + xPx] < 128 { xPx += 1 }
            samples.append((Double(yPx) / Double(s), Double(xPx) / Double(s)))
            yPx += step
        }

        let maxCandidate = max(4, min(32, Int((Double(row0) / Double(s)).rounded()) + 2))
        var bestR = Int((Double(row0) / Double(s)).rounded())
        var bestErr = Double.greatestFiniteMagnitude
        for candidate in 2...maxCandidate {
            let r = Double(candidate)
            var err = 0.0
            for (y, ax) in samples {
                let cx = y < r ? (r - sqrt(max(0, r * r - (r - y) * (r - y)))) : 0.0
                err += abs(cx - ax)
            }
            if err < bestErr {
                bestErr = err
                bestR = candidate
            }
        }
        return CGFloat(bestR)
    }

    /// Lists visible normal-layer windows intersecting `displayBounds`, ordered front-to-back.
    public static func enumerateVisibleWindows(on displayBounds: CGRect, excludingPID: pid_t? = nil) -> [WindowCandidate] {
        guard let rawList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var result: [WindowCandidate] = []
        for info in rawList {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            if let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid == excludingPID { continue }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0.01 { continue }
            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width >= 30, bounds.height >= 30 else { continue }
            let clipped = bounds.intersection(displayBounds)
            guard !clipped.isNull, clipped.width >= 30, clipped.height >= 30 else { continue }

            let isClipped = abs(clipped.width - bounds.width) > 1 || abs(clipped.height - bounds.height) > 1
            // Convert to display-local top-left coordinates.
            let local = CGRect(
                x: clipped.minX - displayBounds.minX,
                y: clipped.minY - displayBounds.minY,
                width: clipped.width,
                height: clipped.height
            )
            let wid = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value ?? 0
            let owner = info[kCGWindowOwnerName as String] as? String ?? ""
            let title = info[kCGWindowName as String] as? String ?? ""
            result.append(WindowCandidate(windowID: wid, ownerName: owner, title: title, frame: local, isClippedByDisplay: isClipped))
        }
        return result
    }
}
