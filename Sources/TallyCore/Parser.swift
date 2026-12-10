import Foundation

indirect enum Expr: Equatable, Sendable {
    case number(Decimal)
    case date(CalendarDate)
    case invalidDate
    case today
    case tomorrow
    case yesterday
    case prev
    case sum
    case avg
    case variable(String)
    case attachUnit(Expr, UnitKind)
    case compound([Expr])
    case unaryPlus(Expr)
    case unaryMinus(Expr)
    case binary(BinaryOp, Expr, Expr)
    case percentOf(Expr, Expr)
    case asPercentOf(Expr, Expr)
    case convert(Expr, UnitKind)
}

enum BinaryOp: Equatable, Sendable {
    case add, sub, mul, div, mod, pow
}

struct ParsedLine: Equatable, Sendable {
    let assignmentName: String?
    let expression: Expr
    let usesAggregate: Bool
}

struct Parser {
    private let tokens: [Token]
    private var index: Int = 0
    private let definedVariables: Set<String>
    private let rates: CurrencyRates
    private var usesAggregate: Bool = false
    private var depth: Int = 0
    private static let maxDepth = 32

    static func parse(
        tokens: [Token],
        definedVariables: Set<String>,
        rates: CurrencyRates
    ) -> ParsedLine? {
        guard !tokens.isEmpty else { return nil }

        // Check assignment: `<single word> = <rhs>`
        if let eqIdx = tokens.firstIndex(where: { $0.kind == .equals }) {
            guard eqIdx == 1, tokens.count >= 3 else { return nil }
            guard case .word(let varName) = tokens[0].kind else { return nil }
            guard isValidVariableIdentifier(varName),
                  !Lexer.isReservedVariableName(varName, rates: rates) else {
                return nil
            }
            let rhsTokens = Array(tokens[(eqIdx + 1)...])
            // Reject additional `=` in RHS
            if rhsTokens.contains(where: { $0.kind == .equals }) { return nil }
            guard let stripped = stripOuterUnknownWords(rhsTokens, definedVariables: definedVariables, rates: rates) else {
                return nil
            }
            var parser = Parser(tokens: stripped, definedVariables: definedVariables, rates: rates)
            guard let expr = parser.parseExpression(), parser.isAtEnd else { return nil }
            return ParsedLine(assignmentName: varName.lowercased(), expression: expr, usesAggregate: parser.usesAggregate)
        }

        guard let stripped = stripOuterUnknownWords(tokens, definedVariables: definedVariables, rates: rates) else {
            return nil
        }
        var parser = Parser(tokens: stripped, definedVariables: definedVariables, rates: rates)
        guard let expr = parser.parseExpression(), parser.isAtEnd else { return nil }
        return ParsedLine(assignmentName: nil, expression: expr, usesAggregate: parser.usesAggregate)
    }

    private static func isValidVariableIdentifier(_ name: String) -> Bool {
        guard let first = name.first, first.isLetter else { return false }
        return name.allSatisfy { $0.isLetter || ($0 >= "0" && $0 <= "9") || $0 == "_" }
    }

    /// Classifies whether a token is an unknown prose word (not a unit, currency, defined variable, or keyword).
    private static func isUnknownWord(
        _ token: Token,
        definedVariables: Set<String>,
        rates: CurrencyRates
    ) -> Bool {
        guard case .word(let raw) = token.kind else { return false }
        if definedVariables.contains(raw.lowercased()) { return false }
        if UnitRegistry.resolveMeasureUnit(raw: raw, attachedToPrev: !token.spaceBefore) != nil { return false }
        if UnitRegistry.resolveCurrency(raw: raw, rates: rates) != nil { return false }
        return true
    }

    private static func canStartExpression(
        _ token: Token,
        definedVariables: Set<String>
    ) -> Bool {
        switch token.kind {
        case .number, .date, .invalidDate, .currencySymbol, .lparen:
            return true
        case .keyword(let kw):
            switch kw {
            case .today, .tomorrow, .yesterday, .prev, .sum, .avg:
                return true
            default:
                return false
            }
        case .word(let raw):
            return definedVariables.contains(raw.lowercased())
        case .minus:
            // Attached unary minus like `такси -350` (not spaced dash separator)
            return !token.spaceAfter
        default:
            return false
        }
    }

