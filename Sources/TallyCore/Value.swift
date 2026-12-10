import Foundation

public enum TallyValue: Equatable, Sendable {
    case quantity(Decimal, UnitKind)
    case date(CalendarDate)

    public var cliString: String {
        switch self {
        case .date(let d):
            return d.isoString
        case .quantity(let amount, let unit):
            let maxDigits = unit.isCurrency ? 2 : 6
            let numStr = DecimalMath.formatPlain(amount, maxFractionDigits: maxDigits)
            if let code = unit.code {
                return "\(numStr) \(code)"
            }
            return numStr
        }
    }

    public var displayString: String {
        switch self {
        case .date(let d):
            return d.russianString
        case .quantity(let amount, let unit):
            let maxDigits = unit.isCurrency ? 2 : 6
            let numStr = DecimalMath.formatRussian(amount, maxFractionDigits: maxDigits, withThousandsSeparator: true)
            if let code = unit.code {
                return "\(numStr) \(code)"
            }
            return numStr
        }
    }

    /// String placed on the clipboard when the user clicks a result:
    /// number without thousands separators (Russian comma), or date `DD.MM.YYYY`.
    public var clipboardString: String {
        switch self {
        case .date(let d):
            return d.russianString
        case .quantity(let amount, let unit):
            let maxDigits = unit.isCurrency ? 2 : 6
            return DecimalMath.formatRussian(amount, maxFractionDigits: maxDigits, withThousandsSeparator: false)
        }
    }
}
