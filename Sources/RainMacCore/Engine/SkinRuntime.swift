import Foundation
import CoreGraphics

public protocol SkinLayoutMetricsProvider: AnyObject {
    func measureStringSize(
        text: String,
        options: [String: String],
        maxWidth: CGFloat?
    ) -> CGSize
    func measureImageSize(at url: URL) -> CGSize?
}

public struct RenderedMeterState: Sendable {
    public var name: String
    public var meterType: String
    public var frame: CGRect
    public var hidden: Bool
    public var resolvedOptions: [String: String]
    public var primaryMeasureValue: MeasureValue?
    public var secondaryMeasureValue: MeasureValue?
    public var measureValues: [MeasureValue]
    public var primaryHistory: [Double]
    public var secondaryHistory: [Double]
    public var tooltipText: String?

    public init(
        name: String,
        meterType: String,
        frame: CGRect,
        hidden: Bool,
        resolvedOptions: [String: String],
        primaryMeasureValue: MeasureValue? = nil,
        secondaryMeasureValue: MeasureValue? = nil,
        measureValues: [MeasureValue] = [],
        primaryHistory: [Double] = [],
        secondaryHistory: [Double] = [],
        tooltipText: String? = nil
    ) {
        self.name = name
        self.meterType = meterType
        self.frame = frame
        self.hidden = hidden
        self.resolvedOptions = resolvedOptions
        self.primaryMeasureValue = primaryMeasureValue
        self.secondaryMeasureValue = secondaryMeasureValue
        self.measureValues = measureValues
        self.primaryHistory = primaryHistory
        self.secondaryHistory = secondaryHistory
        self.tooltipText = tooltipText
    }
}

public struct SkinRenderFrame: Sendable {
    public var size: CGSize
    public var backgroundMode: Int
    public var backgroundImagePath: String?
    public var backgroundMargins: (l: CGFloat, t: CGFloat, r: CGFloat, b: CGFloat)
    public var frostedGlass: Bool
    public var solidColor: RMColor?
    public var solidColor2: RMColor?
    public var gradientAngle: Double
    public var meters: [RenderedMeterState]
}

public final class SkinRuntime: LuaSkinBridge {
    public private(set) var document: SkinDocument
    public let packageDirectory: URL
    public let skinCurrentDirectory: URL
    public let resourcesDirectory: URL

    public weak var hostDelegate: SkinBangHostDelegate?
    public weak var metricsProvider: SkinLayoutMetricsProvider?
    public var wallpaperPathProvider: (() -> String?)? {
        didSet { evaluator.wallpaperPathProvider = wallpaperPathProvider }
    }
    public var onFrameUpdated: ((SkinRenderFrame) -> Void)?

    private let resolver = VariableResolver()
    private let evaluator = MeasureEvaluator()
    private let bangExecutor = BangExecutor()

    private var tickCount: Int = 0
    private var measureValues: [String: MeasureValue] = [:]
    private var meterFrames: [String: CGRect] = [:]
    private var histogramHistoryPrimary: [String: [Double]] = [:]
    private var histogramHistorySecondary: [String: [Double]] = [:]
    private var hoveredMeterNames: Set<String> = []
    private var rootConfigName: String = ""

    public private(set) var latestFrame: SkinRenderFrame

    public init(document: SkinDocument, packageDirectory: URL) {
        self.document = document
        self.packageDirectory = packageDirectory

        let resBase = packageDirectory.appendingPathComponent("resources")
        let skinDir = resBase.appendingPathComponent(document.configFolder)
        self.skinCurrentDirectory = skinDir
        self.resourcesDirectory = Self.locateResourcesDir(startingAt: skinDir, packageResourcesRoot: resBase)
        self.rootConfigName = Self.locateRootConfigName(from: document.relativePath, resourcesDir: self.resourcesDirectory, packageResourcesRoot: resBase)

        self.latestFrame = SkinRenderFrame(
            size: CGSize(width: 240, height: 120),
            backgroundMode: 1,
            backgroundImagePath: nil,
            backgroundMargins: (0, 0, 0, 0),
            frostedGlass: false,
            solidColor: nil,
            solidColor2: nil,
            gradientAngle: 0,
            meters: []
        )

        self.evaluator.luaBridge = self
        self.evaluator.scriptPathResolver = { [weak self] rawPath in
            self?.resolveAssetURL(for: rawPath)
        }
        self.evaluator.onAsyncDataReady = { [weak self] in
            DispatchQueue.main.async {
                self?.tickUpdate()
            }
        }
    }

    public func startInitialTick() {
        if let onRefresh = document.rainmeter["onrefreshaction"], !onRefresh.isEmpty {
            bangExecutor.execute(actionString: onRefresh, on: self, hostDelegate: hostDelegate)
        }
        tickUpdate()
    }

