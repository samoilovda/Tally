import Foundation

public struct CurrencyRates: Equatable, Sendable {
    public let base: String
    public let date: String?
    /// Units of currency per 1 `base` (normally USD).
    public let rates: [String: Decimal]

    public init(base: String = "USD", date: String? = nil, rates: [String: Decimal]) {
        self.base = base.uppercased()
        self.date = date
        var normalized: [String: Decimal] = [:]
        for (k, v) in rates where v > 0 && !v.isNaN && !v.isInfinite {
            normalized[k.uppercased()] = v
        }
        if normalized[self.base] == nil {
            normalized[self.base] = 1
        }
        self.rates = normalized
    }

    public static let empty = CurrencyRates(base: "USD", date: nil, rates: [:])

    /// Parses either `acceptance/rates.json` format (`{"base":"USD","date":"...","rates":{...}}`)
    /// or `open.er-api.com/v6/latest/USD` format (`{"result":"success","base_code":"USD","time_last_update_utc":"...","rates":{...}}`).
    public static func decode(from data: Data) throws -> CurrencyRates {
        let obj = try JSONSerialization.jsonObject(with: data, options: [])
        guard let dict = obj as? [String: Any] else {
            throw NSError(domain: "TallyCore.CurrencyRates", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid JSON root"])
        }
        if let result = dict["result"] as? String, result != "success" {
            throw NSError(domain: "TallyCore.CurrencyRates", code: 2, userInfo: [NSLocalizedDescriptionKey: "API result is not success"])
        }
        let base = (dict["base"] as? String) ?? (dict["base_code"] as? String) ?? "USD"
        let date = (dict["date"] as? String) ?? (dict["time_last_update_utc"] as? String)
        guard let rawRates = dict["rates"] as? [String: Any], !rawRates.isEmpty else {
            throw NSError(domain: "TallyCore.CurrencyRates", code: 3, userInfo: [NSLocalizedDescriptionKey: "Missing rates dictionary"])
        }

        var parsed: [String: Decimal] = [:]
        for (code, rawValue) in rawRates {
            guard code.count >= 2 && code.count <= 6 else { continue }
            let decimalValue: Decimal?
            if let num = rawValue as? NSNumber {
                // Convert via string to avoid binary float artifacts when possible.
                decimalValue = Decimal(string: num.stringValue, locale: Locale(identifier: "en_US_POSIX"))
            } else if let str = rawValue as? String {
                decimalValue = Decimal(string: str, locale: Locale(identifier: "en_US_POSIX"))
            } else {
                decimalValue = nil
            }
            if let d = decimalValue, d > 0 && !d.isNaN && !d.isInfinite {
                parsed[code.uppercased()] = d
            }
        }
        guard !parsed.isEmpty else {
            throw NSError(domain: "TallyCore.CurrencyRates", code: 4, userInfo: [NSLocalizedDescriptionKey: "No valid rates found"])
        }
        return CurrencyRates(base: base, date: date, rates: parsed)
    }

    public func rate(for code: String) -> Decimal? {
        rates[code.uppercased()]
    }

    public func convert(_ amount: Decimal, from: String, to: String) -> Decimal? {
        let src = from.uppercased()
        let dst = to.uppercased()
        if src == dst {
            // Still verify we have a rate if converting to self? No, 100 USD in USD is always 100 USD.
            return amount
        }
        guard let srcRate = rate(for: src), let dstRate = rate(for: dst),
              srcRate > 0, dstRate > 0 else {
            return nil
        }
        guard let inBase = DecimalMath.divide(amount, srcRate) else { return nil }
        return DecimalMath.multiply(inBase, dstRate)
    }
}

public enum UnitDimension: Equatable, Hashable, Sendable {
    case length
    case mass
    case volume
    case area
    case time
    case calendarDuration
    case temperature
    case data
}

public enum MeasureUnit: String, Equatable, Hashable, Sendable, CaseIterable {
    // Length (base: meter)
    case mm, cm, dm, m, km, inch = "in", ft, yd, mi, nmi
    // Mass (base: gram)
    case mg, g, kg, t, oz, lb
    // Volume (base: milliliter)
    case ml, cl, dl, l, m3, cm3, tsp, tbsp, floz, cup, pt, qt, gal
    // Area (base: square meter)
    case mm2, cm2, m2, km2, ha, are = "a", acre, ft2, in2, mi2
    // Time (base: second)
    case ms, s, min, h, day, week
    // Calendar duration (base: month)
    case month, year
    // Temperature
    case celsius = "C", fahrenheit = "F", kelvin = "K"
    // Data (base: byte)
    case bit, kbit, mbit, gbit
    case B, KB, MB, GB, TB, PB
    case KiB, MiB, GiB, TiB, PiB

