import AppKit
import CoreGraphics
import Foundation
import RainMacCore

public protocol SkinCanvasViewDelegate: AnyObject {
    func canvasDidRequestDragWindow(by delta: CGPoint)
    func canvasDidFinishDraggingWindow()
    func canvasContextMenu() -> NSMenu
}

public final class SkinCanvasView: NSView, SkinLayoutMetricsProvider {
    public weak var runtime: SkinRuntime?
    public weak var canvasDelegate: SkinCanvasViewDelegate?
    public var isDraggable: Bool = true
    public var renderScale: CGFloat = 1.0 {
        didSet { needsDisplay = true }
    }

    private var frameSnapshot: SkinRenderFrame?
    private var imageCache: [String: NSImage] = [:]
    private var imagePixelSizeCache: [String: CGSize] = [:]
    private var trackingArea: NSTrackingArea?
    private var dragStartScreenPoint: CGPoint?
    private var didDragMove: Bool = false
    private let expr = ExpressionEvaluator()

    public override var isFlipped: Bool { true }
    public override var isOpaque: Bool { false }

    public func updateFrame(_ frame: SkinRenderFrame) {
        self.frameSnapshot = frame
        self.needsDisplay = true
    }

    public func measureStringSize(
        text: String,
        options: [String: String],
        maxWidth: CGFloat?
    ) -> CGSize {
        let safeText = text.isEmpty ? " " : text
        let (attrStr, extraKern) = FontLoader.shared.buildAttributedString(text: safeText, options: options)

        let constraint = CGSize(
            width: maxWidth ?? CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        let drawOpts: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let rect = attrStr.boundingRect(with: constraint, options: drawOpts, context: nil)

        let w = ceil(rect.width + max(2, extraKern * 0.5))
        let h = ceil(rect.height + 2)
        return CGSize(width: w, height: h)
    }

    public func measureImageSize(at url: URL) -> CGSize? {
        let key = url.standardizedFileURL.path
        if let cached = imagePixelSizeCache[key] {
            return cached
        }
        guard let image = NSImage(contentsOf: url) else { return nil }
        imageCache[key] = image

        if let rep = image.representations.first, rep.pixelsWide > 0 && rep.pixelsHigh > 0 {
            let size = CGSize(width: CGFloat(rep.pixelsWide), height: CGFloat(rep.pixelsHigh))
            imagePixelSizeCache[key] = size
            return size
        }
        let size = image.size
        if size.width > 0 && size.height > 0 {
            imagePixelSizeCache[key] = size
            return size
        }
        return nil
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    public override func mouseDown(with event: NSEvent) {
        let pt = skinPoint(from: event)
        dragStartScreenPoint = NSEvent.mouseLocation
        didDragMove = false
        runtime?.handleMouseEvent(.leftDown, at: pt)
    }

    public override func mouseDragged(with event: NSEvent) {
        guard isDraggable, let last = dragStartScreenPoint else { return }
        let current = NSEvent.mouseLocation
        let dx = current.x - last.x
        let dy = current.y - last.y
        if abs(dx) > 1.5 || abs(dy) > 1.5 {
            didDragMove = true
        }
        if didDragMove {
            dragStartScreenPoint = current
            canvasDelegate?.canvasDidRequestDragWindow(by: CGPoint(x: dx, y: dy))
        }
    }

    public override func mouseUp(with event: NSEvent) {
        let wasDragging = didDragMove
        dragStartScreenPoint = nil
        didDragMove = false

        if wasDragging {
            canvasDelegate?.canvasDidFinishDraggingWindow()
            return
        }

        let pt = skinPoint(from: event)
        if event.clickCount == 2 {
            if runtime?.handleMouseEvent(.leftDoubleClick, at: pt) == true {
                return
            }
        }
        runtime?.handleMouseEvent(.leftUp, at: pt)
    }

    public override func rightMouseUp(with event: NSEvent) {
        let pt = skinPoint(from: event)
        if !event.modifierFlags.contains(.option),
           runtime?.handleMouseEvent(.rightUp, at: pt) == true {
            return
        }
        if let menu = canvasDelegate?.canvasContextMenu() {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        }
    }

    public override func mouseMoved(with event: NSEvent) {
        let pt = skinPoint(from: event)
        runtime?.handleMouseMoved(to: pt)
        if let hit = runtime?.hitTestMeter(at: pt), let tip = hit.tooltipText, !tip.isEmpty {
            self.toolTip = tip
        } else {
            self.toolTip = nil
        }
    }

    public override func mouseExited(with event: NSEvent) {
        runtime?.handleMouseMoved(to: nil)
    }

    public override func scrollWheel(with event: NSEvent) {
        let pt = skinPoint(from: event)
        if event.scrollingDeltaY > 0 {
            runtime?.handleMouseEvent(.scrollUp, at: pt)
        } else if event.scrollingDeltaY < 0 {
            runtime?.handleMouseEvent(.scrollDown, at: pt)
        }
    }

    private func skinPoint(from event: NSEvent) -> CGPoint {
        let local = convert(event.locationInWindow, from: nil)
        let s = max(0.1, renderScale)
        return CGPoint(x: local.x / s, y: local.y / s)
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext,
              let frame = frameSnapshot else {
            return
        }

        ctx.saveGState()
        ctx.clear(bounds)
        ctx.scaleBy(x: renderScale, y: renderScale)

        if frame.backgroundMode == 0,
           let bgPath = frame.backgroundImagePath,
           let bgURL = runtime?.resolveAssetURL(for: bgPath),
           let bgImage = loadImage(at: bgURL) {
            drawNineSliceImage(bgImage, in: CGRect(origin: .zero, size: frame.size), margins: frame.backgroundMargins, ctx: ctx)
        } else if frame.backgroundMode == 2, let bg1 = frame.solidColor {
            let bgRect = CGRect(origin: .zero, size: frame.size)
            drawSolidOrGradient(in: ctx, rect: bgRect, color1: bg1, color2: frame.solidColor2, angleDeg: frame.gradientAngle)
        }

        let containerNames = Set(frame.meters.compactMap { $0.resolvedOptions["container"]?.lowercased() }.filter { !$0.isEmpty })
        let meterByLowerName = Dictionary(uniqueKeysWithValues: frame.meters.map { ($0.name.lowercased(), $0) })

        for meter in frame.meters where !meter.hidden {
            if containerNames.contains(meter.name.lowercased()) {
                continue
            }
            ctx.saveGState()
            if let contName = meter.resolvedOptions["container"]?.lowercased(),
               let containerMeter = meterByLowerName[contName] {
                applyContainerClip(containerMeter, in: ctx)
            }
            let antiAlias = meter.resolvedOptions["antialias"] != "0"
            ctx.setShouldAntialias(antiAlias)
            ctx.setAllowsAntialiasing(antiAlias)

            if meter.meterType != "bar" && meter.meterType != "histogram",
               let sc = RMColor.parse(meter.resolvedOptions["solidcolor"]) {
                let sc2 = RMColor.parse(meter.resolvedOptions["solidcolor2"])
                let angle = parseNumeric(meter.resolvedOptions["gradientangle"], defaultValue: 0)
                drawSolidOrGradient(in: ctx, rect: meter.frame, color1: sc, color2: sc2, angleDeg: angle)
            }

            switch meter.meterType {
            case "string":
                drawStringMeter(meter, in: ctx)
            case "image":
                drawImageMeter(meter, in: ctx)
            case "bar":
                drawBarMeter(meter, in: ctx)
            case "roundline":
                drawRoundlineMeter(meter, in: ctx)
            case "histogram":
                drawHistogramMeter(meter, in: ctx)
            case "line":
                drawLineMeter(meter, in: ctx)
            case "shape":
                drawShapeMeter(meter, in: ctx)
            case "rotator":
                drawRotatorMeter(meter, in: ctx)
            case "bitmap":
                drawBitmapMeter(meter, in: ctx)
            default:
                break
            }

            ctx.restoreGState()
        }

        ctx.restoreGState()
    }

    private func drawStringMeter(_ meter: RenderedMeterState, in ctx: CGContext) {
        guard let runtime = runtime else { return }
        let opts = meter.resolvedOptions
        let text = runtime.formatMeterText(options: opts, boundMeasures: meter.measureValues)
        guard !text.isEmpty else { return }

        let (attrStr, _) = FontLoader.shared.buildAttributedString(text: text, options: opts)
        let pad = parsePadding(opts["padding"])
        var drawRect = CGRect(
            x: meter.frame.origin.x + pad.l,
            y: meter.frame.origin.y + pad.t,
            width: max(1, meter.frame.width - pad.l - pad.r),
            height: max(1, meter.frame.height - pad.t - pad.b)
        )

        if let primaryFont = attrStr.attribute(.font, at: 0, effectiveRange: nil) as? NSFont {
            drawRect.origin.y += FontLoader.shared.windowsVerticalBaselineOffset(for: primaryFont)
        }

        let alignStr = (opts["stringalign"] ?? "lefttop").lowercased()
        let hasExplicitH = opts["h"] != nil
        if hasExplicitH {
            let measuredH = ceil(attrStr.boundingRect(
                with: CGSize(width: drawRect.width, height: CGFloat.greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                context: nil
            ).height)
            if (alignStr.hasSuffix("center") && alignStr != "center") {
                drawRect.origin.y += max(0, (drawRect.height - measuredH) / 2.0)
            } else if alignStr.hasSuffix("bottom") {
                drawRect.origin.y += max(0, drawRect.height - measuredH)
            }
        }

        let angleRad = CGFloat(parseNumeric(opts["angle"], defaultValue: 0))

        ctx.saveGState()
        if abs(angleRad) > 0.001 {
            ctx.translateBy(x: drawRect.origin.x, y: drawRect.origin.y)
            ctx.rotate(by: angleRad)
            let localRect = CGRect(origin: .zero, size: drawRect.size)
            attrStr.draw(with: localRect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        } else {
            if opts["clipstring"] == "1" {
                ctx.clip(to: drawRect)
            }
            attrStr.draw(with: drawRect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        }
        ctx.restoreGState()
    }

    private func drawImageMeter(_ meter: RenderedMeterState, in ctx: CGContext) {
        let opts = meter.resolvedOptions
        guard let url = runtime?.resolveImageAssetURL(options: opts, primaryMeasureValue: meter.primaryMeasureValue),
              let image = loadImage(at: url) else {
            return
        }

        let alpha = CGFloat(parseNumeric(opts["imagealpha"], defaultValue: 255) / 255.0)
        let rotateDeg = CGFloat(parseNumeric(opts["imagerotate"], defaultValue: 0))
        let preserveAspect = Int(parseNumeric(opts["preserveaspectratio"], defaultValue: 0))
        let tint = RMColor.parse(opts["imagetint"])
        let greyscale = opts["greyscale"] == "1"
        let flipMode = (opts["imageflip"] ?? "none").lowercased()
        let tile = opts["tile"] == "1"

        var drawImage = image
        if greyscale {
            drawImage = greyscaleImage(drawImage)
        }
        if let tint = tint {
            drawImage = multiplyTintedImage(drawImage, color: nsColor(from: tint))
        }

        var sourceCrop = NSRect.zero
        if let cropSpec = opts["imagecrop"] {
            let parts = cropSpec.split(separator: ",").map { parseNumeric(String($0), defaultValue: 0) }
            if parts.count >= 4, parts[2] > 0, parts[3] > 0 {

                let imgH = Double(drawImage.size.height)
                let flippedY = max(0, imgH - parts[1] - parts[3])
                sourceCrop = NSRect(x: parts[0], y: flippedY, width: parts[2], height: parts[3])
            }
        }

        ctx.saveGState()
        if let maskPath = opts["maskimagename"],
           let maskURL = runtime?.resolveAssetURL(for: maskPath),
           let maskNS = loadImage(at: maskURL),
           let maskCG = maskNS.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            ctx.clip(to: meter.frame, mask: maskCG)
        }

        if tile && drawImage.size.width > 0 && drawImage.size.height > 0 {
            ctx.clip(to: meter.frame)
            var y = meter.frame.minY
            while y < meter.frame.maxY {
                var x = meter.frame.minX
                while x < meter.frame.maxX {
                    let tileRect = CGRect(x: x, y: y, width: drawImage.size.width, height: drawImage.size.height)
                    drawImage.draw(in: tileRect, from: sourceCrop, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
                    x += drawImage.size.width
                }
                y += drawImage.size.height
            }
            ctx.restoreGState()
            return
        }

        var targetRect = meter.frame
        if preserveAspect == 1 && drawImage.size.width > 0 && drawImage.size.height > 0 {
            let scale = min(targetRect.width / drawImage.size.width, targetRect.height / drawImage.size.height)
            let w = drawImage.size.width * scale
            let h = drawImage.size.height * scale
            targetRect = CGRect(
                x: targetRect.midX - w / 2,
                y: targetRect.midY - h / 2,
                width: w,
                height: h
            )
        } else if preserveAspect == 2 && drawImage.size.width > 0 && drawImage.size.height > 0 {
            ctx.clip(to: meter.frame)
            let scale = max(targetRect.width / drawImage.size.width, targetRect.height / drawImage.size.height)
            let w = drawImage.size.width * scale
            let h = drawImage.size.height * scale
            targetRect = CGRect(x: targetRect.midX - w / 2, y: targetRect.midY - h / 2, width: w, height: h)
        }

        ctx.interpolationQuality = .high
        let flipH = flipMode == "horizontal" || flipMode == "both"
        let flipV = flipMode == "vertical" || flipMode == "both"

        if abs(rotateDeg) > 0.01 || flipH || flipV {
            ctx.translateBy(x: targetRect.midX, y: targetRect.midY)
            if abs(rotateDeg) > 0.01 { ctx.rotate(by: rotateDeg * .pi / 180.0) }
            if flipH || flipV { ctx.scaleBy(x: flipH ? -1 : 1, y: flipV ? -1 : 1) }
            let centered = CGRect(x: -targetRect.width / 2, y: -targetRect.height / 2, width: targetRect.width, height: targetRect.height)
            drawImage.draw(in: centered, from: sourceCrop, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
        } else {
            drawImage.draw(in: targetRect, from: sourceCrop, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
        }
        ctx.restoreGState()
    }

    private func drawBarMeter(_ meter: RenderedMeterState, in ctx: CGContext) {
        let opts = meter.resolvedOptions
        let rect = meter.frame
        let pct = CGFloat(meter.primaryMeasureValue?.percentValue ?? 0)
        let isVertical = (opts["barorientation"] ?? "horizontal").lowercased() == "vertical"
        let flip = opts["flip"] == "1"
        let cornerRadius = min(rect.width, rect.height) / 2.0

        if let trackColor = RMColor.parse(opts["solidcolor"]) {
            let trackPath = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
            ctx.addPath(trackPath)
            ctx.setFillColor(cgColor(from: trackColor))
            ctx.fillPath()
        }

        guard pct > 0.001 else { return }

        let fillRect: CGRect
        if isVertical {
            let h = rect.height * pct
            fillRect = CGRect(
                x: rect.minX,
                y: flip ? rect.minY : (rect.maxY - h),
                width: rect.width,
                height: h
            )
        } else {
            let w = rect.width * pct
            fillRect = CGRect(
                x: flip ? (rect.maxX - w) : rect.minX,
                y: rect.minY,
                width: w,
                height: rect.height
            )
        }

        if let barImgName = opts["barimage"],
           let url = runtime?.resolveAssetURL(for: barImgName),
           let barImg = loadImage(at: url) {
            ctx.saveGState()
            ctx.clip(to: fillRect)
            barImg.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
            ctx.restoreGState()
        } else {
            let barColor = RMColor.parse(opts["barcolor"]) ?? RMColor(r: 0.37, g: 0.92, b: 0.83, a: 1.0)
            let cr = min(cornerRadius, min(fillRect.width, fillRect.height) / 2.0)
            let fillPath = CGPath(roundedRect: fillRect, cornerWidth: cr, cornerHeight: cr, transform: nil)
            ctx.addPath(fillPath)
            ctx.setFillColor(cgColor(from: barColor))
            ctx.fillPath()
        }
    }

    private func drawRoundlineMeter(_ meter: RenderedMeterState, in ctx: CGContext) {
        let opts = meter.resolvedOptions
        let rect = meter.frame
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let startAngle = CGFloat(parseNumeric(opts["startangle"], defaultValue: 0))
        let rotationAngle = CGFloat(parseNumeric(opts["rotationangle"], defaultValue: Double.pi * 2))
        let lineStart = CGFloat(parseNumeric(opts["linestart"], defaultValue: 0))
        let defaultLen = Double(min(rect.width, rect.height) / 2.0)
        let lineLength = CGFloat(parseNumeric(opts["linelength"], defaultValue: defaultLen))
        let lineWidth = CGFloat(parseNumeric(opts["linewidth"], defaultValue: 2))
        let isSolid = opts["solid"] == "1"
        let color = RMColor.parse(opts["linecolor"]) ?? .white

        let pct: CGFloat
        if let mv = meter.primaryMeasureValue {
            let rem = parseNumeric(opts["valueremainder"], defaultValue: 0)
            if rem > 0 {
                pct = CGFloat(mv.numberValue.truncatingRemainder(dividingBy: rem) / rem)
            } else {
                pct = CGFloat(mv.percentValue)
            }
        } else {
            pct = 1.0
        }

        let endAngle = startAngle + rotationAngle * pct

        if isSolid {
            let innerR = max(0, min(lineStart, lineLength))
            let outerR = max(lineStart, lineLength)
            let midR = (innerR + outerR) / 2.0
            let strokeW = max(1, outerR - innerR)

            ctx.setStrokeColor(cgColor(from: color))
            ctx.setLineWidth(strokeW)
            ctx.setLineCap(abs(pct - 1.0) < 0.005 ? .butt : .round)
            ctx.addArc(
                center: center,
                radius: midR,
                startAngle: startAngle,
                endAngle: endAngle,
                clockwise: rotationAngle < 0
            )
            ctx.strokePath()
        } else {
            let p1 = CGPoint(
                x: center.x + cos(endAngle) * lineStart,
                y: center.y + sin(endAngle) * lineStart
            )
            let p2 = CGPoint(
                x: center.x + cos(endAngle) * lineLength,
                y: center.y + sin(endAngle) * lineLength
            )
            ctx.setStrokeColor(cgColor(from: color))
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round)
            ctx.move(to: p1)
            ctx.addLine(to: p2)
            ctx.strokePath()
        }
    }

    private func drawHistogramMeter(_ meter: RenderedMeterState, in ctx: CGContext) {
        let opts = meter.resolvedOptions
        let rect = meter.frame

        if let bg = RMColor.parse(opts["solidcolor"]) {
            let bgPath = CGPath(roundedRect: rect, cornerWidth: 6, cornerHeight: 6, transform: nil)
            ctx.addPath(bgPath)
            ctx.setFillColor(cgColor(from: bg))
            ctx.fillPath()
        }

        let primaryColor = RMColor.parse(opts["primarycolor"]) ?? RMColor(r: 0.37, g: 0.92, b: 0.83, a: 0.75)
        let secondaryColor = RMColor.parse(opts["secondarycolor"]) ?? RMColor(r: 0.51, g: 0.55, b: 0.97, a: 0.65)
        let flip = opts["flip"] == "1"

        func drawSeries(_ samples: [Double], color: RMColor) {
            guard !samples.isEmpty else { return }
            let maxBars = max(1, Int(rect.width / 2.5))
            let visible = samples.suffix(maxBars)
            let barW = rect.width / CGFloat(max(1, maxBars))

            ctx.saveGState()
            let clipPath = CGPath(roundedRect: rect, cornerWidth: 6, cornerHeight: 6, transform: nil)
            ctx.addPath(clipPath)
            ctx.clip()

            let path = CGMutablePath()
            let startX = rect.maxX - CGFloat(visible.count) * barW
            let baseY = flip ? rect.minY : rect.maxY
            path.move(to: CGPoint(x: startX, y: baseY))

            for (idx, val) in visible.enumerated() {
                let x = startX + CGFloat(idx) * barW + barW * 0.5
                let h = CGFloat(max(0.02, min(1.0, val))) * rect.height
                let y = flip ? (rect.minY + h) : (rect.maxY - h)
                path.addLine(to: CGPoint(x: x, y: y))
            }
            path.addLine(to: CGPoint(x: rect.maxX, y: baseY))
            path.closeSubpath()

            ctx.addPath(path)
            ctx.setFillColor(cgColor(from: color))
            ctx.fillPath()

            let strokePath = CGMutablePath()
            for (idx, val) in visible.enumerated() {
                let x = startX + CGFloat(idx) * barW + barW * 0.5
                let h = CGFloat(max(0.02, min(1.0, val))) * rect.height
                let y = flip ? (rect.minY + h) : (rect.maxY - h)
                if idx == 0 { strokePath.move(to: CGPoint(x: x, y: y)) }
                else { strokePath.addLine(to: CGPoint(x: x, y: y)) }
            }
            ctx.addPath(strokePath)
            ctx.setStrokeColor(cgColor(from: RMColor(r: color.r, g: color.g, b: color.b, a: 1.0)))
            ctx.setLineWidth(1.5)
            ctx.strokePath()
            ctx.restoreGState()
        }

        drawSeries(meter.primaryHistory, color: primaryColor)
        drawSeries(meter.secondaryHistory, color: secondaryColor)
    }

    private func drawLineMeter(_ meter: RenderedMeterState, in ctx: CGContext) {
        let opts = meter.resolvedOptions
        let rect = meter.frame
        let lineWidth = CGFloat(parseNumeric(opts["linewidth"], defaultValue: 1.5))
        let color1 = RMColor.parse(opts["linecolor"]) ?? RMColor(r: 0.37, g: 0.92, b: 0.83, a: 1.0)
        let color2 = RMColor.parse(opts["linecolor2"]) ?? RMColor(r: 0.51, g: 0.55, b: 0.97, a: 1.0)

        func strokeSeries(_ samples: [Double], color: RMColor) {
            guard samples.count >= 2 else { return }
            let step = rect.width / CGFloat(max(1, samples.count - 1))
            ctx.beginPath()
            for (idx, v) in samples.enumerated() {
                let x = rect.minX + CGFloat(idx) * step
                let y = rect.maxY - CGFloat(max(0, min(1, v))) * rect.height
                if idx == 0 { ctx.move(to: CGPoint(x: x, y: y)) }
                else { ctx.addLine(to: CGPoint(x: x, y: y)) }
            }
            ctx.setStrokeColor(cgColor(from: color))
            ctx.setLineWidth(lineWidth)
            ctx.strokePath()
        }

        strokeSeries(meter.primaryHistory, color: color1)
        strokeSeries(meter.secondaryHistory, color: color2)
    }

    private func drawShapeMeter(_ meter: RenderedMeterState, in ctx: CGContext) {
        let opts = meter.resolvedOptions
        let origin = meter.frame.origin

        var shapeEntries: [(Int, String, String)] = []
        for (k, v) in opts {
            if k == "shape" {
                shapeEntries.append((1, k, v))
            } else if k.hasPrefix("shape"), let idx = Int(k.dropFirst(5)) {
                shapeEntries.append((idx, k, v))
            }
        }
        shapeEntries.sort { $0.0 < $1.0 }

        var combinedChildren = Set<String>()
        for (_, _, rawDef) in shapeEntries {
            let firstSeg = rawDef.components(separatedBy: "|").first?.trimmingCharacters(in: .whitespaces) ?? ""
            if firstSeg.lowercased().hasPrefix("combine ") {
                let parts = rawDef.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                let baseName = String(parts[0].dropFirst("combine ".count)).trimmingCharacters(in: .whitespaces).lowercased()
                combinedChildren.insert(baseName)
                for seg in parts.dropFirst() {
                    let tokens = seg.split(separator: " ")
                    if tokens.count >= 2 {
                        let op = tokens[0].lowercased()
                        if ["union", "intersect", "xor", "exclude"].contains(op) {
                            combinedChildren.insert(tokens[1].lowercased())
                        }
                    }
                }
            }
        }

        var builtPaths: [String: CGMutablePath] = [:]
        for (_, keyName, rawDef) in shapeEntries {
            let geomSpec = rawDef.components(separatedBy: "|").first?.trimmingCharacters(in: .whitespaces) ?? ""
            if !geomSpec.lowercased().hasPrefix("combine "),
               let p = buildShapeGeometryPath(geomSpec: geomSpec, origin: origin, opts: opts) {
                builtPaths[keyName.lowercased()] = p
            }
        }

        for (_, keyName, rawDef) in shapeEntries {
            if combinedChildren.contains(keyName.lowercased()) { continue }

            let segments = rawDef.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            guard let geomSpec = segments.first, !geomSpec.isEmpty else { continue }
            let modifiers = Array(segments.dropFirst())

            let isCombine = geomSpec.lowercased().hasPrefix("combine ")
            var useEvenOdd = false
            let path = CGMutablePath()

            if isCombine {
                let baseName = String(geomSpec.dropFirst("combine ".count)).trimmingCharacters(in: .whitespaces).lowercased()
                if let bp = builtPaths[baseName] { path.addPath(bp) }
                for seg in modifiers {
                    let tokens = seg.split(separator: " ")
                    guard tokens.count >= 2 else { continue }
                    let op = tokens[0].lowercased()
                    let otherName = tokens[1].lowercased()
                    if let opPath = builtPaths[otherName] {
                        if op == "union" || op == "xor" || op == "exclude" {
                            path.addPath(opPath)
                            if op == "xor" || op == "exclude" { useEvenOdd = true }
                        }
                    }
                }
            } else if let built = builtPaths[keyName.lowercased()] {
                path.addPath(built)
            } else {
                continue
            }

            let kind = geomSpec.split(separator: " ", maxSplits: 1).first?.lowercased() ?? ""

            var fillColor: RMColor? = .white
            var strokeColor: RMColor? = .black
            var strokeWidth: CGFloat = 1.0
            var linearGradName: String? = nil
            var radialGradName: String? = nil
            var offsetX: CGFloat = 0
            var offsetY: CGFloat = 0
            var rotateDeg: CGFloat = 0
            var scaleX: CGFloat = 1
            var scaleY: CGFloat = 1
            var strokeDashes: [CGFloat] = []
            var lineCap: CGLineCap = .butt
            var lineJoin: CGLineJoin = .miter

            func parseArg(_ raw: Substring) -> Double? {
                let s = raw.trimmingCharacters(in: .whitespaces)
                return Double(s) ?? expr.evaluate(s)
            }

            func applyModifier(_ mod: String) {
                let lower = mod.lowercased()
                if lower.hasPrefix("fill color ") {
                    fillColor = RMColor.parse(String(mod.dropFirst("fill color ".count)))
                } else if lower.hasPrefix("fill lineargradient ") {
                    linearGradName = String(mod.dropFirst("fill lineargradient ".count)).trimmingCharacters(in: .whitespaces).lowercased()
                } else if lower.hasPrefix("fill radialgradient ") {
                    radialGradName = String(mod.dropFirst("fill radialgradient ".count)).trimmingCharacters(in: .whitespaces).lowercased()
                } else if lower.hasPrefix("stroke color ") {
                    strokeColor = RMColor.parse(String(mod.dropFirst("stroke color ".count)))
                } else if lower.hasPrefix("strokewidth ") {
                    strokeWidth = CGFloat(parseNumeric(String(mod.dropFirst("strokewidth ".count)), defaultValue: 1.0))
                } else if lower.hasPrefix("strokedashes ") {
                    let vals = String(mod.dropFirst("strokedashes ".count)).split(separator: ",").compactMap(parseArg)
                    strokeDashes = vals.map { CGFloat(max(0.5, $0 * Double(max(1, strokeWidth)))) }
                } else if lower.hasPrefix("strokestartcap ") || lower.hasPrefix("strokeendcap ") {
                    if lower.contains("round") { lineCap = .round }
                    else if lower.contains("square") { lineCap = .square }
                    else { lineCap = .butt }
                } else if lower.hasPrefix("strokelinejoin ") {
                    if lower.contains("round") { lineJoin = .round }
                    else if lower.contains("bevel") { lineJoin = .bevel }
                    else { lineJoin = .miter }
                } else if lower.hasPrefix("offset ") {
                    let vals = String(mod.dropFirst("offset ".count)).split(separator: ",").compactMap(parseArg)
                    if vals.count >= 2 { offsetX += CGFloat(vals[0]); offsetY += CGFloat(vals[1]) }
                } else if lower.hasPrefix("rotate ") {
                    let vals = String(mod.dropFirst("rotate ".count)).split(separator: ",").compactMap(parseArg)
                    if let deg = vals.first { rotateDeg += CGFloat(deg) }
                } else if lower.hasPrefix("scale ") {
                    let vals = String(mod.dropFirst("scale ".count)).split(separator: ",").compactMap(parseArg)
                    if vals.count >= 2 { scaleX *= CGFloat(vals[0]); scaleY *= CGFloat(vals[1]) }
                } else if lower.hasPrefix("extend ") {
                    let extNames = String(mod.dropFirst("extend ".count)).split(separator: " ")
                    for ext in extNames {
                        if let extDef = opts[ext.lowercased()] {
                            for em in extDef.components(separatedBy: "|").map({ $0.trimmingCharacters(in: .whitespaces) }) {
                                applyModifier(em)
                            }
                        }
                    }
                }
            }

            for mod in modifiers { applyModifier(mod) }

            ctx.saveGState()
            if offsetX != 0 || offsetY != 0 { ctx.translateBy(x: offsetX, y: offsetY) }
            if abs(rotateDeg) > 0.01 || abs(scaleX - 1) > 0.001 || abs(scaleY - 1) > 0.001 {
                let b = path.boundingBox
                ctx.translateBy(x: b.midX, y: b.midY)
                if abs(rotateDeg) > 0.01 { ctx.rotate(by: rotateDeg * .pi / 180.0) }
                if abs(scaleX - 1) > 0.001 || abs(scaleY - 1) > 0.001 { ctx.scaleBy(x: scaleX, y: scaleY) }
                ctx.translateBy(x: -b.midX, y: -b.midY)
            }

            if let gName = linearGradName, let gradSpec = opts[gName] {
                ctx.saveGState()
                ctx.addPath(path)
                if useEvenOdd { ctx.clip(using: .evenOdd) } else { ctx.clip() }
                drawShapeLinearGradient(spec: gradSpec, in: path.boundingBox, ctx: ctx)
                ctx.restoreGState()
            } else if let rName = radialGradName, let gradSpec = opts[rName] {
                ctx.saveGState()
                ctx.addPath(path)
                if useEvenOdd { ctx.clip(using: .evenOdd) } else { ctx.clip() }
                drawShapeRadialGradient(spec: gradSpec, in: path.boundingBox, ctx: ctx)
                ctx.restoreGState()
            } else if let fc = fillColor, fc.a > 0.001, kind != "line" {
                ctx.addPath(path)
                ctx.setFillColor(cgColor(from: fc))
                if useEvenOdd { ctx.fillPath(using: .evenOdd) } else { ctx.fillPath() }
            }

            if strokeWidth > 0.01, let sc = strokeColor, sc.a > 0.001 {
                ctx.addPath(path)
                ctx.setStrokeColor(cgColor(from: sc))
                ctx.setLineWidth(strokeWidth)
                ctx.setLineCap(lineCap)
                ctx.setLineJoin(lineJoin)
                if !strokeDashes.isEmpty { ctx.setLineDash(phase: 0, lengths: strokeDashes) }
                ctx.strokePath()
            }
            ctx.restoreGState()
        }
    }

    private func buildShapeGeometryPath(geomSpec: String, origin: CGPoint, opts: [String: String]) -> CGMutablePath? {
        func parseArg(_ raw: Substring) -> Double? {
            let s = raw.trimmingCharacters(in: .whitespaces)
            return Double(s) ?? expr.evaluate(s)
        }
        let geomParts = geomSpec.split(separator: " ", maxSplits: 1)
        guard geomParts.count == 2 else { return nil }
        let kind = geomParts[0].lowercased()
        let argStr = geomParts[1]
        let nums = argStr.split(separator: ",").compactMap(parseArg)
        let path = CGMutablePath()

        switch kind {
        case "rectangle":
            guard nums.count >= 4, abs(nums[2]) > 0.001, abs(nums[3]) > 0.001 else { return nil }
            let r = CGRect(x: origin.x + nums[0], y: origin.y + nums[1], width: nums[2], height: nums[3]).standardized
            let rx = nums.count >= 5 ? CGFloat(max(0, nums[4])) : 0
            let ry = nums.count >= 6 ? CGFloat(max(0, nums[5])) : rx
            if rx > 0 || ry > 0 {
                path.addRoundedRect(in: r, cornerWidth: min(rx, r.width / 2), cornerHeight: min(ry, r.height / 2))
            } else {
                path.addRect(r)
            }
            return path

        case "ellipse":
            guard nums.count >= 3 else { return nil }
            let rx = max(0, nums[2])
            let ry = nums.count >= 4 ? max(0, nums[3]) : rx
            guard rx > 0 && ry > 0 else { return nil }
            path.addEllipse(in: CGRect(x: origin.x + nums[0] - rx, y: origin.y + nums[1] - ry, width: rx * 2, height: ry * 2))
            return path

        case "line":
            guard nums.count >= 4 else { return nil }
            path.move(to: CGPoint(x: origin.x + nums[0], y: origin.y + nums[1]))
            path.addLine(to: CGPoint(x: origin.x + nums[2], y: origin.y + nums[3]))
            return path

        case "curve":
            guard nums.count >= 6 else { return nil }
            path.move(to: CGPoint(x: origin.x + nums[0], y: origin.y + nums[1]))
            let endPt = CGPoint(x: origin.x + nums[2], y: origin.y + nums[3])
            let c1 = CGPoint(x: origin.x + nums[4], y: origin.y + nums[5])
            if nums.count >= 8 {
                let c2 = CGPoint(x: origin.x + nums[6], y: origin.y + nums[7])
                path.addCurve(to: endPt, control1: c1, control2: c2)
            } else {
                path.addQuadCurve(to: endPt, control: c1)
            }
            return path

        case "arc":
            guard nums.count >= 6 else { return nil }
            let p1 = CGPoint(x: origin.x + nums[0], y: origin.y + nums[1])
            let p2 = CGPoint(x: origin.x + nums[2], y: origin.y + nums[3])
            path.move(to: p1)
            let mid = CGPoint(x: (p1.x + p2.x) / 2, y: (p1.y + p2.y) / 2 - nums[4] * 0.35)
            path.addQuadCurve(to: p2, control: mid)
            return path

        case "path":
            let pathName = argStr.trimmingCharacters(in: .whitespaces).lowercased()
            guard let pathDef = opts[pathName] else { return nil }
            let segs = pathDef.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            guard let startSpec = segs.first else { return nil }
            let startNums = startSpec.split(separator: ",").compactMap(parseArg)
            guard startNums.count >= 2 else { return nil }
            path.move(to: CGPoint(x: origin.x + startNums[0], y: origin.y + startNums[1]))
            for seg in segs.dropFirst() {
                let parts = seg.split(separator: " ", maxSplits: 1)
                guard let cmd = parts.first?.lowercased() else { continue }
                let vals = parts.count > 1 ? parts[1].split(separator: ",").compactMap(parseArg) : []
                switch cmd {
                case "lineto":
                    if vals.count >= 2 { path.addLine(to: CGPoint(x: origin.x + vals[0], y: origin.y + vals[1])) }
                case "curveto":
                    if vals.count >= 6 {
                        path.addCurve(
                            to: CGPoint(x: origin.x + vals[0], y: origin.y + vals[1]),
                            control1: CGPoint(x: origin.x + vals[2], y: origin.y + vals[3]),
                            control2: CGPoint(x: origin.x + vals[4], y: origin.y + vals[5])
                        )
                    } else if vals.count >= 4 {
                        path.addQuadCurve(
                            to: CGPoint(x: origin.x + vals[0], y: origin.y + vals[1]),
                            control: CGPoint(x: origin.x + vals[2], y: origin.y + vals[3])
                        )
                    }
                case "arcto":
                    if vals.count >= 2 { path.addLine(to: CGPoint(x: origin.x + vals[0], y: origin.y + vals[1])) }
                case "closepath":
                    if vals.first != 0 { path.closeSubpath() }
                default:
                    break
                }
            }
            return path

        default:
            return nil
        }
    }

    private func drawShapeRadialGradient(spec: String, in rect: CGRect, ctx: CGContext) {
        let parts = spec.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 2 else { return }
        var colors: [CGColor] = []
        var locations: [CGFloat] = []
        for stop in parts.dropFirst() {
            let comps = stop.components(separatedBy: ";")
            if let c = RMColor.parse(comps.first) {
                colors.append(cgColor(from: c))
                let loc = comps.count > 1 ? CGFloat(parseNumeric(comps[1], defaultValue: 0)) : CGFloat(locations.count)
                locations.append(loc)
            }
        }
        guard colors.count >= 2,
              let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: locations) else {
            return
        }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = max(rect.width, rect.height) * 0.5
        ctx.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [.drawsAfterEndLocation])
    }

    private func applyContainerClip(_ container: RenderedMeterState, in ctx: CGContext) {
        if container.meterType == "shape",
           let shapeRaw = container.resolvedOptions["shape"],
           let geomSpec = shapeRaw.components(separatedBy: "|").first?.trimmingCharacters(in: .whitespaces),
           let clipPath = buildShapeGeometryPath(geomSpec: geomSpec, origin: container.frame.origin, opts: container.resolvedOptions) {
            ctx.addPath(clipPath)
            ctx.clip()
        } else if container.meterType == "image",
                  let url = runtime?.resolveImageAssetURL(options: container.resolvedOptions, primaryMeasureValue: container.primaryMeasureValue),
                  let maskImg = loadImage(at: url),
                  let maskCG = maskImg.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            ctx.clip(to: container.frame, mask: maskCG)
        } else {
            ctx.clip(to: container.frame)
        }
    }

    private func drawNineSliceImage(_ image: NSImage, in rect: CGRect, margins: (l: CGFloat, t: CGFloat, r: CGFloat, b: CGFloat), ctx: CGContext) {
        if margins.l <= 0 && margins.t <= 0 && margins.r <= 0 && margins.b <= 0 {
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
            return
        }

        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
    }

    private func greyscaleImage(_ image: NSImage) -> NSImage {
        guard let tiff = image.tiffRepresentation,
              let ci = CIImage(data: tiff),
              let filter = CIFilter(name: "CIColorControls") else { return image }
        filter.setValue(ci, forKey: kCIInputImageKey)
        filter.setValue(0.0, forKey: kCIInputSaturationKey)
        guard let output = filter.outputImage else { return image }
        let rep = NSCIImageRep(ciImage: output)
        let out = NSImage(size: image.size)
        out.addRepresentation(rep)
        return out
    }

    private func drawShapeLinearGradient(spec: String, in rect: CGRect, ctx: CGContext) {
        let parts = spec.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 2 else { return }
        let angle = parseNumeric(parts[0], defaultValue: 0)
        var colors: [CGColor] = []
        var locations: [CGFloat] = []

        for stop in parts.dropFirst() {
            let comps = stop.components(separatedBy: ";")
            if let c = RMColor.parse(comps.first) {
                colors.append(cgColor(from: c))
                let loc = comps.count > 1 ? CGFloat(parseNumeric(comps[1], defaultValue: 0)) : CGFloat(locations.count)
                locations.append(loc)
            }
        }
        guard colors.count >= 2,
              let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: locations) else {
            return
        }
        let rad = angle * .pi / 180.0
        let dx = cos(rad) * rect.width * 0.5
        let dy = sin(rad) * rect.height * 0.5
        let start = CGPoint(x: rect.midX - dx, y: rect.midY - dy)
        let end = CGPoint(x: rect.midX + dx, y: rect.midY + dy)
        ctx.drawLinearGradient(gradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    private func drawRotatorMeter(_ meter: RenderedMeterState, in ctx: CGContext) {
        let opts = meter.resolvedOptions
        guard let url = runtime?.resolveImageAssetURL(options: opts, primaryMeasureValue: nil),
              let img = loadImage(at: url) else { return }
        let startAngle = CGFloat(parseNumeric(opts["startangle"], defaultValue: 0))
        let rotAngle = CGFloat(parseNumeric(opts["rotationangle"], defaultValue: Double.pi * 2))
        let pct = CGFloat(meter.primaryMeasureValue?.percentValue ?? 0)
        let angle = startAngle + rotAngle * pct
        let rect = meter.frame

        ctx.saveGState()
        ctx.translateBy(x: rect.midX, y: rect.midY)
        ctx.rotate(by: angle)
        let drawRect = CGRect(x: -rect.width / 2, y: -rect.height / 2, width: rect.width, height: rect.height)
        img.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
        ctx.restoreGState()
    }

    private func drawBitmapMeter(_ meter: RenderedMeterState, in ctx: CGContext) {
        let opts = meter.resolvedOptions
        guard let imgName = opts["bitmapimage"],
              let url = runtime?.resolveAssetURL(for: imgName),
              let img = loadImage(at: url) else { return }
        let frames = max(1, Int(parseNumeric(opts["bitmapframes"], defaultValue: 1)))
        let pct = meter.primaryMeasureValue?.percentValue ?? 0
        let idx = min(frames - 1, max(0, Int(pct * Double(frames))))
        let frameH = img.size.height / CGFloat(frames)
        let srcRect = CGRect(x: 0, y: CGFloat(idx) * frameH, width: img.size.width, height: frameH)
        img.draw(in: meter.frame, from: srcRect, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
    }

    private func drawSolidOrGradient(
        in ctx: CGContext,
        rect: CGRect,
        color1: RMColor,
        color2: RMColor?,
        angleDeg: Double
    ) {
        if let c2 = color2,
           let grad = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [cgColor(from: color1), cgColor(from: c2)] as CFArray,
            locations: [0, 1]
           ) {
            ctx.saveGState()
            ctx.clip(to: rect)
            let rad = angleDeg * .pi / 180.0
            let dx = cos(rad) * rect.width * 0.5
            let dy = sin(rad) * rect.height * 0.5
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: rect.midX - dx, y: rect.midY - dy),
                end: CGPoint(x: rect.midX + dx, y: rect.midY + dy),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
            ctx.restoreGState()
        } else {
            ctx.setFillColor(cgColor(from: color1))
            ctx.fill(rect)
        }
    }

    private func loadImage(at url: URL) -> NSImage? {
        let key = url.standardizedFileURL.path
        if let cached = imageCache[key] { return cached }
        guard let img = NSImage(contentsOf: url) else { return nil }
        imageCache[key] = img
        return img
    }

    private func multiplyTintedImage(_ image: NSImage, color: NSColor) -> NSImage {
        let size = image.size
        guard size.width > 0 && size.height > 0 else { return image }
        let out = NSImage(size: size)
        out.lockFocus()
        let rect = NSRect(origin: .zero, size: size)
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)
        color.setFill()
        rect.fill(using: .multiply)
        image.draw(in: rect, from: .zero, operation: .destinationIn, fraction: 1.0)
        out.unlockFocus()
        return out
    }

    private func parseNumeric(_ raw: String?, defaultValue: Double) -> Double {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return defaultValue
        }
        if let d = Double(raw) { return d }
        if let computed = expr.evaluate(raw) { return computed }
        return defaultValue
    }

    private func parsePadding(_ raw: String?) -> (l: CGFloat, t: CGFloat, r: CGFloat, b: CGFloat) {
        guard let raw = raw else { return (0, 0, 0, 0) }
        let parts = raw.split(separator: ",").map { parseNumeric(String($0), defaultValue: 0) }
        return (
            parts.count > 0 ? CGFloat(parts[0]) : 0,
            parts.count > 1 ? CGFloat(parts[1]) : 0,
            parts.count > 2 ? CGFloat(parts[2]) : 0,
            parts.count > 3 ? CGFloat(parts[3]) : 0
        )
    }

    private func cgColor(from c: RMColor) -> CGColor {
        CGColor(red: c.r, green: c.g, blue: c.b, alpha: c.a)
    }

    private func nsColor(from c: RMColor) -> NSColor {
        NSColor(calibratedRed: c.r, green: c.g, blue: c.b, alpha: c.a)
    }
}
