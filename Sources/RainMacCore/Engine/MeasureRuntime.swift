import Foundation

public struct MeasureValue: Sendable {
    public var numberValue: Double = 0
    public var stringValue: String = ""
    public var minValue: Double = 0
    public var maxValue: Double = 100
    public var percentValue: Double {
        let range = maxValue - minValue
        guard range > 0 else { return 0 }
        return max(0, min(1, (numberValue - minValue) / range))
    }

    public init(numberValue: Double = 0, stringValue: String = "", minValue: Double = 0, maxValue: Double = 100) {
        self.numberValue = numberValue
        self.stringValue = stringValue
        self.minValue = minValue
        self.maxValue = maxValue
    }
}

public final class WebParserCache {
    public struct Entry {
        public var rawBody: String = ""
        public var captures: [String] = []
        public var lastFetch: Date = .distantPast
        public var isFetching: Bool = false
        public var finishActionPending: Bool = false
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]

    public init() {}

    public func entry(for measureKey: String) -> Entry {
        lock.lock()
        defer { lock.unlock() }
        return entries[measureKey] ?? Entry()
    }

    public func consumeFinishActionPending(for measureKey: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard var e = entries[measureKey], e.finishActionPending else { return false }
        e.finishActionPending = false
        entries[measureKey] = e
        return true
    }

    public func reset(for measureKey: String) {
        lock.lock()
        entries.removeValue(forKey: measureKey)
        lock.unlock()
    }

    public func storeDerivedCaptures(for measureKey: String, rawBody: String, captures: [String]) {
        lock.lock()
        var e = entries[measureKey] ?? Entry()
        e.rawBody = rawBody
        e.captures = captures
        e.lastFetch = Date()
        entries[measureKey] = e
        lock.unlock()
    }

    public func triggerFetchIfNeeded(
        measureKey: String,
        urlString: String,
        userAgent: String? = nil,
        regExpPattern: String?,
        updateRateSeconds: Double,
        force: Bool = false,
        onComplete: @escaping () -> Void
    ) {
        guard let url = URL(string: urlString),
              url.scheme == "http" || url.scheme == "https" else { return }

        lock.lock()
        var current = entries[measureKey] ?? Entry()
        let now = Date()
        if !force && (current.isFetching || now.timeIntervalSince(current.lastFetch) < updateRateSeconds) {
            lock.unlock()
            return
        }
        current.isFetching = true
        entries[measureKey] = current
        lock.unlock()

        var request = URLRequest(url: url, timeoutInterval: 12)
        let ua = (userAgent?.isEmpty == false) ? userAgent! : "RainMac/1.0 (macOS Rainmeter Compatible Engine)"
        request.setValue(ua, forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: request) { [weak self] data, _, _ in
            guard let self = self else { return }
            let body = data.flatMap { String(data: $0, encoding: .utf8) ?? String(data: $0, encoding: .isoLatin1) } ?? ""
            var captures: [String] = []
            if let pattern = regExpPattern, !pattern.isEmpty, !body.isEmpty {
                captures = Self.extractCaptures(body: body, pattern: pattern)
            }

            self.lock.lock()
            var updated = self.entries[measureKey] ?? Entry()
            updated.rawBody = body
            updated.captures = captures
            updated.lastFetch = Date()
            updated.isFetching = false
            updated.finishActionPending = !body.isEmpty
            self.entries[measureKey] = updated
            self.lock.unlock()

            onComplete()
        }.resume()
    }

    public static func extractCaptures(body: String, pattern: String) -> [String] {

        var cleaned = pattern
        var options: NSRegularExpression.Options = []
        var isUngreedy = false

        if cleaned.hasPrefix("(?") {
            if let closeIdx = cleaned.firstIndex(of: ")") {
                let flags = String(cleaned[cleaned.index(cleaned.startIndex, offsetBy: 2)..<closeIdx])

                let validFlagSet = CharacterSet(charactersIn: "imsuxU-")
                if !flags.isEmpty && flags.unicodeScalars.allSatisfy({ validFlagSet.contains($0) }) {
                    if flags.contains("i") { options.insert(.caseInsensitive) }
                    if flags.contains("s") { options.insert(.dotMatchesLineSeparators) }
                    if flags.contains("m") { options.insert(.anchorsMatchLines) }
                    if flags.contains("x") { options.insert(.allowCommentsAndWhitespace) }
                    if flags.contains("U") { isUngreedy = true }
                    cleaned = String(cleaned[cleaned.index(after: closeIdx)...])
                }
            }
        }

        if isUngreedy {
            cleaned = translatePCREUngreedy(cleaned)
        }

        guard let regex = try? NSRegularExpression(pattern: cleaned, options: options) else {
            return []
        }
        let nsBody = body as NSString
        let range = NSRange(location: 0, length: nsBody.length)
        guard let match = regex.firstMatch(in: body, options: [], range: range) else {
            return []
        }

        var results: [String] = []
        for idx in 0..<match.numberOfRanges {
            let r = match.range(at: idx)
            if r.location != NSNotFound {
                results.append(nsBody.substring(with: r))
            } else {
                results.append("")
            }
        }
        return results
    }

