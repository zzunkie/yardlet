import Foundation

enum BotCreatureTinting {
    struct Lab: Equatable, Sendable {
        var l: Double
        var a: Double
        var b: Double
    }

    static func apply(to pixels: inout [UInt8], mask: [UInt8], base: [Double], target: UInt32) {
        let count = min(pixels.count / 4, mask.count)
        guard base.count >= 3, count > 0 else { return }
        let goal = lab(Double(target >> 16 & 255) / 255, Double(target >> 8 & 255) / 255, Double(target & 255) / 255)
        let strength = max(hypot(base[1], base[2]), 9)
        for i in 0..<count where mask[i] > 0 && pixels[i * 4 + 3] > 0 {
            let alpha = Double(pixels[i * 4 + 3]) / 255
            let red = min(1, Double(pixels[i * 4]) / 255 / alpha)
            let green = min(1, Double(pixels[i * 4 + 1]) / 255 / alpha)
            let blue = min(1, Double(pixels[i * 4 + 2]) / 255 / alpha)
            let old = lab(red, green, blue)
            let k = min(1.45, max(0.35, hypot(old.a, old.b) / strength)), m = Double(mask[i]) / 255
            let l = min(97, max(2, old.l - base[0] + goal.l))
            let new = rgb(old.l + (l - old.l) * m, old.a + (goal.a * k - old.a) * m, old.b + (goal.b * k - old.b) * m)
            for c in 0..<3 { pixels[i * 4 + c] = UInt8(min(255, max(0, (new[c] * alpha * 255).rounded()))) }
        }
    }

    static func lab(_ r: Double, _ g: Double, _ b: Double) -> Lab {
        func line(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        func f(_ v: Double) -> Double { v > 0.008856 ? cbrt(v) : 7.787 * v + 16 / 116 }
        let red = line(r), green = line(g), blue = line(b)
        let x = f((0.4124 * red + 0.3576 * green + 0.1805 * blue) / 0.95047)
        let y = f(0.2126 * red + 0.7152 * green + 0.0722 * blue)
        let z = f((0.0193 * red + 0.1192 * green + 0.9505 * blue) / 1.08883)
        return Lab(l: 116 * y - 16, a: 500 * (x - y), b: 200 * (y - z))
    }

    static func rgb(_ l: Double, _ a: Double, _ b: Double) -> [Double] {
        func f(_ v: Double) -> Double { v * v * v > 0.008856 ? v * v * v : (v - 16 / 116) / 7.787 }
        func curve(_ v: Double) -> Double {
            let c = min(1, max(0, v))
            return c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055
        }
        let y = (l + 16) / 116, x = f(y + a / 500) * 0.95047, wy = f(y), z = f(y - b / 200) * 1.08883
        return [curve(3.2406 * x - 1.5372 * wy - 0.4986 * z), curve(-0.9689 * x + 1.8758 * wy + 0.0415 * z),
                curve(0.0557 * x - 0.2040 * wy + 1.0570 * z)]
    }

    static func swatch(of base: [Double]) -> [Double] {
        guard base.count >= 3 else { return [0.5, 0.5, 0.5] }
        return rgb(base[0], base[1], base[2])
    }
}
