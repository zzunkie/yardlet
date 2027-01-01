import SwiftUI

struct MailAttachmentPage: View {
    let url: URL
    var isDrawing = false
    var openLink: (URL) -> Void = { _ in }
    @State private var html: String?
    @State private var height: CGFloat = 0

    var body: some View {
        ScrollView {
            if let html {
                MailHTMLBody(html: html, allowsRemoteContent: false, openLink: openLink, height: $height)
                    .frame(height: max(height, 1))
                    .padding(16)
            }
        }
        .background(Color.white)
        .task(id: url) {
            html = nil
            height = 0
            let url = url, isDrawing = isDrawing
            html = await Task.detached(priority: .userInitiated) {
                (try? Data(contentsOf: url)).map(isDrawing ? MailHTMLDocument.drawing : MailHTMLDocument.html(of:)) ?? ""
            }.value
        }
    }
}