    public var code: String { rawValue }

    public var dimension: UnitDimension {
        switch self {
        case .mm, .cm, .dm, .m, .km, .inch, .ft, .yd, .mi, .nmi:
            return .length
        case .mg, .g, .kg, .t, .oz, .lb:
            return .mass
        case .ml, .cl, .dl, .l, .m3, .cm3, .tsp, .tbsp, .floz, .cup, .pt, .qt, .gal:
            return .volume
        case .mm2, .cm2, .m2, .km2, .ha, .are, .acre, .ft2, .in2, .mi2:
            return .area
        case .ms, .s, .min, .h, .day, .week:
            return .time
        case .month, .year:
            return .calendarDuration
        case .celsius, .fahrenheit, .kelvin:
            return .temperature
        case .bit, .kbit, .mbit, .gbit, .B, .KB, .MB, .GB, .TB, .PB, .KiB, .MiB, .GiB, .TiB, .PiB:
            return .data
        }
    }

    /// Factor to convert 1 unit into the dimension's base unit (not used for temperature).
    public var toBaseFactor: Decimal {
        switch self {
        // Length -> m
        case .mm: return Decimal(string: "0.001")!
        case .cm: return Decimal(string: "0.01")!
        case .dm: return Decimal(string: "0.1")!
        case .m: return 1
        case .km: return 1000
        case .inch: return Decimal(string: "0.0254")!
        case .ft: return Decimal(string: "0.3048")!
        case .yd: return Decimal(string: "0.9144")!
        case .mi: return Decimal(string: "1609.344")!
        case .nmi: return 1852

        // Mass -> g
        case .mg: return Decimal(string: "0.001")!
        case .g: return 1
        case .kg: return 1000
        case .t: return 1_000_000
        case .oz: return Decimal(string: "28.349523125")!
        case .lb: return Decimal(string: "453.59237")!

        // Volume -> ml
        case .ml, .cm3: return 1
        case .cl: return 10
        case .dl: return 100
        case .l: return 1000
        case .m3: return 1_000_000
        case .tsp: return Decimal(string: "4.92892159375")!
        case .tbsp: return Decimal(string: "14.78676478125")!
        case .floz: return Decimal(string: "29.5735295625")!
        case .cup: return Decimal(string: "236.5882365")!
        case .pt: return Decimal(string: "473.176473")!
        case .qt: return Decimal(string: "946.352946")!
        case .gal: return Decimal(string: "3785.411784")!

        // Area -> m2
        case .mm2: return Decimal(string: "0.000001")!
        case .cm2: return Decimal(string: "0.0001")!
        case .m2: return 1
        case .are: return 100
        case .ha: return 10_000
        case .km2: return 1_000_000
        case .in2: return Decimal(string: "0.00064516")!
        case .ft2: return Decimal(string: "0.09290304")!
        case .acre: return Decimal(string: "4046.8564224")!
        case .mi2: return Decimal(string: "2589988.110336")!

        // Time -> s
        case .ms: return Decimal(string: "0.001")!
        case .s: return 1
        case .min: return 60
        case .h: return 3600
        case .day: return 86_400
        case .week: return 604_800

        // Calendar duration -> month
        case .month: return 1
        case .year: return 12

        // Temperature (unused directly)
        case .celsius, .fahrenheit, .kelvin: return 1

        // Data -> B
        case .bit: return Decimal(string: "0.125")!
        case .kbit: return 125
        case .mbit: return 125_000
        case .gbit: return 125_000_000
        case .B: return 1
        case .KB: return 1_000
        case .MB: return 1_000_000
        case .GB: return 1_000_000_000
        case .TB: return 1_000_000_000_000
        case .PB: return 1_000_000_000_000_000
        case .KiB: return 1_024
        case .MiB: return 1_048_576
        case .GiB: return 1_073_741_824
        case .TiB: return 1_099_511_627_776
        case .PiB: return 1_125_899_906_842_624
        }
    }

