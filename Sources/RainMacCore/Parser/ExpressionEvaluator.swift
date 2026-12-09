import Foundation

public struct ExpressionEvaluator {
    public typealias SymbolResolver = (String) -> Double?

    public init() {}

    public func evaluate(_ expression: String, resolveSymbol: SymbolResolver? = nil) -> Double? {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let tokens = tokenize(trimmed)
        guard !tokens.isEmpty else { return nil }
        var parser = Parser(tokens: tokens, resolveSymbol: resolveSymbol)
        guard let value = parser.parseTernary(), parser.isAtEnd else {
            return nil
        }
        return value.isNaN ? 0 : value
    }

    private enum Token: Equatable {
        case number(Double)
        case identifier(String)
        case op(String)
        case lparen
        case rparen
        case comma
        case question
        case colon
    }

    private func tokenize(_ input: String) -> [Token] {
        var tokens: [Token] = []
        let chars = Array(input)
        var i = 0

        while i < chars.count {
            let c = chars[i]
            if c.isWhitespace {
                i += 1
                continue
            }

            if c == "0" && i + 1 < chars.count && (chars[i + 1] == "x" || chars[i + 1] == "X") {
                i += 2
                let start = i
                while i < chars.count && chars[i].isHexDigit { i += 1 }
                let hexStr = String(chars[start..<i])
                if let val = UInt64(hexStr, radix: 16) {
                    tokens.append(.number(Double(val)))
                }
                continue
            }

            if c.isNumber || (c == "." && i + 1 < chars.count && chars[i + 1].isNumber) {
                let start = i
                var hasDot = false
                while i < chars.count {
                    if chars[i].isNumber {
                        i += 1
                    } else if chars[i] == "." && !hasDot {
                        hasDot = true
                        i += 1
                    } else if (chars[i] == "e" || chars[i] == "E") && i > start {
                        i += 1
                        if i < chars.count && (chars[i] == "+" || chars[i] == "-") {
                            i += 1
                        }
                    } else {
                        break
                    }
                }
                if let val = Double(String(chars[start..<i])) {
                    tokens.append(.number(val))
                }
                continue
            }

            if c.isLetter || c == "_" {
                let start = i
                while i < chars.count && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_") {
                    i += 1
                }
                tokens.append(.identifier(String(chars[start..<i])))
                continue
            }

            switch c {
            case "(":
                tokens.append(.lparen); i += 1
            case ")":
                tokens.append(.rparen); i += 1
            case ",":
                tokens.append(.comma); i += 1
            case "?":
                tokens.append(.question); i += 1
            case ":":
                tokens.append(.colon); i += 1
            default:

                if i + 1 < chars.count {
                    let two = String([c, chars[i + 1]])
                    if ["**", "<=", ">=", "==", "!=", "<>", "&&", "||", "<<", ">>"].contains(two) {
                        tokens.append(.op(two))
                        i += 2
                        continue
                    }
                }
                if "+-*/%^=<>!&|~".contains(c) {
                    tokens.append(.op(String(c)))
                    i += 1
                } else {

                    return []
                }
            }
        }

