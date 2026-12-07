import AppKit
import Foundation
import ScreenCaptureKit
import YardletAgentTools

@MainActor
enum HelperCapture {
    static func capture(pid: Int32, window number: UInt32, longestEdge: Int,
                        region: ComputerUseRect?) async throws -> ComputerUseCapture {
        try HelperAccess.require(.screenRecording)
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let window = content.windows.first(where: {
            $0.windowID == number && $0.owningApplication?.processID == pid
        }) else {
            throw ComputerUseHelperFailure(.windowNotFound, "the window is gone")
        }
        guard window.isOnScreen else {
            throw ComputerUseHelperFailure(.failed, "the window is minimized or on another Space, so it has no picture")
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let scale = max(1, Double(filter.pointPixelScale))
        let frame = window.frame
        let whole = CGRect(origin: .zero, size: frame.size)
        let source = region.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height).intersection(whole) }
            ?? whole
        guard !source.isNull, source.width >= 1, source.height >= 1 else {
            throw ComputerUseHelperFailure(.failed, "the region lies outside the window")
        }
        let native = CGSize(width: source.width * scale, height: source.height * scale)
        let shrink = min(1, Double(longestEdge) / max(native.width, native.height, 1))
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int((native.width * shrink).rounded()))
        configuration.height = max(1, Int((native.height * shrink).rounded()))
        if region != nil { configuration.sourceRect = source }
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        configuration.capturesAudio = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw ComputerUseHelperFailure(.failed, "the picture could not be encoded")
        }
        return ComputerUseCapture(
            png: png, pixelWidth: image.width, pixelHeight: image.height,
            window: ComputerUseRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height),
            source: ComputerUseRect(x: source.minX, y: source.minY, width: source.width, height: source.height),
            backingScale: scale)
    }
}
