import Foundation

public enum DecimalMath {
    public static func add(_ a: Decimal, _ b: Decimal) -> Decimal? {
        var lhs = a
        var rhs = b
        var result = Decimal()
        let error = NSDecimalAdd(&result, &lhs, &rhs, .plain)
        guard isAcceptable(error, result) else { return nil }
        return result
    }

    public static func subtract(_ a: Decimal, _ b: Decimal) -> Decimal? {
        var lhs = a
        var rhs = b
        var result = Decimal()
        let error = NSDecimalSubtract(&result, &lhs, &rhs, .plain)
        guard isAcceptable(error, result) else { return nil }
        return result
    }

    public static func multiply(_ a: Decimal, _ b: Decimal) -> Decimal? {
        var lhs = a
        var rhs = b
        var result = Decimal()
        let error = NSDecimalMultiply(&result, &lhs, &rhs, .plain)
        guard isAcceptable(error, result) else { return nil }
        return result
    }

    public static func divide(_ a: Decimal, _ b: Decimal) -> Decimal? {
        if b == 0 { return nil }
        var lhs = a
        var rhs = b
        var result = Decimal()
        let error = NSDecimalDivide(&result, &lhs, &rhs, .plain)
        guard isAcceptable(error, result) else { return nil }
        return result
    }

    public static func modulo(_ a: Decimal, _ b: Decimal) -> Decimal? {
        if b == 0 { return nil }
        guard let quotient = divide(a, b) else { return nil }
        let truncated = truncate(quotient)
        guard let product = multiply(truncated, b) else { return nil }
        return subtract(a, product)
    }

    public static func negate(_ a: Decimal) -> Decimal {
        if a == 0 { return 0 }
        return -a
    }

    public static func truncate(_ a: Decimal) -> Decimal {
        var input = a
        var result = Decimal()
        let mode: NSDecimalNumber.RoundingMode = a < 0 ? .up : .down
        NSDecimalRound(&result, &input, 0, mode)
        return result
    }

    public static func isExactInteger(_ a: Decimal) -> Bool {
        guard !a.isNaN && !a.isInfinite else { return false }
        return truncate(a) == a
    }

    public static func exactInt(_ a: Decimal) -> Int? {
        guard isExactInteger(a) else { return nil }
        let maxInt = Decimal(Int.max)
        let minInt = Decimal(Int.min)
        guard a <= maxInt && a >= minInt else { return nil }
        return NSDecimalNumber(decimal: a).intValue
    }

    public static func power(_ base: Decimal, _ exponent: Decimal) -> Decimal? {
        guard !base.isNaN && !base.isInfinite && !exponent.isNaN && !exponent.isInfinite else {
            return nil
        }

        if exponent == 0 {
            return 1
        }

        if let intExp = exactInt(exponent), abs(intExp) <= 10_000 {
            if base == 0 {
                return intExp > 0 ? 0 : nil
            }
            let positiveExp = abs(intExp)
            guard let powered = integerPower(base, positiveExp) else {
                return nil
            }
            if intExp < 0 {
                return divide(1, powered)
            }
            return powered
        }

        // Fractional or very large exponent: fall back to Double as permitted by specification.
        let dBase = NSDecimalNumber(decimal: base).doubleValue
        let dExp = NSDecimalNumber(decimal: exponent).doubleValue
        guard dBase.isFinite && dExp.isFinite else { return nil }
        let dRes = Foundation.pow(dBase, dExp)
        guard dRes.isFinite && !dRes.isNaN else { return nil }
        let formatted = String(format: "%.15g", locale: Locale(identifier: "en_US_POSIX"), dRes)
        guard let dec = Decimal(string: formatted, locale: Locale(identifier: "en_US_POSIX")),
              !dec.isNaN && !dec.isInfinite else {
            return nil
        }
        return dec
    }

    private static func integerPower(_ base: Decimal, _ exp: Int) -> Decimal? {
        var result: Decimal = 1
        var factor = base
        var n = exp
        while n > 0 {
            if (n & 1) == 1 {
                guard let next = multiply(result, factor) else { return nil }
                result = next
            }
            n >>= 1
            if n > 0 {
                guard let nextFactor = multiply(factor, factor) else { return nil }
                factor = nextFactor
            }
        }
        return result
    }

