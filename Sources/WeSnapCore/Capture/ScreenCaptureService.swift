import Foundation
import CoreGraphics
import AppKit
import ApplicationServices
import ScreenCaptureKit

public struct WindowCandidate: Sendable {
    public let windowID: CGWindowID
    public let ownerName: String
    public let title: String
    /// Frame in global top-left display points (matching CGWindowList / ScreenCaptureKit coordinates).
    public let frame: CGRect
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
            result.append(WindowCandidate(windowID: wid, ownerName: owner, title: title, frame: local))
        }
        return result
    }
}
