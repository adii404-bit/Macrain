import Foundation

public struct VariableResolver {
    public struct Context {
        public var variables: [String: String]
        public var currentPath: String
        public var resourcesPath: String
        public var rootConfigPath: String
        public var rootConfig: String
        public var currentConfig: String
        public var currentFile: String
        public var currentSection: String
        public var screenWidth: Double
        public var screenHeight: Double
        public var workAreaWidth: Double
        public var workAreaHeight: Double
        public var measureValueProvider: ((String, String?) -> String?)?
        public var meterMetricProvider: ((String, String) -> Double?)?

        public init(
            variables: [String: String] = [:],
            currentPath: String = "",
            resourcesPath: String = "",
            rootConfigPath: String = "",
            rootConfig: String = "",
            currentConfig: String = "",
            currentFile: String = "",
            currentSection: String = "",
            screenWidth: Double = 1440,
            screenHeight: Double = 900,
            workAreaWidth: Double = 1440,
            workAreaHeight: Double = 875,
            measureValueProvider: ((String, String?) -> String?)? = nil,
            meterMetricProvider: ((String, String) -> Double?)? = nil
        ) {
            self.variables = variables
            self.currentPath = currentPath
            self.resourcesPath = resourcesPath
            self.rootConfigPath = rootConfigPath
            self.rootConfig = rootConfig
            self.currentConfig = currentConfig
            self.currentFile = currentFile
            self.currentSection = currentSection
            self.screenWidth = screenWidth
            self.screenHeight = screenHeight
            self.workAreaWidth = workAreaWidth
            self.workAreaHeight = workAreaHeight
            self.measureValueProvider = measureValueProvider
            self.meterMetricProvider = meterMetricProvider
        }
    }

    private let evaluator = ExpressionEvaluator()

    public init() {}

    public func resolve(_ raw: String, context: Context, resolveSections: Bool = true) -> String {
        var result = raw

        for _ in 0..<8 {
            let afterHash = replaceHashVariables(in: result, context: context)
            let afterDynamic = resolveSections ? replaceDynamicBracketVariables(in: afterHash, context: context) : afterHash
            if afterDynamic == result { break }
            result = afterDynamic
        }

        if resolveSections {
            result = replaceSectionVariables(in: result, context: context)

            result = replaceHashVariables(in: result, context: context)
        }

        if result.contains("#*") && result.contains("*#") {
            result = unescapeHashStars(in: result)
        }

        return result
    }

