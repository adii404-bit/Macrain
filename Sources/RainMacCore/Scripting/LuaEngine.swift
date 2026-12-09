import Foundation

public protocol LuaSkinBridge: AnyObject {
    func luaBang(_ command: String)
    func luaGetVariable(_ name: String) -> String?
    func luaReplaceVariables(_ text: String) -> String
    func luaParseFormula(_ formula: String) -> Double
    func luaGetMeasureValue(_ name: String) -> (number: Double, string: String, min: Double, max: Double)?
    func luaGetSectionOption(section: String, option: String) -> String?
    func luaGetMeterRect(_ name: String) -> (x: Double, y: Double, w: Double, h: Double)?
    func luaHasMeasure(_ name: String) -> Bool
    func luaHasMeter(_ name: String) -> Bool
}

public final class LuaTable {
    public var dict: [String: LuaValue] = [:]
    public var array: [LuaValue] = []

    public init() {}

    public func get(_ key: LuaValue) -> LuaValue {
        if case let .number(n) = key {
            let idx = Int(n)
            if Double(idx) == n && idx >= 1 && idx <= array.count {
                return array[idx - 1]
            }
            return dict[Self.numKey(n)] ?? .nil
        }
        return dict[key.stringKey] ?? .nil
    }

    public func set(_ key: LuaValue, value: LuaValue) {
        if case let .number(n) = key {
            let idx = Int(n)
            if Double(idx) == n && idx >= 1 {
                if idx <= array.count {
                    array[idx - 1] = value
                    while let last = array.last, case .nil = last { array.removeLast() }
                    return
                } else if idx == array.count + 1 {
                    if case .nil = value { return }
                    array.append(value)
                    return
                }
            }
            if case .nil = value { dict.removeValue(forKey: Self.numKey(n)) }
            else { dict[Self.numKey(n)] = value }
            return
        }
        let k = key.stringKey
        if case .nil = value { dict.removeValue(forKey: k) }
        else { dict[k] = value }
    }

    public var length: Int { array.count }

    private static func numKey(_ n: Double) -> String {
        n == n.rounded() ? String(Int(n)) : String(n)
    }
}

public indirect enum LuaValue {
    case `nil`
    case bool(Bool)
    case number(Double)
    case string(String)
    case table(LuaTable)
    case nativeFunc(([LuaValue]) -> [LuaValue])
    case closure(params: [String], vararg: Bool, body: [LuaStmt], env: LuaEnv)

    public var isTruthy: Bool {
        switch self {
        case .nil: return false
        case .bool(let b): return b
        default: return true
        }
    }

    public var asNumber: Double? {
        switch self {
        case .number(let n): return n
        case .string(let s): return Double(s.trimmingCharacters(in: .whitespaces))
        case .bool(let b): return b ? 1 : 0
        default: return nil
        }
    }

    public var asString: String {
        switch self {
        case .nil: return ""
        case .bool(let b): return b ? "true" : "false"
        case .number(let n):
            if abs(n - n.rounded()) < 1e-9 && abs(n) < 1e15 {
                return String(Int64(n.rounded()))
            }
            return String(n)
        case .string(let s): return s
        case .table: return "table"
        case .nativeFunc, .closure: return "function"
        }
    }

    public var stringKey: String { asString }

    public var luaTypeName: String {
        switch self {
        case .nil: return "nil"
        case .bool: return "boolean"
        case .number: return "number"
        case .string: return "string"
        case .table: return "table"
        case .nativeFunc, .closure: return "function"
        }
    }
}

public final class LuaEnv {
    public var vars: [String: LuaValue] = [:]
    public let parent: LuaEnv?

    public init(parent: LuaEnv? = nil) {
        self.parent = parent
    }

    public func get(_ name: String) -> LuaValue {
        if let v = vars[name] { return v }
        return parent?.get(name) ?? .nil
    }

    public func setLocal(_ name: String, _ value: LuaValue) {
        vars[name] = value
    }

    public func assign(_ name: String, _ value: LuaValue) {
        if vars[name] != nil {
            vars[name] = value
            return
        }
        if let p = parent, p.hasKey(name) {
            p.assign(name, value)
            return
        }

        root.vars[name] = value
    }

    private func hasKey(_ name: String) -> Bool {
        if vars[name] != nil { return true }
        return parent?.hasKey(name) ?? false
    }

    private var root: LuaEnv {
        var cur = self
        while let p = cur.parent { cur = p }
        return cur
    }
}

public indirect enum LuaExpr {
    case nilLit
    case boolLit(Bool)
    case numLit(Double)
    case strLit(String)
    case vararg
    case ident(String)
    case tableLit([(key: LuaExpr?, value: LuaExpr)])
    case unary(String, LuaExpr)
    case binary(String, LuaExpr, LuaExpr)
    case index(LuaExpr, LuaExpr)
    case call(LuaExpr, [LuaExpr])
    case methodCall(LuaExpr, String, [LuaExpr])
    case funcDef(params: [String], vararg: Bool, body: [LuaStmt])
}

public indirect enum LuaStmt {
    case localAssign([String], [LuaExpr])
    case assign([LuaExpr], [LuaExpr])
    case exprStmt(LuaExpr)
    case ifStmt([(cond: LuaExpr, body: [LuaStmt])], elseBody: [LuaStmt]?)
    case whileStmt(LuaExpr, [LuaStmt])
    case repeatStmt([LuaStmt], LuaExpr)
    case forNum(String, LuaExpr, LuaExpr, LuaExpr?, [LuaStmt])
    case forIn([String], [LuaExpr], [LuaStmt])
    case returnStmt([LuaExpr])
    case breakStmt
    case doBlock([LuaStmt])
}

private enum LuaTok: Equatable {
    case ident(String)
    case number(Double)
    case string(String)
    case sym(String)
    case eof
}

private struct LuaLexer {
    let chars: [Character]
    var i = 0

    init(_ source: String) {
        self.chars = Array(source)
    }