    public static func convert(_ value: Decimal, from: MeasureUnit, to: MeasureUnit) -> Decimal? {
        guard from.dimension == to.dimension else { return nil }
        if from == to { return value }

        if from.dimension == .temperature {
            return convertTemperature(value, from: from, to: to)
        }

        guard let inBase = DecimalMath.multiply(value, from.toBaseFactor) else { return nil }
        return DecimalMath.divide(inBase, to.toBaseFactor)
    }

    private static func convertTemperature(_ value: Decimal, from: MeasureUnit, to: MeasureUnit) -> Decimal? {
        let kelvinOffset = Decimal(string: "273.15")!
        // First convert to Celsius
        let celsius: Decimal?
        switch from {
        case .celsius:
            celsius = value
        case .fahrenheit:
            // (F - 32) * 5 / 9
            if let minus32 = DecimalMath.subtract(value, 32),
               let times5 = DecimalMath.multiply(minus32, 5) {
                celsius = DecimalMath.divide(times5, 9)
            } else {
                celsius = nil
            }
        case .kelvin:
            celsius = DecimalMath.subtract(value, kelvinOffset)
        default:
            celsius = nil
        }
        guard let c = celsius else { return nil }

        switch to {
        case .celsius:
            return c
        case .fahrenheit:
            // C * 9 / 5 + 32
            guard let times9 = DecimalMath.multiply(c, 9),
                  let div5 = DecimalMath.divide(times9, 5) else { return nil }
            return DecimalMath.add(div5, 32)
        case .kelvin:
            return DecimalMath.add(c, kelvinOffset)
        default:
            return nil
        }
    }
}

public enum UnitKind: Equatable, Hashable, Sendable {
    case none
    case percent
    case currency(String) // Uppercase ISO code, e.g. "USD"
    case measure(MeasureUnit)

    public var code: String? {
        switch self {
        case .none: return nil
        case .percent: return "%"
        case .currency(let code): return code
        case .measure(let unit): return unit.code
        }
    }

