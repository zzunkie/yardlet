import Foundation
@_spi(WinRTInternal) import WindowsFoundation
@_spi(WinRTInternal) import WinUI

enum XamlSetters {
    struct Released: Swift.Error, CustomStringConvertible {
        var description: String { "the element has no WinRT object" }
    }

    @MainActor
    static func setPadding(_ padding: Thickness, on border: Border) throws {
        guard let inner = border._inner else { throw Released() }
        let abi: __ABI_Microsoft_UI_Xaml_Controls.IBorder = try inner.QueryInterface()
        try abi.put_Padding(padding)
    }

    @MainActor
    static func set(corners: CornerRadius, padding: Thickness, onControl object: DependencyObject) throws {
        let abi: __ABI_Microsoft_UI_Xaml_Controls.IControl = try object.thisPtr.QueryInterface()
        try abi.put_CornerRadius(corners)
        try abi.put_Padding(padding)
    }
}

@MainActor
final class TitleBarPaddingApplier {
    private(set) var applied: TitleBarLayout?
    private(set) var attempts = 0
    private var refused: TitleBarLayout?
    private var isApplying = false
    private let set: @MainActor (TitleBarLayout) throws -> Void
    private let log: @MainActor (String) -> Void

    init(set: @escaping @MainActor (TitleBarLayout) throws -> Void, log: @escaping @MainActor (String) -> Void) {
        self.set = set
        self.log = log
    }

    func apply(_ layout: TitleBarLayout) {
        guard !isApplying, layout != applied else { return }
        isApplying = true
        defer { isApplying = false }
        attempts += 1
        do {
            try set(layout)
            applied = layout
            refused = nil
        } catch {
            guard layout != refused else { return }
            refused = layout
            log("title bar: padding \(layout.leading), \(layout.trailing) refused: \(error)")
        }
    }
}
