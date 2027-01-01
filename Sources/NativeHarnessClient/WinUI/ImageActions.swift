import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinAppSDK
import WinUI
import YardletRemote

@MainActor
enum ImageActions {
    static func package(_ data: Data) async -> DataPackage? {
        do {
            let package = DataPackage()
            package.requestedOperation = .copy
            try package.setBitmap(RandomAccessStreamReference.createFromStream(try await WindowsStreams.stream(data)))
            if ImageFileKind(head: data) == .png { try package.setData("PNG", try await WindowsStreams.stream(data)) }
            return package
        } catch {
            QAEventLog.shared.write("image not copied: \(QAEventLog.masked(error))")
            return nil
        }
    }

    private static var saveTitle: String { L10n.string("Save Image…").trimmingCharacters(in: CharacterSet(charactersIn: "…")) }

    @discardableResult
    static func copy(_ data: Data?) async -> Bool {
        guard let data, let package = await package(DrawingPictures.picture(of: data)?.png ?? data),
              WindowsKeptCopies.put(package) else {
            WindowsBeep.refuse(data == nil ? L10n.string("The image could not be opened.") : ConversationStyle.notCopied,
                               about: .copying)
            return false
        }
        LocalRefusals.shared.clear(.copying)
        return true
    }

    nonisolated static func savedName(for name: String, data: Data) -> String {
        let whole = ImageFileKind.fileName(for: name, data: data), longest = 120
        let ending = "." + (whole as NSString).pathExtension
        var stem = whole.dropLast(ending.count)
        guard stem.utf16.count > longest else { return whole }
        stem = stem.prefix(longest)
        while stem.utf16.count > longest { stem.removeLast() }
        return stem.trimmingCharacters(in: .whitespaces) + ending
    }

    @discardableResult
    static func save(_ data: Data, name: String, source: URL? = nil, over root: XamlRoot?) async -> (any Swift.Error)? {
        let window = root?.contentIslandEnvironment?.appWindowId.value ?? 0
        guard let file = await WindowsFolderPicker.chooseSavePlace(window: window, title: saveTitle,
                                                                   name: savedName(for: name, data: data)) else { return nil }
        do {
            try await Task.detached(priority: .userInitiated) { try KeptFile.replace(file, with: data) }.value
            MailAttachmentFiles.keepMark(from: source, on: file)
            QAEventLog.shared.write("image saved: \(data.count) bytes")
            return nil
        } catch {
            QAEventLog.shared.write("image not saved: \(QAEventLog.masked(error))")
            return error
        }
    }

    static func root(of menu: MenuFlyout) -> @MainActor () -> XamlRoot? {
        final class Place { var root: XamlRoot? }
        let place = Place()
        menu.opening.addHandler { sender, _ in place.root = (sender as? FlyoutBase)?.target?.xamlRoot }
        return { place.root }
    }

    static func add(to menu: MenuFlyout, name: String, source: URL? = nil, root: @escaping @MainActor () -> XamlRoot?,
                    data: @escaping @MainActor () async -> Data?) {
        menu.items.append(TaskActions.item(L10n.string("Copy Image")) {
            Task { await copy(data()) }
        })
        menu.items.append(TaskActions.item(L10n.string("Save Image…")) {
            Task {
                let root = root()
                guard let data = await data() else { return WindowsBeep.refuse(L10n.string("The image could not be opened.")) }
                if let error = await save(data, name: name, source: source, over: root) { tell(error, over: root) }
            }
        })
    }

    private static func tell(_ error: any Swift.Error, over root: XamlRoot?) {
        guard let root else { return }
        let dialog = ContentDialog()
        dialog.title = saveTitle
        dialog.content = error.localizedDescription
        dialog.closeButtonText = L10n.string("Close")
        dialog.place(over: root)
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
