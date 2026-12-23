import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinAppSDK
import WinUI

@MainActor
enum ImageActions {
    static func package(_ data: Data) async -> DataPackage? {
        do {
            let package = DataPackage()
            package.requestedOperation = .copy
            guard let picture = try await stream(data) else { return nil }
            try package.setBitmap(RandomAccessStreamReference.createFromStream(picture))
            if ImageFileKind(head: data) == .png, let original = try await stream(data) { try package.setData("PNG", original) }
            return package
        } catch {
            QAEventLog.shared.write("image not copied: \(error)")
            return nil
        }
    }

    private static var saveTitle: String { L10n.string("Save Image…").trimmingCharacters(in: CharacterSet(charactersIn: "…")) }

    @discardableResult
    static func copy(_ data: Data) async -> Bool {
        guard let package = await package(data) else { return false }
        return (try? Clipboard.setContentWithOptions(package, ClipboardContentOptions())) == true
    }

    @discardableResult
    static func save(_ data: Data, name: String, over root: XamlRoot?) -> (any Swift.Error)? {
        let window = root?.contentIslandEnvironment?.appWindowId.value ?? 0
        guard let file = WindowsFolderPicker.chooseSavePlace(window: window, title: saveTitle,
                                                             name: ImageFileKind.fileName(for: name, data: data)) else { return nil }
        do {
            try data.write(to: file, options: .atomic)
            QAEventLog.shared.write("image saved: \(data.count) bytes")
            return nil
        } catch {
            QAEventLog.shared.write("image not saved: \(error)")
            return error
        }
    }

    static func root(of menu: MenuFlyout) -> @MainActor () -> XamlRoot? {
        final class Place { var root: XamlRoot? }
        let place = Place()
        menu.opening.addHandler { sender, _ in place.root = (sender as? FlyoutBase)?.target?.xamlRoot }
        return { place.root }
    }

    static func add(to menu: MenuFlyout, name: String, root: @escaping @MainActor () -> XamlRoot?,
                    data: @escaping @MainActor () async -> Data?) {
        menu.items.append(TaskActions.item(L10n.string("Copy Image")) {
            Task { if let data = await data() { await copy(data) } }
        })
        menu.items.append(TaskActions.item(L10n.string("Save Image…")) {
            Task {
                guard let data = await data(), let error = save(data, name: name, over: root()) else { return }
                tell(error, over: root())
            }
        })
    }

    private static func stream(_ data: Data) async throws -> InMemoryRandomAccessStream? {
        let stream = InMemoryRandomAccessStream()
        let writer = DataWriter(try stream.getOutputStreamAt(0))
        try writer.writeBytes([UInt8](data))
        _ = try await writer.storeAsync()?.get()
        _ = try writer.detachStream()
        try stream.seek(0)
        return stream
    }

    private static func tell(_ error: any Swift.Error, over root: XamlRoot?) {
        guard let root else { return }
        let dialog = ContentDialog()
        dialog.title = saveTitle
        dialog.content = error.localizedDescription
        dialog.closeButtonText = L10n.string("Close")
        dialog.xamlRoot = root
        Task { _ = try? await dialog.showAsync()?.get() }
    }
}

extension ConversationPicture {
    @MainActor
    func originalData() async -> Data? {
        if let inlineData { return inlineData }
        guard let file else { return nil }
        return await Self.read(file)
    }

    @concurrent private nonisolated static func read(_ file: URL) async -> Data? {
        try? Data(contentsOf: file, options: .mappedIfSafe)
    }
}