    mutating func tokenize() -> [LuaTok] {
        var tokens: [LuaTok] = []
        while i < chars.count {
            let c = chars[i]
            if c.isWhitespace { i += 1; continue }

            if c == "-" && i + 1 < chars.count && chars[i + 1] == "-" {
                i += 2
                if i + 1 < chars.count && chars[i] == "[" && chars[i + 1] == "[" {
                    i += 2
                    while i + 1 < chars.count && !(chars[i] == "]" && chars[i + 1] == "]") { i += 1 }
                    i = min(chars.count, i + 2)
                } else {
                    while i < chars.count && chars[i] != "\n" { i += 1 }
                }
                continue
            }

            if c == "[" && i + 1 < chars.count && chars[i + 1] == "[" {
                i += 2
                if i < chars.count && chars[i] == "\n" { i += 1 }
                let start = i
                while i + 1 < chars.count && !(chars[i] == "]" && chars[i + 1] == "]") { i += 1 }
                tokens.append(.string(String(chars[start..<i])))
                i = min(chars.count, i + 2)
                continue
            }

            if c == "\"" || c == "'" {
                let quote = c
                i += 1
                var str = ""
                while i < chars.count && chars[i] != quote {
                    if chars[i] == "\\" && i + 1 < chars.count {
                        i += 1
                        switch chars[i] {
                        case "n": str.append("\n")
                        case "r": str.append("\r")
                        case "t": str.append("\t")
                        case "\\": str.append("\\")
                        case "\"": str.append("\"")
                        case "'": str.append("'")
                        default: str.append(chars[i])
                        }
                        i += 1
                    } else {
                        str.append(chars[i])
                        i += 1
                    }
                }
                if i < chars.count { i += 1 }
                tokens.append(.string(str))
                continue
            }

            if c.isNumber || (c == "." && i + 1 < chars.count && chars[i + 1].isNumber) {
                if c == "0" && i + 1 < chars.count && (chars[i + 1] == "x" || chars[i + 1] == "X") {
                    i += 2
                    let start = i
                    while i < chars.count && chars[i].isHexDigit { i += 1 }
                    let val = UInt64(String(chars[start..<i]), radix: 16) ?? 0
                    tokens.append(.number(Double(val)))
                    continue
                }
                let start = i
                while i < chars.count && (chars[i].isNumber || chars[i] == ".") { i += 1 }
                if i < chars.count && (chars[i] == "e" || chars[i] == "E") {
                    i += 1
                    if i < chars.count && (chars[i] == "+" || chars[i] == "-") { i += 1 }
                    while i < chars.count && chars[i].isNumber { i += 1 }
                }
                tokens.append(.number(Double(String(chars[start..<i])) ?? 0))
                continue
            }

            if c.isLetter || c == "_" {
                let start = i
                while i < chars.count && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_") { i += 1 }
                tokens.append(.ident(String(chars[start..<i])))
                continue
            }

            if i + 2 < chars.count && String(chars[i...(i + 2)]) == "..." {
                tokens.append(.sym("...")); i += 3; continue
            }
            if i + 1 < chars.count {
                let two = String(chars[i...(i + 1)])
                if ["==", "~=", "<=", ">=", ".."].contains(two) {
                    tokens.append(.sym(two)); i += 2; continue
                }
            }
            tokens.append(.sym(String(c)))
            i += 1
        }
        tokens.append(.eof)
        return tokens
    }
}

private struct LuaParser {
    let tokens: [LuaTok]
    var pos = 0

    var current: LuaTok { pos < tokens.count ? tokens[pos] : .eof }
    mutating func next() -> LuaTok {
        defer { if pos < tokens.count { pos += 1 } }
        return current
    }
    func isKeyword(_ kw: String) -> Bool {
        if case let .ident(s) = current { return s == kw }
        return false
    }
    func isSym(_ s: String) -> Bool { current == .sym(s) }
    mutating func consumeKeyword(_ kw: String) -> Bool {
        if isKeyword(kw) { pos += 1; return true }
        return false
    }
    mutating func consumeSym(_ s: String) -> Bool {
        if isSym(s) { pos += 1; return true }
        return false
    }

    mutating func parseBlock(stopKeywords: Set<String> = []) -> [LuaStmt] {
        var stmts: [LuaStmt] = []
        while current != .eof {
            if case let .ident(kw) = current, stopKeywords.contains(kw) {
                break
            }
            if consumeSym(";") { continue }
            if let stmt = parseStmt() {
                stmts.append(stmt)
            } else {
                pos += 1
            }
        }
        return stmts
    }

    mutating func parseStmt() -> LuaStmt? {
        if consumeKeyword("local") {
            if consumeKeyword("function") {
                guard case let .ident(name) = next() else { return nil }
                let fn = parseFuncBody(implicitSelf: false)
                return .localAssign([name], [fn])
            }
            var names: [String] = []
            repeat {
                if case let .ident(n) = next() { names.append(n) }
            } while consumeSym(",")
            var exprs: [LuaExpr] = []
            if consumeSym("=") {
                exprs = parseExprList()
            }
            return .localAssign(names, exprs)
        }

        if consumeKeyword("function") {
            guard case let .ident(first) = next() else { return nil }
            var target: LuaExpr = .ident(first)
            var isMethod = false
            while consumeSym(".") {
                if case let .ident(field) = next() {
                    target = .index(target, .strLit(field))
                }
            }
            if consumeSym(":") {
                if case let .ident(m) = next() {
                    target = .index(target, .strLit(m))
                    isMethod = true
                }
            }
            let fn = parseFuncBody(implicitSelf: isMethod)
            return .assign([target], [fn])
        }

        if consumeKeyword("if") {
            var branches: [(LuaExpr, [LuaStmt])] = []
            let cond = parseExpr()
            _ = consumeKeyword("then")
            let body = parseBlock(stopKeywords: ["elseif", "else", "end"])
            branches.append((cond, body))
            while consumeKeyword("elseif") {
                let c = parseExpr()
                _ = consumeKeyword("then")
                let b = parseBlock(stopKeywords: ["elseif", "else", "end"])
                branches.append((c, b))
            }
            var elseBody: [LuaStmt]? = nil
            if consumeKeyword("else") {
                elseBody = parseBlock(stopKeywords: ["end"])
            }
            _ = consumeKeyword("end")
            return .ifStmt(branches, elseBody: elseBody)
        }

        if consumeKeyword("while") {
            let cond = parseExpr()
            _ = consumeKeyword("do")
            let body = parseBlock(stopKeywords: ["end"])
            _ = consumeKeyword("end")
            return .whileStmt(cond, body)
        }

        if consumeKeyword("repeat") {
            let body = parseBlock(stopKeywords: ["until"])
            _ = consumeKeyword("until")
            let cond = parseExpr()
            return .repeatStmt(body, cond)
        }

        if consumeKeyword("for") {
            guard case let .ident(firstVar) = next() else { return nil }
            if consumeSym("=") {
                let start = parseExpr()
                _ = consumeSym(",")
                let end = parseExpr()
                let step = consumeSym(",") ? parseExpr() : nil
                _ = consumeKeyword("do")
                let body = parseBlock(stopKeywords: ["end"])
                _ = consumeKeyword("end")
                return .forNum(firstVar, start, end, step, body)
            } else {
                var names = [firstVar]
                while consumeSym(",") {
                    if case let .ident(n) = next() { names.append(n) }
                }
                _ = consumeKeyword("in")
                let iters = parseExprList()
                _ = consumeKeyword("do")
                let body = parseBlock(stopKeywords: ["end"])
                _ = consumeKeyword("end")
                return .forIn(names, iters, body)
            }
        }

        if consumeKeyword("do") {
            let body = parseBlock(stopKeywords: ["end"])
            _ = consumeKeyword("end")
            return .doBlock(body)
        }

        if consumeKeyword("return") {
            if isKeyword("end") || isKeyword("else") || isKeyword("elseif") || isKeyword("until") || isSym(";") || current == .eof {
                return .returnStmt([])
            }
            let vals = parseExprList()
            _ = consumeSym(";")
            return .returnStmt(vals)
        }

        if consumeKeyword("break") {
            return .breakStmt
        }

        let firstExpr = parseSuffixedExpr()
        if isSym(",") || isSym("=") {
            var targets = [firstExpr]
            while consumeSym(",") {
                targets.append(parseSuffixedExpr())
            }
            _ = consumeSym("=")
            let values = parseExprList()
            return .assign(targets, values)
        }
        return .exprStmt(firstExpr)
    }

