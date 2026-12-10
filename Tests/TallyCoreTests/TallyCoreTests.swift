import Foundation
import Testing
@testable import TallyCore

private let testRates = CurrencyRates(
    base: "USD",
    date: "2026-12-10",
    rates: [
        "USD": 1,
        "EUR": Decimal(string: "0.85")!,
        "GBP": Decimal(string: "0.75")!,
        "RUB": 90,
        "UZS": 12_500,
        "MXN": 18,
        "JPY": 150,
        "KZT": 500,
        "TRY": 35,
        "ALL": 95
    ]
)

private let testDate = CalendarDate(year: 2026, month: 6, day: 15)!

private func evalLines(_ lines: [String], today: CalendarDate = testDate, rates: CurrencyRates = testRates) -> [String] {
    let engine = TallyEngine()
    let ctx = EvaluationContext(today: today, rates: rates)
    return engine.evaluateCLI(sheet: lines.joined(separator: "\n"), context: ctx)
}

private func evalOne(_ line: String, today: CalendarDate = testDate, rates: CurrencyRates = testRates) -> String {
    evalLines([line], today: today, rates: rates).first ?? ""
}

@Suite("TallyCore Comprehensive Rules")
struct TallyCoreTests {

    // MARK: - Numbers & Decimal Precision

    @Test("Decimal precision and number formats")
    func numbersAndDecimalPrecision() {
        #expect(evalOne("0.2 + 0.4") == "0.6")
        #expect(evalOne("0.3 - 0.1") == "0.2")
        #expect(evalOne("1.005 * 100") == "100.5")
        #expect(evalOne("2 500 000 + 500") == "2500500")
        #expect(evalOne("2\u{00A0}500,75 + 0,25") == "2501")
        #expect(evalOne("12,345.67 + 0.33") == "12346")
        #expect(evalOne("12.345,67 + 0,33") == "12346")
        #expect(evalOne("3,500") == "3.5")
        #expect(evalOne("3.500") == "3.5")
        #expect(evalOne("4,500,000") == "4500000")
        #expect(evalOne("4.500.000") == "4500000")
        #expect(evalOne("15к") == "15000")
        #expect(evalOne("7.5k") == "7500")
        #expect(evalOne("4 тыс") == "4000")
        #expect(evalOne("4 тыс.") == "4000")
        #expect(evalOne("2,5 млн") == "2500000")
        #expect(evalOne("1.2 млрд") == "1200000000")
        // Invalid groupings must be empty
        #expect(evalOne("1,23,456") == "")
        #expect(evalOne("1.23.456") == "")
        #expect(evalOne("1,200.50.1") == "")
    }

    // MARK: - Operations & Precedence

    @Test("Arithmetic operators, Unicode signs, word operators, precedence")
    func operationsAndPrecedence() {
        #expect(evalOne("4 × 6") == "24")
        #expect(evalOne("45 ÷ 9") == "5")
        #expect(evalOne("17 − 8") == "9")
        #expect(evalOne("12 plus 8 minus 5") == "15")
        #expect(evalOne("9 times 4") == "36")
        #expect(evalOne("81 divided by 9") == "9")
        #expect(evalOne("14 плюс 6 минус 3") == "17")
        #expect(evalOne("8 умножить на 5") == "40")
        #expect(evalOne("45 разделить на 6") == "7.5")
        #expect(evalOne("-3^2") == "-9")
        #expect(evalOne("(-3)^2") == "9")
        #expect(evalOne("2^2^3") == "256")
        #expect(evalOne("2^-3") == "0.125")
        #expect(evalOne("9^0.5") == "3")
        #expect(evalOne("(-4)^0.5") == "")
        #expect(evalOne("0^-2") == "")
        #expect(evalOne("17 mod 5") == "2")
        #expect(evalOne("17 mod 0") == "")
        #expect(evalOne("5 / (3 - 3)") == "")
        #expect(evalOne("((2 + 3) * (4 - 1)) / 5") == "3")
    }

    // MARK: - Rounding & Unrounded Propagation