    /// Rounds half away from zero to `scale` decimal places.
    public static func roundHalfAwayFromZero(_ value: Decimal, scale: Int) -> Decimal {
        var input = value
        var result = Decimal()
        NSDecimalRound(&result, &input, scale, .plain)
        if result == 0 {
            return 0
        }
        return result
    }

    /// Formats a Decimal with a dot decimal separator, no thousands separators,
    /// rounded half-away-from-zero to `maxFractionDigits`, with trailing zeros removed.
    public static func formatPlain(_ value: Decimal, maxFractionDigits: Int) -> String {
        let rounded = roundHalfAwayFromZero(value, scale: maxFractionDigits)
        if rounded == 0 {
            return "0"
        }
        var mutable = rounded
        var str = NSDecimalString(&mutable, Locale(identifier: "en_US_POSIX"))

        // Guard against scientific notation if NSDecimalString ever emits it.
        if str.contains("e") || str.contains("E") {
            str = expandScientificNotation(str)
        }

        if str.contains(".") {
            while str.last == "0" {
                str.removeLast()
            }
            if str.last == "." {
                str.removeLast()
            }
        }
        if str == "-0" || str.isEmpty {
            return "0"
        }
        return str
    }

    /// Formats a Decimal for Russian display (spaces in thousands, comma decimal separator)
    /// or clipboard (no spaces in thousands, comma decimal separator).
    public static func formatRussian(
        _ value: Decimal,
        maxFractionDigits: Int,
        withThousandsSeparator: Bool
    ) -> String {
        let plain = formatPlain(value, maxFractionDigits: maxFractionDigits)
        let isNegative = plain.hasPrefix("-")
        let unsigned = isNegative ? String(plain.dropFirst()) : plain
        let parts = unsigned.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        let intPart = String(parts[0])
        let fracPart = parts.count > 1 ? String(parts[1]) : nil

        let groupedInt: String
        if withThousandsSeparator && intPart.count > 3 {
            var chars: [Character] = []
            chars.reserveCapacity(intPart.count + intPart.count / 3)
            let digits = Array(intPart)
            for (idx, ch) in digits.enumerated() {
                let remaining = digits.count - idx
                if idx > 0 && remaining % 3 == 0 {
                    chars.append("\u{00A0}")
                }
                chars.append(ch)
            }
            groupedInt = String(chars)
        } else {
            groupedInt = intPart
        }

        let prefix = isNegative ? "-" : ""
        if let fracPart, !fracPart.isEmpty {
            return "\(prefix)\(groupedInt),\(fracPart)"
        }
        return "\(prefix)\(groupedInt)"
    }

    private static func expandScientificNotation(_ str: String) -> String {
        let isNegative = str.hasPrefix("-")
        let body = isNegative ? String(str.dropFirst()) : str
        let parts = body.lowercased().split(separator: "e", maxSplits: 1)
        guard parts.count == 2, let exp = Int(parts[1]) else { return str }
        let mantissaParts = parts[0].split(separator: ".", maxSplits: 1)
        let intDigits = String(mantissaParts[0])
        let fracDigits = mantissaParts.count > 1 ? String(mantissaParts[1]) : ""
        let allDigits = intDigits + fracDigits
        let decimalPos = intDigits.count + exp

        let result: String
        if decimalPos <= 0 {
            result = "0." + String(repeating: "0", count: -decimalPos) + allDigits
        } else if decimalPos >= allDigits.count {
            result = allDigits + String(repeating: "0", count: decimalPos - allDigits.count)
        } else {
            let idx = allDigits.index(allDigits.startIndex, offsetBy: decimalPos)
            result = String(allDigits[..<idx]) + "." + String(allDigits[idx...])
        }
        return isNegative ? "-" + result : result
    }

    private static func isAcceptable(_ error: NSDecimalNumber.CalculationError, _ result: Decimal) -> Bool {
        switch error {
        case .noError, .lossOfPrecision:
            return !result.isNaN && !result.isInfinite
        case .underflow:
            return !result.isNaN && !result.isInfinite
        case .overflow, .divideByZero:
            return false
        @unknown default:
            return false
        }
    }
}