    mutating func parseFuncBody(implicitSelf: Bool) -> LuaExpr {
        _ = consumeSym("(")
        var params: [String] = implicitSelf ? ["self"] : []
        var vararg = false
        if !isSym(")") {
            repeat {
                if consumeSym("...") {
                    vararg = true
                    break
                } else if case let .ident(p) = next() {
                    params.append(p)
                }
            } while consumeSym(",")
        }
        _ = consumeSym(")")
        let body = parseBlock(stopKeywords: ["end"])
        _ = consumeKeyword("end")
        return .funcDef(params: params, vararg: vararg, body: body)
    }

    mutating func parseExprList() -> [LuaExpr] {
        var list = [parseExpr()]
        while consumeSym(",") {
            list.append(parseExpr())
        }
        return list
    }

    mutating func parseExpr() -> LuaExpr { parseOr() }

    mutating func parseOr() -> LuaExpr {
        var lhs = parseAnd()
        while consumeKeyword("or") { lhs = .binary("or", lhs, parseAnd()) }
        return lhs
    }

    mutating func parseAnd() -> LuaExpr {
        var lhs = parseRel()
        while consumeKeyword("and") { lhs = .binary("and", lhs, parseRel()) }
        return lhs
    }

    mutating func parseRel() -> LuaExpr {
        var lhs = parseConcat()
        while true {
            if consumeSym("==") { lhs = .binary("==", lhs, parseConcat()) }
            else if consumeSym("~=") { lhs = .binary("~=", lhs, parseConcat()) }
            else if consumeSym("<=") { lhs = .binary("<=", lhs, parseConcat()) }
            else if consumeSym(">=") { lhs = .binary(">=", lhs, parseConcat()) }
            else if consumeSym("<") { lhs = .binary("<", lhs, parseConcat()) }
            else if consumeSym(">") { lhs = .binary(">", lhs, parseConcat()) }
            else { break }
        }
        return lhs
    }

    mutating func parseConcat() -> LuaExpr {
        let lhs = parseAdd()
        if consumeSym("..") {
            return .binary("..", lhs, parseConcat())
        }
        return lhs
    }

    mutating func parseAdd() -> LuaExpr {
        var lhs = parseMul()
        while true {
            if consumeSym("+") { lhs = .binary("+", lhs, parseMul()) }
            else if consumeSym("-") { lhs = .binary("-", lhs, parseMul()) }
            else { break }
        }
        return lhs
    }

    mutating func parseMul() -> LuaExpr {
        var lhs = parseUnary()
        while true {
            if consumeSym("*") { lhs = .binary("*", lhs, parseUnary()) }
            else if consumeSym("/") { lhs = .binary("/", lhs, parseUnary()) }
            else if consumeSym("%") { lhs = .binary("%", lhs, parseUnary()) }
            else { break }
        }
        return lhs
    }

    mutating func parseUnary() -> LuaExpr {
        if consumeKeyword("not") { return .unary("not", parseUnary()) }
        if consumeSym("-") { return .unary("-", parseUnary()) }
        if consumeSym("#") { return .unary("#", parseUnary()) }
        return parsePow()
    }

    mutating func parsePow() -> LuaExpr {
        let base = parseSuffixedExpr()
        if consumeSym("^") {
            return .binary("^", base, parseUnary())
        }
        return base
    }

    mutating func parseSuffixedExpr() -> LuaExpr {
        var expr = parsePrimary()
        while true {
            if consumeSym(".") {
                if case let .ident(field) = next() {
                    expr = .index(expr, .strLit(field))
                }
            } else if consumeSym("[") {
                let idx = parseExpr()
                _ = consumeSym("]")
                expr = .index(expr, idx)
            } else if consumeSym(":") {
                if case let .ident(method) = next() {
                    let args = parseCallArgs()
                    expr = .methodCall(expr, method, args)
                }
            } else if isSym("(") || isSym("{") {
                let args = parseCallArgs()
                expr = .call(expr, args)
            } else if case .string = current {
                let args = parseCallArgs()
                expr = .call(expr, args)
            } else {
                break
            }
        }
        return expr
    }

    mutating func parseCallArgs() -> [LuaExpr] {
        if consumeSym("(") {
            if consumeSym(")") { return [] }
            let args = parseExprList()
            _ = consumeSym(")")
            return args
        }
        if case let .string(s) = current {
            pos += 1
            return [.strLit(s)]
        }
        if isSym("{") {
            return [parseTableLiteral()]
        }
        return []
    }

    mutating func parsePrimary() -> LuaExpr {
        if consumeKeyword("nil") { return .nilLit }
        if consumeKeyword("true") { return .boolLit(true) }
        if consumeKeyword("false") { return .boolLit(false) }
        if consumeKeyword("function") { return parseFuncBody(implicitSelf: false) }
        if consumeSym("...") { return .vararg }
        if consumeSym("(") {
            let e = parseExpr()
            _ = consumeSym(")")
            return e
        }
        if isSym("{") {
            return parseTableLiteral()
        }
        switch next() {
        case .number(let n): return .numLit(n)
        case .string(let s): return .strLit(s)
        case .ident(let id): return .ident(id)
        default: return .nilLit
        }
    }

