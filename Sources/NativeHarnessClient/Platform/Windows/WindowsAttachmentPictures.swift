import Foundation

enum WindowsAttachmentPictures {
    static let redraw: AttachmentCheck.Redraw = { picture, kind in
        await Task.detached(priority: .userInitiated) {
            await PersonalAgentImagePreparation.redraw(picture, as: kind == .jpeg ? .jpeg : .png, side: nil)
        }.value
    }
}
