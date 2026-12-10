import Foundation

enum KeywordKind: Equatable, Sendable {
    case plus
    case minus
    case mul
    case div
    case mod
    case convert     // в, in, to
    case of          // от, of
    case asPercentOf // как % от, as % of, в % от
    case sum         // sum, сумма, итого
    case avg         // avg, среднее
    case prev        // prev, пред
    case today       // today, сегодня
    case tomorrow    // tomorrow, завтра
    case yesterday   // yesterday, вчера
}

enum TokenKind: Equatable, Sendable {
    case number(Decimal)
    case date(CalendarDate)
    case invalidDate
    case currencySymbol(String) // $, €, £, ₽, ...
    case plus
    case minus
    case dashSeparator          // em-dash / en-dash (—, –) or spaced hyphen when acting as separator
    case mul
    case div
    case pow
    case percent
    case lparen
    case rparen
    case equals
    case keyword(KeywordKind)
    case multiplier(Decimal)    // k/к (attached), тыс, млн, млрд, ...
    case word(String)           // raw word (could be unit, currency, variable, or unknown prose)
}

struct Token: Equatable, Sendable {
    let kind: TokenKind
    let spaceBefore: Bool
    let spaceAfter: Bool
}

enum Lexer {
    /// Longer lines are pasted text, not calculations; the limits also keep recursion in parser and evaluator bounded.
    static let maxLineLength = 2_000
    static let maxTokens = 200

    static let reservedWords: Set<String> = [
        "plus", "minus", "times", "multiplied", "divided", "mod",
        "in", "to", "of", "as",
        "sum", "avg", "prev",
        "today", "tomorrow", "yesterday",
        "плюс", "минус", "умножить", "разделить", "делить",
        "в", "от", "как",
        "сумма", "итого", "среднее", "пред",
        "сегодня", "завтра", "вчера",
        "тыс", "тысяча", "тысячи", "тысяч",
        "млн", "миллион", "миллиона", "миллионов",
        "млрд", "миллиард", "миллиарда", "миллиардов",
        "thousand", "thousands", "million", "millions", "billion", "billions"
    ]

    static let abbreviationsWithOptionalDot: Set<String> = [
        "руб", "тыс", "млн", "млрд", "мин", "сек", "мес", "нед",
        "г", "гр", "кг", "мг", "мм", "см", "дм", "м", "км", "л", "мл", "ч", "дн"
    ]

    static let standaloneMultipliers: [String: Decimal] = [
        "тыс": 1_000,
        "тысяча": 1_000,
        "тысячи": 1_000,
        "тысяч": 1_000,
        "thousand": 1_000,
        "thousands": 1_000,
        "млн": 1_000_000,
        "миллион": 1_000_000,
        "миллиона": 1_000_000,
        "миллионов": 1_000_000,
        "million": 1_000_000,
        "millions": 1_000_000,
        "млрд": 1_000_000_000,
        "миллиард": 1_000_000_000,
        "миллиарда": 1_000_000_000,
        "миллиардов": 1_000_000_000,
        "billion": 1_000_000_000,
        "billions": 1_000_000_000
    ]

    static func isReservedVariableName(_ raw: String, rates: CurrencyRates) -> Bool {
        let lower = raw.lowercased()
        if reservedWords.contains(lower) { return true }
        if UnitRegistry.measureAliases[lower] != nil { return true }
        if UnitRegistry.currencyWordAliases[lower] != nil { return true }
        if UnitRegistry.resolveCurrency(raw: raw, rates: rates) != nil { return true }
        return false
    }

    /// Strips `//` comments, rejects `#` headings, and drops optional label before `:`.
    static func preprocessLine(_ rawLine: String) -> String? {
        var line = rawLine
        // Remove trailing \r if present
        if line.hasSuffix("\r") {
            line.removeLast()
        }

        // Strip `//` comment
        if let commentRange = line.range(of: "//") {
            line = String(line[..<commentRange.lowerBound])
        }

        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return nil }
        if trimmed.hasPrefix("#") { return nil }

        // Drop label before first `:`
        if let colonIndex = trimmed.firstIndex(of: ":") {
            // `15:30` is a time or a score, not a label: no result is better than `30`.
            let next = trimmed.index(after: colonIndex)
            if colonIndex > trimmed.startIndex, next < trimmed.endIndex,
               trimmed[trimmed.index(before: colonIndex)].isNumber, trimmed[next].isNumber {
                return nil
            }
            let afterColon = trimmed[trimmed.index(after: colonIndex)...].trimmingCharacters(in: .whitespaces)
            if afterColon.isEmpty { return nil }
            return afterColon
        }