    private func replaceDynamicBracketVariables(in text: String, context: Context) -> String {
        guard text.contains("[#") else { return text }
        var output = ""
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            if chars[i] == "[" && i + 1 < chars.count && chars[i + 1] == "#" {

                var j = i + 2
                var hitInnerBracket = false
                while j < chars.count && chars[j] != "]" && chars[j] != "\n" {
                    if chars[j] == "[" {
                        hitInnerBracket = true
                        break
                    }
                    j += 1
                }
                if !hitInnerBracket && j < chars.count && chars[j] == "]" {
                    let varName = String(chars[(i + 2)..<j]).lowercased()
                    if let val = lookupVariable(varName, context: context) {
                        output.append(val)
                        i = j + 1
                        continue
                    }
                }
            }
            output.append(chars[i])
            i += 1
        }
        return output
    }

    private func unescapeHashStars(in text: String) -> String {
        var out = ""
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            if chars[i] == "#" && i + 1 < chars.count && chars[i + 1] == "*" {
                var j = i + 2
                while j + 1 < chars.count && !(chars[j] == "*" && chars[j + 1] == "#") {
                    j += 1
                }
                if j + 1 < chars.count && chars[j] == "*" && chars[j + 1] == "#" {
                    out.append("#")
                    out.append(contentsOf: chars[(i + 2)..<j])
                    out.append("#")
                    i = j + 2
                    continue
                }
            }
            out.append(chars[i])
            i += 1
        }
        return out
    }

    private func lookupVariable(_ lower: String, context: Context) -> String? {
        if let v = context.variables[lower] { return v }
        switch lower {
        case "@": return ensureTrailingSlash(context.resourcesPath)
        case "currentpath": return ensureTrailingSlash(context.currentPath)
        case "rootconfigpath": return ensureTrailingSlash(context.rootConfigPath)
        case "rootconfig": return context.rootConfig
        case "currentconfig": return context.currentConfig
        case "currentfile": return context.currentFile
        case "currentsection": return context.currentSection
        case "screenareawidth": return String(Int(context.screenWidth))
        case "screenareaheight": return String(Int(context.screenHeight))
        case "workareawidth": return String(Int(context.workAreaWidth))
        case "workareaheight": return String(Int(context.workAreaHeight))
        case "screenareax", "screenareay", "workareax": return "0"
        case "workareay": return "25"
        case "crlf": return "\n"
        case "pi": return String(Double.pi)
        default: return nil
        }
    }

    public func resolveNumber(_ raw: String?, defaultValue: Double = 0, context: Context) -> Double {
        guard let raw = raw else { return defaultValue }
        let resolved = resolve(raw, context: context, resolveSections: true)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !resolved.isEmpty else { return defaultValue }

        if let direct = Double(resolved) {
            return direct
        }
        if let computed = evaluator.evaluate(resolved) {
            return computed
        }
        return defaultValue
    }

    public func evaluateInlineFormulas(in text: String) -> String {
        guard text.contains("(") && text.contains(")") else { return text }
        var result = ""
        let chars = Array(text)
        var i = 0

        while i < chars.count {
            if chars[i] == "(" {
                var depth = 1
                var j = i + 1
                while j < chars.count && depth > 0 {
                    if chars[j] == "(" { depth += 1 }
                    else if chars[j] == ")" { depth -= 1 }
                    j += 1
                }
                if depth == 0 {
                    let inner = String(chars[(i + 1)..<(j - 1)])
                    if let val = evaluator.evaluate(inner) {
                        result.append(formatCompactNumber(val))
                        i = j
                        continue
                    }
                }
            }
            result.append(chars[i])
            i += 1
        }
        return result
    }

    public static func stripOuterQuotes(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if trimmed.count >= 2 && trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"") {
            return String(trimmed.dropFirst().dropLast())
        }
        return raw
    }

    private func replaceHashVariables(in text: String, context: Context) -> String {
        guard text.contains("#") else { return text }

        var lookup: [String: String] = [
            "@": ensureTrailingSlash(context.resourcesPath),
            "currentpath": ensureTrailingSlash(context.currentPath),
            "rootconfigpath": ensureTrailingSlash(context.rootConfigPath),
            "rootconfig": context.rootConfig,
            "currentconfig": context.currentConfig,
            "currentfile": context.currentFile,
            "currentsection": context.currentSection,
            "screenareawidth": String(Int(context.screenWidth)),
            "screenareaheight": String(Int(context.screenHeight)),
            "workareawidth": String(Int(context.workAreaWidth)),
            "workareaheight": String(Int(context.workAreaHeight)),
            "screenareax": "0",
            "screenareay": "0",
            "workareax": "0",
            "workareay": "25",
            "crlf": "\n",
            "pi": String(Double.pi)
        ]
        for (k, v) in context.variables {
            lookup[k.lowercased()] = v
        }

        var output = ""
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            if chars[i] == "#" {

                var j = i + 1
                while j < chars.count && chars[j] != "#" && chars[j] != "\n" {
                    j += 1
                }
                if j < chars.count && chars[j] == "#" && j > i + 1 {
                    let varName = String(chars[(i + 1)..<j])
                    let lower = varName.lowercased()
                    if let replacement = lookup[lower] {
                        output.append(replacement)
                        i = j + 1
                        continue
                    }
                }
            }
            output.append(chars[i])
            i += 1
        }
        return output
    }

    private func replaceSectionVariables(in text: String, context: Context) -> String {
        guard text.contains("[") && text.contains("]") else { return text }

        var output = ""
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            if chars[i] == "[" {
                var j = i + 1
                while j < chars.count && chars[j] != "]" && chars[j] != "[" && chars[j] != "\n" {
                    j += 1
                }
                if j < chars.count && chars[j] == "]" && j > i + 1 {
                    var inner = String(chars[(i + 1)..<j])
                    if inner.hasPrefix("!") || inner.contains(" ") {

                        output.append(chars[i])
                        i += 1
                        continue
                    }

                    if inner.hasPrefix("#") {
                        let varName = String(inner.dropFirst()).lowercased()
                        if let found = context.variables[varName] {
                            output.append(found)
                            i = j + 1
                            continue
                        }
                    }
                    if inner.hasPrefix("&") {
                        inner.removeFirst()
                    }
                    let parts = inner.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                    let secName = parts[0]
                    let modifier = parts.count > 1 ? parts[1] : nil

                    if let mod = modifier?.lowercased(),
                       ["x", "y", "w", "h", "xw", "yh"].contains(mod),
                       let metric = context.meterMetricProvider?(secName, mod) {
                        output.append(formatCompactNumber(metric))
                        i = j + 1
                        continue
                    }

                    if let val = context.measureValueProvider?(secName, modifier) {
                        output.append(val)
                        i = j + 1
                        continue
                    }
                }
            }
            output.append(chars[i])
            i += 1
        }
        return output
    }

    private func ensureTrailingSlash(_ path: String) -> String {
        guard !path.isEmpty else { return "" }
        return path.hasSuffix("/") ? path : path + "/"
    }

    private func formatCompactNumber(_ value: Double) -> String {
        if value == value.rounded() {
            return String(Int(value))
        }
        return String(format: "%.2f", value)
    }
}
