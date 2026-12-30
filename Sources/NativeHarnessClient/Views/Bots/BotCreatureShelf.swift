import CoreGraphics
import Foundation

@MainActor
final class BotCreatureShelf {
    static let shared = BotCreatureShelf(folder: bundledFolder(), diskCache: diskCacheFolder())

    let folder: URL?
    let rigs: BotCreatureRigs
    private let diskCache: URL?
    private let kept = NSCache<NSString, CGImage>()
    private(set) var tintedThisRun = 0

    init(folder: URL?, diskCache: URL?) {
        self.folder = folder
        let data = folder.flatMap { try? Data(contentsOf: $0.appending(path: BotCreatureRigs.fileName)) }
        rigs = BotCreatureRigs(rigs: data.flatMap { try? BotCreatureRigs(data: $0).rigs } ?? [:])
        let version = data.map { String(BotContentHash.of(String(decoding: $0, as: UTF8.self)).prefix(12)) } ?? "none"
        self.diskCache = diskCache?.appending(path: version, directoryHint: .isDirectory)
        kept.totalCostLimit = 96 * 1_048_576
    }

    static func bundledFolder() -> URL? {
        let packaged = Bundle.main.bundleURL.pathExtension == "app"
        return Bundle.main.url(forResource: BotCreatureRigs.folderName, withExtension: nil)
            ?? (packaged ? nil : Bundle.module.url(forResource: BotCreatureRigs.folderName, withExtension: nil))
    }

    private static func diskCacheFolder() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appending(path: Bundle.main.bundleIdentifier ?? "com.zzunkie.yardlet", directoryHint: .isDirectory)
            .appending(path: "BotCreatures", directoryHint: .isDirectory)
    }

    func rig(_ look: BotCreatureLook) -> BotCreatureRig { rigs.rig(for: look) }

    func piece(_ look: BotCreatureLook, _ piece: String) -> CGImage? {
        let tinted = BotCreatureRigs.maskPath(look, for: piece) != nil && look.tint.target != nil
        let tint = tinted ? look.tint : .natural
        let key = "\(look.style.rawValue)-\(look.creature.rawValue)-\(piece)-\(tint.rawValue)"
        if let hit = kept.object(forKey: key as NSString) { return hit }
        guard let folder, let plain = BotCreaturePaint.load(folder.appending(path: BotCreatureRigs.piecePath(look, piece)))
        else { return nil }
        var image = plain
        if tinted, let target = tint.target {
            image = stored(key) ?? paint(plain, look, piece, target, key: key) ?? plain
        }
        kept.setObject(image, forKey: key as NSString, cost: image.bytesPerRow * image.height)
        return image
    }

    func naturalSwatch(_ look: BotCreatureLook) -> [Double] { BotCreatureTinting.swatch(of: rig(look).tint) }

    func forgetMemory() { kept.removeAllObjects() }

    private func paint(_ image: CGImage, _ look: BotCreatureLook, _ piece: String, _ target: UInt32, key: String) -> CGImage? {
        guard let folder, let maskPath = BotCreatureRigs.maskPath(look, for: piece),
              let mask = BotCreaturePaint.load(folder.appending(path: maskPath)),
              let painted = BotCreaturePaint.over(image, mask, from: rig(look).tint, to: target) else { return nil }
        tintedThisRun += 1
        if let diskCache, let data = BotCreaturePaint.png(painted) {
            try? FileManager.default.createDirectory(at: diskCache, withIntermediateDirectories: true)
            try? data.write(to: diskCache.appending(path: key + ".png"), options: .atomic)
        }
        return painted
    }

    private func stored(_ key: String) -> CGImage? {
        guard let diskCache else { return nil }
        return BotCreaturePaint.load(diskCache.appending(path: key + ".png"))
    }
}
