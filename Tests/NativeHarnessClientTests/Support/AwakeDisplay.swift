import CoreGraphics
import XCTest

func requireAwakeDisplay() throws {
    try XCTSkipIf(CGDisplayIsAsleep(CGMainDisplayID()) != 0, "Scrolling needs an awake display")
    let session = CGSessionCopyCurrentDictionary() as? [String: Any]
    try XCTSkipIf((session?["CGSSessionScreenIsLocked"] as? Bool) == true, "Scrolling needs an unlocked screen")
}