    /// Strips leading and trailing unknown words (and dash-with-spaces separator after leading prose),
    /// while preserving unknown words in the middle of an expression so they cause parse failure.
    private static func stripOuterUnknownWords(
        _ tokens: [Token],
        definedVariables: Set<String>,
        rates: CurrencyRates
    ) -> [Token]? {
        var slice = tokens

        // 1. Check for leading prose followed by a dash separator (` - `, ` — `, ` – `)
        // Example: `такси - 350`, `такси в аэропорт - 350 руб`
        if let first = slice.first, isUnknownWord(first, definedVariables: definedVariables, rates: rates) {
            if let dashIdx = slice.firstIndex(where: { tok in
                switch tok.kind {
                case .dashSeparator:
                    return true
                case .minus:
                    return tok.spaceBefore && tok.spaceAfter
                default:
                    return false
                }
            }) {
                // Prefix before dash must contain ONLY prose/words/prepositions — no numbers, dates,
                // parens, operators, currency symbols, defined variables, or value keywords.
                let prefix = slice[..<dashIdx]
                let prefixIsPureProse = !prefix.isEmpty && prefix.allSatisfy { tok in
                    if isUnknownWord(tok, definedVariables: definedVariables, rates: rates) { return true }
                    // Allow prepositions like `в`, `от` inside leading prose before ` - `
                    if case .keyword(let kw) = tok.kind, (kw == .convert || kw == .of) { return true }
                    return false
                }
                if prefixIsPureProse, dashIdx + 1 < slice.count {
                    slice = Array(slice[(dashIdx + 1)...])
                }
            }
        }

        // 2. Strip consecutive leading unknown words if immediately followed by a valid expression start.
        var leadCount = 0
        while leadCount < slice.count && isUnknownWord(slice[leadCount], definedVariables: definedVariables, rates: rates) {
            leadCount += 1
        }
        if leadCount > 0 {
            if leadCount == slice.count {
                // Entire line is unknown words
                return nil
            }
            let nextTok = slice[leadCount]
            if canStartExpression(nextTok, definedVariables: definedVariables) {
                slice = Array(slice[leadCount...])
            } else {
                // e.g. `цена * 2` when `цена` is undefined -> do NOT strip, let parse fail
                return nil
            }
        }

        // 3. Strip trailing unknown words (and prepositions `в`/`от` sandwiched inside trailing prose).
        while !slice.isEmpty {
            let last = slice[slice.count - 1]
            if isUnknownWord(last, definedVariables: definedVariables, rates: rates) {
                slice.removeLast()
                // Also drop preposition `в`/`от` ONLY if it was preceded by another unknown word
                // (so `"1500 на обед в кафе"` strips cleanly, while `"100 USD в XYZ"` keeps `в` and fails!).
                while slice.count >= 2 {
                    let tail = slice[slice.count - 1]
                    let beforeTail = slice[slice.count - 2]
                    if case .keyword(let kw) = tail.kind,
                       (kw == .convert || kw == .of),
                       isUnknownWord(beforeTail, definedVariables: definedVariables, rates: rates) {
                        slice.removeLast()
                    } else {
                        break
                    }
                }
            } else {
                break
            }
        }

        return slice.isEmpty ? nil : slice
    }

    // MARK: - Recursive Descent

    private var isAtEnd: Bool { index >= tokens.count }

    private var current: Token? { index < tokens.count ? tokens[index] : nil }

    private mutating func advance() -> Token {
        let tok = tokens[index]
        index += 1
        return tok
    }

    private mutating func parseExpression() -> Expr? {
        parseAsPercentOf()
    }

