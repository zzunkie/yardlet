import Foundation
import YardletRemote

@MainActor
final class RemoteTabCopies {
    let binding = "__yardletCopy" + String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12))
    var control: String { binding + "Answer" }
    var isWatched: (BrowserTab) -> Bool = { _ in false }
    var deliver: (BrowserTab, String, RemoteTabPermit) -> Void = { _, _, _ in }
    var carriesFilledValue: (String) -> Bool = { _ in true }
    var showsPage: (BrowserTab) async -> Bool = { _ in false }

    private struct Hook {
        var tab: BrowserTab
        var observer: UUID
        var script: String?
        var installing: Task<Void, Never>?
    }

    private var hooks: [BrowserTabID: Hook] = [:]
    private var contexts: [BrowserTabID: Set<Int64>] = [:]
    private var inputs: [BrowserTabID: (permit: RemoteTabPermit, at: ContinuousClock.Instant)] = [:]
    private var prints: [BrowserTabID: RemoteTabPermit?] = [:]

    func setWatched(_ watched: Bool, tab: BrowserTab) {
        if watched {
            guard hooks[tab.id] == nil, !tab.isClosed else { return }
            let observer = tab.devTools.observeEvents { [weak self, weak tab] method, params in
                guard method == "Runtime.bindingCalled", let self, let tab,
                      params["name"]?.stringValue == self.binding else { return }
                self.pageSaid(params["payload"]?.stringValue ?? "", context: params["executionContextId"]?.integerValue, on: tab)
            }
            hooks[tab.id] = Hook(tab: tab, observer: observer)
            hooks[tab.id]?.installing = Task { [weak self] in await self?.install(on: tab, hook: observer) }
        } else if let hook = hooks.removeValue(forKey: tab.id) {
            inputs[tab.id] = nil
            guard !tab.isClosed else {
                hook.installing?.cancel()
                contexts[tab.id] = nil
                return tab.devTools.stopObservingEvents(hook.observer)
            }
            Task { [weak self] in await self?.uninstall(hook) }
        }
    }

    func forget(_ tab: BrowserTab) {
        contexts[tab.id] = nil
        inputs[tab.id] = nil
        prints[tab.id] = nil
        guard let hook = hooks.removeValue(forKey: tab.id) else { return }
        hook.installing?.cancel()
        tab.devTools.stopObservingEvents(hook.observer)
    }

    private func install(on tab: BrowserTab, hook: UUID) async {
        let devTools = tab.devTools
        let timeout = RemoteTabBridge.inputTimeout
        _ = try? await devTools.send("Page.enable", timeout: timeout)
        _ = try? await devTools.send("Runtime.addBinding", ["name": .string(binding)], timeout: timeout)
        let source = Self.hookScript(binding: binding, control: control)
        let added = try? await devTools.send("Page.addScriptToEvaluateOnNewDocument", ["source": .string(source)], timeout: timeout)
        let script = added?["identifier"]?.stringValue
        guard !Task.isCancelled, hooks[tab.id]?.observer == hook else {
            if let script {
                _ = try? await devTools.send("Page.removeScriptToEvaluateOnNewDocument", ["identifier": .string(script)], timeout: timeout)
            }
            return
        }
        hooks[tab.id]?.script = script
        _ = try? await devTools.send("Runtime.evaluate", ["expression": .string(source)], timeout: timeout)
        await call("on()", in: contexts[tab.id] ?? [], of: tab)
    }

    func pageLoaded(_ tab: BrowserTab) {
        guard let hook = hooks[tab.id], hook.script != nil else { return }
        let source = Self.hookScript(binding: binding, control: control)
        Task {
            _ = try? await tab.devTools.send("Runtime.evaluate", ["expression": .string(source)], timeout: RemoteTabBridge.inputTimeout)
        }
    }

    private func uninstall(_ hook: Hook) async {
        let tab = hook.tab
        let observer = tab.devTools.observeEvents { [weak self, weak tab] method, params in
            guard method == "Runtime.bindingCalled", let self, let tab, self.hooks[tab.id] == nil,
                  params["name"]?.stringValue == self.binding,
                  let context = params["executionContextId"]?.integerValue else { return }
            let payload = params["payload"]?.stringValue ?? ""
            if payload == Self.hello {
                Task { await self.call("off()", in: [context], of: tab) }
            } else if let id = Self.offer(payload)?.id {
                self.answer(id, taken: false, context: context, on: tab)
            }
        }
        tab.devTools.stopObservingEvents(hook.observer)
        defer { tab.devTools.stopObservingEvents(observer) }
        await hook.installing?.value
        let timeout = RemoteTabBridge.inputTimeout
        if let script = hook.script {
            _ = try? await tab.devTools.send("Page.removeScriptToEvaluateOnNewDocument", ["identifier": .string(script)],
                                             timeout: timeout)
        }
        guard hooks[tab.id] == nil, !tab.isClosed else { return }
        _ = try? await tab.devTools.send("Runtime.evaluate", ["expression": .string(release)], timeout: timeout)
        await call("off()", in: contexts[tab.id] ?? [], of: tab)
        if hooks[tab.id] == nil {
            _ = try? await tab.devTools.send("Runtime.removeBinding", ["name": .string(binding)], timeout: timeout)
        }
    }

    private var release: String { "globalThis[\(Self.literal(control))]?.off()" }

    private func call(_ method: String, in known: Set<Int64>, of tab: BrowserTab) async {
        for context in known {
            let answered = try? await tab.devTools.send("Runtime.evaluate", [
                "expression": .string("globalThis[\(Self.literal(control))]?.\(method)"), "contextId": .integer(context)
            ], timeout: RemoteTabBridge.inputTimeout)
            if answered == nil { contexts[tab.id]?.remove(context) }
        }
    }

    func noteInput(on tab: BrowserTab, permit: RemoteTabPermit) {
        inputs[tab.id] = (permit, .now)
    }

    func notePrint(_ printing: Bool, on tab: BrowserTab) {
        guard printing else { prints[tab.id] = nil; return }
        if prints[tab.id] == nil { prints[tab.id] = .some(devicesCopy(on: tab, within: RemoteTabCopyPermit.wait)) }
    }

    func openedPrint(on tab: BrowserTab, permit: RemoteTabPermit) -> Bool {
        guard let opener = prints[tab.id] ?? nil else { return false }
        return opener === permit && permit.isValid
    }

    func copy(on tab: BrowserTab, cut: Bool, permit: RemoteTabPermit) async throws {
        noteInput(on: tab, permit: permit)
        guard !tab.isPasswordFieldFocused else { return }
        let devTools = tab.devTools
        let timeout = RemoteTabBridge.inputTimeout
        let tree = try await devTools.send("Page.getFrameTree", [:], timeout: timeout)
        guard let frame = tree["frameTree"]?["frame"]?["id"]?.stringValue else { return }
        let world = try await devTools.send("Page.createIsolatedWorld", [
            "frameId": .string(frame), "worldName": .string(Self.worldName)
        ], timeout: timeout)
        guard let context = world["executionContextId"]?.integerValue else { return }
        let copied = try await devTools.send("Runtime.callFunctionOn", [
            "functionDeclaration": .string(Self.copyFunction), "executionContextId": .integer(context),
            "arguments": .array([.object(["value": .bool(cut)]), .object(["value": .bool(true)])]),
            "returnByValue": .bool(true), "userGesture": .bool(true)
        ], timeout: timeout)
        guard let text = copied["result"]?["value"]?["text"]?.stringValue else { return }
        send(text, from: tab, permit: permit)
    }

    private static func offer(_ payload: String) -> (id: Int64, text: String, active: Bool)? {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(payload.utf8)),
              let id = value["id"]?.integerValue, let text = value["text"]?.stringValue else { return nil }
        return (id, text, value["active"] == .bool(true))
    }

    private func pageSaid(_ payload: String, context: Int64?, on tab: BrowserTab) {
        guard let context, hooks[tab.id] != nil else { return }
        if payload == Self.hello {
            contexts[tab.id, default: []].insert(context)
            return
        }
        guard let offer = Self.offer(payload) else { return }
        guard offer.active, let permit = devicesCopy(on: tab) else {
            return answer(offer.id, taken: false, context: context, on: tab)
        }
        answer(offer.id, taken: true, context: context, on: tab)
        Task { [weak self] in
            guard let self, await self.showsPage(tab) else { return }
            self.send(offer.text, from: tab, permit: permit)
        }
    }

    private func devicesCopy(on tab: BrowserTab, within time: Duration = .seconds(RemoteProtocol.tabCopyWindow)) -> RemoteTabPermit? {
        guard let input = inputs[tab.id], input.permit.isValid, isWatched(tab), tab.remoteInputIsLast,
              ContinuousClock.now - input.at <= time else { return nil }
        return input.permit
    }

    private func answer(_ id: Int64, taken: Bool, context: Int64, on tab: BrowserTab) {
        let expression = "globalThis[\(Self.literal(control))]?.answer(\(id), \(taken))"
        Task {
            _ = try? await tab.devTools.send("Runtime.evaluate", [
                "expression": .string(expression), "contextId": .integer(context)
            ], timeout: RemoteTabBridge.inputTimeout)
        }
    }

    private func send(_ text: String, from tab: BrowserTab, permit: RemoteTabPermit) {
        guard !text.isEmpty, text.utf8.count <= RemoteProtocol.maxTabCopyBytes, !carriesFilledValue(text),
              permit.isValid, isWatched(tab) else { return }
        deliver(tab, text, permit)
    }

    private static func literal(_ text: String) -> String {
        let encoded = (try? JSONEncoder().encode(text)).map { String(decoding: $0, as: UTF8.self) }
        return encoded ?? "\"\""
    }

    static let worldName = "yardlet-remote-copy"
    static let hello = #"{"hello":1}"#

    static let copyFunction = """
        function (cut, deep) {
          let doc = document, active = doc.activeElement;
          while (deep && active) {
            if (active.shadowRoot && active.shadowRoot.activeElement) { active = active.shadowRoot.activeElement; continue; }
            let inner = null;
            if (active.tagName === 'IFRAME' || active.tagName === 'FRAME') { try { inner = active.contentDocument; } catch (e) {} }
            if (!inner) break;
            doc = inner;
            active = inner.activeElement;
          }
          const view = doc.defaultView || window;
          const secret = element => {
            if (!element || element.nodeType !== 1) return false;
            if (element.tagName === 'INPUT' && String(element.type).toLowerCase() === 'password') return true;
            try {
              const style = view.getComputedStyle(element);
              return (style.getPropertyValue('-webkit-text-security') || 'none') !== 'none';
            } catch (e) { return false; }
          };
          if (secret(active)) return null;
          const field = active && (active.tagName === 'TEXTAREA'
            || (active.tagName === 'INPUT' && typeof active.selectionStart === 'number')) ? active : null;
          const selection = doc.getSelection();
          const node = selection && selection.anchorNode;
          const anchor = node ? (node.nodeType === 1 ? node : node.parentElement) : null;
          if (!field && secret(anchor)) return null;
          let selected = '';
          if (field) { try { selected = field.value.slice(field.selectionStart, field.selectionEnd); } catch (e) {} }
          else if (selection) { selected = String(selection); }
          const editable = field ? !field.readOnly && !field.disabled
            : Boolean((active && active.isContentEditable) || (anchor && anchor.isContentEditable));
          const target = field || (active && active.isContentEditable ? active : null) || anchor || doc.body || doc.documentElement;
          if (!target) return null;
          const data = new view.DataTransfer();
          const event = new view.ClipboardEvent(cut ? 'cut' : 'copy',
            { bubbles: true, cancelable: true, composed: true, clipboardData: data });
          let text = selected;
          if (!target.dispatchEvent(event)) text = data.getData('text/plain');
          else if (cut && selected && editable) doc.execCommand('delete');
          return text ? { text } : null;
        }
        """

    static func hookScript(binding: String, control: String) -> String {
        """
        (() => {
          const existing = globalThis[\(literal(control))];
          if (existing) { existing.on(); return; }
          const send = globalThis[\(literal(binding))];
          if (typeof send !== 'function') return;
          const copyHere = \(copyFunction);
          const writeText = globalThis.Clipboard && Clipboard.prototype.writeText;
          const write = globalThis.Clipboard && Clipboard.prototype.write;
          const execCommand = Document.prototype.execCommand;
          const activation = globalThis.UserActivation
            && Object.getOwnPropertyDescriptor(UserActivation.prototype, 'isActive');
          const userActivation = navigator.userActivation;
          const active = () => { try { return activation.get.call(userActivation) === true; } catch (e) { return false; } };
          const waiting = new Map();
          let armed = false, next = 0, copying = false;
          const offer = (text, activated = active()) => new Promise(resolve => {
            if (!armed || typeof text !== 'string' || !text) return resolve(false);
            const id = ++next;
            waiting.set(id, resolve);
            setTimeout(() => { if (waiting.delete(id)) resolve(false); }, 1000);
            try { send(JSON.stringify({ id, text, active: activated })); } catch (e) { waiting.delete(id); resolve(false); }
          });
          Object.defineProperty(globalThis, \(literal(control)), { configurable: true, value: {
            answer(id, taken) { const resolve = waiting.get(id); if (resolve) { waiting.delete(id); resolve(taken === true); } },
            on() { armed = true; try { send(\(literal(hello))); } catch (e) {} },
            off() { armed = false; for (const resolve of waiting.values()) resolve(false); waiting.clear(); }
          } });
          if (writeText) Clipboard.prototype.writeText = { writeText(data) {
            if (!armed || arguments.length < 1) return writeText.apply(this, arguments);
            const self = this, args = arguments;
            return offer(String(data)).then(taken => taken ? undefined : writeText.apply(self, args));
          } }.writeText;
          if (write) Clipboard.prototype.write = { write(items) {
            if (!armed || arguments.length < 1) return write.apply(this, arguments);
            const self = this, args = arguments, activated = active();
            return (async () => {
              let text = null;
              try {
                for (const item of items) {
                  if (item.types.includes('text/plain')) { text = await (await item.getType('text/plain')).text(); break; }
                }
              } catch (e) {}
              if (text !== null && await offer(text, activated)) return undefined;
              return write.apply(self, args);
            })();
          } }.write;
          Document.prototype.execCommand = { execCommand(command) {
            const kind = String(command).toLowerCase();
            if (!armed || copying || this !== document || (kind !== 'copy' && kind !== 'cut')) return execCommand.apply(this, arguments);
            copying = true;
            let copied = null;
            try { copied = copyHere(kind === 'cut', false); } catch (e) {} finally { copying = false; }
            if (!copied) return false;
            offer(copied.text).then(taken => {
              if (!taken && writeText) writeText.call(navigator.clipboard, copied.text).catch(() => {});
            });
            return true;
          } }.execCommand;
          globalThis[\(literal(control))].on();
        })()
        """
    }
}
