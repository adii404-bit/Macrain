import Foundation

public struct RMColor: Codable, Equatable, Hashable, Sendable {
    public var r: Double
    public var g: Double
    public var b: Double
    public var a: Double

    public init(r: Double, g: Double, b: Double, a: Double = 1.0) {
        self.r = max(0, min(1, r))
        self.g = max(0, min(1, g))
        self.b = max(0, min(1, b))
        self.a = max(0, min(1, a))
    }

    public static let clear = RMColor(r: 0, g: 0, b: 0, a: 0)
    public static let white = RMColor(r: 1, g: 1, b: 1, a: 1)
    public static let black = RMColor(r: 0, g: 0, b: 0, a: 1)

    public static func parse(_ raw: String?) -> RMColor? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }

        if raw.contains(",") {
            let parts = raw.split(separator: ",").map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard parts.count >= 3 else { return nil }
            guard let rv = Double(parts[0]),
                  let gv = Double(parts[1]),
                  let bv = Double(parts[2]) else {
                return nil
            }
            let av: Double = parts.count >= 4 ? (Double(parts[3]) ?? 255.0) : 255.0
            return RMColor(r: rv / 255.0, g: gv / 255.0, b: bv / 255.0, a: av / 255.0)
        }

        var hex = raw
        if hex.hasPrefix("#") {
            hex.removeFirst()
        } else if hex.lowercased().hasPrefix("0x") {
            hex.removeFirst(2)
        }

        guard hex.count == 6 || hex.count == 8, let value = UInt64(hex, radix: 16) else {
            return nil
        }

        if hex.count == 6 {
            let r = Double((value >> 16) & 0xFF) / 255.0
            let g = Double((value >> 8) & 0xFF) / 255.0
            let b = Double(value & 0xFF) / 255.0
            return RMColor(r: r, g: g, b: b, a: 1.0)
        } else {
            let r = Double((value >> 24) & 0xFF) / 255.0
            let g = Double((value >> 16) & 0xFF) / 255.0
            let b = Double((value >> 8) & 0xFF) / 255.0
            let a = Double(value & 0xFF) / 255.0
            return RMColor(r: r, g: g, b: b, a: a)
        }
    }
}