    public func tickUpdate() {
        var actionQueue: [String] = []
        let ctx = makeVariableContext()
        measureValues = evaluator.evaluateAll(
            measures: document.measures,
            tick: tickCount,
            updateIntervalMs: document.updateIntervalMs,
            baseContext: ctx,
            existingValues: measureValues,
            actionQueue: &actionQueue
        )
        tickCount += 1

        recordGraphHistories()

        for action in actionQueue {
            bangExecutor.execute(actionString: action, on: self, hostDelegate: hostDelegate)
        }

        rebuildLayout()
    }

    public func rebuildLayout() {
        let frame = computeRenderFrame()
        latestFrame = frame
        onFrameUpdated?(frame)
    }

    public func resolveString(_ raw: String, sectionName: String = "") -> String {
        let ctx = makeVariableContext(currentSection: sectionName)
        return resolver.resolve(raw, context: ctx, resolveSections: true)
    }

    public func setOption(section: String, key: String, value: String) {
        let lowerSec = section.lowercased()
        let lowerKey = key.lowercased()
        if lowerSec == "rainmeter" {
            document.rainmeter[lowerKey] = value
            return
        }
        if let idx = document.meters.firstIndex(where: { $0.name.lowercased() == lowerSec }) {
            document.meters[idx][lowerKey] = value
            return
        }
        if let idx = document.measures.firstIndex(where: { $0.name.lowercased() == lowerSec }) {
            document.measures[idx][lowerKey] = value
        }
    }

    public func setOptionGroup(group: String, key: String, value: String) {
        let target = group.lowercased()
        let lowerKey = key.lowercased()
        for i in document.meters.indices {
            if meterMatchesGroup(document.meters[i], group: target) {
                document.meters[i][lowerKey] = value
            }
        }
        for i in document.measures.indices {
            if meterMatchesGroup(document.measures[i], group: target) {
                document.measures[i][lowerKey] = value
            }
        }
    }

    public func setVariable(name: String, value: String) {
        document.variables[name.lowercased()] = value
    }

    public func setMeterHidden(name: String, hidden: Bool) {
        if let idx = document.meters.firstIndex(where: { $0.name.lowercased() == name.lowercased() }) {
            document.meters[idx]["hidden"] = hidden ? "1" : "0"
        }
    }

    public func toggleMeterHidden(name: String) {
        if let idx = document.meters.firstIndex(where: { $0.name.lowercased() == name.lowercased() }) {
            let currentlyHidden = document.meters[idx]["hidden"] == "1"
            document.meters[idx]["hidden"] = currentlyHidden ? "0" : "1"
        }
    }

    public func setMeterGroupHidden(group: String, hidden: Bool) {
        let target = group.lowercased()
        for i in document.meters.indices where meterMatchesGroup(document.meters[i], group: target) {
            document.meters[i]["hidden"] = hidden ? "1" : "0"
        }
    }

    public func toggleMeterGroupHidden(group: String) {
        let target = group.lowercased()
        for i in document.meters.indices where meterMatchesGroup(document.meters[i], group: target) {
            let currentlyHidden = document.meters[i]["hidden"] == "1"
            document.meters[i]["hidden"] = currentlyHidden ? "0" : "1"
        }
    }

    public func setMeasureDisabled(name: String, disabled: Bool) {
        if let idx = document.measures.firstIndex(where: { $0.name.lowercased() == name.lowercased() }) {
            document.measures[idx]["disabled"] = disabled ? "1" : "0"
        }
    }

    public func toggleMeasureDisabled(name: String) {
        if let idx = document.measures.firstIndex(where: { $0.name.lowercased() == name.lowercased() }) {
            let currentlyDisabled = document.measures[idx]["disabled"] == "1"
            document.measures[idx]["disabled"] = currentlyDisabled ? "0" : "1"
        }
    }

    public func setMeasureGroupDisabled(group: String, disabled: Bool) {
        let target = group.lowercased()
        for i in document.measures.indices where meterMatchesGroup(document.measures[i], group: target) {
            document.measures[i]["disabled"] = disabled ? "1" : "0"
        }
    }

    public func toggleMeasureGroupDisabled(group: String) {
        let target = group.lowercased()
        for i in document.measures.indices where meterMatchesGroup(document.measures[i], group: target) {
            let currentlyDisabled = document.measures[i]["disabled"] == "1"
            document.measures[i]["disabled"] = currentlyDisabled ? "0" : "1"
        }
    }

    public func commandMeasure(name: String, command: String) {
        guard let measure = document.measures.first(where: { $0.name.lowercased() == name.lowercased() }) else {
            return
        }
        let type = resolveString(measure["measure"] ?? "", sectionName: measure.name).lowercased()
        let plugin = resolveString(measure["plugin"] ?? "", sectionName: measure.name)
            .replacingOccurrences(of: ".dll", with: "", options: .caseInsensitive)
            .lowercased()

        if type == "webparser" {
            if command.lowercased() == "update" || command.lowercased() == "reset" {
                evaluator.resetWebParser(measureName: measure.name)
                tickUpdate()
            }
            return
        }

        if plugin == "nowplaying" || plugin == "webnowplaying" {
            SystemMetricsCollector.shared.sendNowPlayingCommand(command, preferredPlayer: resolveString(measure["playername"] ?? ""))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.tickUpdate()
            }
            return
        }