    public var isCurrency: Bool {
        if case .currency = self { return true }
        return false
    }
}

public enum UnitRegistry {
    /// Lowercased word -> MeasureUnit
    public static let measureAliases: [String: MeasureUnit] = {
        var map: [String: MeasureUnit] = [:]
        func add(_ unit: MeasureUnit, _ names: [String]) {
            for name in names {
                map[name.lowercased()] = unit
            }
        }

        // Length
        add(.mm, ["mm", "мм", "миллиметр", "миллиметра", "миллиметров", "миллиметрах", "миллиметры", "миллиметре", "миллиметру", "millimeter", "millimeters", "millimetre", "millimetres"])
        add(.cm, ["cm", "см", "сантиметр", "сантиметра", "сантиметров", "сантиметрах", "сантиметры", "сантиметре", "сантиметру", "centimeter", "centimeters", "centimetre", "centimetres"])
        add(.dm, ["dm", "дм", "дециметр", "дециметра", "дециметров", "дециметрах", "дециметры", "decimeter", "decimeters", "decimetre", "decimetres"])
        add(.m, ["m", "м", "метр", "метра", "метров", "метрах", "метры", "метре", "метру", "meter", "meters", "metre", "metres"])
        add(.km, ["km", "км", "километр", "километра", "километров", "километрах", "километры", "километре", "километру", "kilometer", "kilometers", "kilometre", "kilometres"])
        add(.inch, ["inch", "inches", "дюйм", "дюйма", "дюймов", "дюймах", "дюймы", "дюйме", "дюйму"])
        add(.ft, ["ft", "foot", "feet", "фут", "фута", "футов", "футах", "футы", "футе", "футу"])
        add(.yd, ["yd", "yard", "yards", "ярд", "ярда", "ярдов", "ярдах", "ярды"])
        add(.mi, ["mi", "mile", "miles", "миля", "мили", "миль", "милях", "милю", "миле"])
        add(.nmi, ["nmi"])

        // Mass
        add(.mg, ["mg", "мг", "миллиграмм", "миллиграмма", "миллиграммов", "миллиграммах", "миллиграммы", "milligram", "milligrams"])
        add(.g, ["g", "г", "гр", "грамм", "грамма", "граммов", "граммах", "граммы", "грамме", "gram", "grams"])
        add(.kg, ["kg", "кг", "килограмм", "килограмма", "килограммов", "килограммах", "килограммы", "кило", "kilogram", "kilograms", "kilo", "kilos"])
        add(.t, ["t", "т", "тонна", "тонны", "тонн", "тоннах", "тонну", "тонне", "ton", "tons", "tonne", "tonnes"])
        add(.oz, ["oz", "ounce", "ounces", "унция", "унции", "унций", "унциях", "унцию"])
        add(.lb, ["lb", "lbs", "pound", "pounds", "фунт", "фунта", "фунтов", "фунтах", "фунты"])

        // Volume
        add(.ml, ["ml", "мл", "миллилитр", "миллилитра", "миллилитров", "миллилитрах", "миллилитры", "milliliter", "milliliters", "millilitre", "millilitres"])
        add(.cl, ["cl", "сл", "centiliter", "centiliters", "centilitre", "centilitres"])
        add(.dl, ["dl", "дл", "deciliter", "deciliters", "decilitre", "decilitres"])
        add(.l, ["l", "л", "литр", "литра", "литров", "литрах", "литры", "литре", "литру", "liter", "liters", "litre", "litres"])
        add(.m3, ["m3", "m³", "м3", "м³", "кубометр", "кубометра", "кубометров", "кубометрах", "кубометры"])
        add(.cm3, ["cm3", "cm³", "см3", "см³", "cc"])
        add(.tsp, ["tsp", "teaspoon", "teaspoons"])
        add(.tbsp, ["tbsp", "tablespoon", "tablespoons"])
        add(.floz, ["floz"])
        add(.cup, ["cup", "cups", "чашка", "чашки", "чашек", "чашках", "чашку"])
        add(.pt, ["pt", "pint", "pints", "пинта", "пинты", "пинт", "пинтах", "пинту"])
        add(.qt, ["qt", "quart", "quarts", "кварта", "кварты", "кварт"])
        add(.gal, ["gal", "gallon", "gallons", "галлон", "галлона", "галлонов", "галлонах", "галлоны"])

        // Area
        add(.mm2, ["mm2", "mm²", "мм2", "мм²"])
        add(.cm2, ["cm2", "cm²", "см2", "см²"])
        add(.m2, ["m2", "m²", "м2", "м²", "sqm"])
        add(.km2, ["km2", "km²", "км2", "км²", "sqkm"])
        add(.ha, ["ha", "га", "гектар", "гектара", "гектаров", "гектарах", "гектары", "hectare", "hectares"])
        add(.are, ["сотка", "сотки", "соток", "сотках", "сотку", "are", "ares"])
        add(.acre, ["acre", "acres", "акр", "акра", "акров", "акрах", "акры"])
        add(.ft2, ["ft2", "ft²", "sqft"])
        add(.in2, ["in2", "in²", "sqin"])
        add(.mi2, ["mi2", "mi²", "sqmi"])

        // Time
        add(.ms, ["ms", "мс", "миллисекунда", "миллисекунды", "миллисекунд", "миллисекунду", "миллисекундах", "millisecond", "milliseconds"])
        add(.s, ["s", "sec", "secs", "second", "seconds", "сек", "секунда", "секунды", "секунд", "секунду", "секундах"])
        add(.min, ["min", "mins", "minute", "minutes", "мин", "минута", "минуты", "минут", "минуту", "минутах"])
        add(.h, ["h", "hr", "hrs", "hour", "hours", "ч", "час", "часа", "часов", "часах", "часы", "часе"])
        add(.day, ["d", "day", "days", "дн", "день", "дня", "дней", "днях", "дни", "сутки", "суток", "сутках"])
        add(.week, ["w", "wk", "wks", "week", "weeks", "нед", "неделя", "недели", "недель", "неделю", "неделях"])

        // Calendar duration
        add(.month, ["mo", "month", "months", "мес", "месяц", "месяца", "месяцев", "месяцах", "месяцы", "месяце"])
        add(.year, ["y", "yr", "yrs", "year", "years", "год", "года", "лет", "годах", "годы", "году"])

        // Temperature
        add(.celsius, ["c", "°c", "celsius", "цельсий", "цельсия", "цельсию", "цельсиях"])
        add(.fahrenheit, ["f", "°f", "fahrenheit", "фаренгейт", "фаренгейта", "фаренгейту", "фаренгейтах"])
        add(.kelvin, ["°k", "kelvin", "kelvins", "кельвин", "кельвина", "кельвинов", "кельвинах", "кельвины"])

        // Data
        add(.bit, ["bit", "bits", "бит", "бита", "битов", "битах", "биты"])
        add(.kbit, ["kbit", "кбит", "kilobit", "kilobits", "килобит", "килобита", "килобитов"])
        add(.mbit, ["mbit", "мбит", "megabit", "megabits", "мегабит", "мегабита", "мегабитов"])
        add(.gbit, ["gbit", "гбит", "gigabit", "gigabits", "гигабит", "гигабита", "гигабитов"])
        add(.B, ["byte", "bytes", "байт", "байта", "байтов", "байтах", "байты"])
        add(.KB, ["kb", "кб", "kilobyte", "kilobytes", "килобайт", "килобайта", "килобайтов", "килобайтах"])
        add(.MB, ["mb", "мб", "megabyte", "megabytes", "мегабайт", "мегабайта", "мегабайтов", "мегабайтах"])
        add(.GB, ["gb", "гб", "gigabyte", "gigabytes", "гигабайт", "гигабайта", "гигабайтов", "гигабайтах"])
        add(.TB, ["tb", "тб", "terabyte", "terabytes", "терабайт", "терабайта", "терабайтов", "терабайтах"])
        add(.PB, ["pb", "пб", "petabyte", "petabytes", "петабайт", "петабайта", "петабайтов", "петабайтах"])
        add(.KiB, ["kib", "киб", "kibibyte", "kibibytes", "кибибайт", "кибибайта", "кибибайтов"])
        add(.MiB, ["mib", "миб", "mebibyte", "mebibytes", "мебибайт", "мебибайта", "мебибайтов"])
        add(.GiB, ["gib", "гиб", "gibibyte", "gibibytes", "гибибайт", "гибибайта", "гибибайтов"])
        add(.TiB, ["tib", "тиб", "tebibyte", "tebibytes", "тебибайт", "тебибайта", "тебибайтов"])
        add(.PiB, ["pib", "пиб", "pebibyte", "pebibytes", "пебибайт", "пебибайта", "пебибайтов"])

        return map
    }()

