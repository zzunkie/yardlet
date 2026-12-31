import Foundation
import Testing
import WinSDK
@testable import NativeHarnessClient

@MainActor
struct WindowsSightTests {
    private typealias Area = WindowsSight.Area
    private let screen = Area(left: 0, top: 0, right: 1920, bottom: 1080)
    private let window = Area(left: 100, top: 100, right: 900, bottom: 700)

    private func isSeen(_ window: Area, on screens: [Area], under covers: [Area]) -> Bool {
        !window.uncovered(on: screens, by: covers).isEmpty
    }

    @Test
    func aWindowBesideAnotherProgramIsSeen() {
        #expect(isSeen(window, on: [screen], under: []))
        #expect(isSeen(window, on: [screen], under: [Area(left: 900, top: 0, right: 1920, bottom: 1080)]))
        #expect(isSeen(window, on: [screen], under: [Area(left: 0, top: 0, right: 860, bottom: 1080)]))
    }

    @Test
    func aWhollyCoveredWindowIsNotSeen() {
        #expect(!isSeen(window, on: [screen], under: [screen]))
        #expect(!isSeen(window, on: [screen], under: [Area(left: 0, top: 0, right: 500, bottom: 1080),
                                                      Area(left: 500, top: 0, right: 1920, bottom: 1080)]))
        #expect(!isSeen(window, on: [screen], under: [Area(left: 0, top: 0, right: 892, bottom: 1080)]))
    }

    @Test
    func onlyThePartOnAScreenCounts() {
        let second = Area(left: 1920, top: 0, right: 3840, bottom: 1080)
        let across = Area(left: 1800, top: 100, right: 2200, bottom: 700)
        #expect(!isSeen(Area(left: -900, top: 0, right: -100, bottom: 600), on: [screen], under: []))
        #expect(isSeen(across, on: [screen, second], under: [screen]))
        #expect(!isSeen(across, on: [screen], under: [screen]))
    }

    @Test
    func hundredsOfWindowsLeaveWhatEachOfThemLeaves() {
        func pieces(of area: Area, without cover: Area) -> [Area] {
            let top = max(area.top, cover.top), bottom = min(area.bottom, cover.bottom)
            let left = max(area.left, cover.left), right = min(area.right, cover.right)
            guard left < right, top < bottom else { return [area] }
            return [Area(left: area.left, top: area.top, right: area.right, bottom: top),
                    Area(left: area.left, top: bottom, right: area.right, bottom: area.bottom),
                    Area(left: area.left, top: top, right: left, bottom: bottom),
                    Area(left: right, top: top, right: area.right, bottom: bottom)].filter { $0.left < $0.right && $0.top < $0.bottom }
        }
        func isReadable(_ area: Area) -> Bool {
            area.right - area.left >= Area.smallest && area.bottom - area.top >= Area.smallest
        }
        var state: UInt64 = 20_261_227
        func next(_ limit: Int32) -> Int32 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int32(truncatingIfNeeded: (state >> 33) % UInt64(limit))
        }
        var answers: Set<Bool> = []
        for size: Int32 in [20, 60, 200] {
            let covers = (0..<300).map { _ in
                let left = next(1920), top = next(1080)
                return Area(left: left, top: top, right: left + 1 + next(size), bottom: top + 1 + next(size))
            }
            for count in [0, 10, 100, 300] {
                let some = Array(covers.prefix(count))
                var expected = [window]
                for cover in some { expected = expected.flatMap { pieces(of: $0, without: cover) } }
                expected = expected.filter(isReadable)
                #expect(window.uncovered(on: [screen], by: some) == expected)
                #expect(window.uncovered(on: [screen], by: some + [screen]).isEmpty)
                answers.insert(expected.isEmpty)
            }
        }
        #expect(answers.contains(false))
    }

    @Test
    func whatWaitsHappensOnceWhenItsWindowIsSeen() {
        var seen: Set<UInt64> = [], told: [String] = []
        let sight = WindowsSight(sees: { seen.contains($0) }, mayBeUncovered: { _ in false })
        let id = Foundation.UUID()
        sight.whenSeen(1, .task, id) { told.append("first") }
        sight.whenSeen(1, .task, id) { told.append("task") }
        sight.whenSeen(2, .task, id) { told.append("other") }
        sight.look()
        #expect(told.isEmpty)
        seen = [1]
        sight.look()
        sight.look()
        #expect(told == ["task"])
        sight.forget(2)
        seen = [2]
        sight.look()
        #expect(told == ["task"])
    }

    @MainActor
    private final class Desk {
        var idle = 0.0
        var clock = 1000.0
        var told: [Bool] = []
        lazy var sight = WindowsSight(sees: { _ in false }, mayBeUncovered: { _ in false },
                                      idleSeconds: { [unowned self] in idle }, now: { [unowned self] in clock })

        func follow() { sight.follow(self) { [unowned self] in told.append(sight.isAway) } }
    }

    @Test
    func aNewWindowsSessionCountsAsLookedAt() {
        #expect(!Desk().sight.isAway)
    }

    @Test
    func everyReasonToBeAwayHasToEnd() {
        typealias Step = @MainActor (WindowsSight) -> Void
        let reasons: [(leave: Step, comeBack: Step)] = [
            ({ $0.sessionChanged(Int32(WTS_SESSION_LOCK)) }, { $0.sessionChanged(Int32(WTS_SESSION_UNLOCK)) }),
            ({ $0.sessionChanged(Int32(WTS_REMOTE_DISCONNECT)) }, { $0.sessionChanged(Int32(WTS_CONSOLE_CONNECT)) }),
            ({ $0.displayChanged(isOff: true) }, { $0.displayChanged(isOff: false) })
        ]
        let orders = [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]]
        for leaving in orders {
            for returning in orders {
                let desk = Desk()
                for reason in leaving {
                    reasons[reason].leave(desk.sight)
                    #expect(desk.sight.isAway)
                }
                for reason in returning {
                    #expect(desk.sight.isAway)
                    reasons[reason].comeBack(desk.sight)
                }
                #expect(!desk.sight.isAway)
            }
        }
    }

    @Test
    func aWindowThatComesForwardEndsALockButNotADisplayThatIsOff() {
        let desk = Desk()
        desk.sight.sessionChanged(Int32(WTS_SESSION_LOCK))
        desk.sight.cameForward()
        #expect(!desk.sight.isAway)
        desk.sight.sessionChanged(Int32(WTS_SESSION_LOCK))
        desk.sight.displayChanged(isOff: true)
        desk.sight.cameForward()
        #expect(desk.sight.isAway)
    }

    @Test
    func aDisplayToldOffCountsAsOnOnceSomebodyUsesThePC() {
        let desk = Desk()
        desk.idle = 300
        desk.sight.displayChanged(isOff: true)
        desk.clock += 60
        desk.idle = 360
        desk.sight.lookForInput()
        #expect(desk.sight.isAway)
        desk.idle = 59.5
        desk.sight.lookForInput()
        #expect(desk.sight.isAway, "what turned the display off is no use of it")
        desk.idle = 2
        desk.sight.lookForInput()
        #expect(!desk.sight.isAway)
        desk.sight.sessionChanged(Int32(WTS_SESSION_LOCK))
        desk.sight.lookForInput()
        #expect(desk.sight.isAway, "words typed on the lock screen don't end the lock")
    }

    @Test
    func followersHearOnlyOfChanges() {
        let desk = Desk()
        desk.follow()
        desk.sight.displayChanged(isOff: true)
        desk.sight.tell()
        desk.sight.sessionChanged(Int32(WTS_SESSION_LOCK))
        desk.sight.tell()
        desk.sight.displayChanged(isOff: false)
        desk.sight.tell()
        #expect(desk.told == [true])
        desk.sight.sessionChanged(Int32(WTS_SESSION_UNLOCK))
        desk.sight.tell()
        desk.sight.tell()
        #expect(desk.told == [true, false])
    }

    @Test
    func whoFollowsWhileAwayHearsOfIt() async {
        let desk = Desk()
        desk.sight.displayChanged(isOff: true)
        desk.sight.tell()
        desk.follow()
        for _ in 0..<200 where desk.told.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(desk.told == [true])
    }

    @Test
    func displayNewsIsReadFromItsMessage() {
        func read(_ setting: GUID, _ state: DWORD, length: DWORD = 4) -> Bool? {
            var bytes = withUnsafeBytes(of: setting) { Array($0) }
            for value in [length, state] { withUnsafeBytes(of: value) { bytes += Array($0) } }
            return bytes.withUnsafeBytes { WindowsDisplayNews.isOff($0.baseAddress) }
        }
        let display = WindowsDisplayNews.sessionDisplay
        #expect(read(display, 0) == true)
        #expect(read(display, 1) == false)
        #expect(read(display, 2) == false, "a dimmed display is on")
        #expect(read(display, 0, length: 0) == nil)
        #expect(read(GUID(), 0) == nil)
        #expect(WindowsDisplayNews.isOff(nil) == nil)
    }

    @Test
    func aSessionThatIsLockedAtTheStartIsKnown() {
        func answer(level: UInt32 = 1, flags: Int32, count: Int = 24) -> Bool {
            var bytes = [UInt8](repeating: 0, count: 24)
            withUnsafeBytes(of: level) { bytes.replaceSubrange(0..<4, with: $0) }
            withUnsafeBytes(of: flags) { bytes.replaceSubrange(16..<20, with: $0) }
            return Array(bytes.prefix(count)).withUnsafeBytes { WindowsSessionState.isLocked($0) }
        }
        #expect(answer(flags: 0))
        #expect(!answer(flags: 1))
        #expect(!answer(flags: -1))
        #expect(!answer(level: 0, flags: 0))
        #expect(!answer(flags: 0, count: 18))
        #expect(!answer(flags: 0, count: 0))
        _ = WindowsSessionState.isLocked()
    }

    @Test
    func nobodyIsAtASessionThatIsLockedOrDisconnected() {
        func answer(level: UInt32 = 1, state: Int32 = 0, flags: Int32 = 1, count: Int = 24) -> Bool {
            var bytes = [UInt8](repeating: 0, count: 24)
            withUnsafeBytes(of: level) { bytes.replaceSubrange(0..<4, with: $0) }
            withUnsafeBytes(of: state) { bytes.replaceSubrange(12..<16, with: $0) }
            withUnsafeBytes(of: flags) { bytes.replaceSubrange(16..<20, with: $0) }
            return Array(bytes.prefix(count)).withUnsafeBytes { WindowsSessionState.isOutOfReach($0) }
        }
        #expect(!answer())
        #expect(!answer(state: 1))
        #expect(answer(flags: 0))
        #expect(answer(state: 4))
        #expect(answer(state: 4, flags: 0))
        #expect(!answer(level: 0, state: 4))
        #expect(!answer(state: 4, count: 18))
        #expect(!answer(count: 0))
        if WindowsSessionState.isLocked() { #expect(WindowsSessionState.isOutOfReach()) }
    }

    @Test
    func aPageRestsOnlyWhenNothingNeedsIt() {
        #expect(WebPageRest().rests(isAway: true, isResting: false))
        #expect(!WebPageRest().rests(isAway: false, isResting: true))
        let holds: [WritableKeyPath<WebPageRest, Bool>] = [
            \.isWatched, \.isUsed, \.isPlaying, \.isCapturing, \.isLoading, \.isDownloading, \.hasQuestion, \.hasKeyboard,
            \.isFullScreen, \.hasCover, \.hasDevTools
        ]
        for hold in holds {
            var page = WebPageRest()
            page[keyPath: hold] = true
            #expect(!page.rests(isAway: true, isResting: false))
            #expect(page.rests(isAway: true, isResting: true) == (hold != \.isWatched && hold != \.isUsed))
        }
        let now = ContinuousClock.now
        #expect(!WebPageRest.isUsed(at: nil, now: now))
        #expect(WebPageRest.isUsed(at: now - .seconds(59), now: now))
        #expect(!WebPageRest.isUsed(at: now - .seconds(60), now: now))
    }
}
