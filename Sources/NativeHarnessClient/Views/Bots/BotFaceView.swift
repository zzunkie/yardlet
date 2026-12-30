import AppKit
import SwiftUI

struct BotFaceView: View {
    let source: BotFaceSource
    var size: CGFloat = 18
    var pose: BotCreaturePose = .resting
    var name: String?

    var body: some View {
        face
            .frame(width: size, height: size)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(name ?? "")
            .accessibilityHidden(name?.isEmpty ?? true)
    }

    @ViewBuilder private var face: some View {
        switch source {
        case let .creature(look):
            BotCreatureLayers(look: look, size: size, pose: pose)
        case let .image(files):
            BotImageFace(files: files, size: size, pose: pose.wholeBody)
        }
    }
}

private struct BotCreatureLayers: View {
    let look: BotCreatureLook
    let size: CGFloat
    let pose: BotCreaturePose

    var body: some View {
        let shelf = BotCreatureShelf.shared, rig = shelf.rig(look), side = size < 26 ? size * 1.12 : size
        ZStack {
            ZStack {
                ForEach(rig.layers.indices, id: \.self) { index in
                    let layer = rig.layers[index]
                    if layer.behind {
                        piece(layer.file, side)
                            .rotationEffect(.degrees(pose.wing * ((layer.pivot.first ?? 0.5) < 0.5 ? 1 : -1)),
                                            anchor: point(layer.pivot))
                    }
                }
                piece("body", side)
                ForEach(rig.layers.indices, id: \.self) { index in
                    if !rig.layers[index].behind { piece(rig.layers[index].file, side).offset(y: -pose.brow * side) }
                }
                ForEach(rig.eyes.indices, id: \.self) { index in
                    piece("eye-\(index)", side)
                        .scaleEffect(y: pose.lid, anchor: point(rig.eyes[index]))
                        .offset(x: pose.x * side, y: pose.y * side)
                }
            }
            .scaleEffect(1 - 0.22 * pose.away, anchor: .bottom)
            .opacity(1 - BotCreatureMotion.ease(pose.away * 2 - 0.7))
            if pose.away > 0 {
                piece("off", side)
                    .scaleEffect(0.92 + 0.08 * pose.away, anchor: .bottom)
                    .saturation(1 - 0.55 * pose.away)
                    .opacity(BotCreatureMotion.ease(pose.away * 2 - 0.3) * (1 - 0.3 * pose.away))
            }
        }
        .modifier(BotBodyPose(pose: pose, side: side))
        .accessibilityHidden(true)
    }

    @ViewBuilder private func piece(_ file: String, _ side: CGFloat) -> some View {
        if let image = BotCreatureShelf.shared.piece(look, file) {
            Image(decorative: image, scale: 1).resizable().interpolation(.high).frame(width: side, height: side)
        }
    }

    private func point(_ at: [Double]) -> UnitPoint {
        at.count >= 2 ? UnitPoint(x: at[0], y: at[1]) : .center
    }
}

private struct BotImageFace: View {
    let files: BotFaceImageFiles
    let size: CGFloat
    let pose: BotCreaturePose

    var body: some View {
        let small = BotFaceMedia.picksSmall(for: size) ? files.small : nil
        Group {
            if let image = BotFaceImages.image(at: small ?? files.full) {
                Image(decorative: image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
            } else {
                Circle().fill(ParityTheme.selectedFill)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .saturation(1 - 0.55 * pose.away)
        .opacity(1 - 0.45 * pose.away)
        .modifier(BotBodyPose(pose: pose, side: size))
        .accessibilityHidden(true)
    }
}

private struct BotBodyPose: ViewModifier {
    let pose: BotCreaturePose
    let side: CGFloat

    func body(content: Content) -> some View {
        content
            .scaleEffect(x: (1 - pose.squash) * pose.wide, y: 1 + pose.squash, anchor: .bottom)
            .rotationEffect(.degrees(pose.tilt), anchor: .bottom)
            .offset(x: pose.slide * side, y: -pose.lift * side)
    }
}

@MainActor
enum BotFaceImages {
    private static let kept: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 64
        cache.totalCostLimit = 32 * 1_048_576
        return cache
    }()

    static func image(at url: URL) -> CGImage? {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        guard let size = values?.fileSize, size <= BotFaceMedia.largestUpload else { return nil }
        let key = "\(url.path(percentEncoded: false))|\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)" as NSString
        if let hit = kept.object(forKey: key) { return hit }
        guard let image = BotCreaturePaint.thumbnail(url, longestSide: BotFaceMedia.fullSide) else { return nil }
        kept.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }
}
