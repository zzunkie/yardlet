import Foundation
import XCTest
@testable import NativeHarnessClient

final class BotCreatureTests: XCTestCase {
    func testTheBundledCreaturesCoverEveryStyleAndCreatureAndOnlyTheirOwnFiles() throws {
        let folder = try XCTUnwrap(Bundle.module.url(forResource: BotCreatureRigs.folderName, withExtension: nil))
        let rigs = try BotCreatureRigs(data: Data(contentsOf: folder.appending(path: BotCreatureRigs.fileName)))
        XCTAssertEqual(Set(rigs.rigs.keys), Set(BotCreatureStyle.allCases.map(\.rawValue)))
        XCTAssertEqual(BotLook.styles, BotCreatureStyle.allCases.map(\.rawValue))
        XCTAssertEqual(BotLook.creatures, BotCreature.allCases.map(\.rawValue))
        XCTAssertEqual(BotLook.colors, BotCreatureTint.allCases.map(\.rawValue))
        var expected: Set<String> = [BotCreatureRigs.fileName]
        for style in BotCreatureStyle.allCases {
            XCTAssertEqual(Set(rigs.rigs[style.rawValue].map { Array($0.keys) } ?? []), Set(BotCreature.allCases.map(\.rawValue)))
            for creature in BotCreature.allCases {
                let look = BotCreatureLook(style: style, creature: creature)
                XCTAssertEqual(rigs.rig(for: look), rigs.rigs[style.rawValue]?[creature.rawValue])
                for piece in rigs.pieces(for: look) { expected.insert(BotCreatureRigs.piecePath(look, piece)) }
                for piece in ["body", "off"] {
                    guard let mask = BotCreatureRigs.maskPath(look, for: piece) else { continue }
                    if piece == "body" || FileManager.default.fileExists(atPath: folder.appending(path: mask).path) {
                        expected.insert(mask)
                    }
                }
            }
        }
        var found = Set<String>(), bytes = 0
        for path in try FileManager.default.subpathsOfDirectory(atPath: folder.path(percentEncoded: false)) {
            let attributes = try FileManager.default.attributesOfItem(atPath: folder.appending(path: path).path(percentEncoded: false))
            guard attributes[.type] as? FileAttributeType == .typeRegular else { continue }
            found.insert(path)
            bytes += attributes[.size] as? Int ?? 0
        }
        XCTAssertEqual(found.subtracting(expected), [], "Files the app does not draw were bundled")
        XCTAssertEqual(expected.subtracting(found), [], "A file a rig names is missing")
        XCTAssertLessThan(bytes, 3 * 1_048_576)
        XCTAssertFalse(found.contains { $0.hasPrefix("source/") || $0.hasPrefix("tools/") || $0.hasSuffix("drawn.webp") })
    }