    mutating func parseTableLiteral() -> LuaExpr {
        _ = consumeSym("{")
        var entries: [(LuaExpr?, LuaExpr)] = []
        while !isSym("}") && current != .eof {
            if consumeSym("[") {
                let k = parseExpr()
                _ = consumeSym("]")
                _ = consumeSym("=")
                let v = parseExpr()
                entries.append((k, v))
            } else if case let .ident(k) = current, pos + 1 < tokens.count, tokens[pos + 1] == .sym("=") {
                pos += 2
                let v = parseExpr()
                entries.append((.strLit(k), v))
            } else {
                let v = parseExpr()
                entries.append((nil, v))
            }
            if !consumeSym(",") && !consumeSym(";") { break }
        }
        _ = consumeSym("}")
        return .tableLit(entries)
    }
}

public final class LuaScriptInstance {
    private let globalEnv = LuaEnv()
    private weak var bridge: LuaSkinBridge?
    private let selfMeasureName: String
    private var stepBudget = 100_000
    private var initialized = false

    private enum FlowSignal {
        case none
        case returnVals([LuaValue])
        case breakLoop
    }

    public init(source: String, measureName: String, bridge: LuaSkinBridge) {
        self.selfMeasureName = measureName
        self.bridge = bridge
        installStandardLibrary()
        installRainmeterAPI()
        _ = runCode(source)
    }

    public func ensureInitialized() {
        guard !initialized else { return }
        initialized = true
        _ = callGlobal(named: "Initialize", args: [])
    }

    public func callUpdate() -> MeasureValue? {
        ensureInitialized()
        let vals = callGlobal(named: "Update", args: [])
        let ret = vals.first ?? .nil
        var num: Double = 0
        var str: String = ""

        switch ret {
        case .number(let n):
            num = n
            str = ret.asString
        case .string(let s):
            str = s
            num = Double(s) ?? 0
        case .bool(let b):
            num = b ? 1 : 0
            str = b ? "1" : "0"
        default:
            break
        }

        if case .closure = globalEnv.get("GetStringValue") {
            let sVals = callGlobal(named: "GetStringValue", args: [])
            if let first = sVals.first, case .nil = first {} else if let first = sVals.first {
                str = first.asString
            }
        }

        return MeasureValue(numberValue: num, stringValue: str, minValue: 0, maxValue: 100)
    }

    @discardableResult
    public func runCode(_ code: String) -> [LuaValue] {
        stepBudget = 120_000
        var lexer = LuaLexer(code)
        let tokens = lexer.tokenize()
        var parser = LuaParser(tokens: tokens)
        let stmts = parser.parseBlock()
        if case let .returnVals(vals) = execBlock(stmts, env: globalEnv) {
            return vals
        }
        return []
    }

    @discardableResult
    public func callGlobal(named name: String, args: [LuaValue]) -> [LuaValue] {
        stepBudget = 120_000
        let fn = globalEnv.get(name)
        return invoke(fn, args: args)
    }

    private func execBlock(_ stmts: [LuaStmt], env: LuaEnv) -> FlowSignal {
        for stmt in stmts {
            stepBudget -= 1
            if stepBudget <= 0 { return .breakLoop }
            let sig = execStmt(stmt, env: env)
            switch sig {
            case .none: continue
            case .returnVals, .breakLoop: return sig
            }
        }
        return .none
    }

    private func execStmt(_ stmt: LuaStmt, env: LuaEnv) -> FlowSignal {
        switch stmt {
        case .localAssign(let names, let exprs):
            let vals = evalExprList(exprs, env: env)
            for (idx, name) in names.enumerated() {
                env.setLocal(name, idx < vals.count ? vals[idx] : .nil)
            }
            return .none

        case .assign(let targets, let exprs):
            let vals = evalExprList(exprs, env: env)
            for (idx, target) in targets.enumerated() {
                let val = idx < vals.count ? vals[idx] : .nil
                switch target {
                case .ident(let name):
                    env.assign(name, val)
                case .index(let objExpr, let keyExpr):
                    if case let .table(tbl) = evalExpr(objExpr, env: env) {
                        tbl.set(evalExpr(keyExpr, env: env), value: val)
                    }
                default:
                    break
                }
            }
            return .none

        case .exprStmt(let e):
            _ = evalExpr(e, env: env)
            return .none

        case .ifStmt(let branches, let elseBody):
            for (cond, body) in branches {
                if evalExpr(cond, env: env).isTruthy {
                    return execBlock(body, env: LuaEnv(parent: env))
                }
            }
            if let eb = elseBody {
                return execBlock(eb, env: LuaEnv(parent: env))
            }
            return .none

        case .whileStmt(let cond, let body):
            while stepBudget > 0 && evalExpr(cond, env: env).isTruthy {
                let sig = execBlock(body, env: LuaEnv(parent: env))
                if case .returnVals = sig { return sig }
                if case .breakLoop = sig { break }
            }
            return .none

        case .repeatStmt(let body, let cond):
            repeat {
                let loopEnv = LuaEnv(parent: env)
                let sig = execBlock(body, env: loopEnv)
                if case .returnVals = sig { return sig }
                if case .breakLoop = sig { break }
                if evalExpr(cond, env: loopEnv).isTruthy { break }
            } while stepBudget > 0
            return .none

        case .forNum(let varName, let startE, let endE, let stepE, let body):
            guard let start = evalExpr(startE, env: env).asNumber,
                  let end = evalExpr(endE, env: env).asNumber else { return .none }
            let step = stepE.flatMap { evalExpr($0, env: env).asNumber } ?? 1.0
            guard step != 0 else { return .none }
            var cur = start
            while stepBudget > 0 && ((step > 0 && cur <= end) || (step < 0 && cur >= end)) {
                let loopEnv = LuaEnv(parent: env)
                loopEnv.setLocal(varName, .number(cur))
                let sig = execBlock(body, env: loopEnv)
                if case .returnVals = sig { return sig }
                if case .breakLoop = sig { break }
                cur += step
            }
            return .none

        case .forIn(let names, let iterExprs, let body):
            let iterVals = evalExprList(iterExprs, env: env)
            guard let iterFn = iterVals.first else { return .none }
            let state = iterVals.count > 1 ? iterVals[1] : .nil
            var control = iterVals.count > 2 ? iterVals[2] : .nil

            while stepBudget > 0 {
                let results = invoke(iterFn, args: [state, control])
                guard let first = results.first else { break }
                if case .nil = first { break }
                control = first
                let loopEnv = LuaEnv(parent: env)
                for (idx, name) in names.enumerated() {
                    loopEnv.setLocal(name, idx < results.count ? results[idx] : .nil)
                }
                let sig = execBlock(body, env: loopEnv)
                if case .returnVals = sig { return sig }
                if case .breakLoop = sig { break }
            }
            return .none

        case .returnStmt(let exprs):
            return .returnVals(evalExprList(exprs, env: env))

        case .breakStmt:
            return .breakLoop

        case .doBlock(let body):
            return execBlock(body, env: LuaEnv(parent: env))
        }
    }

