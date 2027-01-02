import Foundation
import YardletRemote

struct WorkSurfaceTab: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let systemName: String
    var isAvailable = true
    var isClosable = true
    var harness: HarnessKind? = nil
    var shortcut: String? = nil
    var detail: String? = nil
    var favicon: Data? = nil
    var isLoading = false
    var waitNote: String? = nil
    var isAgentUsing = false
    var isDiscarded = false
    var audio: BrowserTabAudio? = nil
    var isMuted = false
}

enum TaskSidePanelTabs {
    static func taskTab(_ session: SessionRecord, project: String? = nil) -> WorkSurfaceTab {
        WorkSurfaceTab(id: TaskSurfaceNavigationProjection.taskTabID(session.id), title: session.title,
                       systemName: "text.bubble", harness: session.harness, detail: project)
    }

    @MainActor
    static func browserTab(_ key: UUID, in tabs: TaskBrowserTabs) -> WorkSurfaceTab {
        let tab = tabs.tab(key)
        return WorkSurfaceTab(id: TaskSurfaceNavigationProjection.browserTabID(key),
                              title: BrowserTabTitle.make(pageTitle: tab?.title ?? "", address: tab?.address),
                              systemName: "globe", favicon: tab?.favicon, isLoading: tab?.isLoading ?? false,
                              waitNote: tab?.wait.map { BrowserPersonWaitText.describe($0, site: tab?.site) },
                              isAgentUsing: tab?.isAgentUsing ?? false, isDiscarded: tab?.isDiscarded ?? false,
                              audio: tab?.audio, isMuted: tab?.isMuted ?? false)
    }

    @MainActor
    static func visitedPageTabs(_ tabs: TaskBrowserTabs, icons: BrowserAddressHistory?, limit: Int) -> [WorkSurfaceTab] {
        tabs.suggestedPages(limit: limit).map { page in
            WorkSurfaceTab(id: page.address, title: BrowserTabTitle.make(pageTitle: page.title, address: page.address),
                           systemName: "globe", detail: BrowserAddressHistory.site(of: page.address) ?? page.address,
                           favicon: icons?.icon(of: page.address))
        }
    }

    @MainActor
    static func tab(_ id: String, filePaths: [String], browserTabs: TaskBrowserTabs?,
                    simulator: ((UUID) -> WorkSurfaceTab)?, fileSymbol: @MainActor (URL) -> String) -> WorkSurfaceTab? {
        if let path = TaskSurfaceNavigationProjection.filePath(inTab: id) {
            let url = URL(filePath: path)
            func components(_ path: String) -> [String] {
                var parts = PathRules.current.names(path)
                while parts.count > 1 && parts.last?.isEmpty == true { parts.removeLast() }
                return parts
            }
            let parts = components(path)
            let peers = filePaths.map(components).filter { $0 != parts }
            var length = 1
            while length < parts.count && peers.contains(where: { $0.suffix(length).elementsEqual(parts.suffix(length)) }) {
                length += 1
            }
            let title = parts.suffix(length).joined(separator: "/")
            return WorkSurfaceTab(id: id, title: title.isEmpty ? url.lastPathComponent : title,
                                  systemName: fileSymbol(url))
        }
        if let key = TaskSurfaceNavigationProjection.browserKey(inTab: id) {
            return browserTabs.map { browserTab(key, in: $0) }
        }
        if let key = TaskSurfaceNavigationProjection.simulatorKey(inTab: id) {
            return simulator?(key)
        }
        return switch id {
        case "diff":
            WorkSurfaceTab(id: id, title: L10n.string("Review"), systemName: "plus.rectangle")
        case "files":
            WorkSurfaceTab(id: id, title: L10n.string("Files"), systemName: "folder")
        case "sideChat":
            WorkSurfaceTab(id: id, title: L10n.string("Side chat"), systemName: "bubble.left.and.bubble.right")
        case TaskSurfaceNavigationProjection.terminalID:
            WorkSurfaceTab(id: id, title: L10n.string("Terminal"), systemName: "terminal")
        default:
            nil
        }
    }

