import CoreGraphics
@testable import NativeHarnessClient

extension TranscriptReadingTracker {
    func place(_ id: String, at frame: CGRect?) {
        let others = rowFrame
        rowFrame = { $0 == id ? frame : others?($0) }
    }
}
