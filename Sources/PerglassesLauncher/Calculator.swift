import Foundation

/// Result of a pure-Swift deterministic calculation.
public struct CalculationResult: Equatable, Sendable {
    public let expression: String
    public let formattedValue: String
    public let numericValue: Double
    public let hexValue: String?
    public let binValue: String?

    public init(expression: String, formattedValue: String, numericValue: Double,
                hexValue: String? = nil, binValue: String? = nil) {
        self.expression = expression
        self.formattedValue = formattedValue
        self.numericValue = numericValue
        self.hexValue = hexValue
        self.binValue = binValue
    }
}

/// Pure-Swift deterministic recursive-descent calculator (no NSExpression, no eval, no exceptions).
///
/// Supports arithmetic (`+`, `-`, `*`, `/`, `^`, `%`), parentheses, unary signs, percentages (`200 * 15%`, `15% of 200`),
/// hex (`0xFF`), binary (`0b1010`), octal (`0o755`), constants (`pi`, `e`), and functions
/// (`sqrt`, `abs`, `sin`, `cos`, `tan`, `log`, `ln`, `round`, `floor`, `ceil`, `hex`, `bin`).
public nonisolated enum Calculator {
    private enum Token: Equatable {
        case number(Double)
        case ident(String)
        case plus, minus, star, slash, caret, percent
        case lparen, rparen, comma
    }

    public static func evaluate(_ raw: String) -> CalculationResult? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 256 else { return nil }

        // Support leading "=" (e.g. "= 2 + 2") and "X% of Y" shorthand.
        var expr = trimmed
        let hadLeadingEquals = expr.hasPrefix("=")
        if hadLeadingEquals {
            expr = String(expr.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !expr.isEmpty else { return nil }

        // Normalize "15% of 200" -> "(15 / 100) * 200"
        if let range = expr.range(of: "% of ", options: .caseInsensitive) {
            let lhs = expr[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            let rhs = expr[range.upperBound...].trimmingCharacters(in: .whitespaces)
            if !lhs.isEmpty, !rhs.isEmpty {
                expr = "((\(lhs)) / 100) * (\(rhs))"
            }
        }

        // Support explicit "hex(255)" or "bin(42)" wrappers.
        var forceFormat: String?
        if expr.lowercased().hasPrefix("hex(") && expr.hasSuffix(")") {
            forceFormat = "hex"
            expr = String(expr.dropFirst(4).dropLast())
        } else if expr.lowercased().hasPrefix("bin(") && expr.hasSuffix(")") {
            forceFormat = "bin"
            expr = String(expr.dropFirst(4).dropLast())
        }

        guard let tokens = tokenize(expr), !tokens.isEmpty else { return nil }

        // Avoid hijacking plain words or standalone decimal numbers like "2026" unless prefixed with `=`,
        // a radix literal (`0x`, `0b`, `0o`), a function call, or an operator.
        let hasOperatorOrFunc = tokens.contains { token in
            switch token {
            case .plus, .minus, .star, .slash, .caret, .percent, .lparen:
                return true
            case .ident:
                return true
            case .number, .rparen, .comma:
                return false
            }
        }
        let hasRadixLiteral = expr.lowercased().contains("0x") || expr.lowercased().contains("0b")
            || expr.lowercased().contains("0o")
        guard hadLeadingEquals || forceFormat != nil || hasOperatorOrFunc || hasRadixLiteral else {
            return nil
        }
        // Reject bare single identifiers like "pi" or "e" without an operator or "=".
        if tokens.count == 1, case .ident = tokens[0], !hadLeadingEquals, forceFormat == nil {
            return nil
        }

        var parser = Parser(tokens: tokens)
        guard let value = parser.parseExpression(), parser.isAtEnd, value.isFinite else { return nil }

        let intVal: Int64? = (value.rounded() == value && value >= Double(Int64.min) / 2 && value <= Double(Int64.max) / 2)
            ? Int64(value) : nil
        let hexStr = intVal.map { $0 < 0 ? "-0x" + String(-$0, radix: 16, uppercase: true) : "0x" + String($0, radix: 16, uppercase: true) }
        let binStr = intVal.flatMap { abs($0) <= 0xFFFF_FFFF ? ($0 < 0 ? "-0b" + String(-$0, radix: 2) : "0b" + String($0, radix: 2)) : nil }

        let formatted: String
        if forceFormat == "hex", let hexStr {
            formatted = hexStr
        } else if forceFormat == "bin", let binStr {
            formatted = binStr
        } else {
            formatted = formatNumber(value)
        }

        return CalculationResult(
            expression: trimmed,
            formattedValue: formatted,
            numericValue: value,
            hexValue: hexStr,
            binValue: binStr
        )
    }

    private static func formatNumber(_ value: Double) -> String {
        if value == 0 { return "0" }
        let rounded = value.rounded()
        if abs(value - rounded) < 1e-12, abs(rounded) < 1e15 {
            return String(Int64(rounded))
        }
        let formatted = String(format: "%.10g", value)
        return formatted
    }

    private static func tokenize(_ input: String) -> [Token]? {
        var tokens: [Token] = []
        let chars = Array(input)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c.isWhitespace || c == "_" || c == "," {
                if c == "," && !tokens.isEmpty {
                    // Comma could be a function arg separator or thousands separator.
                    let prevIsDigit = i > 0 && chars[i - 1].isNumber
                    let nextIsDigit = i + 1 < chars.count && chars[i + 1].isNumber
                    if !(prevIsDigit && nextIsDigit) {
                        tokens.append(.comma)
                    }
                }
                i += 1
                continue
            }
            switch c {
            case "+": tokens.append(.plus); i += 1; continue
            case "-", "−": tokens.append(.minus); i += 1; continue
            case "*", "×": tokens.append(.star); i += 1; continue
            case "/", "÷": tokens.append(.slash); i += 1; continue
            case "^": tokens.append(.caret); i += 1; continue
            case "%": tokens.append(.percent); i += 1; continue
            case "(": tokens.append(.lparen); i += 1; continue
            case ")": tokens.append(.rparen); i += 1; continue
            default: break
            }

            // Hex / Binary / Octal literals
            if c == "0", i + 1 < chars.count {
                let next = chars[i + 1].lowercased()
                if next == "x" || next == "b" || next == "o" {
                    let radix = next == "x" ? 16 : (next == "b" ? 2 : 8)
                    i += 2
                    let start = i
                    while i < chars.count, chars[i] == "_" || Int(String(chars[i]), radix: radix) != nil {
                        i += 1
                    }
                    let digits = String(chars[start..<i]).replacingOccurrences(of: "_", with: "")
                    guard !digits.isEmpty, let parsed = UInt64(digits, radix: radix) else { return nil }
                    tokens.append(.number(Double(parsed)))
                    continue
                }
            }

            // Decimal number (including scientific notation like 1e6)
            if c.isNumber || (c == "." && i + 1 < chars.count && chars[i + 1].isNumber) {
                let start = i
                var seenDot = false
                while i < chars.count {
                    let ch = chars[i]
                    if ch.isNumber || ch == "_" {
                        i += 1
                    } else if ch == ".", !seenDot {
                        seenDot = true
                        i += 1
                    } else {
                        break
                    }
                }
                if i < chars.count, chars[i] == "e" || chars[i] == "E" {
                    let expStart = i
                    i += 1
                    if i < chars.count, chars[i] == "+" || chars[i] == "-" { i += 1 }
                    let digitsStart = i
                    while i < chars.count, chars[i].isNumber { i += 1 }
                    if i == digitsStart { i = expStart }
                }
                let numStr = String(chars[start..<i]).replacingOccurrences(of: "_", with: "")
                guard let num = Double(numStr) else { return nil }
                tokens.append(.number(num))
                continue
            }

            // Identifier (constant or function)
            if c.isLetter {
                let start = i
                while i < chars.count, chars[i].isLetter || chars[i].isNumber { i += 1 }
                let word = String(chars[start..<i]).lowercased()
                // Support "mod" as modulo operator
                if word == "mod" {
                    tokens.append(.percent)
                } else {
                    tokens.append(.ident(word))
                }
                continue
            }

            // Unknown character -> not a math expression
            return nil
        }
        return tokens
    }

    private struct Parser {
        let tokens: [Token]
        var pos = 0

        var isAtEnd: Bool { pos >= tokens.count }
        var current: Token? { isAtEnd ? nil : tokens[pos] }

        mutating func parseExpression() -> Double? {
            parseAdditive()
        }

        private mutating func parseAdditive() -> Double? {
            guard var lhs = parseMultiplicative() else { return nil }
            while let tok = current {
                switch tok {
                case .plus:
                    pos += 1
                    guard let rhs = parseMultiplicative() else { return nil }
                    lhs += rhs
                case .minus:
                    pos += 1
                    guard let rhs = parseMultiplicative() else { return nil }
                    lhs -= rhs
                default:
                    return lhs
                }
            }
            return lhs
        }

        private mutating func parseMultiplicative() -> Double? {
            guard var lhs = parseUnary() else { return nil }
            while let tok = current {
                switch tok {
                case .star:
                    pos += 1
                    guard let rhs = parseUnary() else { return nil }
                    lhs *= rhs
                case .slash:
                    pos += 1
                    guard let rhs = parseUnary(), rhs != 0 else { return nil }
                    lhs /= rhs
                case .percent:
                    // Infix `%` modulo applies ONLY when followed by a number, identifier, or `(` (NOT `+`/`-`!).
                    if pos + 1 < tokens.count, startsModuloOperand(tokens[pos + 1]) {
                        pos += 1
                        guard let rhs = parseUnary(), rhs != 0 else { return nil }
                        lhs = lhs.truncatingRemainder(dividingBy: rhs)
                    } else {
                        pos += 1
                        lhs /= 100.0
                    }
                default:
                    return lhs
                }
            }
            return lhs
        }

        private func startsModuloOperand(_ token: Token) -> Bool {
            switch token {
            case .number, .ident, .lparen: return true
            default: return false
            }
        }

        private mutating func parseUnary() -> Double? {
            if current == .plus {
                pos += 1
                return parseUnary()
            }
            if current == .minus {
                pos += 1
                guard let val = parseUnary() else { return nil }
                return -val
            }
            return parsePower()
        }

        private mutating func parsePower() -> Double? {
            guard let base = parsePostfix() else { return nil }
            if current == .caret {
                pos += 1
                guard let exp = parseUnary() else { return nil }
                return pow(base, exp)
            }
            return base
        }

        private mutating func parsePostfix() -> Double? {
            guard var val = parsePrimary() else { return nil }
            while current == .percent {
                // If followed by a number/ident/`(`, let multiplicative handle binary modulo (`10 % 3`).
                if pos + 1 < tokens.count, startsModuloOperand(tokens[pos + 1]) {
                    break
                }
                pos += 1
                val /= 100.0
            }
            return val
        }

        private mutating func parsePrimary() -> Double? {
            guard let tok = current else { return nil }
            switch tok {
            case let .number(val):
                pos += 1
                return val
            case .lparen:
                pos += 1
                guard let val = parseExpression(), current == .rparen else { return nil }
                pos += 1
                return val
            case let .ident(name):
                pos += 1
                if name == "pi" { return Double.pi }
                if name == "e" { return M_E }
                guard current == .lparen else { return nil }
                pos += 1
                guard let arg = parseExpression(), current == .rparen else { return nil }
                pos += 1
                switch name {
                case "sqrt": return arg >= 0 ? sqrt(arg) : nil
                case "abs": return abs(arg)
                case "sin": return sin(arg)
                case "cos": return cos(arg)
                case "tan": return tan(arg)
                case "log", "log10": return arg > 0 ? log10(arg) : nil
                case "ln": return arg > 0 ? log(arg) : nil
                case "round": return arg.rounded()
                case "floor": return floor(arg)
                case "ceil": return ceil(arg)
                default: return nil
                }
            default:
                return nil
            }
        }
    }
}