    private func evalExprList(_ exprs: [LuaExpr], env: LuaEnv) -> [LuaValue] {
        var out: [LuaValue] = []
        for (idx, e) in exprs.enumerated() {
            if idx == exprs.count - 1 {
                out.append(contentsOf: evalMulti(e, env: env))
            } else {
                out.append(evalExpr(e, env: env))
            }
        }
        return out
    }

    private func evalMulti(_ expr: LuaExpr, env: LuaEnv) -> [LuaValue] {
        switch expr {
        case .call(let fnExpr, let argExprs):
            return invoke(evalExpr(fnExpr, env: env), args: evalExprList(argExprs, env: env))
        case .methodCall(let objExpr, let method, let argExprs):
            let obj = evalExpr(objExpr, env: env)
            let fn = resolveMethod(on: obj, method: method)
            var args = [obj]
            args.append(contentsOf: evalExprList(argExprs, env: env))
            return invoke(fn, args: args)
        case .vararg:
            if case let .table(t) = env.get("...") { return t.array }
            return []
        default:
            return [evalExpr(expr, env: env)]
        }
    }

    private func evalExpr(_ expr: LuaExpr, env: LuaEnv) -> LuaValue {
        switch expr {
        case .nilLit: return .nil
        case .boolLit(let b): return .bool(b)
        case .numLit(let n): return .number(n)
        case .strLit(let s): return .string(s)
        case .vararg:
            if case let .table(t) = env.get("...") { return t.array.first ?? .nil }
            return .nil
        case .ident(let name): return env.get(name)
        case .tableLit(let entries):
            let tbl = LuaTable()
            var nextArrayIdx = 1
            for (kOpt, vExpr) in entries {
                if let kExpr = kOpt {
                    tbl.set(evalExpr(kExpr, env: env), value: evalExpr(vExpr, env: env))
                } else {
                    tbl.set(.number(Double(nextArrayIdx)), value: evalExpr(vExpr, env: env))
                    nextArrayIdx += 1
                }
            }
            return .table(tbl)

        case .unary(let op, let e):
            let v = evalExpr(e, env: env)
            switch op {
            case "not": return .bool(!v.isTruthy)
            case "-": return .number(-(v.asNumber ?? 0))
            case "#":
                if case let .string(s) = v { return .number(Double(s.count)) }
                if case let .table(t) = v { return .number(Double(t.length)) }
                return .number(0)
            default: return .nil
            }

        case .binary(let op, let lExpr, let rExpr):
            if op == "and" {
                let l = evalExpr(lExpr, env: env)
                return l.isTruthy ? evalExpr(rExpr, env: env) : l
            }
            if op == "or" {
                let l = evalExpr(lExpr, env: env)
                return l.isTruthy ? l : evalExpr(rExpr, env: env)
            }
            let l = evalExpr(lExpr, env: env)
            let r = evalExpr(rExpr, env: env)
            switch op {
            case "+": return .number((l.asNumber ?? 0) + (r.asNumber ?? 0))
            case "-": return .number((l.asNumber ?? 0) - (r.asNumber ?? 0))
            case "*": return .number((l.asNumber ?? 0) * (r.asNumber ?? 0))
            case "/":
                let d = r.asNumber ?? 0
                return .number(d == 0 ? 0 : (l.asNumber ?? 0) / d)
            case "%":
                let a = l.asNumber ?? 0
                let b = r.asNumber ?? 0
                if b == 0 { return .number(0) }
                return .number(a - floor(a / b) * b)
            case "^": return .number(pow(l.asNumber ?? 0, r.asNumber ?? 0))
            case "..": return .string(l.asString + r.asString)
            case "==": return .bool(luaEquals(l, r))
            case "~=": return .bool(!luaEquals(l, r))
            case "<": return .bool(luaLessThan(l, r))
            case "<=": return .bool(luaLessThan(l, r) || luaEquals(l, r))
            case ">": return .bool(luaLessThan(r, l))
            case ">=": return .bool(luaLessThan(r, l) || luaEquals(l, r))
            default: return .nil
            }

        case .index(let objExpr, let keyExpr):
            let obj = evalExpr(objExpr, env: env)
            let key = evalExpr(keyExpr, env: env)
            if case let .table(t) = obj {
                return t.get(key)
            }
            if case .string = obj {
                if case let .table(strLib) = globalEnv.get("string") {
                    return strLib.get(key)
                }
            }
            return .nil

        case .call, .methodCall:
            return evalMulti(expr, env: env).first ?? .nil

        case .funcDef(let params, let vararg, let body):
            return .closure(params: params, vararg: vararg, body: body, env: env)
        }
    }

    private func resolveMethod(on obj: LuaValue, method: String) -> LuaValue {
        if case let .table(t) = obj {
            return t.get(.string(method))
        }
        if case .string = obj, case let .table(strLib) = globalEnv.get("string") {
            return strLib.get(.string(method))
        }
        return .nil
    }

    private func invoke(_ fn: LuaValue, args: [LuaValue]) -> [LuaValue] {
        switch fn {
        case .nativeFunc(let native):
            return native(args)
        case .closure(let params, let vararg, let body, let closureEnv):
            let callEnv = LuaEnv(parent: closureEnv)
            for (idx, p) in params.enumerated() {
                callEnv.setLocal(p, idx < args.count ? args[idx] : .nil)
            }
            if vararg {
                let va = LuaTable()
                if args.count > params.count {
                    va.array = Array(args[params.count...])
                }
                callEnv.setLocal("...", .table(va))
            }
            if case let .returnVals(vals) = execBlock(body, env: callEnv) {
                return vals
            }
            return []
        default:
            return []
        }
    }

    private func luaEquals(_ a: LuaValue, _ b: LuaValue) -> Bool {
        switch (a, b) {
        case (.nil, .nil): return true
        case (.bool(let x), .bool(let y)): return x == y
        case (.number(let x), .number(let y)): return abs(x - y) < 1e-9
        case (.string(let x), .string(let y)): return x == y
        case (.table(let x), .table(let y)): return x === y
        default: return false
        }
    }

    private func luaLessThan(_ a: LuaValue, _ b: LuaValue) -> Bool {
        switch (a, b) {
        case (.number(let x), .number(let y)): return x < y
        case (.string(let x), .string(let y)): return x < y
        default: return (a.asNumber ?? 0) < (b.asNumber ?? 0)
        }
    }