    // conversion ( (как % от | as % of) conversion )?
    private mutating func parseAsPercentOf() -> Expr? {
        guard let lhs = parseConversion() else { return nil }
        if let tok = current, tok.kind == .keyword(.asPercentOf) {
            _ = advance()
            guard let rhs = parseConversion() else { return nil }
            return .asPercentOf(lhs, rhs)
        }
        return lhs
    }

    // additive ( (в | in | to) targetUnit )*
    private mutating func parseConversion() -> Expr? {
        guard var expr = parseAdditive() else { return nil }
        while let tok = current, tok.kind == .keyword(.convert) {
            _ = advance()
            guard let target = parseTargetUnit() else { return nil }
            expr = .convert(expr, target)
        }
        return expr
    }

    private mutating func parseTargetUnit() -> UnitKind? {
        guard let tok = current else { return nil }
        switch tok.kind {
        case .currencySymbol(let code):
            _ = advance()
            return .currency(code)
        case .word(let raw):
            if let unit = UnitRegistry.resolveMeasureUnit(raw: raw, attachedToPrev: !tok.spaceBefore) {
                _ = advance()
                return .measure(unit)
            }
            if let code = UnitRegistry.resolveCurrency(raw: raw, rates: rates) {
                _ = advance()
                return .currency(code)
            }
            return nil
        default:
            return nil
        }
    }

    // multiplicative ( (+ | -) multiplicative )*
    private mutating func parseAdditive() -> Expr? {
        guard var lhs = parseMultiplicative() else { return nil }
        while let tok = current {
            switch tok.kind {
            case .plus, .keyword(.plus):
                _ = advance()
                guard let rhs = parseMultiplicative() else { return nil }
                lhs = .binary(.add, lhs, rhs)
            case .minus, .keyword(.minus):
                _ = advance()
                guard let rhs = parseMultiplicative() else { return nil }
                lhs = .binary(.sub, lhs, rhs)
            default:
                return lhs
            }
        }
        return lhs
    }

    // percentOf ( (* | / | mod) percentOf )*
    private mutating func parseMultiplicative() -> Expr? {
        guard var lhs = parsePercentOf() else { return nil }
        while let tok = current {
            switch tok.kind {
            case .mul, .keyword(.mul):
                _ = advance()
                guard let rhs = parsePercentOf() else { return nil }
                lhs = .binary(.mul, lhs, rhs)
            case .div, .keyword(.div):
                _ = advance()
                guard let rhs = parsePercentOf() else { return nil }
                lhs = .binary(.div, lhs, rhs)
            case .keyword(.mod):
                _ = advance()
                guard let rhs = parsePercentOf() else { return nil }
                lhs = .binary(.mod, lhs, rhs)
            default:
                return lhs
            }
        }
        return lhs
    }

    // unary ( (от | of) unary )?
    private mutating func parsePercentOf() -> Expr? {
        guard let lhs = parseUnary() else { return nil }
        if let tok = current, tok.kind == .keyword(.of) {
            _ = advance()
            guard let rhs = parseUnary() else { return nil }
            return .percentOf(lhs, rhs)
        }
        return lhs
    }

    // (+ | -) unary | power
    private mutating func parseUnary() -> Expr? {
        // Every nested level (parentheses, signs, powers) passes through here.
        depth += 1
        defer { depth -= 1 }
        guard depth <= Self.maxDepth, let tok = current else { return nil }
        switch tok.kind {
        case .plus:
            _ = advance()
            guard let inner = parseUnary() else { return nil }
            return .unaryPlus(inner)
        case .minus:
            _ = advance()
            guard let inner = parseUnary() else { return nil }
            return .unaryMinus(inner)
        default:
            return parsePower()
        }
    }

    // compound ('^' unary)?  (right-associative; `-2^2` = `-(2^2)`)
    private mutating func parsePower() -> Expr? {
        guard let base = parseCompound() else { return nil }
        if let tok = current, tok.kind == .pow {
            _ = advance()
            guard let exponent = parseUnary() else { return nil }
            return .binary(.pow, base, exponent)
        }
        return base
    }

