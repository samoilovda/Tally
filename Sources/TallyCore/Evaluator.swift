import Foundation

public struct LineResult: Equatable, Sendable {
    public let lineIndex: Int
    public let value: TallyValue?

    public init(lineIndex: Int, value: TallyValue?) {
        self.lineIndex = lineIndex
        self.value = value
    }

    public var cliString: String {
        value?.cliString ?? ""
    }

    public var displayString: String {
        value?.displayString ?? ""
    }

    public var clipboardString: String? {
        value?.clipboardString
    }
}

public struct EvaluationContext: Sendable {
    public let today: CalendarDate
    public let rates: CurrencyRates

    public init(today: CalendarDate = .todayLocal(), rates: CurrencyRates = .empty) {
        self.today = today
        self.rates = rates
    }
}

public struct TallySheetEvaluator: Sendable {
    public init() {}

    public func evaluate(sheet: String, context: EvaluationContext = EvaluationContext()) -> [LineResult] {
        let lines = sheet.components(separatedBy: "\n")
        return evaluate(lines: lines, context: context)
    }

    public func evaluate(lines: [String], context: EvaluationContext = EvaluationContext()) -> [LineResult] {
        var results: [LineResult] = []
        results.reserveCapacity(lines.count)

        var variables: [String: TallyValue] = [:]
        var definedVarNames: Set<String> = []
        var lastNonEmptyValue: TallyValue? = nil
        var currentBlockValues: [TallyValue] = []

        // A failed redefinition (`цена = 5/0`) must not leave the old value in use below.
        func forgetAssignedVariable(in rawLine: String) {
            guard let line = Lexer.preprocessLine(rawLine), let eq = line.firstIndex(of: "=") else { return }
            let name = line[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            variables[name] = nil
            definedVarNames.remove(name)
        }

        for (idx, rawLine) in lines.enumerated() {
            let trimmedForBlank = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedForBlank.isEmpty {
                // Empty line resets the sum/avg block (but NOT prev or variables)
                currentBlockValues.removeAll(keepingCapacity: true)
                results.append(LineResult(lineIndex: idx, value: nil))
                continue
            }

            guard let preprocessed = Lexer.preprocessLine(rawLine),
                  let tokens = Lexer.tokenize(preprocessed),
                  let parsed = Parser.parse(tokens: tokens, definedVariables: definedVarNames, rates: context.rates) else {
                forgetAssignedVariable(in: rawLine)
                results.append(LineResult(lineIndex: idx, value: nil))
                continue
            }

            let env = LineEvalEnv(
                today: context.today,
                rates: context.rates,
                variables: variables,
                prev: lastNonEmptyValue,
                blockValues: currentBlockValues
            )

            let evaluated = eval(parsed.expression, env: env)
            if evaluated == nil { forgetAssignedVariable(in: rawLine) }

            if let val = evaluated {
                if let varName = parsed.assignmentName {
                    variables[varName] = val
                    definedVarNames.insert(varName)
                }
                lastNonEmptyValue = val
                if parsed.usesAggregate {
                    // Subsequent sum/avg stops at this summary line (not including it)
                    currentBlockValues.removeAll(keepingCapacity: true)
                } else {
                    currentBlockValues.append(val)
                }
            } else if parsed.usesAggregate {
                // Even if an aggregate line produced empty (e.g. mixed units), it still acted as a summary boundary.
                currentBlockValues.removeAll(keepingCapacity: true)
            }

            results.append(LineResult(lineIndex: idx, value: evaluated))
        }

        return results
    }

    private struct LineEvalEnv {
        let today: CalendarDate
        let rates: CurrencyRates
        let variables: [String: TallyValue]
        let prev: TallyValue?
        let blockValues: [TallyValue]
    }

    private func eval(_ expr: Expr, env: LineEvalEnv) -> TallyValue? {
        switch expr {
        case .number(let dec):
            return .quantity(dec, .none)

        case .date(let d):
            return .date(d)

        case .invalidDate:
            return nil

        case .today:
            return .date(env.today)

        case .tomorrow:
            guard let d = env.today.addingDays(1) else { return nil }
            return .date(d)

        case .yesterday:
            guard let d = env.today.addingDays(-1) else { return nil }
            return .date(d)

        case .prev:
            return env.prev

        case .sum:
            return evalAggregate(env.blockValues, average: false, rates: env.rates)

        case .avg:
            return evalAggregate(env.blockValues, average: true, rates: env.rates)

        case .variable(let name):
            return env.variables[name]

        case .attachUnit(let inner, let unit):
            guard let val = eval(inner, env: env) else { return nil }
            guard case .quantity(let amount, .none) = val else { return nil }
            return .quantity(amount, unit)

        case .compound(let parts):
            return evalCompound(parts, targetUnit: nil, env: env)

        case .unaryPlus(let inner):
            guard let val = eval(inner, env: env),
                  case .quantity = val else { return nil }
            return val

        case .unaryMinus(let inner):
            guard let val = eval(inner, env: env),
                  case .quantity(let amount, let unit) = val else { return nil }
            return .quantity(DecimalMath.negate(amount), unit)

        case .binary(let op, let lhsExpr, let rhsExpr):
            guard let lhs = eval(lhsExpr, env: env),
                  let rhs = eval(rhsExpr, env: env) else { return nil }
            return evalBinary(op, lhs: lhs, rhs: rhs, rates: env.rates)

        case .percentOf(let pctExpr, let baseExpr):
            guard let pctVal = eval(pctExpr, env: env),
                  let baseVal = eval(baseExpr, env: env) else { return nil }
            guard case .quantity(let pct, .percent) = pctVal,
                  case .quantity(let base, let baseUnit) = baseVal else {
                return nil
            }
            guard let ratio = DecimalMath.divide(pct, 100),
                  let result = DecimalMath.multiply(base, ratio) else { return nil }
            return .quantity(result, baseUnit)

        case .asPercentOf(let partExpr, let wholeExpr):
            guard let partVal = eval(partExpr, env: env),
                  let wholeVal = eval(wholeExpr, env: env) else { return nil }
            guard let ratio = evalRatio(partVal, wholeVal, rates: env.rates),
                  let pct = DecimalMath.multiply(ratio, 100) else {
                return nil
            }
            return .quantity(pct, .percent)

        case .convert(let inner, let targetUnit):
            // Special exact path for compound expressions like `3 ч 20 мин в мин`
            if case .compound(let parts) = inner, case .measure(let targetMeasure) = targetUnit {
                return evalCompound(parts, targetUnit: targetMeasure, env: env)
            }
            guard let val = eval(inner, env: env) else { return nil }
            return convertValue(val, to: targetUnit, rates: env.rates)
        }
    }

    private func evalCompound(
        _ parts: [Expr],
        targetUnit: MeasureUnit?,
        env: LineEvalEnv
    ) -> TallyValue? {
        guard !parts.isEmpty else { return nil }
        var baseSum: Decimal = 0
        var firstUnit: MeasureUnit? = nil

        for part in parts {
            guard let val = eval(part, env: env),
                  case .quantity(let amount, .measure(let unit)) = val else { return nil }
            if let existing = firstUnit {
                guard unit.dimension == existing.dimension else { return nil }
            } else {
                firstUnit = unit
            }
            guard let inBase = DecimalMath.multiply(amount, unit.toBaseFactor),
                  let nextSum = DecimalMath.add(baseSum, inBase) else { return nil }
            baseSum = nextSum
        }

        guard let defaultTarget = firstUnit else { return nil }
        let finalTarget = targetUnit ?? defaultTarget
        guard finalTarget.dimension == defaultTarget.dimension else { return nil }
        guard let converted = DecimalMath.divide(baseSum, finalTarget.toBaseFactor) else { return nil }
        return .quantity(converted, .measure(finalTarget))
    }

    private func evalAggregate(
        _ values: [TallyValue],
        average: Bool,
        rates: CurrencyRates
    ) -> TallyValue? {
        guard let first = values.first else { return nil }
        guard case .quantity(var total, let targetUnit) = first else { return nil }

        for val in values.dropFirst() {
            guard let converted = convertForAddition(val, to: targetUnit, rates: rates) else {
                return nil
            }
            guard let next = DecimalMath.add(total, converted) else { return nil }
            total = next
        }

        if average {
            guard let avg = DecimalMath.divide(total, Decimal(values.count)) else { return nil }
            return .quantity(avg, targetUnit)
        }
        return .quantity(total, targetUnit)
    }

    private func evalBinary(
        _ op: BinaryOp,
        lhs: TallyValue,
        rhs: TallyValue,
        rates: CurrencyRates
    ) -> TallyValue? {
        switch op {
        case .add:
            return evalAdd(lhs: lhs, rhs: rhs, rates: rates)
        case .sub:
            return evalSub(lhs: lhs, rhs: rhs, rates: rates)
        case .mul:
            return evalMul(lhs: lhs, rhs: rhs)
        case .div:
            return evalDiv(lhs: lhs, rhs: rhs, rates: rates)
        case .mod:
            return evalMod(lhs: lhs, rhs: rhs, rates: rates)
        case .pow:
            return evalPow(lhs: lhs, rhs: rhs)
        }
    }

    private func evalAdd(lhs: TallyValue, rhs: TallyValue, rates: CurrencyRates) -> TallyValue? {
        switch (lhs, rhs) {
        case (.date(let d), .quantity(let amount, .measure(let unit))):
            return addDuration(to: d, amount: amount, unit: unit, sign: 1)
        case (.quantity(let amount, .measure(let unit)), .date(let d)):
            return addDuration(to: d, amount: amount, unit: unit, sign: 1)

        case (.quantity(let a, .percent), .quantity(let b, .percent)):
            guard let res = DecimalMath.add(a, b) else { return nil }
            return .quantity(res, .percent)

        case (.quantity(let a, let unitA), .quantity(let pct, .percent)) where unitA != .percent:
            // A + p% = A * (1 + p/100)
            guard let frac = DecimalMath.divide(pct, 100),
                  let delta = DecimalMath.multiply(a, frac),
                  let res = DecimalMath.add(a, delta) else { return nil }
            return .quantity(res, unitA)

        case (.quantity(let a, let unitA), .quantity):
            guard let bInA = convertForAddition(rhs, to: unitA, rates: rates),
                  let res = DecimalMath.add(a, bInA) else { return nil }
            return .quantity(res, unitA)

        default:
            return nil
        }
    }

    private func evalSub(lhs: TallyValue, rhs: TallyValue, rates: CurrencyRates) -> TallyValue? {
        switch (lhs, rhs) {
        case (.date(let d), .quantity(let amount, .measure(let unit))):
            return addDuration(to: d, amount: amount, unit: unit, sign: -1)

        case (.date(let d1), .date(let d2)):
            let diff = d1.days(since: d2)
            return .quantity(Decimal(diff), .measure(.day))

        case (.quantity(let a, .percent), .quantity(let b, .percent)):
            guard let res = DecimalMath.subtract(a, b) else { return nil }
            return .quantity(res, .percent)

        case (.quantity(let a, let unitA), .quantity(let pct, .percent)) where unitA != .percent:
            // A - p% = A * (1 - p/100)
            guard let frac = DecimalMath.divide(pct, 100),
                  let delta = DecimalMath.multiply(a, frac),
                  let res = DecimalMath.subtract(a, delta) else { return nil }
            return .quantity(res, unitA)

        case (.quantity(let a, let unitA), .quantity):
            guard let bInA = convertForAddition(rhs, to: unitA, rates: rates),
                  let res = DecimalMath.subtract(a, bInA) else { return nil }
            return .quantity(res, unitA)

        default:
            return nil
        }
    }

    private func evalMul(lhs: TallyValue, rhs: TallyValue) -> TallyValue? {
        guard case .quantity(let a, let unitA) = lhs,
              case .quantity(let b, let unitB) = rhs else { return nil }

        switch (unitA, unitB) {
        case (.none, .none):
            guard let res = DecimalMath.multiply(a, b) else { return nil }
            return .quantity(res, .none)
        case (.none, .percent):
            guard let frac = DecimalMath.divide(b, 100),
                  let res = DecimalMath.multiply(a, frac) else { return nil }
            return .quantity(res, .none)
        case (.percent, .none):
            guard let frac = DecimalMath.divide(a, 100),
                  let res = DecimalMath.multiply(b, frac) else { return nil }
            return .quantity(res, .none)
        case (.percent, .percent):
            guard let prod = DecimalMath.multiply(a, b),
                  let res = DecimalMath.divide(prod, 100) else { return nil }
            return .quantity(res, .percent)
        case (.none, let u):
            guard let res = DecimalMath.multiply(a, b) else { return nil }
            return .quantity(res, u)
        case (let u, .none):
            guard let res = DecimalMath.multiply(a, b) else { return nil }
            return .quantity(res, u)
        case (let u, .percent):
            guard let frac = DecimalMath.divide(b, 100),
                  let res = DecimalMath.multiply(a, frac) else { return nil }
            return .quantity(res, u)
        case (.percent, let u):
            guard let frac = DecimalMath.divide(a, 100),
                  let res = DecimalMath.multiply(b, frac) else { return nil }
            return .quantity(res, u)
        default:
            // Product of two dimensional quantities is empty in v1.
            return nil
        }
    }

    private func evalDiv(lhs: TallyValue, rhs: TallyValue, rates: CurrencyRates) -> TallyValue? {
        guard case .quantity(let a, let unitA) = lhs,
              case .quantity(let b, let unitB) = rhs else { return nil }
        if b == 0 { return nil }

        switch (unitA, unitB) {
        case (.none, .none):
            guard let res = DecimalMath.divide(a, b) else { return nil }
            return .quantity(res, .none)
        case (let u, .none):
            guard let res = DecimalMath.divide(a, b) else { return nil }
            return .quantity(res, u)
        case (let u, .percent) where u != .percent:
            guard let frac = DecimalMath.divide(b, 100),
                  let res = DecimalMath.divide(a, frac) else { return nil }
            return .quantity(res, u)
        case (.percent, .percent):
            guard let res = DecimalMath.divide(a, b) else { return nil }
            return .quantity(res, .none)
        default:
            guard let ratio = evalRatio(lhs, rhs, rates: rates) else { return nil }
            return .quantity(ratio, .none)
        }
    }

    private func evalMod(lhs: TallyValue, rhs: TallyValue, rates: CurrencyRates) -> TallyValue? {
        guard case .quantity(let a, let unitA) = lhs,
              case .quantity = rhs else { return nil }
        guard let bInA = convertForAddition(rhs, to: unitA, rates: rates) else { return nil }
        guard let res = DecimalMath.modulo(a, bInA) else { return nil }
        return .quantity(res, unitA)
    }

    private func evalPow(lhs: TallyValue, rhs: TallyValue) -> TallyValue? {
        guard case .quantity(let a, .none) = lhs,
              case .quantity(let b, .none) = rhs else { return nil }
        guard let res = DecimalMath.power(a, b) else { return nil }
        return .quantity(res, .none)
    }

    private func evalRatio(_ lhs: TallyValue, _ rhs: TallyValue, rates: CurrencyRates) -> Decimal? {
        guard case .quantity(let a, let unitA) = lhs,
              case .quantity(let b, let unitB) = rhs else { return nil }
        if b == 0 { return nil }
        if unitA == unitB {
            return DecimalMath.divide(a, b)
        }
        guard let bInA = convertForAddition(rhs, to: unitA, rates: rates), bInA != 0 else {
            return nil
        }
        return DecimalMath.divide(a, bInA)
    }

    private func convertForAddition(
        _ val: TallyValue,
        to targetUnit: UnitKind,
        rates: CurrencyRates
    ) -> Decimal? {
        guard case .quantity(let amount, let srcUnit) = val else { return nil }
        switch (srcUnit, targetUnit) {
        case (.none, .none):
            return amount
        case (.percent, .percent):
            return amount
        case (.currency(let src), .currency(let dst)):
            return rates.convert(amount, from: src, to: dst)
        case (.measure(let src), .measure(let dst)):
            return MeasureUnit.convert(amount, from: src, to: dst)
        default:
            return nil
        }
    }

    private func convertValue(
        _ val: TallyValue,
        to targetUnit: UnitKind,
        rates: CurrencyRates
    ) -> TallyValue? {
        guard case .quantity(let amount, let srcUnit) = val else { return nil }
        switch (srcUnit, targetUnit) {
        case (.currency(let src), .currency(let dst)):
            guard let converted = rates.convert(amount, from: src, to: dst) else { return nil }
            return .quantity(converted, .currency(dst))
        case (.measure(let src), .measure(let dst)):
            guard let converted = MeasureUnit.convert(amount, from: src, to: dst) else { return nil }
            return .quantity(converted, .measure(dst))
        default:
            return nil
        }
    }

    private func addDuration(
        to date: CalendarDate,
        amount: Decimal,
        unit: MeasureUnit,
        sign: Int
    ) -> TallyValue? {
        switch unit {
        case .day:
            guard let days = DecimalMath.exactInt(amount) else { return nil }
            guard let res = date.addingDays(days * sign) else { return nil }
            return .date(res)
        case .week:
            guard let weeks = DecimalMath.exactInt(amount) else {
                // Check if fractional weeks equals exact days (e.g. `1.5` won't, `2/7` would)
                guard let daysDec = DecimalMath.multiply(amount, 7),
                      let days = DecimalMath.exactInt(daysDec),
                      let res = date.addingDays(days * sign) else { return nil }
                return .date(res)
            }
            guard let res = date.addingWeeks(weeks * sign) else { return nil }
            return .date(res)
        case .month:
            guard let months = DecimalMath.exactInt(amount) else { return nil }
            guard let res = date.addingMonths(months * sign) else { return nil }
            return .date(res)
        case .year:
            guard let years = DecimalMath.exactInt(amount) else {
                // Support e.g. `1.5 years` = 18 months
                guard let monthsDec = DecimalMath.multiply(amount, 12),
                      let months = DecimalMath.exactInt(monthsDec),
                      let res = date.addingMonths(months * sign) else { return nil }
                return .date(res)
            }
            guard let res = date.addingYears(years * sign) else { return nil }
            return .date(res)
        default:
            return nil
        }
    }
}