        return tokens
    }

    private struct Parser {
        let tokens: [Token]
        let resolveSymbol: SymbolResolver?
        var pos: Int = 0

        var isAtEnd: Bool { pos >= tokens.count }
        var current: Token? { pos < tokens.count ? tokens[pos] : nil }

        mutating func advance() -> Token? {
            guard pos < tokens.count else { return nil }
            defer { pos += 1 }
            return tokens[pos]
        }

        mutating func matchOp(_ ops: String...) -> String? {
            if case let .op(s) = current, ops.contains(s) {
                pos += 1
                return s
            }
            return nil
        }

        mutating func parseTernary() -> Double? {
            guard let cond = parseLogicalOr() else { return nil }
            if current == .question {
                pos += 1
                guard let trueVal = parseTernary() else { return nil }
                guard current == .colon else { return nil }
                pos += 1
                guard let falseVal = parseTernary() else { return nil }
                return cond != 0 ? trueVal : falseVal
            }
            return cond
        }

        mutating func parseLogicalOr() -> Double? {
            guard var lhs = parseLogicalAnd() else { return nil }
            while let op = matchOp("||", "|") {
                guard let rhs = parseLogicalAnd() else { return nil }
                if op == "||" {
                    lhs = (lhs != 0 || rhs != 0) ? 1 : 0
                } else {
                    lhs = Double(Int64(lhs) | Int64(rhs))
                }
            }
            return lhs
        }

        mutating func parseLogicalAnd() -> Double? {
            guard var lhs = parseEquality() else { return nil }
            while let op = matchOp("&&", "&") {
                guard let rhs = parseEquality() else { return nil }
                if op == "&&" {
                    lhs = (lhs != 0 && rhs != 0) ? 1 : 0
                } else {
                    lhs = Double(Int64(lhs) & Int64(rhs))
                }
            }
            return lhs
        }

        mutating func parseEquality() -> Double? {
            guard var lhs = parseComparison() else { return nil }
            while let op = matchOp("==", "=", "!=", "<>") {
                guard let rhs = parseComparison() else { return nil }
                switch op {
                case "==", "=": lhs = (abs(lhs - rhs) < 1e-9) ? 1 : 0
                case "!=", "<>": lhs = (abs(lhs - rhs) >= 1e-9) ? 1 : 0
                default: break
                }
            }
            return lhs
        }

        mutating func parseComparison() -> Double? {
            guard var lhs = parseShift() else { return nil }
            while let op = matchOp("<", "<=", ">", ">=") {
                guard let rhs = parseShift() else { return nil }
                switch op {
                case "<": lhs = lhs < rhs ? 1 : 0
                case "<=": lhs = lhs <= rhs ? 1 : 0
                case ">": lhs = lhs > rhs ? 1 : 0
                case ">=": lhs = lhs >= rhs ? 1 : 0
                default: break
                }
            }
            return lhs
        }

        mutating func parseShift() -> Double? {
            guard var lhs = parseAdditive() else { return nil }
            while let op = matchOp("<<", ">>") {
                guard let rhs = parseAdditive() else { return nil }
                if op == "<<" {
                    lhs = Double(Int64(lhs) << Int64(rhs))
                } else {
                    lhs = Double(Int64(lhs) >> Int64(rhs))
                }
            }
            return lhs
        }

        mutating func parseAdditive() -> Double? {
            guard var lhs = parseMultiplicative() else { return nil }
            while let op = matchOp("+", "-") {
                guard let rhs = parseMultiplicative() else { return nil }
                lhs = (op == "+") ? (lhs + rhs) : (lhs - rhs)
            }
            return lhs
        }

        mutating func parseMultiplicative() -> Double? {
            guard var lhs = parsePower() else { return nil }
            while let op = matchOp("*", "/", "%") {
                guard let rhs = parsePower() else { return nil }
                switch op {
                case "*": lhs *= rhs
                case "/": lhs = (rhs == 0) ? 0 : (lhs / rhs)
                case "%": lhs = (rhs == 0) ? 0 : lhs.truncatingRemainder(dividingBy: rhs)
                default: break
                }
            }
            return lhs
        }

        mutating func parsePower() -> Double? {
            guard let base = parseUnary() else { return nil }
            if let op = matchOp("**", "^") {
                guard let exp = parsePower() else { return nil }
                if op == "**" {
                    return pow(base, exp)
                } else {
                    return pow(base, exp)
                }
            }
            return base
        }

        mutating func parseUnary() -> Double? {
            if let op = matchOp("+", "-", "!", "~") {
                guard let val = parseUnary() else { return nil }
                switch op {
                case "+": return val
                case "-": return -val
                case "!": return val == 0 ? 1 : 0
                case "~": return Double(~Int64(val))
                default: return val
                }
            }
            return parsePrimary()
        }

        mutating func parsePrimary() -> Double? {
            guard let tok = advance() else { return nil }
            switch tok {
            case .number(let n):
                return n
            case .lparen:
                guard let val = parseTernary() else { return nil }
                guard current == .rparen else { return nil }
                pos += 1
                return val
            case .identifier(let name):
                let lower = name.lowercased()
                if current == .lparen {
                    pos += 1
                    var args: [Double] = []
                    if current != .rparen {
                        while true {
                            guard let arg = parseTernary() else { return nil }
                            args.append(arg)
                            if current == .comma {
                                pos += 1
                            } else {
                                break
                            }
                        }
                    }
                    guard current == .rparen else { return nil }
                    pos += 1
                    return callFunction(lower, args: args)
                }

                switch lower {
                case "pi": return Double.pi
                case "e": return M_E
                case "true": return 1
                case "false": return 0
                default:
                    if let resolved = resolveSymbol?(name) {
                        return resolved
                    }
                    return 0
                }
            default:
                return nil
            }
        }

        private func callFunction(_ name: String, args: [Double]) -> Double {
            switch name {
            case "abs": return abs(args.first ?? 0)
            case "sin": return sin(args.first ?? 0)
            case "cos": return cos(args.first ?? 0)
            case "tan": return tan(args.first ?? 0)
            case "asin": return asin(max(-1, min(1, args.first ?? 0)))
            case "acos": return acos(max(-1, min(1, args.first ?? 0)))
            case "atan": return atan(args.first ?? 0)
            case "atan2": return args.count >= 2 ? atan2(args[0], args[1]) : 0
            case "sqrt": return sqrt(max(0, args.first ?? 0))
            case "pow": return args.count >= 2 ? pow(args[0], args[1]) : 0
            case "exp": return exp(args.first ?? 0)
            case "ln": return log(max(1e-12, args.first ?? 1))
            case "log": return log10(max(1e-12, args.first ?? 1))
            case "floor": return floor(args.first ?? 0)
            case "ceil": return ceil(args.first ?? 0)
            case "round":
                guard let val = args.first else { return 0 }
                if args.count >= 2 {
                    let mult = pow(10.0, args[1])
                    return (val * mult).rounded() / mult
                }
                return val.rounded()
            case "trunc": return trunc(args.first ?? 0)
            case "frac":
                let v = args.first ?? 0
                return v - trunc(v)
            case "min": return args.min() ?? 0
            case "max": return args.max() ?? 0
            case "clamp":
                guard args.count >= 3 else { return args.first ?? 0 }
                return max(args[1], min(args[2], args[0]))
            case "rad": return (args.first ?? 0) * Double.pi / 180.0
            case "deg": return (args.first ?? 0) * 180.0 / Double.pi
            case "sgn":
                let v = args.first ?? 0
                return v > 0 ? 1 : (v < 0 ? -1 : 0)
            case "random":
                if args.count >= 2 {
                    let low = Int(args[0])
                    let high = Int(args[1])
                    return high >= low ? Double(Int.random(in: low...high)) : Double(low)
                }
                return Double.random(in: 0..<1)
            default:
                return 0
            }
        }
    }
}
