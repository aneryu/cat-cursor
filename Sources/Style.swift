import AppKit
import simd

enum Animal: String, Codable, CaseIterable, Identifiable {
    case cat, fox, bunny, bear, dog, picture
    var id: String { rawValue }
    var index: Float {
        switch self {
        case .cat: return 0
        case .fox: return 1
        case .bunny: return 2
        case .bear: return 3
        case .dog: return 4
        case .picture: return 5
        }
    }
    var label: String { self == .picture ? "Picture / emoji" : rawValue.capitalized }
    var word: String {
        switch self {
        case .cat: return "MEOW!"
        case .fox: return "YIP!"
        case .bunny: return "SQUEAK!"
        case .bear: return "ROAR!"
        case .dog: return "WOOF!"
        case .picture: return "HEY!"
        }
    }
}

enum Pattern: Int, Codable, CaseIterable, Identifiable {
    case solid, tabby, tuxedo, patches, points, spots
    var id: Int { rawValue }
    var label: String { ["Solid", "Tabby stripes", "Tuxedo", "Patches", "Dark points", "Spots"][rawValue] }
}

enum Accessory: String, Codable, CaseIterable, Identifiable {
    case none, collar, bow, santa
    var id: String { rawValue }
    var label: String { ["none": "None", "collar": "Collar and bell", "bow": "Bow", "santa": "Santa hat"][rawValue]! }
}