    @Test("Half-away-from-zero rounding and unrounded propagation")
    func roundingAndPropagation() {
        #expect(evalOne("1.005 USD") == "1.01 USD")
        #expect(evalOne("-1.005 USD") == "-1.01 USD")
        #expect(evalOne("1.025 USD") == "1.03 USD")
        #expect(evalOne("-1.025 USD") == "-1.03 USD")
        #expect(evalOne("0.0000005") == "0.000001")
        #expect(evalOne("-0.0000005") == "-0.000001")
        #expect(evalOne("-0.0000001") == "0")

        // Unrounded intermediate value propagates through prev and variables
        let lines = evalLines([
            "x = 1 / 3",
            "x * 3",
            "1000000 сум в USD",
            "prev * 5"
        ])
        #expect(lines == ["0.333333", "1", "80 USD", "400 USD"])

        let unroundedCurrency = evalLines([
            "10 USD / 3",
            "prev * 3"
        ])
        #expect(unroundedCurrency == ["3.33 USD", "10 USD"])
    }

    // MARK: - Percentages

    @Test("Percentage rules")
    func percentages() {
        #expect(evalOne("15% от 400") == "60")
        #expect(evalOne("12.5% of 800") == "100")
        #expect(evalOne("500 + 20%") == "600")
        #expect(evalOne("500 - 20%") == "400")
        #expect(evalOne("200 + 100 + 25%") == "375")
        #expect(evalOne("100 + 10% - 10%") == "99")
        #expect(evalOne("12% + 8%") == "20 %")
        #expect(evalOne("12% - 5%") == "7 %")
        #expect(evalOne("75 как % от 300") == "25 %")
        #expect(evalOne("30 as % of 120") == "25 %")
        #expect(evalOne("500 г как % от 2 кг") == "25 %")
        #expect(evalOne("400 * 15%") == "60")
        #expect(evalOne("15% * 400") == "60")
        #expect(evalOne("60 / 15%") == "400")
        #expect(evalOne("200 USD - 10%") == "180 USD")
        #expect(evalOne("25% от 200 USD") == "50 USD")
        #expect(evalOne("100 + 20% от 500") == "200")
        #expect(evalOne("50 как % от 0") == "")
    }

    // MARK: - Text, Labels, Comments, Unknown Words

