import AppKit
import CoreText
import Foundation
import RainMacCore

public final class FontLoader {
    public static let shared = FontLoader()

    public static let rainmeterDPIScale: CGFloat = 96.0 / 72.0

    private var registeredFontURLs = Set<String>()

    private var bundledPostScriptByAlias: [String: String] = [:]
    private var fontCache: [String: NSFont] = [:]
    private let expr = ExpressionEvaluator()

    private init() {}

    public func registerPackageFonts(in packageDir: URL) {
        let fm = FileManager.default
        let resDir = packageDir.appendingPathComponent("resources")
        guard let enumerator = fm.enumerator(at: resDir, includingPropertiesForKeys: nil) else { return }

        while let url = enumerator.nextObject() as? URL {
            let ext = url.pathExtension.lowercased()
            guard ext == "ttf" || ext == "otf" || ext == "ttc" else { continue }

            let path = url.standardizedFileURL.path
            if !registeredFontURLs.contains(path) {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
                registeredFontURLs.insert(path)
                fontCache.removeAll()
            }

            if let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] {
                let stem = url.deletingPathExtension().lastPathComponent.lowercased()
                for desc in descriptors {
                    guard let psName = CTFontDescriptorCopyAttribute(desc, kCTFontNameAttribute) as? String else {
                        continue
                    }
                    bundledPostScriptByAlias[psName.lowercased()] = psName
                    if let family = CTFontDescriptorCopyAttribute(desc, kCTFontFamilyNameAttribute) as? String {
                        bundledPostScriptByAlias[family.lowercased()] = psName
                    }
                    if let display = CTFontDescriptorCopyAttribute(desc, kCTFontDisplayNameAttribute) as? String {
                        bundledPostScriptByAlias[display.lowercased()] = psName
                    }
                    if bundledPostScriptByAlias[stem] == nil {
                        bundledPostScriptByAlias[stem] = psName
                    }
                }
            }
        }
    }

    public func resolveFont(
        face: String?,
        fallbackFace: String?,
        size: CGFloat,
        weight: Int?,
        style: String?
    ) -> NSFont {
        let clampedSize = max(4, min(320, size))
        let cacheKey = "\(face ?? "")|\(fallbackFace ?? "")|\(String(format: "%.2f", clampedSize))|\(weight ?? 400)|\(style ?? "")"
        if let cached = fontCache[cacheKey] {
            return cached
        }

        let styleLower = (style ?? "").lowercased()
        let isBold = styleLower.contains("bold") || (weight ?? 400) >= 600
        let isItalic = styleLower.contains("italic") || styleLower.contains("oblique")
        let nsWeight = mapWeight(weight, isBold: isBold)

        let candidates = [face, fallbackFace]
            .compactMap { $0.map { VariableResolver.stripOuterQuotes($0).trimmingCharacters(in: .whitespacesAndNewlines) } }
            .filter { !$0.isEmpty }

        var baseFont: NSFont? = nil

        for name in candidates {
            let lower = name.lowercased()

            if let psName = bundledPostScriptByAlias[lower],
               let bundled = NSFont(name: psName, size: clampedSize) {
                baseFont = bundled
                break
            }

            if let exact = NSFont(name: name, size: clampedSize) {
                baseFont = exact
                break
            }

            var traits: NSFontTraitMask = []
            if isBold { traits.insert(.boldFontMask) }
            if isItalic { traits.insert(.italicFontMask) }
            let weightIdx = max(1, min(14, (weight ?? (isBold ? 700 : 400)) / 80))
            if let familyFont = NSFontManager.shared.font(withFamily: name, traits: traits, weight: weightIdx, size: clampedSize) {
                baseFont = familyFont
                break
            }
        }

        var font = baseFont ?? NSFont.systemFont(ofSize: clampedSize, weight: nsWeight)

        if isBold {
            let converted = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
            if converted.fontName != font.fontName { font = converted }
        }
        if isItalic {
            let converted = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
            if converted.fontName != font.fontName { font = converted }
        }

        fontCache[cacheKey] = font
        return font
    }

    public func windowsVerticalBaselineOffset(for font: NSFont) -> CGFloat {
        let ctFont = font as CTFont
        guard let os2Data = CTFontCopyTable(ctFont, CTFontTableTag(kCTFontTableOS2), []) as Data?,
              let hheaData = CTFontCopyTable(ctFont, CTFontTableTag(kCTFontTableHhea), []) as Data?,
              let headData = CTFontCopyTable(ctFont, CTFontTableTag(kCTFontTableHead), []) as Data?,
              os2Data.count >= 78, hheaData.count >= 6, headData.count >= 20 else {
            return 0
        }

        func readUInt16(_ d: Data, _ offset: Int) -> UInt16 {
            (UInt16(d[offset]) << 8) | UInt16(d[offset + 1])
        }
        func readInt16(_ d: Data, _ offset: Int) -> Int16 {
            Int16(bitPattern: readUInt16(d, offset))
        }

        let unitsPerEm = Double(readUInt16(headData, 18))
        guard unitsPerEm > 0 else { return 0 }
        let winAscent = Double(readUInt16(os2Data, 74))
        let hheaAscent = Double(readInt16(hheaData, 4))

        let diffUnits = winAscent - hheaAscent
        if abs(diffUnits) < 2 { return 0 }
        let deltaPx = (diffUnits / unitsPerEm) * Double(font.pointSize)
        return CGFloat(max(-font.pointSize * 0.45, min(font.pointSize * 0.45, deltaPx)))
    }

    public func buildAttributedString(
        text: String,
        options: [String: String]
    ) -> (attributed: NSAttributedString, extraTrailingKern: CGFloat) {
        let rawFontSize = parseNumeric(options["fontsize"], defaultValue: 12)
        let scaledSize = CGFloat(rawFontSize) * Self.rainmeterDPIScale
        let fontWeight = options["fontweight"].flatMap { Int(parseNumeric($0, defaultValue: 400)) }
        let baseFont = resolveFont(
            face: options["fontface"],
            fallbackFace: options["rainmac_fallbackfont"],
            size: scaledSize,
            weight: fontWeight,
            style: options["stringstyle"]
        )

        let textColor = nsColor(from: RMColor.parse(options["fontcolor"]) ?? .white)
        let paragraph = NSMutableParagraphStyle()
        let alignStr = (options["stringalign"] ?? "left").lowercased()
        if alignStr.hasPrefix("center") {
            paragraph.alignment = .center
        } else if alignStr.hasPrefix("right") {
            paragraph.alignment = .right
        } else {
            paragraph.alignment = .left
        }

        let clip = Int(options["clipstring"] ?? "0") ?? 0
        if clip == 1 {
            paragraph.lineBreakMode = .byTruncatingTail
        } else if clip == 2 {
            paragraph.lineBreakMode = .byWordWrapping
        } else {
            paragraph.lineBreakMode = .byClipping
        }

        var baseAttrs: [NSAttributedString.Key: Any] = [
            .font: baseFont,
            .foregroundColor: textColor,
            .paragraphStyle: paragraph
        ]

        let effect = (options["stringeffect"] ?? "none").lowercased()
        if effect == "shadow" || effect == "border" {
            let shadow = NSShadow()
            shadow.shadowColor = nsColor(from: RMColor.parse(options["fonteffectcolor"]) ?? RMColor(r: 0, g: 0, b: 0, a: 0.75))
            shadow.shadowOffset = effect == "shadow" ? NSSize(width: 1, height: -1) : NSSize(width: 0, height: 0)
            shadow.shadowBlurRadius = effect == "shadow" ? 2.0 : 1.5
            baseAttrs[.shadow] = shadow
        }

        let mutable = NSMutableAttributedString(string: text, attributes: baseAttrs)
        var extraKern: CGFloat = 0

        var inlineEntries: [(Int, String)] = []
        for (k, v) in options {
            if k == "inlinesetting" {
                inlineEntries.append((1, v))
            } else if k.hasPrefix("inlinesetting"), let idx = Int(k.dropFirst("inlinesetting".count)) {
                inlineEntries.append((idx, v))
            }
        }
        inlineEntries.sort { $0.0 < $1.0 }

        for (idx, settingRaw) in inlineEntries {
            let patternKey = idx == 1 ? "inlinepattern" : "inlinepattern\(idx)"
            let pattern = options[patternKey].map { VariableResolver.stripOuterQuotes($0) }
            let ranges = matchingRanges(in: mutable.string, pattern: pattern)
            guard !ranges.isEmpty else { continue }

            let parts = settingRaw.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            guard let command = parts.first?.lowercased() else { continue }

            switch command {
            case "characterspacing":
                let leading = parts.count > 1 ? parseNumeric(parts[1], defaultValue: 0) : 0
                let trailing = parts.count > 2 ? parseNumeric(parts[2], defaultValue: 0) : 0
                let spacing = CGFloat(leading + trailing)
                extraKern = max(extraKern, spacing)
                for r in ranges {

                    let kernLen = max(0, r.length - 1)
                    if kernLen > 0 {
                        mutable.addAttribute(.kern, value: spacing, range: NSRange(location: r.location, length: kernLen))
                    }
                }

            case "size":
                if parts.count > 1 {
                    let newPt = CGFloat(parseNumeric(parts[1], defaultValue: rawFontSize)) * Self.rainmeterDPIScale
                    for r in ranges {
                        let curFont = (mutable.attribute(.font, at: r.location, effectiveRange: nil) as? NSFont) ?? baseFont
                        if let resized = NSFont(descriptor: curFont.fontDescriptor, size: max(4, newPt)) {
                            mutable.addAttribute(.font, value: resized, range: r)
                        }
                    }
                }

            case "color":
                if parts.count > 1, let c = RMColor.parse(parts[1]) {
                    for r in ranges {
                        mutable.addAttribute(.foregroundColor, value: nsColor(from: c), range: r)
                    }
                }

            case "gradientcolor":

                if parts.count > 2 {
                    let firstStop = parts[2].components(separatedBy: ";").first
                    if let c = RMColor.parse(firstStop) {
                        for r in ranges {
                            mutable.addAttribute(.foregroundColor, value: nsColor(from: c), range: r)
                        }
                    }
                }

            case "case":
                if parts.count > 1 {
                    let mode = parts[1].lowercased()
                    for r in ranges.reversed() {
                        let sub = (mutable.string as NSString).substring(with: r)
                        let replaced: String
                        switch mode {
                        case "upper": replaced = sub.uppercased()
                        case "lower": replaced = sub.lowercased()
                        case "proper": replaced = sub.capitalized
                        default: replaced = sub
                        }
                        mutable.replaceCharacters(in: r, with: replaced)
                    }
                }

            case "weight":
                if parts.count > 1 {
                    let w = Int(parseNumeric(parts[1], defaultValue: 400))
                    let weightedFont = resolveFont(
                        face: options["fontface"],
                        fallbackFace: options["rainmac_fallbackfont"],
                        size: scaledSize,
                        weight: w,
                        style: options["stringstyle"]
                    )
                    for r in ranges {
                        mutable.addAttribute(.font, value: weightedFont, range: r)
                    }
                }

            case "face":
                if parts.count > 1 {
                    let faceFont = resolveFont(
                        face: parts[1],
                        fallbackFace: nil,
                        size: scaledSize,
                        weight: fontWeight,
                        style: options["stringstyle"]
                    )
                    for r in ranges {
                        mutable.addAttribute(.font, value: faceFont, range: r)
                    }
                }

            case "italic", "oblique":
                for r in ranges {
                    let curFont = (mutable.attribute(.font, at: r.location, effectiveRange: nil) as? NSFont) ?? baseFont
                    let italic = NSFontManager.shared.convert(curFont, toHaveTrait: .italicFontMask)
                    mutable.addAttribute(.font, value: italic, range: r)
                }

            case "underline":
                for r in ranges {
                    mutable.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: r)
                }

            case "strikethrough":
                for r in ranges {
                    mutable.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: r)
                }

            case "shadow":
                let sx = parts.count > 1 ? parseNumeric(parts[1], defaultValue: 1) : 1
                let sy = parts.count > 2 ? parseNumeric(parts[2], defaultValue: 1) : 1
                let blur = parts.count > 3 ? parseNumeric(parts[3], defaultValue: 2) : 2
                let color = parts.count > 4 ? (RMColor.parse(parts[4]) ?? RMColor(r: 0, g: 0, b: 0, a: 0.7)) : RMColor(r: 0, g: 0, b: 0, a: 0.7)
                let shadow = NSShadow()
                shadow.shadowOffset = NSSize(width: sx, height: -sy)
                shadow.shadowBlurRadius = CGFloat(blur)
                shadow.shadowColor = nsColor(from: color)
                for r in ranges {
                    mutable.addAttribute(.shadow, value: shadow, range: r)
                }

            default:
                break
            }
        }

        return (mutable, extraKern)
    }

    private func matchingRanges(in text: String, pattern: String?) -> [NSRange] {
        let fullLen = (text as NSString).length
        guard fullLen > 0 else { return [] }
        guard let pattern = pattern, !pattern.isEmpty else {
            return [NSRange(location: 0, length: fullLen)]
        }
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return [NSRange(location: 0, length: fullLen)]
        }
        return regex.matches(in: text, range: NSRange(location: 0, length: fullLen)).map(\.range)
    }

    private func parseNumeric(_ raw: String?, defaultValue: Double) -> Double {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return defaultValue
        }
        if let d = Double(raw) { return d }
        if let computed = expr.evaluate(raw) { return computed }
        return defaultValue
    }

    private func nsColor(from c: RMColor) -> NSColor {
        NSColor(calibratedRed: c.r, green: c.g, blue: c.b, alpha: c.a)
    }

    private func mapWeight(_ weight: Int?, isBold: Bool) -> NSFont.Weight {
        guard let w = weight else {
            return isBold ? .bold : .regular
        }
        switch w {
        case ..<200: return .ultraLight
        case 200..<300: return .thin
        case 300..<400: return .light
        case 400..<500: return .regular
        case 500..<600: return .medium
        case 600..<700: return .semibold
        case 700..<800: return .bold
        case 800..<900: return .heavy
        default: return .black
        }
    }
}