    /// Currency symbols -> ISO code
    public static let currencySymbols: [Character: String] = [
        "$": "USD",
        "€": "EUR",
        "£": "GBP",
        "₽": "RUB",
        "¥": "JPY",
        "₴": "UAH",
        "₸": "KZT",
        "₺": "TRY",
        "₹": "INR",
        "₩": "KRW",
        "฿": "THB",
        "₪": "ILS",
        "₫": "VND"
    ]

    /// Lowercased Russian/English currency names -> ISO code
    public static let currencyWordAliases: [String: String] = {
        var map: [String: String] = [:]
        func add(_ code: String, _ names: [String]) {
            for name in names {
                map[name.lowercased()] = code
            }
        }
        add("USD", ["usd", "доллар", "доллара", "долларов", "долларах", "доллары", "долларе", "доллару", "долларом", "долларами", "бакс", "бакса", "баксов", "баксы", "dollar", "dollars"])
        add("EUR", ["eur", "евро", "euro", "euros"])
        add("GBP", ["gbp", "стерлинг", "стерлингов"])
        add("RUB", ["rub", "rur", "руб", "рубль", "рубля", "рублей", "рубли", "рубле", "рублю", "рублём", "рублем", "рублях", "рублями", "ruble", "rubles", "rouble", "roubles"])
        add("UZS", ["uzs", "сум", "сума", "сумов", "сумы", "суме", "суму", "сумом", "сумах", "сумами"])
        add("MXN", ["mxn", "песо", "peso", "pesos"])
        add("KZT", ["kzt", "тенге", "tenge"])
        add("UAH", ["uah", "гривна", "гривны", "гривен", "гривну", "гривне", "гривнах", "гривень", "hryvnia"])
        add("CNY", ["cny", "юань", "юаня", "юаней", "юани", "юанях", "yuan"])
        add("JPY", ["jpy", "иена", "иены", "иен", "йена", "йены", "йен", "yen"])
        add("CHF", ["chf", "франк", "франка", "франков", "франки", "franc", "francs"])
        add("TRY", ["лира", "лиры", "лир", "лиру", "лирах", "lira"])
        add("AED", ["aed", "дирхам", "дирхама", "дирхамов", "дирхамы", "dirham", "dirhams"])
        add("THB", ["thb", "бат", "бата", "батов", "баты", "baht"])
        add("GEL", ["лари", "lari"])
        add("AMD", ["amd", "драм", "драма", "драмов", "dram"])
        add("PLN", ["pln", "злотый", "злотых", "злотого", "злотые", "zloty"])
        add("RSD", ["rsd", "динар", "динара", "динаров", "dinar"])
        add("INR", ["inr", "рупия", "рупии", "рупий", "rupee", "rupees"])
        add("KRW", ["krw", "вона", "воны", "вон", "won"])
        add("VND", ["vnd", "донг", "донга", "донгов", "dong"])
        add("CAD", ["cad"])
        add("AUD", ["aud"])
        add("NZD", ["nzd"])
        add("BYN", ["byn"])
        add("KGS", ["kgs"])
        add("AZN", ["azn"])
        add("TJS", ["tjs"])
        add("CZK", ["czk", "крона", "кроны", "крон"])
        add("SEK", ["sek"])
        add("NOK", ["nok"])
        add("DKK", ["dkk"])
        add("HUF", ["huf"])
        add("BGN", ["bgn"])
        add("BRL", ["brl"])
        add("ARS", ["ars"])
        add("HKD", ["hkd"])
        add("SGD", ["sgd"])
        add("TWD", ["twd"])
        add("ILS", ["ils", "шекель", "шекеля", "шекелей"])
        add("ZAR", ["zar"])
        return map
    }()

