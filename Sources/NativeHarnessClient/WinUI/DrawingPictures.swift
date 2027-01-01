import Foundation
import YardletRemote

@MainActor
enum DrawingPictures {
    nonisolated static let sizeLimit = 4_000_000
    private nonisolated static let longestSide: CGFloat = 30_000

    static func picture(of data: Data) async -> MermaidDiagram? {
        guard data.count <= sizeLimit, isDrawing(data) else { return nil }
        return await drawn(data)
    }

    nonisolated static func isDrawing(_ data: Data) -> Bool {
        ImageFileKind(head: data) == .svg
    }

    static func picture(of picture: ConversationPicture) async -> MermaidDiagram? {
        if let data = picture.inlineData { return await self.picture(of: data) }
        guard let file = picture.file, let data = await source(at: file) else { return nil }
        return await drawn(data)
    }

    private static func drawn(_ data: Data) async -> MermaidDiagram? {
        let key = MermaidDiagrams.Key(source: await text(data), isDark: false)
        guard case let .diagram(drawing)? = await MermaidDiagrams.drawings.result(for: key) else { return nil }
        return drawing
    }

    @concurrent private nonisolated static func text(_ data: Data) async -> String { data.base64EncodedString() }

    @concurrent nonisolated static func source(at file: URL) async -> Data? {
        guard let opened = try? FileHandle.reading(file) else { return nil }
        defer { try? opened.close() }
        guard let head = try? opened.read(upToCount: ImageFileKind.drawingHeadLength), isDrawing(head) else { return nil }
        let rest = (try? opened.read(upToCount: sizeLimit)) ?? Data()
        return head.count + rest.count <= sizeLimit ? head + rest : nil
    }

    nonisolated static let script = """
    const out = document.getElementById('diagram');
    out.replaceChildren();
    const image = new Image();
    image.decoding = 'sync';
    const isRead = await new Promise(done => {
      image.onload = () => done(true);
      image.onerror = () => done(false);
      image.src = 'data:image/svg+xml;base64,' + source;
    });
    if (!isRead) { return { error: 'Not a drawing' }; }
    let width = image.naturalWidth, height = image.naturalHeight;
    const words = new TextDecoder().decode(Uint8Array.from(atob(source), letter => letter.charCodeAt(0)));
    const root = new DOMParser().parseFromString(words, 'image/svg+xml').documentElement;
    const box = root.viewBox && root.viewBox.baseVal;
    const isOpen = name => { const length = root.getAttribute(name); return !length || length.trim().endsWith('%'); };
    if (box && box.width > 0 && box.height > 0 && isOpen('width') && isOpen('height')) {
      width = box.width;
      height = box.height;
    }
    const longest = Math.max(width, height);
    if (!(longest > 0)) { return { error: 'No size' }; }
    const enlarged = Math.min(64, Math.min(2000, Math.max(512, longest)) / longest);
    width = Math.max(1, width * enlarged);
    height = Math.max(1, height * enlarged);
    image.style.display = 'block';
    image.style.width = width + 'px';
    image.style.height = height + 'px';
    out.appendChild(image);
    return { width, height, enlarged, scale: window.devicePixelRatio || 1 };
    """

    nonisolated static func size(of drawn: CGSize, enlarged: CGFloat) -> CGSize {
        guard enlarged > 0 else { return drawn }
        let scale = min(1 / enlarged, longestSide / max(drawn.width, drawn.height))
        return CGSize(width: max(1, (drawn.width * scale).rounded()), height: max(1, (drawn.height * scale).rounded()))
    }
}

extension MermaidDiagram {
    var pixels: ImagePixelSize { ImagePixelSize(width: Int(saturating: size.width), height: Int(saturating: size.height)) }
}