    private func installRainmeterAPI() {
        let skinTable = LuaTable()
        skinTable.set(.string("Bang"), value: .nativeFunc { [weak self] args in

            let params = args.count >= 2 ? Array(args.dropFirst()) : args
            guard !params.isEmpty else { return [] }
            let cmd: String
            if params.count == 1 {
                cmd = params[0].asString
            } else {
                let head = params[0].asString
                let rest = params.dropFirst().map { "\"\($0.asString)\"" }.joined(separator: " ")
                cmd = "[\(head) \(rest)]"
            }
            self?.bridge?.luaBang(cmd)
            return []
        })

        skinTable.set(.string("GetVariable"), value: .nativeFunc { [weak self] args in
            guard args.count >= 2 else { return [.nil] }
            let name = args[1].asString
            let def = args.count >= 3 ? args[2] : .nil
            if let val = self?.bridge?.luaGetVariable(name) {
                return [.string(val)]
            }
            return [def]
        })

        skinTable.set(.string("ReplaceVariables"), value: .nativeFunc { [weak self] args in
            guard args.count >= 2 else { return [.string("")] }
            return [.string(self?.bridge?.luaReplaceVariables(args[1].asString) ?? args[1].asString)]
        })

        skinTable.set(.string("ParseFormula"), value: .nativeFunc { [weak self] args in
            guard args.count >= 2 else { return [.number(0)] }
            return [.number(self?.bridge?.luaParseFormula(args[1].asString) ?? 0)]
        })

        skinTable.set(.string("GetMeasure"), value: .nativeFunc { [weak self] args in
            guard let self = self, args.count >= 2 else { return [.nil] }
            let name = args[1].asString
            guard self.bridge?.luaHasMeasure(name) == true else { return [.nil] }
            return [.table(self.makeMeasureProxy(name: name))]
        })

        skinTable.set(.string("GetMeter"), value: .nativeFunc { [weak self] args in
            guard let self = self, args.count >= 2 else { return [.nil] }
            let name = args[1].asString
            guard self.bridge?.luaHasMeter(name) == true else { return [.nil] }
            return [.table(self.makeMeterProxy(name: name))]
        })

        globalEnv.setLocal("SKIN", .table(skinTable))
        globalEnv.setLocal("SELF", .table(makeMeasureProxy(name: selfMeasureName)))
    }

    private func makeMeasureProxy(name: String) -> LuaTable {
        let t = LuaTable()
        t.set(.string("GetName"), value: .nativeFunc { _ in [.string(name)] })
        t.set(.string("GetValue"), value: .nativeFunc { [weak self] _ in
            [.number(self?.bridge?.luaGetMeasureValue(name)?.number ?? 0)]
        })
        t.set(.string("GetStringValue"), value: .nativeFunc { [weak self] _ in
            [.string(self?.bridge?.luaGetMeasureValue(name)?.string ?? "")]
        })
        t.set(.string("GetMinValue"), value: .nativeFunc { [weak self] _ in
            [.number(self?.bridge?.luaGetMeasureValue(name)?.min ?? 0)]
        })
        t.set(.string("GetMaxValue"), value: .nativeFunc { [weak self] _ in
            [.number(self?.bridge?.luaGetMeasureValue(name)?.max ?? 100)]
        })
        t.set(.string("GetOption"), value: .nativeFunc { [weak self] args in
            guard args.count >= 2 else { return [.string("")] }
            let opt = args[1].asString
            let def = args.count >= 3 ? args[2].asString : ""
            return [.string(self?.bridge?.luaGetSectionOption(section: name, option: opt) ?? def)]
        })
        t.set(.string("GetNumberOption"), value: .nativeFunc { [weak self] args in
            guard args.count >= 2 else { return [.number(0)] }
            let opt = args[1].asString
            let def = args.count >= 3 ? (args[2].asNumber ?? 0) : 0
            if let raw = self?.bridge?.luaGetSectionOption(section: name, option: opt) {
                return [.number(self?.bridge?.luaParseFormula(raw) ?? def)]
            }
            return [.number(def)]
        })
        t.set(.string("Disable"), value: .nativeFunc { [weak self] _ in
            self?.bridge?.luaBang("[!DisableMeasure \"\(name)\"]"); return []
        })
        t.set(.string("Enable"), value: .nativeFunc { [weak self] _ in
            self?.bridge?.luaBang("[!EnableMeasure \"\(name)\"]"); return []
        })
        return t
    }

    private func makeMeterProxy(name: String) -> LuaTable {
        let t = LuaTable()
        t.set(.string("GetName"), value: .nativeFunc { _ in [.string(name)] })
        t.set(.string("GetOption"), value: .nativeFunc { [weak self] args in
            guard args.count >= 2 else { return [.string("")] }
            let opt = args[1].asString
            let def = args.count >= 3 ? args[2].asString : ""
            return [.string(self?.bridge?.luaGetSectionOption(section: name, option: opt) ?? def)]
        })
        t.set(.string("GetX"), value: .nativeFunc { [weak self] _ in [.number(self?.bridge?.luaGetMeterRect(name)?.x ?? 0)] })
        t.set(.string("GetY"), value: .nativeFunc { [weak self] _ in [.number(self?.bridge?.luaGetMeterRect(name)?.y ?? 0)] })
        t.set(.string("GetW"), value: .nativeFunc { [weak self] _ in [.number(self?.bridge?.luaGetMeterRect(name)?.w ?? 0)] })
        t.set(.string("GetH"), value: .nativeFunc { [weak self] _ in [.number(self?.bridge?.luaGetMeterRect(name)?.h ?? 0)] })
        t.set(.string("Show"), value: .nativeFunc { [weak self] _ in self?.bridge?.luaBang("[!ShowMeter \"\(name)\"]"); return [] })
        t.set(.string("Hide"), value: .nativeFunc { [weak self] _ in self?.bridge?.luaBang("[!HideMeter \"\(name)\"]"); return [] })
        return t
    }