        if plugin == "win7audioplugin" || plugin == "win7audio" {
            SystemMetricsCollector.shared.handleSystemVolumeCommand(command)
            tickUpdate()
            return
        }

        if plugin == "inputtext" {
            let lowerCmd = command.trimmingCharacters(in: .whitespaces).lowercased()
            let batchIndex: Int
            if lowerCmd.hasPrefix("executebatch ") {
                batchIndex = Int(lowerCmd.dropFirst("executebatch ".count).trimmingCharacters(in: .whitespaces)) ?? 1
            } else {
                batchIndex = 1
            }
            let cmdKey = "command\(batchIndex)"
            guard let commandTemplate = measure[cmdKey] else { return }
            let defaultVal = resolveString(measure["defaultvalue"] ?? "", sectionName: measure.name)
            hostDelegate?.skinDidRequestInputText(prompt: measure.name, defaultValue: defaultVal) { [weak self] entered in
                guard let self = self, let userText = entered else { return }
                let expanded = commandTemplate.replacingOccurrences(of: "$UserInput$", with: userText, options: .caseInsensitive)
                self.bangExecutor.execute(actionString: expanded, on: self, hostDelegate: self.hostDelegate)
            }
            return
        }

        if plugin == "recyclemanager" {
            if command.lowercased().contains("empty") {
                SystemMetricsCollector.shared.emptyTrash()
            } else if command.lowercased().contains("open") {
                hostDelegate?.skinDidRequestOpenTarget("~/.Trash")
            }
            return
        }

        if type == "script" {
            evaluator.executeLuaCommand(measureName: measure.name, code: command)
            rebuildLayout()
            return
        }

        if plugin == "fileview" {
            let pageSize = Int(resolveString(measure["count"] ?? "5")) ?? 5
            evaluator.commandFileView(measureName: measure.name, command: command, pageSize: pageSize)
            tickUpdate()
            return
        }

        if plugin == "runcommand" {
            if command.lowercased() == "run" {
                evaluator.triggerRunCommand(measure: measure) { [weak self] raw in
                    self?.resolveString(raw, sectionName: measure.name) ?? raw
                }
            }
            return
        }

