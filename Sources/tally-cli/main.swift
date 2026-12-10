import Foundation
import TallyCore

@main
struct TallyCLI {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        var nowDate = CalendarDate.todayLocal()
        var rates = CurrencyRates.empty
        var inputPath: String?

        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--now", i + 1 < args.count {
                if let parsed = CalendarDate(isoString: args[i + 1]) {
                    nowDate = parsed
                }
                i += 2
            } else if arg == "--rates", i + 1 < args.count {
                let ratesPath = args[i + 1]
                if let data = try? Data(contentsOf: URL(fileURLWithPath: ratesPath)),
                   let parsedRates = try? CurrencyRates.decode(from: data) {
                    rates = parsedRates
                }
                i += 2
            } else if !arg.hasPrefix("-") {
                inputPath = arg
                i += 1
            } else {
                i += 1
            }
        }

        let content: String
        if let path = inputPath {
            guard let fileContent = try? String(contentsOfFile: path, encoding: .utf8) else {
                exit(0)
            }
            content = fileContent
        } else {
            let data = FileHandle.standardInput.readDataToEndOfFile()
            content = String(data: data, encoding: .utf8) ?? ""
        }

        let engine = TallyEngine()
        let context = EvaluationContext(today: nowDate, rates: rates)
        let lines = engine.evaluateCLI(sheet: content, context: context)

        let output = lines.joined(separator: "\n") + "\n"
        if let outData = output.data(using: .utf8) {
            FileHandle.standardOutput.write(outData)
        }
        exit(0)
    }
}
