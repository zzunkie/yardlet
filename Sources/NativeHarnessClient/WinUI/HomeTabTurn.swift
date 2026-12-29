struct HomeTabTurn {
    private(set) var isInLists = false
    private var cameByTab = false
    private var isReturning = false

    var goesToLists: Bool { !cameByTab }

    mutating func boxTookKeyboard(byTab: Bool) {
        cameByTab = byTab || isReturning
        isReturning = false
        isInLists = false
    }

    mutating func typed() { cameByTab = false }

    mutating func enteredLists() { isInLists = true }

    mutating func leftLists() { isInLists = false }

    mutating func returnsToBox() {
        isInLists = false
        isReturning = true
    }

    mutating func boxRefused() { isReturning = false }
}