    // Handles compound physical quantities like `3 ч 20 мин`, `1 кг 500 г`, `5 ft 10 inch`.
    private mutating func parseCompound() -> Expr? {
        guard let first = parsePostfix() else { return nil }
        guard case .attachUnit(_, .measure(let firstUnit)) = first,
              firstUnit.dimension != .temperature else {
            return first
        }

        var parts: [Expr] = [first]
        var lastUnit = firstUnit

        while let nextTok = current, case .number = nextTok.kind {
            let savedIndex = index
            if let nextExpr = parsePostfix(),
               case .attachUnit(_, .measure(let nextUnit)) = nextExpr,
               nextUnit.dimension == lastUnit.dimension,
               nextUnit.toBaseFactor < lastUnit.toBaseFactor {
                parts.append(nextExpr)
                lastUnit = nextUnit
            } else {
                index = savedIndex
                break
            }
        }

        return parts.count == 1 ? first : .compound(parts)
    }

    // atom multiplier? unit?
    private mutating func parsePostfix() -> Expr? {
        guard var expr = parseAtom() else { return nil }

        // Optional multiplier suffix (`10к`, `3 млн`, `2 тыс`)
        while let tok = current, case .multiplier(let factor) = tok.kind {
            _ = advance()
            expr = .binary(.mul, expr, .number(factor))
        }

        // Optional postfix unit / currency / `%`
        if let tok = current {
            switch tok.kind {
            case .percent:
                _ = advance()
                expr = .attachUnit(expr, .percent)
            case .currencySymbol(let code):
                _ = advance()
                expr = .attachUnit(expr, .currency(code))
            case .word(let raw):
                // Do not steal a defined variable name as a unit
                if !definedVariables.contains(raw.lowercased()) {
                    if let unit = UnitRegistry.resolveMeasureUnit(raw: raw, attachedToPrev: !tok.spaceBefore) {
                        _ = advance()
                        expr = .attachUnit(expr, .measure(unit))
                    } else if let code = UnitRegistry.resolveCurrency(raw: raw, rates: rates) {
                        _ = advance()
                        expr = .attachUnit(expr, .currency(code))
                    }
                }
            default:
                break
            }
        }

        return expr
    }

    private mutating func parseAtom() -> Expr? {
        guard let tok = current else { return nil }

        switch tok.kind {
        case .number(let dec):
            _ = advance()
            return .number(dec)

        case .date(let d):
            _ = advance()
            return .date(d)

        case .invalidDate:
            _ = advance()
            return .invalidDate

        case .currencySymbol(let code):
            _ = advance()
            // Prefix currency symbol: `$100`, `$10k`, `$3 млн`, `$(10 + 20)`, `$prev`
            guard var inner = parseAtomWithoutCurrencyPrefix() else { return nil }
            while let multTok = current, case .multiplier(let factor) = multTok.kind {
                _ = advance()
                inner = .binary(.mul, inner, .number(factor))
            }
            return .attachUnit(inner, .currency(code))

        case .lparen:
            _ = advance()
            guard let inner = parseExpression() else { return nil }
            guard let closing = current, closing.kind == .rparen else { return nil }
            _ = advance()
            return inner

        case .keyword(let kw):
            switch kw {
            case .today:
                _ = advance()
                return .today
            case .tomorrow:
                _ = advance()
                return .tomorrow
            case .yesterday:
                _ = advance()
                return .yesterday
            case .prev:
                _ = advance()
                return .prev
            case .sum:
                _ = advance()
                usesAggregate = true
                return .sum
            case .avg:
                _ = advance()
                usesAggregate = true
                return .avg
            default:
                return nil
            }

        case .word(let raw):
            let lower = raw.lowercased()
            if definedVariables.contains(lower) {
                _ = advance()
                return .variable(lower)
            }
            return nil

        default:
            return nil
        }
    }

    private mutating func parseAtomWithoutCurrencyPrefix() -> Expr? {
        guard let tok = current else { return nil }
        if case .currencySymbol = tok.kind { return nil }
        return parseAtom()
    }
}
