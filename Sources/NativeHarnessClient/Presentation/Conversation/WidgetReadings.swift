import Foundation
import YardletAgentTools

struct WidgetReadings: Equatable {
    static let timeLimit: Duration = .seconds(3)
    static let quietPeriod: Duration = .milliseconds(250)
    static let maximumImageBytes = 250_000
    static let maximumHeight: Double = 1_000_000
    static let maximumErrorCharacters = 2_000
    static let pictures: [(scale: Double, quality: Double)] = [(2, 0.7), (1.5, 0.6), (1, 0.6), (1, 0.4)]
    private static let errorType = "yardlet-widget-error"

    private(set) var height: Double?
    private(set) var errors: [String] = []
    private(set) var errorCount = 0

    mutating func receive(_ text: String) -> Bool {
        guard text.utf8.count <= MCPAppBridge.maximumMessageLength,
              let message = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
              let type = message["type"] as? String else { return false }
        switch type {
        case "height":
            guard let reported = message["height"] as? Double, reported.isFinite, reported >= 0 else { return false }
            height = min(reported, Self.maximumHeight)
            return true
        case Self.errorType:
            guard let error = message["message"] as? String else { return false }
            errorCount += 1
            if errors.count < WidgetToolCatalog.maximumErrors {
                errors.append(String(error.prefix(Self.maximumErrorCharacters)))
            }
            return false
        default:
            return false
        }
    }

    static let errorScript = """
    (() => {
      if (window.top === window) { return; }
      let port = null;
      const pending = [];
      const describe = (value) => {
        if (value instanceof Error) { return `${value.name}: ${value.message}`; }
        if (typeof value === "string") { return value; }
        try { return JSON.stringify(value); } catch (error) { return String(value); }
      };
      const send = (text) => {
        const message = { type: "\(errorType)", message: String(text).slice(0, \(maximumErrorCharacters)) };
        if (port) { port.postMessage(message); } else if (pending.length < 50) { pending.push(message); }
      };
      addEventListener("message", (event) => {
        if (port || event.source !== parent || !event.data || event.data.type !== "codex-visualization-initialize"
            || !event.ports || event.ports.length !== 1) { return; }
        port = event.ports[0];
        pending.splice(0).forEach((message) => port.postMessage(message));
      }, { capture: true });
      addEventListener("error", (event) => {
        if (event instanceof ErrorEvent) {
          send(event.error ? describe(event.error) : event.message);
        } else if (event.target instanceof Element) {
          const source = event.target.getAttribute("src") || event.target.getAttribute("href") || "";
          send(`Failed to load <${event.target.localName}> ${source}`.trim());
        }
      }, true);
      addEventListener("unhandledrejection", (event) => send(`Unhandled promise rejection: ${describe(event.reason)}`));
      document.addEventListener("securitypolicyviolation", (event) =>
        send(`Blocked by the view's policy (${event.effectiveDirective}): ${event.blockedURI || "inline"}`));
      const original = console.error;
      console.error = function (...values) {
        send(`console.error: ${values.map(describe).join(" ")}`);
        return original.apply(this, values);
      };
    })();
    """
}
