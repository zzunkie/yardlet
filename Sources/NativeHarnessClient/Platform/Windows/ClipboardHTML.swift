import Foundation

enum ClipboardHTML {
    static func document(_ fragment: String) -> String {
        let start = "<html><body>\r\n<!--StartFragment-->", end = "<!--EndFragment-->\r\n</body></html>"
        func header(_ places: [Int]) -> String {
            let numbers = places.map { String(format: "%010d", $0) }
            return "Version:0.9\r\nStartHTML:\(numbers[0])\r\nEndHTML:\(numbers[1])\r\n"
                + "StartFragment:\(numbers[2])\r\nEndFragment:\(numbers[3])\r\n"
        }
        let first = header([0, 0, 0, 0]).utf8.count, inside = first + start.utf8.count
        let last = inside + fragment.utf8.count
        return header([first, last + end.utf8.count, inside, last]) + start + fragment + end
    }
}

enum ClipboardWords {
    static func windowsLines(_ text: String) -> String {
        guard text.utf8.contains(10) else { return text }
        return text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")
    }
}