    static func choices(canOpenSideChat: Bool, offersReview: Bool?, offersSimulator: Bool,
                        keys: (String) -> String?) -> [WorkSurfaceTab] {
        let review = WorkSurfaceTab(id: "diff", title: L10n.string("Review"), systemName: "plus.rectangle",
                                    shortcut: keys("diff"))
        let terminal = WorkSurfaceTab(id: "terminal", title: L10n.string("Terminal"), systemName: "terminal",
                                      shortcut: keys("terminal"))
        let browser = WorkSurfaceTab(id: "browser", title: L10n.string("Browser"), systemName: "globe",
                                     shortcut: keys("browser"))
        let files = WorkSurfaceTab(id: "files", title: L10n.string("Files"), systemName: "folder")
        let sideChat = WorkSurfaceTab(id: "sideChat", title: L10n.string("Side chat"),
                                      systemName: "bubble.left.and.bubble.right", isAvailable: canOpenSideChat)
        let simulator = offersSimulator ? [simulatorChoice] : []
        return offersReview == false
            ? [files, sideChat, browser] + simulator + [terminal]
            : [review, terminal, browser] + simulator + [files, sideChat]
    }

    static var simulatorChoice: WorkSurfaceTab {
        WorkSurfaceTab(id: TaskSurfaceNavigationProjection.simulatorChoiceID, title: L10n.string("Simulator"),
                       systemName: SimulatorTabSymbol.name(for: nil))
    }

    static func simulatorTab(_ key: UUID, device: SimulatorDevice?) -> WorkSurfaceTab {
        WorkSurfaceTab(id: TaskSurfaceNavigationProjection.simulatorTabID(key),
                       title: device?.name ?? L10n.string("Simulator"),
                       systemName: SimulatorTabSymbol.name(for: device?.platform))
    }
}

enum SidePanelLauncherList {
    static let recentCount = CommandPaletteSelection.recentTaskCount
    static let matchLimit = CommandPaletteSelection.taskLimit
    static let pageCount = 5
    static let menuCount = 8

    static func shown(_ tasks: [WorkSurfaceTab], query: String) -> [WorkSurfaceTab] {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines).localizedLowercase
        guard !normalized.isEmpty else { return Array(tasks.prefix(recentCount)) }
        return Array(tasks.filter {
            $0.title.localizedLowercase.contains(normalized)
                || ($0.detail?.localizedLowercase.contains(normalized) ?? false)
        }.prefix(matchLimit))
    }
}

enum PanelTabMetrics {
    static let spacing: CGFloat = 4
    static let maxWidth: CGFloat = 200
    static let shownMinWidth: CGFloat = 120
    static let shownFloor: CGFloat = 72
    static let markWidth: CGFloat = 32
    static let titledWidth: CGFloat = 68

    static func widths(natural: [CGFloat], shown: Int, room: CGFloat) -> [CGFloat] {
        let natural = natural.map { min(maxWidth, $0) }
        let even = shared(natural, room: room)
        guard natural.indices.contains(shown), even[shown] < min(natural[shown], shownMinWidth) else { return even }
        let others = natural.indices.filter { $0 != shown }
        var widths = natural
        widths[shown] = min(natural[shown], shownMinWidth)
        let rest = shared(others.map { natural[$0] }, room: room - widths[shown], floor: markWidth)
        for (index, width) in zip(others, rest) { widths[index] = width }
        widths[shown] = max(min(natural[shown], shownFloor), min(widths[shown], room - rest.reduce(0, +)))
        return widths
    }

    static func designWidths(natural: [CGFloat], shown: Int, room: CGFloat) -> [CGFloat] {
        let capped = natural.map { min(maxWidth, $0) }
        guard capped.indices.contains(shown) else { return widths(natural: natural, shown: shown, room: room) }
        if room.isFinite, capped.reduce(0, +) <= room, room >= 520 {
            return capped
        }
        var result = Array(repeating: markWidth, count: capped.count)
        let othersTotal = markWidth * CGFloat(max(0, capped.count - 1))
        let availableForShown = room.isFinite ? max(shownFloor, room - othersTotal) : capped[shown]
        result[shown] = min(capped[shown], max(shownFloor, availableForShown))
        return result
    }

    static func offset(revealing shown: Int, widths: [CGFloat], from offset: CGFloat, room: CGFloat) -> CGFloat {
        guard widths.indices.contains(shown) else { return offset }
        let start = widths[..<shown].reduce(0) { $0 + $1 + spacing }
        return min(start, max(offset, start + widths[shown] - room))
    }

    static func shared(_ natural: [CGFloat], room: CGFloat, floor: CGFloat = 0) -> [CGFloat] {
        guard natural.reduce(0, +) > room else { return natural }
        var remaining = room, left = CGFloat(natural.count)
        for width in natural.sorted() {
            guard width <= remaining / left else { break }
            remaining -= width
            left -= 1
        }
        let cap = max(floor, remaining / max(left, 1))
        return natural.map { min($0, cap) }
    }
}