/// Everything that makes one character look different from another. Colours are "RRGGBB".
struct Style: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var name = "Midnight"
    var animal = Animal.cat
    var pattern = Pattern.solid
    var fur = "070709"
    var fur2 = "2A2A2E"
    var eye = "EAB73C"
    var pupil = "050505"
    var pupilSize: Float = 0.0
    var eyeSize: Float = 1.06
    var outline = "F6F6F3"
    var outlineWidth: Float = 0.96
    var inner = "1B1B1E"
    var nose = false
    var accent = "EAB73C"
    var accessory = Accessory.none
    var accessoryColor = "D8392F"
    var chub: Float = 1.06
    var head: Float = 1.08
    var ears: Float = 0.96
    var tail: Float = 1.0
    var fluff: Float = 1.05
    var word = "MEOW!"
    var emoji = "🐸"
    var imageFile: String? = nil

    static let builtins: [Style] = [
        Style(id: "midnight"),
        Style(id: "marmalade", name: "Marmalade", pattern: .tabby, fur: "EE8E35", fur2: "C55F14", eye: "FFF3D6", pupil: "1D0D04", pupilSize: 0.62, eyeSize: 1.04, inner: "F6B07A", nose: false),
        Style(id: "tuxedo", name: "Tuxedo", pattern: .tuxedo, fur: "17181C", fur2: "FBFAF6", eye: "8CCB5E", pupil: "0B0B0B", pupilSize: 0.60, eyeSize: 1.04, outline: "F6F6F3", inner: "F2B6B6", nose: true, accessory: .bow),
        Style(id: "calico", name: "Calico", pattern: .patches, fur: "FBF5EA", fur2: "E58A3A", eye: "5B9E6B", pupil: "171310", pupilSize: 0.62, eyeSize: 1.04, outline: "C9BBA6", inner: "F4B8AE", nose: true),
        Style(id: "siamese", name: "Siamese", pattern: .points, fur: "EFE2CC", fur2: "4A382F", eye: "6FB6E8", pupil: "14202B", pupilSize: 0.56, eyeSize: 1.04, inner: "6B5145", nose: false),
        Style(id: "smoke", name: "Smoke", pattern: .tabby, fur: "8E97A3", fur2: "59626F", eye: "F2D24B", pupil: "15181C", pupilSize: 0.56, eyeSize: 1.04, inner: "D2AAB0", nose: true, accessory: .collar, chub: 1.12),
        Style(id: "fox", name: "Fox", animal: .fox, pattern: .tuxedo, fur: "E2642B", fur2: "FFF6EA", eye: "2A1712", pupil: "1A0E0A", pupilSize: 0.9, eyeSize: 0.92, inner: "3A2019", nose: true, ears: 1.05, tail: 1.05, fluff: 2.6, word: "YIP!"),
        Style(id: "bunny", name: "Bunny", animal: .bunny, pattern: .solid, fur: "FFF9F3", fur2: "F3DCD3", eye: "3A2B2B", pupil: "241919", pupilSize: 0.9, eyeSize: 0.96, outline: "D9C6BF", inner: "F6B8BE", nose: true, accent: "F08CA0", word: "SQUEAK!"),
        Style(id: "bear", name: "Bear", animal: .bear, pattern: .solid, fur: "8A5A3A", fur2: "D9B48C", eye: "20130C", pupil: "160C07", pupilSize: 0.9, eyeSize: 0.88, inner: "D9B48C", nose: true, chub: 1.18, word: "ROAR!"),
        Style(id: "puppy", name: "Puppy", animal: .dog, pattern: .patches, fur: "FFF4E2", fur2: "A86A3D", eye: "2A1B12", pupil: "1B110B", pupilSize: 0.9, eyeSize: 0.94, outline: "CDB79C", inner: "A86A3D", nose: true, accessory: .collar, accessoryColor: "3E8EDE", word: "WOOF!"),
        Style(id: "santa", name: "Santa Paws", fur: "070709", pupilSize: 0.0, eyeSize: 1.06, accessory: .santa),
        Style(id: "frog", name: "Emoji", animal: .picture, word: "RIBBIT!", emoji: "🐸"),
    ]
    var isBuiltin: Bool { Style.builtins.contains { $0.id == id } }

    static func random() -> Style {
        func hex(_ h: CGFloat, _ s: CGFloat, _ b: CGFloat) -> String { NSColor(hue: h.truncatingRemainder(dividingBy: 1), saturation: s, brightness: b, alpha: 1).hex }
        var s = Style()
        s.id = UUID().uuidString
        s.name = ["Biscuit", "Pixel", "Mochi", "Noodle", "Waffles", "Pickle", "Comet", "Olive", "Tofu", "Ziggy"].randomElement()!
        s.animal = [.cat, .cat, .cat, .fox, .bunny, .bear, .dog].randomElement()!
        s.word = s.animal.word
        s.pattern = Pattern.allCases.randomElement()!
        let h = CGFloat.random(in: 0...1), dark = Bool.random()
        s.fur = hex(h, .random(in: 0.15...0.7), dark ? .random(in: 0.1...0.35) : .random(in: 0.75...1))
        s.fur2 = hex(h + .random(in: -0.08...0.08), .random(in: 0.2...0.7), dark ? .random(in: 0.6...1) : .random(in: 0.3...0.6))
        s.eye = hex(h + 0.5, 0.65, 0.95)
        s.pupil = "101010"
        s.pupilSize = .random(in: 0.6...0.85)
        s.inner = hex(0.98, 0.3, 0.92)
        s.nose = Bool.random()
        s.accent = s.eye
        s.accessory = Accessory.allCases.randomElement()!
        s.accessoryColor = hex(h + 0.35, 0.75, 0.85)
        s.chub = .random(in: 0.88...1.22); s.head = .random(in: 0.9...1.15)
        s.ears = .random(in: 0.8...1.25); s.tail = .random(in: 0.7...1.2)
        s.fluff = s.animal == .fox ? 2.4 : .random(in: 0.9...1.9)
        return s
    }
}

extension NSColor {
    convenience init(hex: String) {
        let v = UInt32(hex, radix: 16) ?? 0
        self.init(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }
    var hex: String {
        guard let c = usingColorSpace(.sRGB) else { return "000000" }
        let f = { (x: CGFloat) in Int((min(max(x, 0), 1) * 255).rounded()) }
        return String(format: "%02X%02X%02X", f(c.redComponent), f(c.greenComponent), f(c.blueComponent))
    }
    var rgba: SIMD4<Float> {
        let c = usingColorSpace(.sRGB) ?? .black
        return SIMD4(Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent), 1)
    }
}
