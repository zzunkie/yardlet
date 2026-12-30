import WinUI

@MainActor
final class RailComputerPicture {
    private let image = Image()
    private var place: Border?
    private var key: String?
    private var reads = 0
    private var shown = 0

    func framed(_ picture: ConversationPicture) -> Border {
        place?.child = nil
        let next = RailBrowserPicture.frame(image)
        place = next
        guard key != picture.key else { return next }
        key = picture.key
        reads += 1
        let read = reads
        Task { [weak self] in
            let bitmap = BitmapImage()
            guard await ConversationImages.read(picture, upTo: 640, into: bitmap), let self, read > self.shown else { return }
            self.shown = read
            self.image.source = bitmap
        }
        return next
    }

    func hide() {
        guard key != nil else { return }
        key = nil
        shown = reads
        image.source = nil
    }
}
