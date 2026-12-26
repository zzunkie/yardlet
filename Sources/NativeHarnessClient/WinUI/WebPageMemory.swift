import Foundation
@_spi(WinRTInternal) @preconcurrency import WebView2Core
@preconcurrency import WindowsFoundation

struct WebPageSignals: Equatable {
    var isLoading = false
    var isCapturing = false
    var hasPlayedSound = false
    var isMuted = false
    var isPosted = false
    var hasDevTools = false
    var mayNotify = false

    func refusal(urgent: Bool) -> String? {
        if isLoading { return "loading" }
        if isCapturing { return "capturing" }
        if hasPlayedSound, !isMuted { return "audible" }
        if isPosted { return "post" }
        if hasDevTools { return "devtools" }
        return mayNotify && !urgent ? "notifications" : nil
    }
}

struct WebPageAnswer: Equatable {
    static let script = """
        (function(){var r=0,shut=0,held=0;
        function look(d){var m=d.querySelectorAll('audio,video');
        for(var i=0;i<m.length;i++){var e=m[i];if(!e.paused&&!e.ended&&!e.muted&&e.volume>0)r|=1;}
        var f=d.querySelectorAll('input,textarea,select');
        for(var j=0;j<f.length&&!(r&2);j++){var x=f[j];if(x.disabled)continue;var t=(x.type||'').toLowerCase();
        if(x.tagName==='SELECT'){for(var k=0;k<x.options.length;k++){
        if(x.options[k].selected!==x.options[k].defaultSelected){r|=2;break;}}}
        else if(t==='checkbox'||t==='radio'){if(x.checked!==x.defaultChecked)r|=2;}
        else if(t==='file'){if(x.files&&x.files.length)r|=2;}
        else if(t!=='hidden'&&t!=='submit'&&t!=='button'&&t!=='reset'&&t!=='image'&&!x.readOnly&&x.value!==x.defaultValue)r|=2;}
        if(d.contentType==='application/pdf')r|=4;
        var w=d.defaultView,n=w?w.length:0;
        for(var c=0;c<n;c++){var inner=null;try{inner=w[c].document}catch(e){}if(inner)look(inner);else shut++;}}
        look(document);
        if(window.parent!==window)try{held=window.parent.document?8:0}catch(e){}
        return r+held+16*shut;})()
        """

    var isPlaying = false
    var isEdited = false
    var isPDF = false
    var isReadByParent = false
    var shutFrames = 0

    init?(_ result: String) {
        guard let flags = Int(result), flags >= 0 else { return nil }
        isPlaying = flags & 1 != 0
        isEdited = flags & 2 != 0
        isPDF = flags & 4 != 0
        isReadByParent = flags & 8 != 0
        shutFrames = flags >> 4
    }

    static func refusal(_ page: WebPageAnswer?, frames: [WebPageAnswer?], isMuted: Bool, allowsForm: Bool) -> String? {
        guard let page else { return "unread" }
        let apart = frames.compactMap(\.self).filter { !$0.isReadByParent }, read = [page] + apart
        if read.contains(where: \.isPDF) { return "pdf" }
        guard read.reduce(0, { $0 + $1.shutFrames }) <= apart.count else { return "unread" }
        if !isMuted, read.contains(where: \.isPlaying) { return "media" }
        return !allowsForm && read.contains(where: \.isEdited) ? "form" : nil
    }
}

@MainActor
final class WebPageFrames {
    private var frames: [UInt32: CoreWebView2Frame] = [:]

    func follow(_ core: CoreWebView2) throws {
        let page4: WebViewABI.ICoreWebView2_4 = try WebViewCalls.interface(of: core)
        _ = try page4.add_FrameCreated { [weak self] _, args in
            if let frame = args?.frame { self?.keep(frame) }
        }
    }

    func forget() { frames = [:] }

    func answers(to script: String, from core: CoreWebView2) async -> (page: String?, frames: [String?]) {
        let page = try? core.executeScriptAsync(script)
        let asked = frames.values.map { try? $0.executeScriptAsync(script) }
        let answer = try? await page?.get()
        var answers: [String?] = []
        for question in asked { answers.append(try? await question?.get()) }
        return (answer, answers)
    }

    private func keep(_ frame: CoreWebView2Frame) {
        let id = frame.frameId
        frames[id] = frame
        frame.destroyed.addHandler { [weak self] _, _ in
            Task { @MainActor in self?.frames[id] = nil }
        }
    }
}