    /// Common English words that happen to be ISO 4217 codes; only match these as currencies when ALL CAPS.
    public static let uppercaseOnlyCurrencyCodes: Set<String> = [
        "ALL", "BAM", "BOB", "CUP", "ERN", "GEL", "IMP", "KID", "MAD", "MOP", "PEN", "RON", "SOS", "TOP", "TRY"
    ]

    /// Resolves a word to a MeasureUnit, taking case into account for `B` (byte) and `K` (kelvin).
    public static func resolveMeasureUnit(raw: String, attachedToPrev: Bool) -> MeasureUnit? {
        if raw == "B" { return .B }
        if raw == "K" && !attachedToPrev { return .kelvin }
        return measureAliases[raw.lowercased()]
    }

    /// Resolves a word to a currency ISO code using built-in aliases + dynamic codes from `rates`.
    public static func resolveCurrency(raw: String, rates: CurrencyRates) -> String? {
        let lower = raw.lowercased()
        let upper = raw.uppercased()

        if let mapped = currencyWordAliases[lower] {
            return mapped
        }

        if rates.rates[upper] != nil {
            if uppercaseOnlyCurrencyCodes.contains(upper) {
                return raw == upper ? upper : nil
            }
            // Don't shadow known measure units when written lowercase (e.g. `cup`, `min`).
            if measureAliases[lower] != nil && raw != upper {
                return nil
            }
            return upper
        }

        return nil
    }
}
