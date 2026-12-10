import Foundation

/// Convenience facade around `TallySheetEvaluator`.
public struct TallyEngine: Sendable {
    private let evaluator = TallySheetEvaluator()

    public init() {}

    public func evaluate(sheet: String, context: EvaluationContext = EvaluationContext()) -> [LineResult] {
        evaluator.evaluate(sheet: sheet, context: context)
    }

    public func evaluateCLI(sheet: String, context: EvaluationContext = EvaluationContext()) -> [String] {
        evaluator.evaluate(sheet: sheet, context: context).map(\.cliString)
    }
}
