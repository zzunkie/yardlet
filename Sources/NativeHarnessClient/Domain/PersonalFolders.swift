import Foundation

enum PersonalFolder: String, CaseIterable, Sendable {
    case desktop = "Desktop"
    case documents = "Documents"
    case downloads = "Downloads"

    typealias Places = @Sendable (PersonalFolder, URL) -> URL?

    static let movedPlaces: Places = { folder, home in
#if os(Windows)
        WindowsKnownFolders.place(of: folder, home: home)
#else
        nil
#endif
    }

    func places(home: URL, moved: Places = movedPlaces) -> [URL] {
        let usual = home.appending(path: rawValue)
        guard let place = moved(self, home),
              !(PathRules.current.isInside(place, folder: usual) && PathRules.current.isInside(usual, folder: place)) else {
            return [usual]
        }
        return [place, usual]
    }
}
