import Foundation

public protocol SkinBangHostDelegate: AnyObject {
    func skinDidRequestRefresh(targetConfig: String?)
    func skinDidRequestMove(x: Double, y: Double)
    func skinDidRequestOpacity(_ opacity: Double)
    func skinDidRequestActivateConfig(_ configPath: String)
    func skinDidRequestDeactivateConfig(_ configPath: String)
    func skinDidRequestToggleConfig(_ configPath: String)
    func skinDidRequestWriteKeyValue(section: String, key: String, value: String, filePath: String?)
    func skinDidRequestInputText(prompt: String, defaultValue: String, completion: @escaping (String?) -> Void)
    func skinDidRequestOpenTarget(_ target: String)
}

public struct BangExecutor {
    public init() {}

    public func parseActionBlocks(_ rawAction: String) -> [String] {
        let trimmed = rawAction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var blocks: [String] = []
        let chars = Array(trimmed)
        var i = 0
        var inQuote = false

        while i < chars.count {
            if chars[i] == "[" && !inQuote {
                var depth = 1
                var j = i + 1
                var innerQuote = false
                while j < chars.count && depth > 0 {
                    if chars[j] == "\"" {
                        innerQuote.toggle()
                    } else if !innerQuote {
                        if chars[j] == "[" { depth += 1 }
                        else if chars[j] == "]" { depth -= 1 }
                    }
                    j += 1
                }
                if depth == 0 {
                    let block = String(chars[(i + 1)..<(j - 1)]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !block.isEmpty {
                        blocks.append(block)
                    }
                    i = j
                    continue
                }
            }
            if chars[i] == "\"" { inQuote.toggle() }
            i += 1
        }

        if blocks.isEmpty {
            return [trimmed]
        }
        return blocks
    }

    public func tokenizeBang(_ command: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quoteChar: Character? = nil
        let chars = Array(command)
        var i = 0

        while i < chars.count {
            let c = chars[i]
            if let q = quoteChar {
                if c == q {
                    quoteChar = nil
                } else {
                    current.append(c)
                }
            } else {
                if c == "\"" || c == "'" {
                    quoteChar = c
                } else if c.isWhitespace {
                    if !current.isEmpty {
                        tokens.append(current)
                        current = ""
                    }
                } else {
                    current.append(c)
                }
            }
            i += 1
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    public func execute(
        actionString: String,
        on runtime: SkinRuntime,
        hostDelegate: SkinBangHostDelegate?
    ) {
        let blocks = parseActionBlocks(actionString)
        for rawBlock in blocks {
            let resolvedBlock = runtime.resolveString(rawBlock)
            if resolvedBlock.hasPrefix("!") {
                executeBang(resolvedBlock, on: runtime, hostDelegate: hostDelegate)
            } else {

                let cleaned = resolvedBlock.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
                if !cleaned.isEmpty {
                    hostDelegate?.skinDidRequestOpenTarget(cleaned)
                }
            }
        }
    }

    private func executeBang(
        _ block: String,
        on runtime: SkinRuntime,
        hostDelegate: SkinBangHostDelegate?
    ) {
        let tokens = tokenizeBang(block)
        guard let rawBang = tokens.first else { return }
        var bang = rawBang.lowercased()

        if bang.hasPrefix("!rainmeter") && bang != "!rainmeter" {
            bang = "!" + String(bang.dropFirst("!rainmeter".count))
        }
        let args = Array(tokens.dropFirst())
        let eval = ExpressionEvaluator()

        func evalFormulaIfWrapped(_ str: String) -> String {
            let trimmed = str.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("(") && trimmed.hasSuffix(")"),
               let val = eval.evaluate(trimmed) {
                if abs(val - val.rounded()) < 1e-6 {
                    return String(Int(val.rounded()))
                }
                return String(format: "%.4g", val)
            }
            return str
        }

        switch bang {
        case "!setoption":
            guard args.count >= 3 else { return }
            runtime.setOption(section: args[0], key: args[1], value: args[2])

        case "!setoptiongroup":
            guard args.count >= 3 else { return }
            runtime.setOptionGroup(group: args[0], key: args[1], value: args[2])

        case "!setvariable":
            guard args.count >= 2 else { return }
            runtime.setVariable(name: args[0], value: evalFormulaIfWrapped(args[1]))

        case "!showmeter":
            guard let name = args.first else { return }
            runtime.setMeterHidden(name: name, hidden: false)

        case "!hidemeter":
            guard let name = args.first else { return }
            runtime.setMeterHidden(name: name, hidden: true)

        case "!togglemeter":
            guard let name = args.first else { return }
            runtime.toggleMeterHidden(name: name)

        case "!showmetergroup":
            guard let group = args.first else { return }
            runtime.setMeterGroupHidden(group: group, hidden: false)

        case "!hidemetergroup":
            guard let group = args.first else { return }
            runtime.setMeterGroupHidden(group: group, hidden: true)

        case "!togglemetergroup":
            guard let group = args.first else { return }
            runtime.toggleMeterGroupHidden(group: group)

        case "!enablemeasure":
            guard let name = args.first else { return }
            runtime.setMeasureDisabled(name: name, disabled: false)

        case "!disablemeasure":
            guard let name = args.first else { return }
            runtime.setMeasureDisabled(name: name, disabled: true)

        case "!togglemeasure":
            guard let name = args.first else { return }
            runtime.toggleMeasureDisabled(name: name)

        case "!enablemeasuregroup":
            guard let group = args.first else { return }
            runtime.setMeasureGroupDisabled(group: group, disabled: false)
            runtime.tickUpdate()

        case "!disablemeasuregroup":
            guard let group = args.first else { return }
            runtime.setMeasureGroupDisabled(group: group, disabled: true)

        case "!togglemeasuregroup":
            guard let group = args.first else { return }
            runtime.toggleMeasureGroupDisabled(group: group)
            runtime.tickUpdate()

        case "!commandmeasure":
            guard args.count >= 2 else { return }
            runtime.commandMeasure(name: args[0], command: args[1])

        case "!pluginbang":
            guard let first = args.first else { return }
            if args.count >= 2 {
                runtime.commandMeasure(name: first, command: args.dropFirst().joined(separator: " "))
            } else {
                let parts = first.split(separator: " ", maxSplits: 1).map(String.init)
                if parts.count == 2 {
                    runtime.commandMeasure(name: parts[0], command: parts[1])
                }
            }

        case "!updatemeter", "!updatemetergroup", "!redraw":
            runtime.rebuildLayout()

        case "!updatemeasure", "!updatemeasuregroup", "!update":
            runtime.tickUpdate()

        case "!refresh", "!refreshapp":
            hostDelegate?.skinDidRequestRefresh(targetConfig: args.first)

        case "!move":
            if args.count >= 2, let x = Double(args[0]), let y = Double(args[1]) {
                hostDelegate?.skinDidRequestMove(x: x, y: y)
            }

        case "!movemeter":
            if args.count >= 3 {
                runtime.setOption(section: args[2], key: "x", value: args[0])
                runtime.setOption(section: args[2], key: "y", value: args[1])
            }

        case "!execute":
            if let inner = args.first {
                execute(actionString: inner, on: runtime, hostDelegate: hostDelegate)
            }

        case "!showfade":
            hostDelegate?.skinDidRequestOpacity(1.0)

        case "!hidefade":
            hostDelegate?.skinDidRequestOpacity(0.15)

        case "!togglefade":
            hostDelegate?.skinDidRequestOpacity(0.5)

        case "!settransparency":
            if let rawAlpha = args.first, let val = Double(rawAlpha) {
                let normalized = val > 1.0 ? (val / 255.0) : val
                hostDelegate?.skinDidRequestOpacity(max(0.1, min(1.0, normalized)))
            }

        case "!writekeyvalue":
            if args.count >= 3 {
                let val = evalFormulaIfWrapped(args[2])
                let filePath = args.count >= 4 ? args[3] : nil
                if filePath == nil {
                    if args[0].lowercased() == "variables" {
                        runtime.setVariable(name: args[1], value: val)
                    } else {
                        runtime.setOption(section: args[0], key: args[1], value: val)
                    }
                }
                hostDelegate?.skinDidRequestWriteKeyValue(section: args[0], key: args[1], value: val, filePath: filePath)
            }

        case "!activateconfig":
            if let cfg = args.first {
                let full = args.count >= 2 ? "\(cfg)/\(args[1])" : cfg
                hostDelegate?.skinDidRequestActivateConfig(full)
            }

        case "!deactivateconfig":
            let cfg = args.first ?? runtime.document.relativePath
            hostDelegate?.skinDidRequestDeactivateConfig(cfg)

        case "!toggleconfig":
            if let cfg = args.first {
                let full = args.count >= 2 ? "\(cfg)/\(args[1])" : cfg
                hostDelegate?.skinDidRequestToggleConfig(full)
            }

        default:
            break
        }
    }
}