    func testUnknownNamesAndMissingRigsFallBackToTheClayOwl() throws {
        XCTAssertEqual(BotCreatureLook(style: "marble", creature: "dragon", color: "neon"), .standard)
        XCTAssertEqual(BotCreatureLook(style: "print", creature: "dragon", color: "sea"),
                       BotCreatureLook(style: .print, creature: .owl, tint: .sea))
        XCTAssertEqual(BotFaceSource.of(.parts(style: "x", creature: "y", color: "z"), in: nil), .creature(.standard))
        XCTAssertEqual(BotFaceSource.of(.image("look.png"), in: nil), .creature(.standard))
        let owl = BotCreatureRig(eyes: [[0.3, 0.4]], layers: [], tint: [47, -4, -11])
        let rigs = BotCreatureRigs(rigs: ["clay": ["owl": owl]])
        XCTAssertEqual(rigs.rig(for: BotCreatureLook(style: .figure, creature: .bee)), owl)
        XCTAssertEqual(BotCreatureRigs(rigs: [:]).rig(for: .standard), .plain)
        XCTAssertEqual(BotCreatureRigs(folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)).rigs, [:])
        XCTAssertThrowsError(try BotCreatureRigs(data: Data("{\"clay\": 3}".utf8)))
    }

    func testTintsAimAtTheirSwatchesAndKeepEachPixelsLightness() {
        XCTAssertEqual(BotCreatureTint.allCases.compactMap(\.target),
                       [0x4A5056, 0xB4BDC4, 0x6F9170, 0x4A829E, 0x5B6BAA, 0x945572, 0xBE6249, 0xCF9A45])
        XCTAssertNil(BotCreatureTint.natural.target)
        let base = [47.4, -4.2, -11.8]
        let shades: [[UInt8]] = [[90, 100, 120], [150, 160, 180], [200, 205, 215]]
        var pixels: [UInt8] = shades.flatMap { $0 + [UInt8(255)] } + [90, 100, 120, 255]
        let mask: [UInt8] = [255, 255, 255, 0]
        BotCreatureTinting.apply(to: &pixels, mask: mask, base: base, target: 0xBE6249)
        let target = BotCreatureTinting.lab(0xBE / 255, 0x62 / 255, 0x49 / 255)
        var lightness: [Double] = []
        for (index, shade) in shades.enumerated() {
            let before = BotCreatureTinting.lab(Double(shade[0]) / 255, Double(shade[1]) / 255, Double(shade[2]) / 255)
            let after = BotCreatureTinting.lab(Double(pixels[index * 4]) / 255, Double(pixels[index * 4 + 1]) / 255,
                                               Double(pixels[index * 4 + 2]) / 255)
            XCTAssertEqual(after.l, min(97, max(2, before.l - base[0] + target.l)), accuracy: 1.2)
            XCTAssertGreaterThan(after.a, 10, "The brick tint should turn the pixel red")
            lightness.append(after.l)
        }
        XCTAssertEqual(lightness, lightness.sorted(), "Shading must keep its order of light and dark")
        XCTAssertEqual(Array(pixels[12..<16]), [90, 100, 120, 255], "A pixel outside the mask keeps its color")
        var untouched = pixels
        BotCreatureTinting.apply(to: &untouched, mask: mask, base: [1], target: 0xBE6249)
        XCTAssertEqual(untouched, pixels)
    }

    func testEveryMoodMovesEveryCreatureWithinItsLoop() {
        for creature in BotCreature.allCases {
            for mood in BotCreatureMood.allCases {
                let poses = stride(from: 0.0, to: BotCreatureMotion.loop, by: 0.05).map {
                    BotCreatureMotion.pose(at: $0, mood, creature)
                }
                XCTAssertTrue(poses.contains { $0 != .resting }, "\(mood) does not move the \(creature)")
                let first = BotCreatureMotion.pose(at: 0.4, mood, creature)
                let next = BotCreatureMotion.pose(at: 0.4 + BotCreatureMotion.loop, mood, creature)
                for path in [\BotCreaturePose.lid, \.x, \.y, \.lift, \.squash, \.wide, \.tilt, \.slide, \.wing, \.brow, \.away] {
                    XCTAssertEqual(first[keyPath: path], next[keyPath: path], accuracy: 1e-9, "\(mood) \(creature)")
                }
                for pose in poses {
                    XCTAssertTrue((0.1...1).contains(pose.lid) && (0...1).contains(pose.away) && abs(pose.tilt) <= 9.01)
                }
            }
        }
        XCTAssertEqual(BotCreatureMotion.pose(at: 1.3, .rest, .owl).lid, 0.1, accuracy: 0.001)
        XCTAssertEqual(BotCreatureMotion.pose(at: 0.1 + 0.26, .done, .frog).lift, 0.13, accuracy: 0.001)
        XCTAssertEqual(BotCreatureMotion.pose(at: 1, .ask, .owl).y, -0.012, accuracy: 0.001)
        XCTAssertEqual(BotCreatureMotion.pose(at: 1, .ask, .frog).y, 0)
        XCTAssertEqual(BotCreatureMotion.pose(at: 0, .off, .snail, settled: true), .settledOff)
        XCTAssertEqual(BotCreatureMotion.pose(at: 2, .off, .snail).away, 1, accuracy: 0.001)
        XCTAssertEqual(BotCreatureMotion.pose(at: 0.5, .off, .snail).away, 0)
        let works = BotCreature.allCases.map { creature in
            stride(from: 0.0, to: BotCreatureMotion.loop, by: 0.1).map { BotCreatureMotion.pose(at: $0, .work, creature) }
        }
        XCTAssertEqual(Set(works.map { "\($0)" }).count, BotCreature.allCases.count, "Each creature works in its own way")
        XCTAssertEqual(BotCreatureMotion.beat(.owl, .natural), 0)
        XCTAssertEqual(BotCreatureMotion.beat(.snail, .ink), 12.0 / 5)
    }

    func testAnUploadedPictureMovesOnlyAsAWholeBody() {
        let pose = BotCreatureMotion.pose(at: 0.3, .ask, .owl).wholeBody
        XCTAssertEqual(pose.lid, 1)
        XCTAssertEqual(pose.x, 0)
        XCTAssertEqual(pose.y, 0)
        XCTAssertEqual(pose.wing, 0)
        XCTAssertEqual(pose.brow, 0)
        XCTAssertNotEqual(pose.tilt, 0)
        XCTAssertEqual(BotCreatureMotion.pose(at: 1.5, .off, .owl).wholeBody.away, 1, accuracy: 0.001)
    }

    func testAFaceTicksOnlyWhereItIsMeantToMoveAndCanBeSeen() {
        func runs(_ animation: BotFaceAnimation, _ mood: BotCreatureMood, reduce: Bool = false, visible: Bool = true,
                  pulsing: Bool = false) -> Bool {
            BotFaceMotionGate(animation: animation, mood: mood, reduceMotion: reduce, isVisible: visible,
                              isPulsing: pulsing).runs
        }
        for mood in BotCreatureMood.allCases {
            XCTAssertFalse(runs(.still, mood, pulsing: true))
            XCTAssertFalse(runs(.pulse, mood), "A sidebar face at rest must not tick")
            XCTAssertFalse(runs(.continuous, mood, reduce: true, pulsing: true))
            XCTAssertFalse(runs(.continuous, mood, visible: false, pulsing: true))
            XCTAssertFalse(runs(.pulse, mood, reduce: true, pulsing: true))
            XCTAssertFalse(runs(.pulse, mood, visible: false, pulsing: true))
        }
        XCTAssertTrue(runs(.pulse, .done, pulsing: true))
        XCTAssertTrue(runs(.continuous, .work))
        XCTAssertFalse(runs(.continuous, .off), "A settled sleeping face is still")
        XCTAssertTrue(runs(.continuous, .off, pulsing: true))
        XCTAssertEqual(BotCreatureMood.allCases.filter { BotFaceMotionGate.pulses(.pulse, into: $0) }, [.done, .off])
        XCTAssertEqual(BotCreatureMood.allCases.filter { BotFaceMotionGate.pulses(.continuous, into: $0) }, [.off])
        XCTAssertTrue(BotCreatureMood.allCases.allSatisfy { !BotFaceMotionGate.pulses(.still, into: $0) })
        XCTAssertEqual(BotCreatureMotion.still(.off), .settledOff)
        XCTAssertEqual(BotCreatureMotion.still(.done), .resting)
    }
}
