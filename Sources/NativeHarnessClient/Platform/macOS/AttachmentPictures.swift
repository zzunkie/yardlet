import Foundation

enum AttachmentPictures {
    static let redraw: AttachmentCheck.Redraw = { picture, kind in
        await Task.detached(priority: .userInitiated) {
            PersonalAgentImagePreparation.draw(picture, as: kind == .jpeg ? .jpeg : .png, limit: nil)
        }.value
    }
}
