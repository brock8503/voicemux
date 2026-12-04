import Foundation

/// A colour a fixed step darker than another in OKLab, a perceptual space: the lightness drops by `step` and the
/// hue and chroma stay, so a darker Dracula is still Dracula's violet-grey and a darker Latte still Latte's.
/// Home's rows and sections sit on the terminal background darkened this way.
enum ThemeShade {
    /// How far a shade sits below its colour, in OKLab lightness (0 is black, 1 white).
    static let step = 0.04

    static func darker(_ hex: UInt32, by step: Double = Self.step) -> UInt32 {
        var lab = OKLab(hex: hex)
        lab.l = max(0, lab.l - step)
        return lab.hex
    }

    /// WCAG's contrast ratio between two colours, from 1 to 21.
    static func contrastRatio(_ first: UInt32, _ second: UInt32) -> Double {
        let (lighter, darker) = {
            let a = relativeLuminance(first), b = relativeLuminance(second)
            return a > b ? (a, b) : (b, a)
        }()
        return (lighter + 0.05) / (darker + 0.05)
    }

    static func relativeLuminance(_ hex: UInt32) -> Double {
        let (r, g, b) = OKLab.linearRGB(hex)
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }
}

/// Björn Ottosson's OKLab, from and to sRGB.
struct OKLab: Equatable {
    var l: Double
    var a: Double
    var b: Double

    init(l: Double, a: Double, b: Double) {
        self.l = l
        self.a = a
        self.b = b
    }

    init(hex: UInt32) {
        let (r, g, b) = Self.linearRGB(hex)
        let lms = (
            cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b),
            cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b),
            cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        )
        l = 0.2104542553 * lms.0 + 0.7936177850 * lms.1 - 0.0040720468 * lms.2
        a = 1.9779984951 * lms.0 - 2.4285922050 * lms.1 + 0.4505937099 * lms.2
        self.b = 0.0259040371 * lms.0 + 0.7827717662 * lms.1 - 0.8086757660 * lms.2
    }

    var hex: UInt32 {
        let l_ = l + 0.3963377774 * a + 0.2158037573 * b
        let m_ = l - 0.1055613458 * a - 0.0638541728 * b
        let s_ = l - 0.0894841775 * a - 1.2914855480 * b
        let (lc, mc, sc) = (l_ * l_ * l_, m_ * m_ * m_, s_ * s_ * s_)
        let r = 4.0767416621 * lc - 3.3077115913 * mc + 0.2309699292 * sc
        let g = -1.2684380046 * lc + 2.6097574011 * mc - 0.3413193965 * sc
        let bl = -0.0041960863 * lc - 0.7034186147 * mc + 1.7076147010 * sc
        return (Self.byte(r) << 16) | (Self.byte(g) << 8) | Self.byte(bl)
    }

    static func linearRGB(_ hex: UInt32) -> (Double, Double, Double) {
        func linear(_ channel: UInt32) -> Double {
            let c = Double(channel & 0xFF) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return (linear(hex >> 16), linear(hex >> 8), linear(hex))
    }

    private static func byte(_ linear: Double) -> UInt32 {
        let c = min(max(linear, 0), 1)
        let encoded = c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055
        return UInt32((min(max(encoded, 0), 1) * 255).rounded())
    }
}