    public static func translatePCREUngreedy(_ pattern: String) -> String {
        let chars = Array(pattern)
        var out = ""
        var i = 0
        var inCharClass = false

        while i < chars.count {
            let c = chars[i]

            if c == "\\" {
                out.append(c)
                if i + 1 < chars.count {
                    out.append(chars[i + 1])
                    i += 2
                } else {
                    i += 1
                }
                continue
            }

            if inCharClass {
                out.append(c)
                if c == "]" { inCharClass = false }
                i += 1
                continue
            }

            if c == "[" {
                inCharClass = true
                out.append(c)

                if i + 1 < chars.count && chars[i + 1] == "^" {
                    out.append("^")
                    i += 2
                } else {
                    i += 1
                }
                if i < chars.count && chars[i] == "]" {
                    out.append("]")
                    i += 1
                }
                continue
            }

            if c == "(" && i + 1 < chars.count && chars[i + 1] == "?" {
                out.append("(")
                out.append("?")
                i += 2
                continue
            }

            if c == "*" || c == "+" || c == "?" {
                if i + 1 < chars.count && chars[i + 1] == "?" {

                    out.append(c)
                    i += 2
                } else if i + 1 < chars.count && chars[i + 1] == "+" {

                    out.append(c)
                    out.append("+")
                    i += 2
                } else {

                    out.append(c)
                    out.append("?")
                    i += 1
                }
                continue
            }

            if c == "{" {
                var j = i + 1
                var isQuant = false
                while j < chars.count && (chars[j].isNumber || chars[j] == ",") {
                    j += 1
                }
                if j > i + 1 && j < chars.count && chars[j] == "}" {
                    isQuant = true
                }
                if isQuant {
                    out.append(contentsOf: chars[i...j])
                    if j + 1 < chars.count && chars[j + 1] == "?" {
                        i = j + 2
                    } else if j + 1 < chars.count && chars[j + 1] == "+" {
                        out.append("+")
                        i = j + 2
                    } else {
                        out.append("?")
                        i = j + 1
                    }
                    continue
                }
            }

            out.append(c)
            i += 1
        }

        return out
    }
}

public final class MeasureEvaluator {
    private let resolver = VariableResolver()
    private let expr = ExpressionEvaluator()
    private let webCache = WebParserCache()
    private let fileViewStore = FileViewStore()
    private let runCmdStore = RunCommandStore()
    private var luaScripts: [String: LuaScriptInstance] = [:]

    private var rollingBuffers: [String: [Double]] = [:]
    private var conditionLastState: [String: Bool] = [:]
    private var previousStringValues: [String: String] = [:]

    public weak var luaBridge: LuaSkinBridge?
    public var scriptPathResolver: ((String) -> URL?)?
    public var wallpaperPathProvider: (() -> String?)?
    public var onAsyncDataReady: (() -> Void)?

    public init() {}

    public func resetWebParser(measureName: String) {
        webCache.reset(for: measureName.lowercased())
    }

    public func executeLuaCommand(measureName: String, code: String) {
        let key = measureName.lowercased()
        if let vm = luaScripts[key] {
            vm.ensureInitialized()
            _ = vm.runCode(code)
        }
    }

    public func commandFileView(measureName: String, command: String, pageSize: Int) {
        fileViewStore.command(key: measureName.lowercased(), command: command, pageSize: pageSize)
    }

    public func triggerRunCommand(measure: SkinSection, resolve: (String) -> String) {
        let prog = VariableResolver.stripOuterQuotes(resolve(measure["program"] ?? ""))
        let param = VariableResolver.stripOuterQuotes(resolve(measure["parameter"] ?? ""))
        runCmdStore.run(key: measure.name.lowercased(), program: prog, parameter: param) { [weak self] in
            self?.onAsyncDataReady?()
        }
    }

    public func evaluateAll(
        measures: [SkinSection],
        tick: Int,
        updateIntervalMs: Int,
        baseContext: VariableResolver.Context,
        existingValues: [String: MeasureValue],
        actionQueue: inout [String]
    ) -> [String: MeasureValue] {
        var results = existingValues
        let needsTrash = measures.contains { ($0["plugin"] ?? "").lowercased() == "recyclemanager" }
        let sys = SystemMetricsCollector.shared.currentSnapshot(includeTrash: needsTrash)

        for measure in measures {
            let lowerName = measure.name.lowercased()

            if measure["disabled"] == "1" || measure["paused"] == "1" {
                continue
            }

            let divider = Int(Double(measure["updatedivider"] ?? "1") ?? 1)
            if divider < 0 && tick > 0 {
                continue
            } else if divider > 1 && tick % divider != 0 {
                continue
            }

            var ctx = baseContext
            ctx.currentSection = measure.name
            ctx.measureValueProvider = { name, mod in
                Self.lookupMeasureString(name: name, modifier: mod, values: results)
            }

            let resolveOpt: (String) -> String? = { key in
                guard let raw = measure[key] else { return nil }
                return self.resolver.resolve(raw, context: ctx, resolveSections: true)
            }

            let measureType = (resolveOpt("measure") ?? "").lowercased()
            var value = evaluateSingle(
                measure: measure,
                type: measureType,
                resolveOpt: resolveOpt,
                sys: sys,
                tick: tick,
                updateIntervalMs: updateIntervalMs,
                currentValues: results,
                actionQueue: &actionQueue
            )

            if let minStr = resolveOpt("minvalue"), let minV = Double(minStr) {
                value.minValue = minV
            }
            if let maxStr = resolveOpt("maxvalue"), let maxV = Double(maxStr) {
                value.maxValue = maxV
            }

            if let avgStr = resolveOpt("averagesize"), let avgSize = Int(avgStr), avgSize > 1 {
                var buf = rollingBuffers[lowerName] ?? []
                buf.append(value.numberValue)
                if buf.count > avgSize {
                    buf.removeFirst(buf.count - avgSize)
                }
                rollingBuffers[lowerName] = buf
                let avg = buf.reduce(0, +) / Double(buf.count)
                value.numberValue = avg
                if value.stringValue.isEmpty || Double(value.stringValue) != nil {
                    value.stringValue = formatNumber(avg)
                }
            }

            if resolveOpt("invertmeasure") == "1" {
                value.numberValue = value.maxValue - value.numberValue + value.minValue
                if Double(value.stringValue) != nil {
                    value.stringValue = formatNumber(value.numberValue)
                }
            }

            if let subSpec = resolveOpt("substitute"), !subSpec.isEmpty {
                let isRegex = resolveOpt("regexpsubstitute") == "1"
                value.stringValue = applySubstitutions(to: value.stringValue, spec: subSpec, isRegex: isRegex)
            }

            results[lowerName] = value

            if let onChange = measure["onchangeaction"], !onChange.isEmpty {
                let prevStr = previousStringValues[lowerName]
                if prevStr != nil && prevStr != value.stringValue {
                    actionQueue.append(onChange)
                }
                previousStringValues[lowerName] = value.stringValue
            }

            evaluateConditionals(
                measure: measure,
                value: value,
                resolveOpt: resolveOpt,
                values: results,
                actionQueue: &actionQueue
            )
        }

        return results
    }

