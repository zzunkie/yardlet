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

    static func movedPlace(of folder: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                           moved: Places = movedPlaces) -> URL? {
        for personal in allCases {
            let places = personal.places(home: home, moved: moved)
            guard places.count > 1, let path = PathRules.current.relativePath(of: folder, in: places[1]),
                  !PathRules.current.isInside(folder, folder: places[0]) else { continue }
            return path.isEmpty ? places[0] : places[0].appending(path: path, directoryHint: .isDirectory)
        }
        return nil
    }
}
