import SwiftUI

struct MailAttachmentPage: View {
    let url: URL
    @State private var html: String?
    @State private var height: CGFloat = 0
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            if let html {
                MailHTMLBody(html: html, allowsRemoteContent: false, openLink: { openURL($0) }, height: $height)
                    .frame(height: max(height, 1))
                    .padding(16)
            }
        }
        .background(Color.white)
        .task(id: url) {
            html = nil
            height = 0
            let url = url
            html = await Task.detached(priority: .userInitiated) {
                (try? Data(contentsOf: url)).map(MailHTMLDocument.html(of:)) ?? ""
            }.value
        }
    }
}
