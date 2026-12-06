import AppKit

extension NSTextView {
    func releaseTextKitLayout() {
        textLayoutManager?.textContainer = nil
    }
}