    @Test("Text handling, labels, comments, dash separators")
    func textHandling() {
        let lines = evalLines([
            "# План расходов",
            "// комментарий с 10 + 20",
            "40 + 5 // встроенный комментарий",
            "Подписка на музыку: 299 руб",
            "кофе - 240",
            "поездка в аэропорт — 1200 руб",
            "корректировка -150",
            "850 на ужин",
            "1500 на обед в кафе",
            "100 к отпуску",
            "просто заметка без чисел",
            "3 кота + 2 собаки",
            "неизвестная + 5",
            "100 USD в неизвестно"
        ])
        #expect(lines == [
            "",
            "",
            "45",
            "299 RUB",
            "240",
            "1200 RUB",
            "-150",
            "850",
            "1500",
            "100",
            "",
            "",
            "",
            ""
        ])
    }

    // MARK: - Variables

    @Test("Variables, case-insensitivity, redefinition, reserved names")
    func variables() {
        let lines = evalLines([
            "ставка = 15%",
            "оклад = 80 000 руб",
            "ОКЛАД - Ставка",
            "оклад = 100 000 руб",
            "оклад - ставка",
            "оклад - 10000 руб",
            "sum = 10",
            "km = 20",
            "usd = 30",
            "два слова = 50",
            "a = 7",
            "b = 3",
            "a * b"
        ])
        #expect(lines == [
            "15 %",
            "80000 RUB",
            "68000 RUB",
            "100000 RUB",
            "85000 RUB",
            "90000 RUB",
            "",
            "",
            "",
            "",
            "7",
            "3",
            "21"
        ])
    }

    // MARK: - Line References (prev, sum, avg)

    @Test("Line references prev, sum, avg and block boundaries")
    func lineReferences() {
        let lines = evalLines([
            "prev",
            "сумма",
            "25",
            "35",
            "40",
            "среднее",
            "10",
            "итого",
            "",
            "prev + 5",
            "",
            "100 EUR",
            "9000 руб",
            "сумма",
            "",
            "200 USD",
            "50",
            "sum"
        ])
        // 100 EUR + 9000 RUB: 9000 RUB = 100 USD = 85 EUR -> 185 EUR
        #expect(lines == [
            "",
            "",
            "25",
            "35",
            "40",
            "33.333333",
            "10",
            "10",
            "",
            "15",
            "",
            "100 EUR",
            "9000 RUB",
            "185 EUR",
            "",
            "200 USD",
            "50",
            ""
        ])
    }

    // MARK: - Currencies

    @Test("Currencies, Russian declensions, symbols, dynamic ISO codes, missing rates")
    func currencies() {
        #expect(evalOne("1800 рублей в долларах") == "20 USD")
        #expect(evalOne("500 песо в USD") == "27.78 USD")
        #expect(evalOne("250 000 сумов в руб") == "1800 RUB")
        #expect(evalOne("£75 в €") == "85 EUR")
        #expect(evalOne("₽9000 to USD") == "100 USD")
        #expect(evalOne("15000 JPY в USD") == "100 USD")
        #expect(evalOne("5000 KZT в RUB") == "900 RUB")
        #expect(evalOne("350 TRY в USD") == "10 USD")
        #expect(evalOne("950 ALL в USD") == "10 USD")
        // Lowercase English word `all` should NOT hijack as Albanian Lek
        #expect(evalOne("100 for all") == "100")
        // Missing currency rate -> empty
        #expect(evalOne("100 CHF в USD") == "")
        #expect(evalOne("100 USD * 2 USD") == "")
        #expect(evalOne("170 EUR / 200 USD") == "1")
    }

    // MARK: - Physical Units

    @Test("All 7 unit dimensions, compound units, dimensional rules")
    func physicalUnits() {
        // Length
        #expect(evalOne("250 см в м") == "2.5 m")
        #expect(evalOne("12 дюймов в см") == "30.48 cm")
        #expect(evalOne("10 ft in m") == "3.048 m")
        // Mass
        #expect(evalOne("2.5 тонны в кг") == "2500 kg")
        #expect(evalOne("10 lb in kg") == "4.535924 kg")
        // Volume
        #expect(evalOne("1 gal in l") == "3.785412 l")
        #expect(evalOne("2 м³ в л") == "2000 l")
        #expect(evalOne("500 мл + 1,5 л") == "2000 ml")
        // Area
        #expect(evalOne("2 га в м2") == "20000 m2")
        #expect(evalOne("6 соток в м²") == "600 m2")
        #expect(evalOne("1 km2 in ha") == "100 ha")
        // Time & compound
        #expect(evalOne("2 ч 45 мин в мин") == "165 min")
        #expect(evalOne("1 кг 250 г в г") == "1250 g")
        #expect(evalOne("2 дня в часах") == "48 h")
        #expect(evalOne("3 недели в днях") == "21 day")
        // Temperature
        #expect(evalOne("100 C in F") == "212 F")
        #expect(evalOne("-40 F в C") == "-40 C")
        #expect(evalOne("0 °C в K") == "273.15 K")
        #expect(evalOne("300 K в C") == "26.85 C")
        // Data (SI vs IEC)
        #expect(evalOne("2 TB in GB") == "2000 GB")
        #expect(evalOne("2 TiB in GiB") == "2048 GiB")
        #expect(evalOne("1 GiB in MB") == "1073.741824 MB")
        #expect(evalOne("8 бит в байт") == "1 B")
        // Dimensional arithmetic
        #expect(evalOne("3 * 4 м") == "12 m")
        #expect(evalOne("2 км / 500 м") == "4")
        #expect(evalOne("3 м * 4 м") == "")
        #expect(evalOne("10 кг + 2 л") == "")
        #expect(evalOne("100 в км") == "")
    }

    // MARK: - Dates

    @Test("Dates, month clamping, leap years, DST safety, invalid dates")
    func dates() {
        #expect(evalOne("завтра") == "2026-06-16")
        #expect(evalOne("вчера") == "2026-06-14")
        #expect(evalOne("tomorrow - yesterday") == "2 day")
        #expect(evalOne("31.01.2024 + 1 месяц") == "2024-02-29")
        #expect(evalOne("29.02.2024 + 1 год") == "2025-02-28")
        #expect(evalOne("31.05.2026 - 1 месяц") == "2026-04-30")
        #expect(evalOne("2026-03-29 + 1 день") == "2026-03-30")
        #expect(evalOne("2026-10-26 - 2026-10-25") == "1 day")
        #expect(evalOne("2026-06-15 + 2 недели") == "2026-06-29")
        #expect(evalOne("2026-06-15 - 2026-06-20") == "-5 day")
        // Invalid dates
        #expect(evalOne("29.02.2025") == "")
        #expect(evalOne("29.02.1900") == "")
        #expect(evalOne("2026-13-01") == "")
        #expect(evalOne("32.01.2026") == "")
        // Valid century leap year
        #expect(evalOne("29.02.2000 + 1 день") == "2000-03-01")
    }

    // MARK: - Display & Clipboard Formatting

    @Test("Russian UI display and clipboard formatting")
    func displayAndClipboardFormatting() {
        let engine = TallyEngine()
        let ctx = EvaluationContext(today: testDate, rates: testRates)
        let results = engine.evaluate(sheet: "1234567.89 USD\n2026-12-10\n3.125 kg", context: ctx)
        #expect(results[0].displayString == "1\u{00A0}234\u{00A0}567,89 USD")
        #expect(results[0].clipboardString == "1234567,89")
        #expect(results[1].displayString == "10.12.2026")
        #expect(results[1].clipboardString == "10.12.2026")
        #expect(results[2].displayString == "3,125 kg")
        #expect(results[2].clipboardString == "3,125")
    }

    // MARK: - Rates Decoding

    @Test("CurrencyRates decodes open.er-api.com format and rejects invalid payloads")
    func ratesDecoding() throws {
        let apiJSON = """
        {"result":"success","base_code":"USD","time_last_update_utc":"Thu, 10 Dec 2026 00:02:31 +0000","rates":{"USD":1,"EUR":0.92,"RUB":88.5}}
        """.data(using: .utf8)!
        let decoded = try CurrencyRates.decode(from: apiJSON)
        #expect(decoded.base == "USD")
        #expect(decoded.rate(for: "EUR") == Decimal(string: "0.92")!)
        #expect(decoded.rate(for: "RUB") == Decimal(string: "88.5")!)

        let errorJSON = """
        {"result":"error","error-type":"unsupported-code"}
        """.data(using: .utf8)!
        #expect(throws: Error.self) {
            _ = try CurrencyRates.decode(from: errorJSON)
        }

        let garbage = "not json".data(using: .utf8)!
        #expect(throws: Error.self) {
            _ = try CurrencyRates.decode(from: garbage)
        }
    }

    // MARK: - Performance (1000 lines)

    @Test("Evaluates 1000-line sheet quickly")
    func performance1000Lines() {
        var lines: [String] = []
        lines.reserveCapacity(1000)
        lines.append("rate = 100 USD")
        for i in 1..<999 {
            switch i % 4 {
            case 0: lines.append("Строка \(i): \(i) * 1.5 + 10%")
            case 1: lines.append("\(i) EUR в RUB")
            case 2: lines.append("\(i) км + 500 м")
            default: lines.append("сегодня + \(i % 30) дней")
            }
        }
        lines.append("10 + 20")
        let sheet = lines.joined(separator: "\n")
        let engine = TallyEngine()
        let ctx = EvaluationContext(today: testDate, rates: testRates)

        let start = ContinuousClock.now
        let results = engine.evaluate(sheet: sheet, context: ctx)
        let elapsed = ContinuousClock.now - start

        #expect(results.count == 1000)
        #expect(results.last?.cliString == "30")
        #expect(elapsed < .milliseconds(500))
    }

    // MARK: - Found in review

    @Test("Never a wrong number for glued words and times")
    func noWrongNumbers() {
        #expect(evalOne("1e5") == "")
        #expect(evalOne("5x3") == "")
        #expect(evalOne("встреча в 15:30") == "")
        #expect(evalOne("15:30") == "")
        #expect(evalOne("Аренда: 500") == "500")
        #expect(evalOne("План 2027: 500") == "500")
        #expect(evalOne("5м2") == evalOne("5 м2"))
        #expect(evalOne("5м2") != "")
    }

    @Test("Sentence punctuation at the end of a line")
    func trailingPunctuation() {
        #expect(evalOne("1500 за продукты.") == "1500")
        #expect(evalOne("700 такси,") == "700")
        #expect(evalOne("100 руб.") == "100 RUB")
    }

    @Test("Failed redefinition does not keep the old value")
    func failedRedefinition() {
        #expect(evalLines(["цена = 100", "цена = 5/0", "цена * 2"]) == ["100", "", ""])
        #expect(evalLines(["цена = 100", "цена = 5 +", "цена * 2"]) == ["100", "", ""])
        #expect(evalLines(["цена = 100", "цена = цена * 2", "цена"]) == ["100", "200", "200"])
    }

    @Test("Huge and deeply nested lines give an empty result, not a crash")
    func hugeLines() {
        for line in [String(repeating: "(", count: 100_000),
                     String(repeating: "-", count: 50_000) + "1",
                     String(repeating: "1+", count: 50_000) + "1",
                     String(repeating: "(", count: 500) + "1" + String(repeating: ")", count: 500)] {
            #expect(evalOne(line) == "")
        }
        #expect(evalOne(String(repeating: "(", count: 25) + "1" + String(repeating: ")", count: 25)) == "1")
    }
}
