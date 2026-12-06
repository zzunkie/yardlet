import AppKit

@MainActor
func trackpadScroll(_ scroll: NSScrollView, up points: Int32, steps count: Int32 = 6) {
    let steps: [(phase: Int64, delta: Int32)] = [(1, 0)]
        + Array(repeating: (2, points / count), count: Int(count)) + [(4, 0)]
    let deadline = Date().addingTimeInterval(testWaitLimitSeconds)
    for step in steps {
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                  wheel1: step.delta, wheel2: 0, wheel3: 0) else { continue }
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: step.phase)
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        let before = scroll.contentView.bounds.minY
        if let wheel = NSEvent(cgEvent: event) { scroll.scrollWheel(with: wheel) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        while step.delta != 0, before > 0, scroll.contentView.bounds.minY == before, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }
}