    private func evaluateSingle(
        measure: SkinSection,
        type: String,
        resolveOpt: (String) -> String?,
        sys: SystemSnapshot,
        tick: Int,
        updateIntervalMs: Int,
        currentValues: [String: MeasureValue],
        actionQueue: inout [String]
    ) -> MeasureValue {
        switch type {
        case "time":
            return evalTime(resolveOpt: resolveOpt)

        case "cpu":
            let procIndex = Int(resolveOpt("processor") ?? "0") ?? 0
            let pct: Double
            if procIndex > 0 && procIndex <= sys.cpuCorePercents.count {
                pct = sys.cpuCorePercents[procIndex - 1]
            } else {
                pct = sys.cpuTotalPercent
            }
            return MeasureValue(numberValue: pct, stringValue: formatNumber(pct), minValue: 0, maxValue: 100)

        case "memory", "physicalmemory":
            let total = Double(sys.memoryTotalBytes)
            let isTotal = resolveOpt("total") == "1"
            let val = isTotal ? total : Double(sys.memoryUsedBytes)
            return MeasureValue(numberValue: val, stringValue: formatNumber(val), minValue: 0, maxValue: max(1, total))

        case "swapmemory":
            let total = Double(max(1, sys.swapTotalBytes))
            let isTotal = resolveOpt("total") == "1"
            let val = isTotal ? Double(sys.swapTotalBytes) : Double(sys.swapUsedBytes)
            return MeasureValue(numberValue: val, stringValue: formatNumber(val), minValue: 0, maxValue: total)

        case "freediskspace":
            let drive = resolveOpt("drive") ?? "/"
            let info = SystemMetricsCollector.shared.diskSpace(forPath: drive)
            let isTotal = resolveOpt("total") == "1"
            let val = isTotal ? Double(info.total) : Double(info.free)
            return MeasureValue(numberValue: val, stringValue: formatNumber(val), minValue: 0, maxValue: max(1, Double(info.total)))

        case "netin":
            let cumulative = resolveOpt("cumulative") == "1"
            let val = cumulative ? Double(sys.netTotalInBytes) : sys.netInBytesPerSec
            let maxVal = Double(resolveOpt("netinspeed") ?? "") ?? 12_500_000
            return MeasureValue(numberValue: val, stringValue: formatNumber(val), minValue: 0, maxValue: max(1, maxVal))

        case "netout":
            let cumulative = resolveOpt("cumulative") == "1"
            let val = cumulative ? Double(sys.netTotalOutBytes) : sys.netOutBytesPerSec
            let maxVal = Double(resolveOpt("netoutspeed") ?? "") ?? 6_250_000
            return MeasureValue(numberValue: val, stringValue: formatNumber(val), minValue: 0, maxValue: max(1, maxVal))

        case "nettotal":
            let cumulative = resolveOpt("cumulative") == "1"
            let val = cumulative ? Double(sys.netTotalInBytes + sys.netTotalOutBytes) : (sys.netInBytesPerSec + sys.netOutBytesPerSec)
            let maxVal = Double(resolveOpt("netinspeed") ?? "") ?? 12_500_000
            return MeasureValue(numberValue: val, stringValue: formatNumber(val), minValue: 0, maxValue: max(1, maxVal))

        case "uptime":
            let secs = sys.uptimeSeconds
            let fmt = resolveOpt("format") ?? "%4!i!d %3!02i!:%2!02i!:%1!02i!"
            let formatted = formatUptime(seconds: secs, pattern: fmt)
            return MeasureValue(numberValue: secs, stringValue: formatted, minValue: 0, maxValue: max(1, secs))

        case "calc":
            let formula = resolveOpt("formula") ?? "0"
            let val = expr.evaluate(formula) { symbol in
                let lower = symbol.lowercased()
                if lower == "counter" { return Double(tick) }
                return currentValues[lower]?.numberValue
            } ?? 0
            return MeasureValue(numberValue: val, stringValue: formatNumber(val), minValue: 0, maxValue: 100)

        case "string":
            let str = resolveOpt("string") ?? ""
            let num = Double(str) ?? 0
            return MeasureValue(numberValue: num, stringValue: str, minValue: 0, maxValue: 100)

        case "loop":
            let start = Int(resolveOpt("startvalue") ?? "1") ?? 1
            let end = Int(resolveOpt("endvalue") ?? "100") ?? 100
            let inc = max(1, Int(resolveOpt("increment") ?? "1") ?? 1)
            let span = max(1, (end - start) / inc + 1)
            let val = Double(start + ((tick % span) * inc))
            return MeasureValue(numberValue: val, stringValue: formatNumber(val), minValue: Double(start), maxValue: Double(end))

        case "webparser":
            return evalWebParser(
                measure: measure,
                resolveOpt: resolveOpt,
                updateIntervalMs: updateIntervalMs,
                actionQueue: &actionQueue
            )

        case "script":
            return evalLuaScript(measure: measure, resolveOpt: resolveOpt)

        case "plugin":
            return evalPlugin(
                measure: measure,
                resolveOpt: resolveOpt,
                sys: sys,
                tick: tick,
                currentValues: currentValues,
                actionQueue: &actionQueue
            )

        default:
            return MeasureValue(numberValue: 0, stringValue: "", minValue: 0, maxValue: 100)
        }
    }

