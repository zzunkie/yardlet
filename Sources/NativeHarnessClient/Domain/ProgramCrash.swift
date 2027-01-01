import Foundation

enum ProgramCrash {
    private static let incomplete: Set<UInt32> = [0xC000_0135, 0xC000_0139]
    private static let unfit: Set<UInt32> = [0xC000_007B, 0xC000_001D]
    private static let crashed: Set<UInt32> = [0xC000_0005, 0xC000_0409, 0xC000_0374, 0xC000_00FD, 0x8000_0003]
    private static let closed: Set<UInt32> = [0xC000_013A, 0x4001_0004]

    static func words(_ code: Int32) -> String? {
        let code = UInt32(bitPattern: code)
        if incomplete.contains(code) {
            return L10n.string("A file this program needs is missing or damaged. Install the program again.")
        }
        if unfit.contains(code) {
            return L10n.string("This program can't run on this PC. It is damaged or made for another kind of processor.")
        }
        if crashed.contains(code) {
            return L10n.string("The program crashed. Try again. If it keeps crashing, update it or install it again.")
        }
        return closed.contains(code) ? L10n.string("Something outside Yardlet closed the program.") : nil
    }
}