        if plugin == "actiontimer" {
            let lowerCmd = command.lowercased()
            if lowerCmd.hasPrefix("execute ") {
                let listKey = lowerCmd.replacingOccurrences(of: "execute ", with: "").trimmingCharacters(in: .whitespaces)
                if let actionDef = measure[listKey] {
                    bangExecutor.execute(actionString: actionDef, on: self, hostDelegate: hostDelegate)
                }
            }
        }
    }

    public enum MouseEventKind {
        case leftDown
        case leftUp
        case leftDoubleClick
        case rightUp
        case scrollUp
        case scrollDown
    }

    @discardableResult
    public func handleMouseEvent(_ kind: MouseEventKind, at point: CGPoint) -> Bool {
        let actionKey: String
        switch kind {
        case .leftDown: actionKey = "leftmousedownaction"
        case .leftUp: actionKey = "leftmouseupaction"
        case .leftDoubleClick: actionKey = "leftmousedoubleclickaction"
        case .rightUp: actionKey = "rightmouseupaction"
        case .scrollUp: actionKey = "mousescrollupaction"
        case .scrollDown: actionKey = "mousescrolldownaction"
        }

        for meter in latestFrame.meters.reversed() where !meter.hidden && meter.frame.contains(point) {
            if let action = meter.resolvedOptions[actionKey], !action.isEmpty {
                let withMouseVars = substituteMouseVariables(action, point: point, meterFrame: meter.frame)
                bangExecutor.execute(actionString: withMouseVars, on: self, hostDelegate: hostDelegate)
                return true
            }
        }

        if let globalAction = document.rainmeter[actionKey], !globalAction.isEmpty {
            let fullRect = CGRect(origin: .zero, size: latestFrame.size)
            let withMouseVars = substituteMouseVariables(globalAction, point: point, meterFrame: fullRect)
            bangExecutor.execute(actionString: withMouseVars, on: self, hostDelegate: hostDelegate)
            return true
        }
        return false
    }

    private func substituteMouseVariables(_ action: String, point: CGPoint, meterFrame: CGRect) -> String {
        guard action.contains("$Mouse") || action.contains("$mouse") else { return action }
        let localX = max(0, min(meterFrame.width, point.x - meterFrame.origin.x))
        let localY = max(0, min(meterFrame.height, point.y - meterFrame.origin.y))
        let pctX = meterFrame.width > 0 ? (localX / meterFrame.width) * 100.0 : 0
        let pctY = meterFrame.height > 0 ? (localY / meterFrame.height) * 100.0 : 0

        var out = action
        out = out.replacingOccurrences(of: "$MouseX:%$", with: String(format: "%.0f", pctX), options: .caseInsensitive)
        out = out.replacingOccurrences(of: "$MouseY:%$", with: String(format: "%.0f", pctY), options: .caseInsensitive)
        out = out.replacingOccurrences(of: "$MouseX$", with: String(format: "%.0f", localX), options: .caseInsensitive)
        out = out.replacingOccurrences(of: "$MouseY$", with: String(format: "%.0f", localY), options: .caseInsensitive)
        return out
    }

    public func resolveImageAssetURL(options: [String: String], primaryMeasureValue: MeasureValue?) -> URL? {
        let basePath = VariableResolver.stripOuterQuotes(options["path"] ?? options["imagepath"] ?? "")
        let rawName = VariableResolver.stripOuterQuotes(options["imagename"] ?? primaryMeasureValue?.stringValue ?? "")
        guard !rawName.isEmpty else { return nil }

        let combined: String
        if !basePath.isEmpty && !rawName.contains("/") && !rawName.contains("\\") {
            let sep = basePath.hasSuffix("/") || basePath.hasSuffix("\\") ? "" : "/"
            combined = basePath + sep + rawName
        } else {
            combined = rawName
        }

        if let exact = resolveAssetURL(for: combined) {
            return exact
        }

        let hasExt = !(combined as NSString).pathExtension.isEmpty
        if !hasExt {
            for ext in ["png", "jpg", "jpeg", "bmp", "gif", "ico"] {
                if let found = resolveAssetURL(for: "\(combined).\(ext)") {
                    return found
                }
            }
        }
        return nil
    }

    public func handleMouseMoved(to point: CGPoint?) {
        let currentHits: Set<String>
        if let pt = point {
            currentHits = Set(latestFrame.meters.filter { !$0.hidden && $0.frame.contains(pt) }.map(\.name))
        } else {
            currentHits = []
        }

        let leftMeters = hoveredMeterNames.subtracting(currentHits)
        let enteredMeters = currentHits.subtracting(hoveredMeterNames)
        hoveredMeterNames = currentHits

        for name in leftMeters {
            if let meter = latestFrame.meters.first(where: { $0.name == name }),
               let leaveAct = meter.resolvedOptions["mouseleaveaction"], !leaveAct.isEmpty {
                bangExecutor.execute(actionString: leaveAct, on: self, hostDelegate: hostDelegate)
            }
        }
        for name in enteredMeters {
            if let meter = latestFrame.meters.first(where: { $0.name == name }),
               let overAct = meter.resolvedOptions["mouseoveraction"], !overAct.isEmpty {
                bangExecutor.execute(actionString: overAct, on: self, hostDelegate: hostDelegate)
            }
        }
    }

    public func hitTestMeter(at point: CGPoint) -> RenderedMeterState? {
        for meter in latestFrame.meters.reversed() {
            if !meter.hidden && meter.frame.contains(point) {
                return meter
            }
        }
        return nil
    }

    public func resolveAssetURL(for rawPath: String) -> URL? {
        let cleaned = resolveString(rawPath)
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }

        let fm = FileManager.default
        if cleaned.hasPrefix("/") && fm.fileExists(atPath: cleaned) {
            return URL(fileURLWithPath: cleaned)
        }

        let candidates = [
            skinCurrentDirectory.appendingPathComponent(cleaned),
            resourcesDirectory.appendingPathComponent(cleaned),
            packageDirectory.appendingPathComponent("resources").appendingPathComponent(cleaned)
        ]
        for url in candidates {
            if fm.fileExists(atPath: url.path) {
                return url
            }
        }

        let targetName = (cleaned as NSString).lastPathComponent.lowercased()
        let resRoot = packageDirectory.appendingPathComponent("resources")
        if let enumerator = fm.enumerator(at: resRoot, includingPropertiesForKeys: nil) {
            while let item = enumerator.nextObject() as? URL {
                if item.lastPathComponent.lowercased() == targetName {
                    return item
                }
            }
        }
        return nil
    }

    private func computeRenderFrame() -> SkinRenderFrame {
        var renderedMeters: [RenderedMeterState] = []
        var prevAnchor = CGPoint.zero
        var prevFrame = CGRect.zero
        var minLeft: CGFloat = 0
        var minTop: CGFloat = 0
        var maxRight: CGFloat = 0
        var maxBottom: CGFloat = 0

        let baseCtx = makeVariableContext()

        for meter in document.meters {
            var ctx = baseCtx
            ctx.currentSection = meter.name

            var resolvedOpts: [String: String] = [:]
            for (k, v) in meter.options {

                if k.hasSuffix("action") {
                    resolvedOpts[k] = v
                } else {
                    var res = resolver.resolve(v, context: ctx, resolveSections: true)

                    if k != "text" && k != "tooltiptext" && k != "imagename" && k != "path" && k != "imagepath" {
                        res = resolver.evaluateInlineFormulas(in: res)
                    }
                    resolvedOpts[k] = res
                }
            }

            let meterType = (resolvedOpts["meter"] ?? "string").lowercased()
            let hiddenVal = resolvedOpts["hidden"]?.trimmingCharacters(in: .whitespaces) ?? "0"
            let isHidden = (Double(hiddenVal) ?? 0) != 0

            let x = parseCoordinate(resolvedOpts["x"], prevOrigin: prevAnchor.x, prevEdge: prevFrame.maxX, ctx: ctx)
            let y = parseCoordinate(resolvedOpts["y"], prevOrigin: prevAnchor.y, prevEdge: prevFrame.maxY, ctx: ctx)

            let boundMeasures = collectBoundMeasures(from: resolvedOpts)
            let primaryVal = boundMeasures.first
            let secondaryVal = boundMeasures.count > 1 ? boundMeasures[1] : nil

            let explicitW = parseOptionalDimension(resolvedOpts["w"], ctx: ctx)
            let explicitH = parseOptionalDimension(resolvedOpts["h"], ctx: ctx)
            let padding = parsePadding(resolvedOpts["padding"])

            let (w, h) = estimateMeterSize(
                type: meterType,
                options: resolvedOpts,
                explicitW: explicitW,
                explicitH: explicitH,
                padding: padding,
                boundMeasures: boundMeasures
            )

            var adjustedX = x
            var adjustedY = y
            if meterType == "string" {
                let align = (resolvedOpts["stringalign"] ?? "lefttop").lowercased()
                if align.hasPrefix("center") {
                    adjustedX = x - w / 2.0
                } else if align.hasPrefix("right") {
                    adjustedX = x - w
                }
                if align.hasSuffix("center") && align != "center" {
                    adjustedY = y - h / 2.0
                } else if align.hasSuffix("bottom") {
                    adjustedY = y - h
                }
            }

            let frame = CGRect(x: adjustedX, y: adjustedY, width: max(1, w), height: max(1, h))
            meterFrames[meter.name.lowercased()] = frame
            prevAnchor = CGPoint(x: x, y: y)
            prevFrame = frame

            if !isHidden {
                minLeft = min(minLeft, frame.minX)
                minTop = min(minTop, frame.minY)
                maxRight = max(maxRight, frame.maxX)
                maxBottom = max(maxBottom, frame.maxY)

                if meterType == "shape" {
                    let shapeBox = computeShapeBoundingBox(options: resolvedOpts)
                    minLeft = min(minLeft, frame.origin.x + shapeBox.minX)
                    minTop = min(minTop, frame.origin.y + shapeBox.minY)
                    maxRight = max(maxRight, frame.origin.x + shapeBox.maxX)
                    maxBottom = max(maxBottom, frame.origin.y + shapeBox.maxY)
                }
            }

            let lowerName = meter.name.lowercased()
            let state = RenderedMeterState(
                name: meter.name,
                meterType: meterType,
                frame: frame,
                hidden: isHidden,
                resolvedOptions: resolvedOpts,
                primaryMeasureValue: primaryVal,
                secondaryMeasureValue: secondaryVal,
                measureValues: boundMeasures,
                primaryHistory: histogramHistoryPrimary[lowerName] ?? [],
                secondaryHistory: histogramHistorySecondary[lowerName] ?? [],
                tooltipText: resolvedOpts["tooltiptext"].map { VariableResolver.stripOuterQuotes($0) }
            )
            renderedMeters.append(state)
        }

        _ = (minLeft, minTop)

        let skinW = parseOptionalDimension(document.rainmeter["skinwidth"], ctx: baseCtx)
        let skinH = parseOptionalDimension(document.rainmeter["skinheight"], ctx: baseCtx)
        let bgMode = Int(document.rainmeter["backgroundmode"] ?? "1") ?? 1
        let bgImage = document.rainmeter["background"].map { VariableResolver.stripOuterQuotes(resolver.resolve($0, context: baseCtx)) }
        let bgMargins = parsePadding(document.rainmeter["backgroundmargins"])
        let hasFrosted = document.measures.contains {
            let p = ($0["plugin"] ?? "").replacingOccurrences(of: ".dll", with: "", options: .caseInsensitive).lowercased()
            return p == "frostedglass"
        }
        let bgSolid = RMColor.parse(resolver.resolve(document.rainmeter["solidcolor"] ?? "", context: baseCtx))
        let bgSolid2 = RMColor.parse(resolver.resolve(document.rainmeter["solidcolor2"] ?? "", context: baseCtx))
        let gradAngle = resolver.resolveNumber(document.rainmeter["gradientangle"], defaultValue: 0, context: baseCtx)

        let finalW = skinW ?? max(40, ceil(maxRight + 4))
        let finalH = skinH ?? max(24, ceil(maxBottom + 4))

        return SkinRenderFrame(
            size: CGSize(width: finalW, height: finalH),
            backgroundMode: bgMode,
            backgroundImagePath: bgImage,
            backgroundMargins: bgMargins,
            frostedGlass: hasFrosted,
            solidColor: bgSolid,
            solidColor2: bgSolid2,
            gradientAngle: gradAngle,
            meters: renderedMeters
        )
    }

    public func luaBang(_ command: String) {
        bangExecutor.execute(actionString: command, on: self, hostDelegate: hostDelegate)
    }

    public func luaGetVariable(_ name: String) -> String? {
        document.variables[name.lowercased()]
    }

    public func luaReplaceVariables(_ text: String) -> String {
        resolveString(text)
    }

    public func luaParseFormula(_ formula: String) -> Double {
        let resolved = resolveString(formula)
        return ExpressionEvaluator().evaluate(resolved) { [weak self] sym in
            self?.measureValues[sym.lowercased()]?.numberValue
        } ?? 0
    }

    public func luaGetMeasureValue(_ name: String) -> (number: Double, string: String, min: Double, max: Double)? {
        guard let v = measureValues[name.lowercased()] else { return nil }
        return (v.numberValue, v.stringValue, v.minValue, v.maxValue)
    }

    public func luaGetSectionOption(section: String, option: String) -> String? {
        let lowSec = section.lowercased()
        let lowOpt = option.lowercased()
        if let m = document.measures.first(where: { $0.name.lowercased() == lowSec }), let raw = m[lowOpt] {
            return resolveString(raw, sectionName: m.name)
        }
        if let mt = document.meters.first(where: { $0.name.lowercased() == lowSec }), let raw = mt[lowOpt] {
            return resolveString(raw, sectionName: mt.name)
        }
        return nil
    }

    public func luaGetMeterRect(_ name: String) -> (x: Double, y: Double, w: Double, h: Double)? {
        guard let r = meterFrames[name.lowercased()] else { return nil }
        return (Double(r.origin.x), Double(r.origin.y), Double(r.size.width), Double(r.size.height))
    }

    public func luaHasMeasure(_ name: String) -> Bool {
        document.measures.contains { $0.name.lowercased() == name.lowercased() }
    }

    public func luaHasMeter(_ name: String) -> Bool {
        document.meters.contains { $0.name.lowercased() == name.lowercased() }
    }

    private func parseCoordinate(
        _ raw: String?,
        prevOrigin: CGFloat,
        prevEdge: CGFloat,
        ctx: VariableResolver.Context
    ) -> CGFloat {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return 0
        }
        if raw.hasSuffix("r") {
            let offsetStr = String(raw.dropLast())
            let offset = resolver.resolveNumber(offsetStr.isEmpty ? "0" : offsetStr, defaultValue: 0, context: ctx)
            return prevOrigin + CGFloat(offset)
        }
        if raw.hasSuffix("R") {
            let offsetStr = String(raw.dropLast())
            let offset = resolver.resolveNumber(offsetStr.isEmpty ? "0" : offsetStr, defaultValue: 0, context: ctx)
            return prevEdge + CGFloat(offset)
        }
        return CGFloat(resolver.resolveNumber(raw, defaultValue: 0, context: ctx))
    }

    private func parseOptionalDimension(_ raw: String?, ctx: VariableResolver.Context) -> CGFloat? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let val = resolver.resolveNumber(raw, defaultValue: -1, context: ctx)
        return val > 0 ? CGFloat(val) : nil
    }

    private func parsePadding(_ raw: String?) -> (l: CGFloat, t: CGFloat, r: CGFloat, b: CGFloat) {
        guard let raw = raw else { return (0, 0, 0, 0) }
        let parts = raw.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        let l = parts.count > 0 ? CGFloat(parts[0]) : 0
        let t = parts.count > 1 ? CGFloat(parts[1]) : 0
        let r = parts.count > 2 ? CGFloat(parts[2]) : 0
        let b = parts.count > 3 ? CGFloat(parts[3]) : 0
        return (l, t, r, b)
    }

    private func estimateMeterSize(
        type: String,
        options: [String: String],
        explicitW: CGFloat?,
        explicitH: CGFloat?,
        padding: (l: CGFloat, t: CGFloat, r: CGFloat, b: CGFloat),
        boundMeasures: [MeasureValue]
    ) -> (CGFloat, CGFloat) {
        switch type {
        case "string":
            let displayText = formatMeterText(options: options, boundMeasures: boundMeasures)
            if let provider = metricsProvider {
                let measured = provider.measureStringSize(
                    text: displayText,
                    options: options,
                    maxWidth: explicitW
                )
                return (
                    (explicitW ?? max(4, measured.width)) + padding.l + padding.r,
                    (explicitH ?? max(8, measured.height)) + padding.t + padding.b
                )
            }
            let fontSize = CGFloat((Double(options["fontsize"] ?? "12") ?? 12) * (96.0 / 72.0))
            let lines = displayText.components(separatedBy: "\n")
            let longestLine = lines.map(\.count).max() ?? 1
            let estW = max(16, CGFloat(longestLine) * fontSize * 0.65 + 8)
            let estH = max(fontSize * 1.25, CGFloat(lines.count) * fontSize * 1.25 + 4)
            return (
                (explicitW ?? estW) + padding.l + padding.r,
                (explicitH ?? estH) + padding.t + padding.b
            )

        case "shape":
            if let explicitW = explicitW, let explicitH = explicitH {
                return (explicitW, explicitH)
            }
            let box = computeShapeBoundingBox(options: options)
            return (
                explicitW ?? max(4, box.maxX),
                explicitH ?? max(4, box.maxY)
            )

        case "roundline":
            let lineLen = CGFloat(Double(options["linelength"] ?? "40") ?? 40)
            let fallback = max(24, lineLen * 2 + 8)
            return (explicitW ?? fallback, explicitH ?? fallback)

        case "bar":
            return (explicitW ?? 150, explicitH ?? 12)

        case "histogram", "line":
            return (explicitW ?? 180, explicitH ?? 50)

        case "image", "rotator", "bitmap":
            if let explicitW = explicitW, let explicitH = explicitH {
                return (explicitW, explicitH)
            }
            if let url = resolveImageAssetURL(options: options, primaryMeasureValue: boundMeasures.first),
               let natural = metricsProvider?.measureImageSize(at: url),
               natural.width > 0 && natural.height > 0 {
                if let w = explicitW {
                    return (w, w * (natural.height / natural.width))
                }
                if let h = explicitH {
                    return (h * (natural.width / natural.height), h)
                }
                return (natural.width, natural.height)
            }
            let fallbackW = explicitW ?? 64
            let fallbackH = explicitH ?? fallbackW
            return (fallbackW, fallbackH)

        default:
            return (explicitW ?? 100, explicitH ?? 24)
        }
    }

    private func computeShapeBoundingBox(options: [String: String]) -> CGRect {
        var minX: CGFloat = 0
        var minY: CGFloat = 0
        var maxX: CGFloat = 0
        var maxY: CGFloat = 0
        var found = false
        let eval = ExpressionEvaluator()

        func parseArg(_ raw: Substring) -> Double? {
            let s = raw.trimmingCharacters(in: .whitespaces)
            return Double(s) ?? eval.evaluate(s)
        }

        for (key, val) in options where key == "shape" || (key.hasPrefix("shape") && Int(key.dropFirst(5)) != nil) {
            let mainPart = val.components(separatedBy: "|").first?.trimmingCharacters(in: .whitespaces) ?? ""
            let parts = mainPart.split(separator: " ", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let kind = parts[0].lowercased()
            let nums = parts[1].split(separator: ",").compactMap(parseArg)
            switch kind {
            case "rectangle":
                if nums.count >= 4 {
                    found = true
                    minX = min(minX, CGFloat(nums[0]))
                    minY = min(minY, CGFloat(nums[1]))
                    maxX = max(maxX, CGFloat(nums[0] + nums[2]))
                    maxY = max(maxY, CGFloat(nums[1] + nums[3]))
                }
            case "ellipse":
                if nums.count >= 3 {
                    found = true
                    let rx = nums[2]
                    let ry = nums.count >= 4 ? nums[3] : rx
                    minX = min(minX, CGFloat(nums[0] - rx))
                    minY = min(minY, CGFloat(nums[1] - ry))
                    maxX = max(maxX, CGFloat(nums[0] + rx))
                    maxY = max(maxY, CGFloat(nums[1] + ry))
                }
            case "line":
                if nums.count >= 4 {
                    found = true
                    minX = min(minX, CGFloat(min(nums[0], nums[2])))
                    minY = min(minY, CGFloat(min(nums[1], nums[3])))
                    maxX = max(maxX, CGFloat(max(nums[0], nums[2])))
                    maxY = max(maxY, CGFloat(max(nums[1], nums[3])))
                }
            default:
                break
            }
        }
        guard found else { return CGRect(x: 0, y: 0, width: 100, height: 40) }
        return CGRect(x: minX, y: minY, width: max(1, maxX - minX), height: max(1, maxY - minY))
    }

    private func collectBoundMeasures(from options: [String: String]) -> [MeasureValue] {
        var list: [MeasureValue] = []
        if let m1 = options["measurename"], let v = measureValues[m1.lowercased()] {
            list.append(v)
        }
        for idx in 2...12 {
            if let mn = options["measurename\(idx)"], let v = measureValues[mn.lowercased()] {
                list.append(v)
            }
        }
        return list
    }

    public func formatMeterText(options: [String: String], boundMeasures: [MeasureValue]) -> String {
        let numDecimals = Int(options["numofdecimals"] ?? "0") ?? 0
        let autoScale = options["autoscale"] == "1"
        let percentual = options["percentual"] == "1"
        let prefix = VariableResolver.stripOuterQuotes(options["prefix"] ?? "")
        let postfix = VariableResolver.stripOuterQuotes(options["postfix"] ?? "")

        func formatMeasure(_ mv: MeasureValue) -> String {
            if percentual {
                return String(format: "%.\(numDecimals)f", mv.percentValue * 100.0)
            }
            if autoScale {
                return Self.formatAutoScale(mv.numberValue, decimals: numDecimals)
            }
            if !mv.stringValue.isEmpty && Double(mv.stringValue) == nil {
                return mv.stringValue
            }
            if numDecimals > 0 {
                return String(format: "%.\(numDecimals)f", mv.numberValue)
            }
            if !mv.stringValue.isEmpty {
                return mv.stringValue
            }
            return String(format: "%.0f", mv.numberValue)
        }

        var result: String
        if let rawText = options["text"] {
            result = VariableResolver.stripOuterQuotes(rawText)
            for (idx, mv) in boundMeasures.enumerated() {
                result = result.replacingOccurrences(of: "%\(idx + 1)", with: formatMeasure(mv))
            }
        } else if let first = boundMeasures.first {
            result = formatMeasure(first)
        } else {
            result = ""
        }

        result = prefix + result + postfix

        if let strCase = options["stringcase"]?.lowercased() {
            switch strCase {
            case "upper": result = result.uppercased()
            case "lower": result = result.lowercased()
            case "proper": result = result.capitalized
            default: break
            }
        }

        return result
    }

    public static func formatAutoScale(_ value: Double, decimals: Int = 1) -> String {
        let absVal = abs(value)
        let units = ["", " k", " M", " G", " T", " P"]
        var scaled = value
        var unitIdx = 0
        while abs(scaled) >= 1024 && unitIdx < units.count - 1 {
            scaled /= 1024.0
            unitIdx += 1
        }
        let d = (unitIdx == 0 && absVal < 1000) ? decimals : max(1, decimals)
        return String(format: "%.\(d)f%@", scaled, units[unitIdx])
    }

    private func recordGraphHistories() {
        for meter in document.meters {
            let mType = (meter["meter"] ?? "").lowercased()
            guard mType == "histogram" || mType == "line" else { continue }
            let key = meter.name.lowercased()
            let maxSamples = max(60, Int(Double(meter["w"] ?? "180") ?? 180))

            if let m1 = meter["measurename"]?.lowercased(), let val = measureValues[m1] {
                var arr = histogramHistoryPrimary[key] ?? []
                arr.append(val.percentValue)
                if arr.count > maxSamples { arr.removeFirst(arr.count - maxSamples) }
                histogramHistoryPrimary[key] = arr
            }
            if let m2 = meter["measurename2"]?.lowercased(), let val = measureValues[m2] {
                var arr = histogramHistorySecondary[key] ?? []
                arr.append(val.percentValue)
                if arr.count > maxSamples { arr.removeFirst(arr.count - maxSamples) }
                histogramHistorySecondary[key] = arr
            }
        }
    }

    private func makeVariableContext(currentSection: String = "") -> VariableResolver.Context {
        VariableResolver.Context(
            variables: document.variables,
            currentPath: skinCurrentDirectory.path,
            resourcesPath: resourcesDirectory.path,
            rootConfigPath: packageDirectory.appendingPathComponent("resources").path,
            rootConfig: rootConfigName,
            currentConfig: document.configFolder,
            currentFile: (document.relativePath as NSString).lastPathComponent,
            currentSection: currentSection,
            measureValueProvider: { [weak self] name, mod in
                guard let self = self else { return nil }
                return MeasureEvaluator.lookupMeasureString(name: name, modifier: mod, values: self.measureValues)
            },
            meterMetricProvider: { [weak self] name, metric in
                guard let rect = self?.meterFrames[name.lowercased()] else { return nil }
                switch metric {
                case "x": return Double(rect.origin.x)
                case "y": return Double(rect.origin.y)
                case "w": return Double(rect.size.width)
                case "h": return Double(rect.size.height)
                case "xw": return Double(rect.maxX)
                case "yh": return Double(rect.maxY)
                default: return nil
                }
            }
        )
    }

    private func meterMatchesGroup(_ section: SkinSection, group: String) -> Bool {
        guard let g = section["group"] else { return false }
        let parts = g.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        return parts.contains(group)
    }

    private static func locateRootConfigName(from relativePath: String, resourcesDir: URL, packageResourcesRoot: URL) -> String {
        let suiteDir = resourcesDir.deletingLastPathComponent()
        if suiteDir.standardizedFileURL.path != packageResourcesRoot.standardizedFileURL.path {
            return suiteDir.lastPathComponent
        }
        return relativePath.split(separator: "/").first.map(String.init) ?? ""
    }

    private static func locateResourcesDir(startingAt skinDir: URL, packageResourcesRoot: URL) -> URL {
        var dir = skinDir
        let rootPath = packageResourcesRoot.standardizedFileURL.path
        for _ in 0..<8 {
            let candidate = dir.appendingPathComponent("@Resources")
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            if dir.standardizedFileURL.path == rootPath { break }
            let parent = dir.deletingLastPathComponent()
            if parent.path == dir.path { break }
            dir = parent
        }
        return packageResourcesRoot.appendingPathComponent("@Resources")
    }
}