    private func evalTime(resolveOpt: (String) -> String?) -> MeasureValue {
        let now = Date()
        var tz = TimeZone.current
        if let tzStr = resolveOpt("timezone"), tzStr.lowercased() != "local" {
            if let offsetHours = Double(tzStr) {
                tz = TimeZone(secondsFromGMT: Int(offsetHours * 3600)) ?? tz
            }
        }

        let format = VariableResolver.stripOuterQuotes(resolveOpt("format") ?? "%H:%M:%S")
        let formatted = formatStrftime(date: now, format: format, timeZone: tz)
        let num = Double(formatted) ?? now.timeIntervalSince1970
        return MeasureValue(numberValue: num, stringValue: formatted, minValue: 0, maxValue: 60)
    }

    private func formatStrftime(date: Date, format: String, timeZone: TimeZone) -> String {
        var cal = Calendar.current
        cal.timeZone = timeZone
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute, .second, .weekday, .weekOfYear], from: date)

        let hour24 = comps.hour ?? 0
        let hour12 = hour24 % 12 == 0 ? 12 : hour24 % 12
        let minute = comps.minute ?? 0
        let second = comps.second ?? 0
        let day = comps.day ?? 1
        let month = comps.month ?? 1
        let year = comps.year ?? 2026
        let weekday = (comps.weekday ?? 1) - 1

        let df = DateFormatter()
        df.timeZone = timeZone
        df.locale = Locale.current

        let fullDay = df.weekdaySymbols[weekday]
        let shortDay = df.shortWeekdaySymbols[weekday]
        let fullMonth = df.monthSymbols[max(0, min(11, month - 1))]
        let shortMonth = df.shortMonthSymbols[max(0, min(11, month - 1))]
        let ampm = hour24 < 12 ? "AM" : "PM"
        let dayOfYear = cal.ordinality(of: .day, in: .year, for: date) ?? 1

        var out = ""
        let chars = Array(format)
        var i = 0
        while i < chars.count {
            if chars[i] == "%" && i + 1 < chars.count {

                var stripZero = false
                var specIdx = i + 1
                if chars[specIdx] == "#" || chars[specIdx] == "-" {
                    stripZero = true
                    specIdx += 1
                }
                if specIdx < chars.count {
                    let spec = chars[specIdx]
                    switch spec {
                    case "H": out += stripZero ? "\(hour24)" : String(format: "%02d", hour24)
                    case "I": out += stripZero ? "\(hour12)" : String(format: "%02d", hour12)
                    case "M": out += stripZero ? "\(minute)" : String(format: "%02d", minute)
                    case "S": out += stripZero ? "\(second)" : String(format: "%02d", second)
                    case "p": out += ampm
                    case "P": out += ampm.lowercased()
                    case "A": out += fullDay
                    case "a": out += shortDay
                    case "B": out += fullMonth
                    case "b", "h": out += shortMonth
                    case "d": out += stripZero ? "\(day)" : String(format: "%02d", day)
                    case "e": out += "\(day)"
                    case "m": out += stripZero ? "\(month)" : String(format: "%02d", month)
                    case "Y": out += String(format: "%04d", year)
                    case "y": out += String(format: "%02d", year % 100)
                    case "j": out += String(format: "%03d", dayOfYear)
                    case "w": out += "\(weekday)"
                    case "W": out += String(format: "%02d", comps.weekOfYear ?? 1)
                    case "Z": out += timeZone.abbreviation(for: date) ?? ""
                    case "X": out += String(format: "%02d:%02d:%02d", hour24, minute, second)
                    case "x": out += String(format: "%02d/%02d/%04d", month, day, year)
                    case "%": out += "%"
                    default: out.append(spec)
                    }
                    i = specIdx + 1
                    continue
                }
            }
            out.append(chars[i])
            i += 1
        }
        return out
    }

    private func evalWebParser(
        measure: SkinSection,
        resolveOpt: (String) -> String?,
        updateIntervalMs: Int,
        actionQueue: inout [String]
    ) -> MeasureValue {
        let rawURL = (measure["url"] ?? "").trimmingCharacters(in: .whitespaces)
        let stringIndex = Int(resolveOpt("stringindex") ?? "0") ?? 0
        let decodeCodePoints = resolveOpt("decodecodepoints") == "1"
        let regExp = resolveOpt("regexp").map { VariableResolver.stripOuterQuotes($0) }
        let key = measure.name.lowercased()

        if rawURL.hasPrefix("[") && rawURL.hasSuffix("]") {
            let parentName = String(rawURL.dropFirst().dropLast()).lowercased()
            let parentEntry = webCache.entry(for: parentName)

            if let pattern = regExp, !pattern.isEmpty {
                let sourceText: String
                if parentEntry.captures.count > 1 && !parentEntry.captures[1].isEmpty {
                    sourceText = parentEntry.captures[1]
                } else {
                    sourceText = parentEntry.rawBody
                }
                if !sourceText.isEmpty {
                    let derived = WebParserCache.extractCaptures(body: sourceText, pattern: pattern)
                    webCache.storeDerivedCaptures(for: key, rawBody: sourceText, captures: derived)
                    var captured = stringIndex < derived.count ? derived[stringIndex] : ""
                    if decodeCodePoints { captured = decodeUnicodeCodePoints(captured) }
                    let decoded = decodeHTMLEntities(captured)
                    return MeasureValue(numberValue: Double(decoded) ?? 0, stringValue: decoded, minValue: 0, maxValue: 100)
                }
                return MeasureValue(numberValue: 0, stringValue: "", minValue: 0, maxValue: 100)
            }

            var captured = stringIndex < parentEntry.captures.count ? parentEntry.captures[stringIndex] : ""
            if decodeCodePoints { captured = decodeUnicodeCodePoints(captured) }
            let decoded = decodeHTMLEntities(captured)
            return MeasureValue(numberValue: Double(decoded) ?? 0, stringValue: decoded, minValue: 0, maxValue: 100)
        }

        let resolvedURL = VariableResolver.stripOuterQuotes(resolveOpt("url") ?? "")
        let userAgent = resolveOpt("useragent").map { VariableResolver.stripOuterQuotes($0) }
        let updateRateTicks = Double(resolveOpt("updaterate") ?? "600") ?? 600
        let effectiveMs = updateIntervalMs > 0 ? updateIntervalMs : 1000
        let updateRateSec = max(10.0, updateRateTicks * Double(effectiveMs) / 1000.0)

        webCache.triggerFetchIfNeeded(
            measureKey: key,
            urlString: resolvedURL,
            userAgent: userAgent,
            regExpPattern: regExp,
            updateRateSeconds: updateRateSec
        ) { [weak self] in
            self?.onAsyncDataReady?()
        }

        if webCache.consumeFinishActionPending(for: key), let finishAct = measure["finishaction"] {
            actionQueue.append(finishAct)
        }

        let entry = webCache.entry(for: key)
        var captured: String
        if stringIndex == 0 {
            captured = entry.captures.first ?? entry.rawBody
        } else if stringIndex < entry.captures.count {
            captured = entry.captures[stringIndex]
        } else {
            captured = ""
        }
        if decodeCodePoints { captured = decodeUnicodeCodePoints(captured) }
        let decoded = decodeHTMLEntities(captured)
        return MeasureValue(numberValue: Double(decoded) ?? 0, stringValue: decoded, minValue: 0, maxValue: 100)
    }

    private func evalLuaScript(measure: SkinSection, resolveOpt: (String) -> String?) -> MeasureValue {
        let key = measure.name.lowercased()
        if luaScripts[key] == nil, let bridge = luaBridge {
            let scriptPath = VariableResolver.stripOuterQuotes(resolveOpt("scriptfile") ?? "")
            if let url = scriptPathResolver?(scriptPath),
               let source = try? INIParser.readTextFile(at: url) {
                luaScripts[key] = LuaScriptInstance(source: source, measureName: measure.name, bridge: bridge)
            }
        }
        if let vm = luaScripts[key], let val = vm.callUpdate() {
            return val
        }
        return MeasureValue(numberValue: 0, stringValue: "", minValue: 0, maxValue: 100)
    }

    private func evalPlugin(
        measure: SkinSection,
        resolveOpt: (String) -> String?,
        sys: SystemSnapshot,
        tick: Int,
        currentValues: [String: MeasureValue],
        actionQueue: inout [String]
    ) -> MeasureValue {
        let plugin = (resolveOpt("plugin") ?? "")
            .replacingOccurrences(of: ".dll", with: "", options: .caseInsensitive)
            .lowercased()

        switch plugin {
        case "powerplugin", "power":
            let state = (resolveOpt("powerstate") ?? "percent").lowercased()
            switch state {
            case "percent":
                return MeasureValue(numberValue: sys.batteryPercent, stringValue: formatNumber(sys.batteryPercent), minValue: 0, maxValue: 100)
            case "acline":
                let v = sys.batteryACConnected ? 1.0 : 0.0
                return MeasureValue(numberValue: v, stringValue: sys.batteryACConnected ? "1" : "0", minValue: 0, maxValue: 1)
            case "status":
                let code: Double = sys.batteryCharging ? 1 : (sys.batteryACConnected ? 4 : 2)
                let label = sys.batteryCharging ? "Charging" : (sys.batteryACConnected ? "Plugged In" : "On Battery")
                return MeasureValue(numberValue: code, stringValue: label, minValue: 0, maxValue: 4)
            case "lifetime":
                let mins = sys.batteryMinutesRemaining
                let text = mins > 0 ? String(format: "%d:%02d", mins / 60, mins % 60) : (sys.batteryACConnected ? "AC Power" : "--:--")
                return MeasureValue(numberValue: Double(max(0, mins * 60)), stringValue: text, minValue: 0, maxValue: 36000)
            default:
                return MeasureValue(numberValue: sys.batteryPercent, stringValue: formatNumber(sys.batteryPercent), minValue: 0, maxValue: 100)
            }

        case "sysinfo":
            let infoType = (resolveOpt("sysinfotype") ?? "os_version").lowercased()
            switch infoType {
            case "host_name", "computer_name":
                return MeasureValue(numberValue: 0, stringValue: sys.hostname)
            case "user_name":
                return MeasureValue(numberValue: 0, stringValue: sys.username)
            case "os_version":
                return MeasureValue(numberValue: 0, stringValue: "macOS \(sys.osVersion)")
            case "ip_address":
                return MeasureValue(numberValue: 0, stringValue: sys.localIPAddress)
            case "internet_connectivity":
                let connected = sys.localIPAddress != "127.0.0.1"
                return MeasureValue(numberValue: connected ? 1 : 0, stringValue: connected ? "1" : "0", minValue: 0, maxValue: 1)
            case "num_monitors":
                return MeasureValue(numberValue: 1, stringValue: "1", minValue: 0, maxValue: 8)
            default:
                return MeasureValue(numberValue: 0, stringValue: sys.osVersion)
            }

        case "nowplaying", "webnowplaying":
            let pref = resolveOpt("playername")
            let np = SystemMetricsCollector.shared.currentNowPlaying(preferredPlayer: pref)
            let pType = (resolveOpt("playertype") ?? "title").lowercased()
            switch pType {
            case "title":
                return MeasureValue(numberValue: Double(np.state), stringValue: np.state == 0 ? "" : np.title)
            case "artist":
                return MeasureValue(numberValue: Double(np.state), stringValue: np.artist)
            case "album":
                return MeasureValue(numberValue: Double(np.state), stringValue: np.album)
            case "cover":
                let defPath = resolveOpt("defaultpath") ?? ""
                return MeasureValue(numberValue: 0, stringValue: defPath)
            case "state":
                return MeasureValue(numberValue: Double(np.state), stringValue: "\(np.state)", minValue: 0, maxValue: 2)
            case "status":
                return MeasureValue(numberValue: np.state > 0 ? 1 : 0, stringValue: np.statusString, minValue: 0, maxValue: 1)
            case "duration":
                return MeasureValue(numberValue: np.durationSeconds, stringValue: formatMMSS(np.durationSeconds), minValue: 0, maxValue: max(1, np.durationSeconds))
            case "position":
                return MeasureValue(numberValue: np.positionSeconds, stringValue: formatMMSS(np.positionSeconds), minValue: 0, maxValue: max(1, np.durationSeconds))
            case "progress":
                return MeasureValue(numberValue: np.progressPercent, stringValue: formatNumber(np.progressPercent), minValue: 0, maxValue: 100)
            case "volume":
                return MeasureValue(numberValue: np.volume, stringValue: formatNumber(np.volume), minValue: 0, maxValue: 100)
            default:
                return MeasureValue(numberValue: Double(np.state), stringValue: np.title)
            }

        case "usagemonitor":
            let cat = (resolveOpt("category") ?? resolveOpt("alias") ?? "processor").lowercased()
            let counter = (resolveOpt("counter") ?? "").lowercased()
            if cat.contains("gpu") || counter.contains("gpu") {
                return MeasureValue(numberValue: sys.gpuUtilizationPercent, stringValue: formatNumber(sys.gpuUtilizationPercent), minValue: 0, maxValue: 100)
            } else if cat.contains("memory") || cat.contains("ram") {
                let pct = sys.memoryTotalBytes > 0 ? (Double(sys.memoryUsedBytes) / Double(sys.memoryTotalBytes)) * 100.0 : 0
                return MeasureValue(numberValue: pct, stringValue: formatNumber(pct), minValue: 0, maxValue: 100)
            } else if cat.contains("disk") {
                let d = SystemMetricsCollector.shared.diskSpace(forPath: "/")
                let pct = d.total > 0 ? (Double(d.used) / Double(d.total)) * 100.0 : 0
                return MeasureValue(numberValue: pct, stringValue: formatNumber(pct), minValue: 0, maxValue: 100)
            } else if cat.contains("network") {
                let total = sys.netInBytesPerSec + sys.netOutBytesPerSec
                return MeasureValue(numberValue: total, stringValue: formatNumber(total), minValue: 0, maxValue: 12_500_000)
            } else {
                return MeasureValue(numberValue: sys.cpuTotalPercent, stringValue: formatNumber(sys.cpuTotalPercent), minValue: 0, maxValue: 100)
            }

        case "msiafterburner":
            let gpu = sys.gpuUtilizationPercent
            return MeasureValue(numberValue: gpu, stringValue: formatNumber(gpu), minValue: 0, maxValue: 100)

        case "win7audioplugin", "win7audio":
            let vol = SystemMetricsCollector.shared.currentSystemVolume()
            let val = vol.muted ? 0 : vol.percent
            return MeasureValue(numberValue: val, stringValue: String(format: "%.0f", val), minValue: 0, maxValue: 100)

        case "inputtext":
            let defVal = resolveOpt("defaultvalue") ?? ""
            return MeasureValue(numberValue: Double(defVal) ?? 0, stringValue: defVal, minValue: 0, maxValue: 100)

        case "recyclemanager":
            let rType = (resolveOpt("recycletype") ?? "count").lowercased()
            if rType == "size" {
                let bytes = Double(sys.trashTotalBytes)
                return MeasureValue(numberValue: bytes, stringValue: formatNumber(bytes), minValue: 0, maxValue: max(1, bytes))
            } else {
                let count = Double(sys.trashItemCount)
                return MeasureValue(numberValue: count, stringValue: "\(sys.trashItemCount)", minValue: 0, maxValue: max(1, count))
            }

        case "process":
            let procName = resolveOpt("processname") ?? ""
            let running = SystemMetricsCollector.shared.isProcessRunning(procName)
            let v: Double = running ? 1 : -1
            return MeasureValue(numberValue: v, stringValue: running ? "1" : "-1", minValue: -1, maxValue: 1)

        case "audiolevel":
            let aType = resolveOpt("type") ?? "band"
            let bandIdx = Int(resolveOpt("bandidx") ?? "0") ?? 0
            let bands = Int(resolveOpt("bands") ?? "20") ?? 20
            let sens = Double(resolveOpt("sensitivity") ?? "35") ?? 35
            let level = AudioSpectrumEngine.shared.sample(type: aType, bandIndex: bandIdx, totalBands: bands, sensitivity: sens)
            return MeasureValue(numberValue: level, stringValue: String(format: "%.3f", level), minValue: 0, maxValue: 1)

        case "fileview":
            let rawParent = measure["path"] ?? ""
            let isChild = rawParent.trimmingCharacters(in: .whitespaces).hasPrefix("[") && rawParent.trimmingCharacters(in: .whitespaces).hasSuffix("]")
            let storeKey: String
            let dirPath: String
            if isChild {
                let pName = String(rawParent.trimmingCharacters(in: .whitespaces).dropFirst().dropLast()).lowercased()
                storeKey = pName
                dirPath = ""
            } else {
                storeKey = measure.name.lowercased()
                dirPath = VariableResolver.stripOuterQuotes(resolveOpt("path") ?? "~")
            }
            let st = fileViewStore.state(
                for: storeKey,
                path: dirPath,
                showFile: resolveOpt("showfile") != "0",
                showFolder: resolveOpt("showfolder") != "0",
                showHidden: resolveOpt("showhidden") == "1",
                sortType: resolveOpt("sorttype") ?? "name",
                ascending: resolveOpt("sortascending") != "0"
            )
            let fType = (resolveOpt("type") ?? "filename").lowercased()
            let idx = max(0, (Int(resolveOpt("index") ?? "1") ?? 1) - 1) + st.pageOffset
            switch fType {
            case "filecount":
                return MeasureValue(numberValue: Double(st.fileCount), stringValue: "\(st.fileCount)")
            case "foldercount":
                return MeasureValue(numberValue: Double(st.folderCount), stringValue: "\(st.folderCount)")
            case "folderpath":
                return MeasureValue(numberValue: 0, stringValue: st.path)
            case "filepath":
                let val = idx < st.items.count ? st.items[idx].fullPath : ""
                return MeasureValue(numberValue: 0, stringValue: val)
            case "filesize":
                let sz = idx < st.items.count ? Double(st.items[idx].size) : 0
                return MeasureValue(numberValue: sz, stringValue: formatNumber(sz))
            default:
                let val = idx < st.items.count ? st.items[idx].name : ""
                return MeasureValue(numberValue: 0, stringValue: val)
            }

        case "chameleon":
            let imgType = (resolveOpt("type") ?? "desktop").lowercased()
            let cType = resolveOpt("color") ?? "foreground1"
            let fmt = resolveOpt("format") ?? "dec"
            let filePath: String?
            if imgType == "file" {
                filePath = VariableResolver.stripOuterQuotes(resolveOpt("path") ?? "")
            } else {
                filePath = wallpaperPathProvider?()
            }
            let colorStr = ChameleonExtractor.shared.color(forImagePath: filePath, type: cType, format: fmt)
            return MeasureValue(numberValue: 0, stringValue: colorStr)

        case "runcommand":
            let key = measure.name.lowercased()
            if runCmdStore.consumeFinish(for: key), let finish = measure["finishaction"] {
                actionQueue.append(finish)
            }
            let out = runCmdStore.output(for: key)
            return MeasureValue(numberValue: Double(out) ?? 0, stringValue: out)

        case "frostedglass":
            return MeasureValue(numberValue: 1, stringValue: "1", minValue: 0, maxValue: 1)

        default:
            return MeasureValue(numberValue: 0, stringValue: "", minValue: 0, maxValue: 100)
        }
    }

    private func evaluateConditionals(
        measure: SkinSection,
        value: MeasureValue,
        resolveOpt: (String) -> String?,
        values: [String: MeasureValue],
        actionQueue: inout [String]
    ) {
        let baseKey = measure.name.lowercased()

        let continuousMode = resolveOpt("ifconditionmode") == "1"
        var condIndices: [Int] = []
        for k in measure.options.keys {
            if k == "ifcondition" {
                condIndices.append(1)
            } else if k.hasPrefix("ifcondition"), let idx = Int(k.dropFirst("ifcondition".count)) {
                condIndices.append(idx)
            }
        }
        for idx in condIndices.sorted() {
            let condKey = idx == 1 ? "ifcondition" : "ifcondition\(idx)"
            let trueKey = idx == 1 ? "iftrueaction" : "iftrueaction\(idx)"
            let falseKey = idx == 1 ? "iffalseaction" : "iffalseaction\(idx)"
            if let condExpr = resolveOpt(condKey), !condExpr.isEmpty {
                let condResult = (expr.evaluate(condExpr) { sym in
                    let low = sym.lowercased()
                    if low == baseKey { return value.numberValue }
                    return values[low]?.numberValue
                } ?? 0) != 0
                let stateKey = "\(baseKey)::ifcond\(idx)"
                let prev = conditionLastState[stateKey]
                if continuousMode || prev == nil || prev != condResult {
                    conditionLastState[stateKey] = condResult
                    if condResult, let act = measure[trueKey] {
                        actionQueue.append(act)
                    } else if !condResult, let act = measure[falseKey] {
                        actionQueue.append(act)
                    }
                }
            }
        }

        if let aboveStr = resolveOpt("ifabovevalue"), let threshold = Double(aboveStr) {
            let isAbove = value.numberValue > threshold
            let key = "\(baseKey)::above"
            if isAbove && conditionLastState[key] != true {
                if let act = measure["ifaboveaction"] { actionQueue.append(act) }
            }
            conditionLastState[key] = isAbove
        }

        if let belowStr = resolveOpt("ifbelowvalue"), let threshold = Double(belowStr) {
            let isBelow = value.numberValue < threshold
            let key = "\(baseKey)::below"
            if isBelow && conditionLastState[key] != true {
                if let act = measure["ifbelowaction"] { actionQueue.append(act) }
            }
            conditionLastState[key] = isBelow
        }

        if let eqStr = resolveOpt("ifequalvalue"), let target = Double(eqStr) {
            let isEq = abs(value.numberValue - target) < 1e-6
            let key = "\(baseKey)::equal"
            if isEq && conditionLastState[key] != true {
                if let act = measure["ifequalaction"] { actionQueue.append(act) }
            }
            conditionLastState[key] = isEq
        }

        if let pattern = resolveOpt("ifmatch"), !pattern.isEmpty {
            let matched = (try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]))?
                .firstMatch(in: value.stringValue, range: NSRange(value.stringValue.startIndex..., in: value.stringValue)) != nil
            let key = "\(baseKey)::match"
            if conditionLastState[key] != matched {
                conditionLastState[key] = matched
                if matched, let act = measure["ifmatchaction"] {
                    actionQueue.append(act)
                } else if !matched, let act = measure["ifnotmatchaction"] {
                    actionQueue.append(act)
                }
            }
        }
    }

    public func applySubstitutions(to input: String, spec: String, isRegex: Bool) -> String {

        var result = input
        let pattern = #"(?:\"([^\"]*)\"|'([^']*)')\s*:\s*(?:\"([^\"]*)\"|'([^']*)')"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return result }
        let nsSpec = spec as NSString
        let matches = regex.matches(in: spec, range: NSRange(location: 0, length: nsSpec.length))

        for m in matches where m.numberOfRanges >= 5 {
            let from = m.range(at: 1).location != NSNotFound
                ? nsSpec.substring(with: m.range(at: 1))
                : (m.range(at: 2).location != NSNotFound ? nsSpec.substring(with: m.range(at: 2)) : "")
            let to = m.range(at: 3).location != NSNotFound
                ? nsSpec.substring(with: m.range(at: 3))
                : (m.range(at: 4).location != NSNotFound ? nsSpec.substring(with: m.range(at: 4)) : "")

            if isRegex {
                if let r = try? NSRegularExpression(pattern: from) {
                    var nsTemplate = to
                    for idx in 1...9 {
                        nsTemplate = nsTemplate.replacingOccurrences(of: "\\\(idx)", with: "$\(idx)")
                    }
                    result = r.stringByReplacingMatches(
                        in: result,
                        range: NSRange(result.startIndex..., in: result),
                        withTemplate: nsTemplate
                    )
                }
            } else {
                if from.isEmpty {
                    if result.isEmpty { result = to }
                } else {
                    result = result.replacingOccurrences(of: from, with: to)
                }
            }
        }
        return result
    }

    private func decodeUnicodeCodePoints(_ str: String) -> String {
        guard str.contains("\\u") else { return str }
        guard let regex = try? NSRegularExpression(pattern: #"\\u([0-9a-fA-F]{4})"#) else { return str }
        var out = str
        let matches = regex.matches(in: out, range: NSRange(out.startIndex..., in: out)).reversed()
        for m in matches {
            if let fullRange = Range(m.range, in: out),
               let hexRange = Range(m.range(at: 1), in: out),
               let code = UInt32(out[hexRange], radix: 16),
               let scalar = UnicodeScalar(code) {
                out.replaceSubrange(fullRange, with: String(scalar))
            }
        }
        return out
    }

    public static func lookupMeasureString(name: String, modifier: String?, values: [String: MeasureValue]) -> String? {
        guard let val = values[name.lowercased()] else { return nil }
        guard let mod = modifier?.trimmingCharacters(in: .whitespacesAndNewlines), !mod.isEmpty else {
            return val.stringValue.isEmpty ? String(format: "%.0f", val.numberValue) : val.stringValue
        }
        if mod == "%" {
            return String(format: "%.0f", val.percentValue * 100.0)
        }
        if let decimals = Int(mod) {
            return String(format: "%.\(max(0, decimals))f", val.numberValue)
        }
        return val.stringValue
    }

    private func formatNumber(_ value: Double) -> String {
        if abs(value - value.rounded()) < 1e-6 {
            return String(format: "%.0f", value)
        }
        return String(format: "%.2f", value)
    }

    private func formatMMSS(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private func formatUptime(seconds: Double, pattern: String) -> String {
        let total = Int(seconds)
        let days = total / 86400
        let hours = (total % 86400) / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60

        var out = pattern
        out = out.replacingOccurrences(of: "%4!i!", with: "\(days)")
        out = out.replacingOccurrences(of: "%4!02i!", with: String(format: "%02d", days))
        out = out.replacingOccurrences(of: "%3!i!", with: "\(hours)")
        out = out.replacingOccurrences(of: "%3!02i!", with: String(format: "%02d", hours))
        out = out.replacingOccurrences(of: "%2!i!", with: "\(mins)")
        out = out.replacingOccurrences(of: "%2!02i!", with: String(format: "%02d", mins))
        out = out.replacingOccurrences(of: "%1!i!", with: "\(secs)")
        out = out.replacingOccurrences(of: "%1!02i!", with: String(format: "%02d", secs))
        return out
    }

    private func decodeHTMLEntities(_ str: String) -> String {
        str.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&deg;", with: "°")
            .replacingOccurrences(of: "&#176;", with: "°")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }
}