        return trimmed
    }

    static func tokenize(_ input: String) -> [Token]? {
        guard input.utf16.count <= maxLineLength else { return nil }
        var chars = Array(input)
        // Sentence punctuation at the very end of a note: `1500 за продукты.`
        while let last = chars.last, ".,;…".contains(last) || last.isWhitespace {
            chars.removeLast()
        }
        let n = chars.count
        var i = 0
        var rawTokens: [(kind: TokenKind, start: Int, end: Int)] = []

        func isSpace(_ ch: Character) -> Bool {
            ch == " " || ch == "\t" || ch == "\u{00A0}" || ch == "\u{202F}"
        }

        func isDigit(_ ch: Character) -> Bool {
            ch >= "0" && ch <= "9"
        }

        func isWordStart(_ ch: Character) -> Bool {
            ch.isLetter || ch == "_" || ch == "°"
        }

        func isWordContinue(_ ch: Character) -> Bool {
            ch.isLetter || isDigit(ch) || ch == "_" || ch == "²" || ch == "³"
        }

        while i < n {
            if isSpace(chars[i]) {
                i += 1
                continue
            }

            let start = i
            let ch = chars[i]

            // Check ISO date YYYY-MM-DD
            if isDigit(ch), i + 9 < n,
               isDigit(chars[i + 1]), isDigit(chars[i + 2]), isDigit(chars[i + 3]),
               chars[i + 4] == "-",
               isDigit(chars[i + 5]), isDigit(chars[i + 6]),
               chars[i + 7] == "-",
               isDigit(chars[i + 8]), isDigit(chars[i + 9]),
               (i + 10 == n || (!isDigit(chars[i + 10]) && chars[i + 10] != "-")) {
                let s = String(chars[i..<(i + 10)])
                i += 10
                if let d = CalendarDate(isoString: s) {
                    rawTokens.append((.date(d), start, i))
                } else {
                    rawTokens.append((.invalidDate, start, i))
                }
                continue
            }

            // Check DMY date DD.MM.YYYY
            if isDigit(ch), i + 9 < n,
               isDigit(chars[i + 1]),
               chars[i + 2] == ".",
               isDigit(chars[i + 3]), isDigit(chars[i + 4]),
               chars[i + 5] == ".",
               isDigit(chars[i + 6]), isDigit(chars[i + 7]), isDigit(chars[i + 8]), isDigit(chars[i + 9]),
               (i + 10 == n || (!isDigit(chars[i + 10]) && chars[i + 10] != ".")) {
                let s = String(chars[i..<(i + 10)])
                i += 10
                if let d = CalendarDate(dmyString: s) {
                    rawTokens.append((.date(d), start, i))
                } else {
                    rawTokens.append((.invalidDate, start, i))
                }
                continue
            }

            // Check number (starts with digit, or `.` followed by digit)
            if isDigit(ch) || (ch == "." && i + 1 < n && isDigit(chars[i + 1])) {
                guard let (decimal, nextIdx) = scanNumber(chars: chars, from: i) else {
                    return nil
                }
                i = nextIdx
                rawTokens.append((.number(decimal), start, i))
                continue
            }

            // Arrow conversion `->` or `→`
            if ch == "-" && i + 1 < n && chars[i + 1] == ">" {
                i += 2
                rawTokens.append((.keyword(.convert), start, i))
                continue
            }
            if ch == "→" {
                i += 1
                rawTokens.append((.keyword(.convert), start, i))
                continue
            }

            // Currency symbols
            if let iso = UnitRegistry.currencySymbols[ch] {
                i += 1
                rawTokens.append((.currencySymbol(iso), start, i))
                continue
            }

            // Single-character operators and punctuation
            switch ch {
            case "+":
                i += 1
                rawTokens.append((.plus, start, i))
                continue
            case "-", "−":
                i += 1
                rawTokens.append((.minus, start, i))
                continue
            case "—", "–":
                i += 1
                rawTokens.append((.dashSeparator, start, i))
                continue
            case "*", "×", "·":
                i += 1
                rawTokens.append((.mul, start, i))
                continue
            case "/", "÷":
                i += 1
                rawTokens.append((.div, start, i))
                continue
            case "^":
                i += 1
                rawTokens.append((.pow, start, i))
                continue
            case "%":
                i += 1
                rawTokens.append((.percent, start, i))
                continue
            case "(":
                i += 1
                rawTokens.append((.lparen, start, i))
                continue
            case ")":
                i += 1
                rawTokens.append((.rparen, start, i))
                continue
            case "=":
                i += 1
                rawTokens.append((.equals, start, i))
                continue
            default:
                break
            }

            // Words (letters, Cyrillic/Latin, optional degree sign prefix `°C`)
            if isWordStart(ch) {
                i += 1
                while i < n && isWordContinue(chars[i]) {
                    i += 1
                }
                let word = String(chars[start..<i])
                // `1e5`, `5x3`: a word glued to a number and containing digits is not prose.
                // Dropping it as an unknown word would silently give a wrong number. `м2`, `m3` stay units.
                if start > 0, isDigit(chars[start - 1]), word.contains(where: isDigit),
                   UnitRegistry.resolveMeasureUnit(raw: word, attachedToPrev: true) == nil {
                    return nil
                }
                // Handle `кв.м`, `кв.км`
                if word.lowercased() == "кв", i + 1 < n, chars[i] == "." {
                    var j = i + 1
                    while j < n && isWordContinue(chars[j]) { j += 1 }
                    let second = String(chars[(i + 1)..<j]).lowercased()
                    if second == "м" || second == "км" || second == "см" || second == "мм" {
                        i = j
                        let mapped = second + "2"
                        rawTokens.append((.word(mapped), start, i))
                        continue
                    }
                }
                // Consume trailing abbreviation dot (e.g. `руб.`, `тыс.`, `млн.`)
                if i < n && chars[i] == "." && abbreviationsWithOptionalDot.contains(word.lowercased()) {
                    if i + 1 == n || !isDigit(chars[i + 1]) {
                        i += 1
                    }
                }
                rawTokens.append((.word(word), start, i))
                continue
            }

            // Unknown punctuation (e.g. `,`, `;`, `!`, `?`, quotes) -> invalid token
            return nil
        }

        // Convert rawTokens into Tokens with spaceBefore / spaceAfter info
        var tokens: [Token] = []
        tokens.reserveCapacity(rawTokens.count)
        for idx in 0..<rawTokens.count {
            let item = rawTokens[idx]
            let spaceBefore = item.start == 0 ? true : isSpace(chars[item.start - 1])
            let spaceAfter = item.end == n ? true : isSpace(chars[item.end])
            tokens.append(Token(kind: item.kind, spaceBefore: spaceBefore, spaceAfter: spaceAfter))
        }

        guard tokens.count <= maxTokens else { return nil }
        return coalesceTokens(tokens)
    }

    private static func scanNumber(chars: [Character], from start: Int) -> (Decimal, Int)? {
        let n = chars.count
        var i = start

        func isDigit(_ ch: Character) -> Bool { ch >= "0" && ch <= "9" }
        func isThousandsSpace(_ ch: Character) -> Bool { ch == " " || ch == "\u{00A0}" || ch == "\u{202F}" }

        // Check leading decimal like `.5`
        if chars[i] == "." {
            i += 1
            let fracStart = i
            while i < n && isDigit(chars[i]) { i += 1 }
            guard i > fracStart else { return nil }
            let s = "0." + String(chars[fracStart..<i])
            guard let dec = Decimal(string: s, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
            return (dec, i)
        }

        // Scan first digit group
        let firstGroupStart = i
        while i < n && isDigit(chars[i]) { i += 1 }
        let firstGroupLen = i - firstGroupStart

        // Check space-separated thousands: e.g. `1 200`, `1 200 000`, `1 200,50`
        // Only if first group has 1..3 digits and each following space-group has EXACTLY 3 digits.
        if firstGroupLen >= 1 && firstGroupLen <= 3 {
            var temp = i
            var digits = String(chars[firstGroupStart..<i])
            var foundSpaceGroup = false

            while temp < n && isThousandsSpace(chars[temp]) {
                // Ensure single space followed by exactly 3 digits
                let gStart = temp + 1
                if gStart + 2 < n && isDigit(chars[gStart]) && isDigit(chars[gStart + 1]) && isDigit(chars[gStart + 2]) {
                    let after3 = gStart + 3
                    if after3 == n || !isDigit(chars[after3]) {
                        // Also make sure we aren't eating into a date like `1 200.12.2026` (already impossible since 3 digits != 2)
                        digits += String(chars[gStart..<after3])
                        temp = after3
                        foundSpaceGroup = true
                        continue
                    }
                }
                break
            }

            if foundSpaceGroup {
                // Optional decimal part with `.` or `,`
                if temp + 1 < n && (chars[temp] == "," || chars[temp] == ".") && isDigit(chars[temp + 1]) {
                    let fracStart = temp + 1
                    var f = fracStart
                    while f < n && isDigit(chars[f]) { f += 1 }
                    // Reject another dot/comma right after fractional digits
                    if f < n && (chars[f] == "." || chars[f] == ",") {
                        return nil
                    }
                    let numStr = digits + "." + String(chars[fracStart..<f])
                    guard let dec = Decimal(string: numStr, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
                    return (dec, f)
                }
                guard let dec = Decimal(string: digits, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
                return (dec, temp)
            }
        }

        // Otherwise, scan contiguous sequence of digits, `.` and `,`
        var end = i
        while end < n {
            let c = chars[end]
            if isDigit(c) {
                end += 1
            } else if (c == "." || c == ",") && end + 1 < n && isDigit(chars[end + 1]) {
                end += 1
            } else {
                break
            }
        }

        let raw = String(chars[start..<end])
        guard let dec = parseNumericLiteral(raw) else { return nil }
        return (dec, end)
    }

    /// Parses a numeric string containing digits, `.` and `,` according to BRIEF rules:
    /// - Both `.` and `,` present: last one is decimal separator; the other is thousands separator.
    /// - Single `,` or single `.`: ALWAYS decimal separator (`1,200` = 1.2).
    /// - Multiple `,` (or multiple `.`): thousands separators (groups after first must be 3 digits).
    static func parseNumericLiteral(_ raw: String) -> Decimal? {
        let dotCount = raw.filter { $0 == "." }.count
        let commaCount = raw.filter { $0 == "," }.count

        if dotCount == 0 && commaCount == 0 {
            return Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX"))
        }

        if dotCount > 0 && commaCount > 0 {
            // Last separator is decimal separator
            guard let lastDot = raw.lastIndex(of: "."),
                  let lastComma = raw.lastIndex(of: ",") else { return nil }
            let decimalSep: Character = lastDot > lastComma ? "." : ","
            let thousandsSep: Character = decimalSep == "." ? "," : "."

            // Decimal separator must appear only once, after all thousands separators
            let decCount = decimalSep == "." ? dotCount : commaCount
            guard decCount == 1 else { return nil }

            let decIdx = raw.lastIndex(of: decimalSep)!
            let intPart = String(raw[..<decIdx])
            let fracPart = String(raw[raw.index(after: decIdx)...])
            guard !fracPart.isEmpty else { return nil }
            guard validateThousandsGroups(intPart, separator: thousandsSep) else { return nil }

            let cleaned = intPart.replacingOccurrences(of: String(thousandsSep), with: "") + "." + fracPart
            return Decimal(string: cleaned, locale: Locale(identifier: "en_US_POSIX"))
        }

        // Only commas
        if commaCount == 1 {
            let cleaned = raw.replacingOccurrences(of: ",", with: ".")
            return Decimal(string: cleaned, locale: Locale(identifier: "en_US_POSIX"))
        }
        if commaCount > 1 {
            guard validateThousandsGroups(raw, separator: ",") else { return nil }
            let cleaned = raw.replacingOccurrences(of: ",", with: "")
            return Decimal(string: cleaned, locale: Locale(identifier: "en_US_POSIX"))
        }

        // Only dots
        if dotCount == 1 {
            return Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX"))
        }
        if dotCount > 1 {
            guard validateThousandsGroups(raw, separator: ".") else { return nil }
            let cleaned = raw.replacingOccurrences(of: ".", with: "")
            return Decimal(string: cleaned, locale: Locale(identifier: "en_US_POSIX"))
        }

        return nil
    }

    private static func validateThousandsGroups(_ str: String, separator: Character) -> Bool {
        let groups = str.split(separator: separator, omittingEmptySubsequences: false)
        guard groups.count >= 2 else { return false }
        guard groups[0].count >= 1 && groups[0].count <= 3 else { return false }
        for g in groups.dropFirst() {
            guard g.count == 3 else { return false }
        }
        return true
    }

    /// Coalesces multi-word operators (`умножить на`, `разделить на`, `divided by`, `как % от`, `as % of`, etc.)
    /// and classifies keywords and multiplier suffixes.
    private static func coalesceTokens(_ tokens: [Token]) -> [Token] {
        var result: [Token] = []
        var i = 0
        let count = tokens.count

        func wordLower(at idx: Int) -> String? {
            guard idx < count else { return nil }
            if case .word(let w) = tokens[idx].kind { return w.lowercased() }
            return nil
        }

        while i < count {
            let tok = tokens[i]

            if case .word(let raw) = tok.kind {
                let lower = raw.lowercased()

                // Multi-word: `как % от`, `as % of`, `в % от`
                if (lower == "как" || lower == "as" || lower == "в"),
                   i + 2 < count,
                   tokens[i + 1].kind == .percent,
                   let third = wordLower(at: i + 2),
                   (third == "от" || third == "of") {
                    result.append(Token(
                        kind: .keyword(.asPercentOf),
                        spaceBefore: tok.spaceBefore,
                        spaceAfter: tokens[i + 2].spaceAfter
                    ))
                    i += 3
                    continue
                }

                // Multi-word: `умножить на`, `multiplied by`
                if lower == "умножить", wordLower(at: i + 1) == "на" {
                    result.append(Token(kind: .keyword(.mul), spaceBefore: tok.spaceBefore, spaceAfter: tokens[i + 1].spaceAfter))
                    i += 2
                    continue
                }
                if lower == "multiplied", wordLower(at: i + 1) == "by" {
                    result.append(Token(kind: .keyword(.mul), spaceBefore: tok.spaceBefore, spaceAfter: tokens[i + 1].spaceAfter))
                    i += 2
                    continue
                }

                // Multi-word: `разделить на`, `делить на`, `divided by`
                if (lower == "разделить" || lower == "делить"), wordLower(at: i + 1) == "на" {
                    result.append(Token(kind: .keyword(.div), spaceBefore: tok.spaceBefore, spaceAfter: tokens[i + 1].spaceAfter))
                    i += 2
                    continue
                }
                if lower == "divided", wordLower(at: i + 1) == "by" {
                    result.append(Token(kind: .keyword(.div), spaceBefore: tok.spaceBefore, spaceAfter: tokens[i + 1].spaceAfter))
                    i += 2
                    continue
                }

                // Multi-word units: `fl oz`, `кв м`, `кв км`, `фунт(а/ов) стерлингов`, `морская миля`
                if lower == "fl", wordLower(at: i + 1) == "oz" {
                    result.append(Token(kind: .word("floz"), spaceBefore: tok.spaceBefore, spaceAfter: tokens[i + 1].spaceAfter))
                    i += 2
                    continue
                }
                if lower == "кв", let nextW = wordLower(at: i + 1),
                   (nextW == "м" || nextW == "км" || nextW == "см" || nextW == "мм") {
                    result.append(Token(kind: .word(nextW + "2"), spaceBefore: tok.spaceBefore, spaceAfter: tokens[i + 1].spaceAfter))
                    i += 2
                    continue
                }
                if (lower == "фунт" || lower == "фунта" || lower == "фунтов" || lower == "фунты"),
                   wordLower(at: i + 1) == "стерлингов" {
                    result.append(Token(kind: .word("GBP"), spaceBefore: tok.spaceBefore, spaceAfter: tokens[i + 1].spaceAfter))
                    i += 2
                    continue
                }

                // Attached `k`/`к` multiplier (e.g. `10к`, `2k`, `1.5K`)
                if !tok.spaceBefore, (lower == "k" || lower == "к") {
                    if let prev = result.last, case .number = prev.kind {
                        result.append(Token(kind: .multiplier(1_000), spaceBefore: tok.spaceBefore, spaceAfter: tok.spaceAfter))
                        i += 1
                        continue
                    }
                }

                // Standalone lowercase `k` multiplier after a number (`2 k`)
                if raw == "k", let prev = result.last, case .number = prev.kind {
                    result.append(Token(kind: .multiplier(1_000), spaceBefore: tok.spaceBefore, spaceAfter: tok.spaceAfter))
                    i += 1
                    continue
                }

                // Standalone multipliers (`тыс`, `млн`, `млрд`, `million`, ...)
                if let mult = standaloneMultipliers[lower] {
                    result.append(Token(kind: .multiplier(mult), spaceBefore: tok.spaceBefore, spaceAfter: tok.spaceAfter))
                    i += 1
                    continue
                }

                // Single-word keywords
                if let kw = singleWordKeyword(lower) {
                    result.append(Token(kind: .keyword(kw), spaceBefore: tok.spaceBefore, spaceAfter: tok.spaceAfter))
                    i += 1
                    continue
                }
            }

            result.append(tok)
            i += 1
        }

        return result
    }

    private static func singleWordKeyword(_ lower: String) -> KeywordKind? {
        switch lower {
        case "plus", "плюс": return .plus
        case "minus", "минус": return .minus
        case "times", "умножить": return .mul
        case "mod": return .mod
        case "в", "in", "to": return .convert
        case "от", "of": return .of
        case "sum", "сумма", "итого": return .sum
        case "avg", "среднее": return .avg
        case "prev", "пред": return .prev
        case "today", "сегодня": return .today
        case "tomorrow", "завтра": return .tomorrow
        case "yesterday", "вчера": return .yesterday
        default: return nil
        }
    }
}