    private func installStandardLibrary() {
        globalEnv.setLocal("tonumber", .nativeFunc { args in
            guard let v = args.first else { return [.nil] }
            if args.count >= 2, let base = args[1].asNumber, let radix = Int(exactly: base), radix >= 2 && radix <= 36 {
                if let parsed = Int(v.asString.trimmingCharacters(in: .whitespaces), radix: radix) {
                    return [.number(Double(parsed))]
                }
                return [.nil]
            }
            return v.asNumber.map { [.number($0)] } ?? [.nil]
        })
        globalEnv.setLocal("tostring", .nativeFunc { args in [.string(args.first?.asString ?? "nil")] })
        globalEnv.setLocal("type", .nativeFunc { args in [.string(args.first?.luaTypeName ?? "nil")] })
        globalEnv.setLocal("print", .nativeFunc { _ in [] })
        globalEnv.setLocal("assert", .nativeFunc { args in args })
        globalEnv.setLocal("pcall", .nativeFunc { [weak self] args in
            guard let self = self, let fn = args.first else { return [.bool(false)] }
            var out: [LuaValue] = [.bool(true)]
            out.append(contentsOf: self.invoke(fn, args: Array(args.dropFirst())))
            return out
        })
        globalEnv.setLocal("select", .nativeFunc { args in
            guard let first = args.first else { return [] }
            let rest = Array(args.dropFirst())
            if case .string("#") = first { return [.number(Double(rest.count))] }
            if let idx = first.asNumber.map(Int.init), idx >= 1 && idx <= rest.count {
                return Array(rest[(idx - 1)...])
            }
            return []
        })
        globalEnv.setLocal("unpack", .nativeFunc { args in
            guard case let .table(t) = args.first else { return [] }
            return t.array
        })
        globalEnv.setLocal("ipairs", .nativeFunc { args in
            guard case let .table(t) = args.first else { return [.nil] }
            let iter: LuaValue = .nativeFunc { callArgs in
                let i = Int(callArgs.count > 1 ? (callArgs[1].asNumber ?? 0) : 0) + 1
                if i >= 1 && i <= t.array.count {
                    return [.number(Double(i)), t.array[i - 1]]
                }
                return [.nil]
            }
            return [iter, .table(t), .number(0)]
        })
        globalEnv.setLocal("pairs", .nativeFunc { args in
            guard case let .table(t) = args.first else { return [.nil] }
            var keys: [(LuaValue, LuaValue)] = []
            for (idx, v) in t.array.enumerated() { keys.append((.number(Double(idx + 1)), v)) }
            for (k, v) in t.dict { keys.append((.string(k), v)) }
            var cursor = 0
            let iter: LuaValue = .nativeFunc { _ in
                guard cursor < keys.count else { return [.nil] }
                defer { cursor += 1 }
                return [keys[cursor].0, keys[cursor].1]
            }
            return [iter, .table(t), .nil]
        })

        let mathTbl = LuaTable()
        mathTbl.set(.string("pi"), value: .number(Double.pi))
        mathTbl.set(.string("huge"), value: .number(Double.greatestFiniteMagnitude))
        mathTbl.set(.string("abs"), value: .nativeFunc { [.number(abs($0.first?.asNumber ?? 0))] })
        mathTbl.set(.string("floor"), value: .nativeFunc { [.number(floor($0.first?.asNumber ?? 0))] })
        mathTbl.set(.string("ceil"), value: .nativeFunc { [.number(ceil($0.first?.asNumber ?? 0))] })
        mathTbl.set(.string("sqrt"), value: .nativeFunc { [.number(sqrt(max(0, $0.first?.asNumber ?? 0)))] })
        mathTbl.set(.string("sin"), value: .nativeFunc { [.number(sin($0.first?.asNumber ?? 0))] })
        mathTbl.set(.string("cos"), value: .nativeFunc { [.number(cos($0.first?.asNumber ?? 0))] })
        mathTbl.set(.string("tan"), value: .nativeFunc { [.number(tan($0.first?.asNumber ?? 0))] })
        mathTbl.set(.string("rad"), value: .nativeFunc { [.number(($0.first?.asNumber ?? 0) * .pi / 180.0)] })
        mathTbl.set(.string("deg"), value: .nativeFunc { [.number(($0.first?.asNumber ?? 0) * 180.0 / .pi)] })
        mathTbl.set(.string("pow"), value: .nativeFunc { [.number(pow($0.first?.asNumber ?? 0, $0.count > 1 ? ($0[1].asNumber ?? 1) : 1))] })
        mathTbl.set(.string("min"), value: .nativeFunc { [.number($0.compactMap(\.asNumber).min() ?? 0)] })
        mathTbl.set(.string("max"), value: .nativeFunc { [.number($0.compactMap(\.asNumber).max() ?? 0)] })
        mathTbl.set(.string("fmod"), value: .nativeFunc {
            let a = $0.first?.asNumber ?? 0; let b = $0.count > 1 ? ($0[1].asNumber ?? 1) : 1
            return [.number(b == 0 ? 0 : a.truncatingRemainder(dividingBy: b))]
        })
        mathTbl.set(.string("modf"), value: .nativeFunc {
            let v = $0.first?.asNumber ?? 0; let t = trunc(v)
            return [.number(t), .number(v - t)]
        })
        mathTbl.set(.string("random"), value: .nativeFunc { args in
            if args.count >= 2, let lo = args[0].asNumber.map(Int.init), let hi = args[1].asNumber.map(Int.init), hi >= lo {
                return [.number(Double(Int.random(in: lo...hi)))]
            } else if args.count == 1, let hi = args[0].asNumber.map(Int.init), hi >= 1 {
                return [.number(Double(Int.random(in: 1...hi)))]
            }
            return [.number(Double.random(in: 0..<1))]
        })
        globalEnv.setLocal("math", .table(mathTbl))

        let strTbl = LuaTable()
        strTbl.set(.string("len"), value: .nativeFunc { [.number(Double($0.first?.asString.count ?? 0))] })
        strTbl.set(.string("lower"), value: .nativeFunc { [.string($0.first?.asString.lowercased() ?? "")] })
        strTbl.set(.string("upper"), value: .nativeFunc { [.string($0.first?.asString.uppercased() ?? "")] })
        strTbl.set(.string("rep"), value: .nativeFunc {
            let s = $0.first?.asString ?? ""; let n = max(0, Int($0.count > 1 ? ($0[1].asNumber ?? 0) : 0))
            return [.string(String(repeating: s, count: n))]
        })
        strTbl.set(.string("sub"), value: .nativeFunc { args in
            let chars = Array(args.first?.asString ?? "")
            let len = chars.count
            guard len > 0 else { return [.string("")] }
            var s = Int(args.count > 1 ? (args[1].asNumber ?? 1) : 1)
            var e = Int(args.count > 2 ? (args[2].asNumber ?? Double(len)) : Double(len))
            if s < 0 { s = len + s + 1 }
            if e < 0 { e = len + e + 1 }
            s = max(1, s); e = min(len, e)
            guard s <= e else { return [.string("")] }
            return [.string(String(chars[(s - 1)..<e]))]
        })
        strTbl.set(.string("gsub"), value: .nativeFunc { args in
            let src = args.first?.asString ?? ""
            let pat = args.count > 1 ? args[1].asString : ""
            let rep = args.count > 2 ? args[2].asString : ""
            let regexPat = Self.luaPatternToRegex(pat)
            if let regex = try? NSRegularExpression(pattern: regexPat) {
                let nsRep = rep.replacingOccurrences(of: "%1", with: "$1")
                    .replacingOccurrences(of: "%2", with: "$2")
                    .replacingOccurrences(of: "%0", with: "$0")
                let out = regex.stringByReplacingMatches(in: src, range: NSRange(src.startIndex..., in: src), withTemplate: nsRep)
                return [.string(out)]
            }
            return [.string(src.replacingOccurrences(of: pat, with: rep))]
        })
        strTbl.set(.string("match"), value: .nativeFunc { args in
            let src = args.first?.asString ?? ""
            let pat = args.count > 1 ? args[1].asString : ""
            let regexPat = Self.luaPatternToRegex(pat)
            if let regex = try? NSRegularExpression(pattern: regexPat),
               let m = regex.firstMatch(in: src, range: NSRange(src.startIndex..., in: src)) {
                let ns = src as NSString
                if m.numberOfRanges > 1 {
                    return (1..<m.numberOfRanges).map { idx in
                        let r = m.range(at: idx)
                        return r.location != NSNotFound ? .string(ns.substring(with: r)) : .nil
                    }
                }
                return [.string(ns.substring(with: m.range))]
            }
            return [.nil]
        })
        strTbl.set(.string("find"), value: .nativeFunc { args in
            let src = args.first?.asString ?? ""
            let pat = args.count > 1 ? args[1].asString : ""
            let plain = args.count > 3 ? args[3].isTruthy : false
            if plain {
                if let range = src.range(of: pat) {
                    let s = src.distance(from: src.startIndex, to: range.lowerBound) + 1
                    let e = src.distance(from: src.startIndex, to: range.upperBound)
                    return [.number(Double(s)), .number(Double(e))]
                }
                return [.nil]
            }
            let regexPat = Self.luaPatternToRegex(pat)
            if let regex = try? NSRegularExpression(pattern: regexPat),
               let m = regex.firstMatch(in: src, range: NSRange(src.startIndex..., in: src)) {
                return [.number(Double(m.range.location + 1)), .number(Double(m.range.location + m.range.length))]
            }
            return [.nil]
        })
        strTbl.set(.string("format"), value: .nativeFunc { args in
            guard let fmt = args.first?.asString else { return [.string("")] }
            return [.string(Self.luaFormat(fmt, args: Array(args.dropFirst())))]
        })
        globalEnv.setLocal("string", .table(strTbl))

        let tblLib = LuaTable()
        tblLib.set(.string("insert"), value: .nativeFunc { args in
            guard case let .table(t) = args.first else { return [] }
            if args.count == 2 {
                t.array.append(args[1])
            } else if args.count >= 3, let pos = args[1].asNumber.map(Int.init) {
                let idx = max(0, min(t.array.count, pos - 1))
                t.array.insert(args[2], at: idx)
            }
            return []
        })
        tblLib.set(.string("remove"), value: .nativeFunc { args in
            guard case let .table(t) = args.first, !t.array.isEmpty else { return [.nil] }
            let idx = args.count > 1 ? max(0, min(t.array.count - 1, (args[1].asNumber.map(Int.init) ?? t.array.count) - 1)) : (t.array.count - 1)
            return [t.array.remove(at: idx)]
        })
        tblLib.set(.string("concat"), value: .nativeFunc { args in
            guard case let .table(t) = args.first else { return [.string("")] }
            let sep = args.count > 1 ? args[1].asString : ""
            return [.string(t.array.map(\.asString).joined(separator: sep))]
        })
        globalEnv.setLocal("table", .table(tblLib))

        let osLib = LuaTable()
        osLib.set(.string("time"), value: .nativeFunc { _ in [.number(floor(Date().timeIntervalSince1970))] })
        osLib.set(.string("clock"), value: .nativeFunc { _ in [.number(ProcessInfo.processInfo.systemUptime)] })
        osLib.set(.string("date"), value: .nativeFunc { args in
            let fmt = args.first?.asString ?? "%c"
            if fmt == "*t" {
                let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second, .weekday], from: Date())
                let dt = LuaTable()
                dt.set(.string("year"), value: .number(Double(c.year ?? 2026)))
                dt.set(.string("month"), value: .number(Double(c.month ?? 1)))
                dt.set(.string("day"), value: .number(Double(c.day ?? 1)))
                dt.set(.string("hour"), value: .number(Double(c.hour ?? 0)))
                dt.set(.string("min"), value: .number(Double(c.minute ?? 0)))
                dt.set(.string("sec"), value: .number(Double(c.second ?? 0)))
                dt.set(.string("wday"), value: .number(Double(c.weekday ?? 1)))
                return [.table(dt)]
            }
            let df = DateFormatter()
            df.dateFormat = "yyyy-MM-dd HH:mm:ss"
            return [.string(df.string(from: Date()))]
        })
        globalEnv.setLocal("os", .table(osLib))
    }

    private static func luaPatternToRegex(_ pat: String) -> String {
        var out = ""
        let chars = Array(pat)
        var i = 0
        while i < chars.count {
            if chars[i] == "%" && i + 1 < chars.count {
                let next = chars[i + 1]
                switch next {
                case "d": out += "\\d"
                case "D": out += "\\D"
                case "s": out += "\\s"
                case "S": out += "\\S"
                case "w": out += "\\w"
                case "W": out += "\\W"
                case "a": out += "[A-Za-z]"
                case "A": out += "[^A-Za-z]"
                case "l": out += "[a-z]"
                case "u": out += "[A-Z]"
                case "p": out += "[\\p{P}]"
                case "%": out += "%"
                default: out += "\\" + String(next)
                }
                i += 2
                continue
            }
            out.append(chars[i])
            i += 1
        }
        return out
    }

    private static func luaFormat(_ fmt: String, args: [LuaValue]) -> String {
        var out = ""
        let chars = Array(fmt)
        var i = 0
        var argIdx = 0
        while i < chars.count {
            if chars[i] == "%" && i + 1 < chars.count {
                if chars[i + 1] == "%" { out.append("%"); i += 2; continue }
                var j = i + 1
                while j < chars.count && "-+ #0123456789.".contains(chars[j]) { j += 1 }
                if j < chars.count {
                    let spec = String(chars[i...j])
                    let typeChar = chars[j]
                    let arg = argIdx < args.count ? args[argIdx] : .nil
                    argIdx += 1
                    switch typeChar {
                    case "s": out += arg.asString
                    case "d", "i", "u": out += String(format: spec.replacingOccurrences(of: "i", with: "d"), Int(arg.asNumber ?? 0))
                    case "x", "X": out += String(format: spec, Int(arg.asNumber ?? 0))
                    case "f", "e", "E", "g", "G": out += String(format: spec, arg.asNumber ?? 0)
                    default: out += arg.asString
                    }
                    i = j + 1
                    continue
                }
            }
            out.append(chars[i])
            i += 1
        }
        return out
    }
}
