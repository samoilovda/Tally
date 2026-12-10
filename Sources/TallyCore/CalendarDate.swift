import Foundation

/// A pure proleptic Gregorian calendar date without timezones or DST shifts.
public struct CalendarDate: Equatable, Hashable, Comparable, Sendable {
    public let year: Int
    public let month: Int
    public let day: Int

    public init?(year: Int, month: Int, day: Int) {
        guard year >= 1 && year <= 9999 else { return nil }
        guard month >= 1 && month <= 12 else { return nil }
        let maxDay = Self.daysInMonth(year: year, month: month)
        guard day >= 1 && day <= maxDay else { return nil }
        self.year = year
        self.month = month
        self.day = day
    }

    /// Parses `YYYY-MM-DD`.
    public init?(isoString: String) {
        let parts = isoString.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) else {
            return nil
        }
        self.init(year: y, month: m, day: d)
    }

    /// Parses `DD.MM.YYYY`.
    public init?(dmyString: String) {
        let parts = dmyString.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 2, parts[1].count == 2, parts[2].count == 4,
              let d = Int(parts[0]), let m = Int(parts[1]), let y = Int(parts[2]) else {
            return nil
        }
        self.init(year: y, month: m, day: d)
    }

    public static func todayLocal() -> CalendarDate {
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return CalendarDate(
            year: comps.year ?? 2026,
            month: comps.month ?? 1,
            day: comps.day ?? 1
        ) ?? CalendarDate(year: 2026, month: 1, day: 1)!
    }

    public static func isLeapYear(_ year: Int) -> Bool {
        (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
    }

    public static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2: return isLeapYear(year) ? 29 : 28
        default: return 0
        }
    }

    /// Howard Hinnant's civil-to-days algorithm (days since 1970-01-01).
    public var daysSinceEpoch: Int {
        let y = year - (month <= 2 ? 1 : 0)
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    /// Howard Hinnant's days-to-civil algorithm.
    public static func from(daysSinceEpoch z: Int) -> CalendarDate? {
        let shifted = z + 719_468
        let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
        let doe = shifted - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp + (mp < 10 ? 3 : -9)
        let finalYear = y + (m <= 2 ? 1 : 0)
        return CalendarDate(year: finalYear, month: m, day: d)
    }

    public func addingDays(_ days: Int) -> CalendarDate? {
        let (sum, overflow) = daysSinceEpoch.addingReportingOverflow(days)
        guard !overflow else { return nil }
        return CalendarDate.from(daysSinceEpoch: sum)
    }

    public func addingWeeks(_ weeks: Int) -> CalendarDate? {
        let (days, overflow) = weeks.multipliedReportingOverflow(by: 7)
        guard !overflow else { return nil }
        return addingDays(days)
    }

    public func addingMonths(_ months: Int) -> CalendarDate? {
        let baseMonths = year * 12 + (month - 1)
        let (totalMonths, overflow) = baseMonths.addingReportingOverflow(months)
        guard !overflow, totalMonths >= 12 else { return nil }
        let newYear = totalMonths / 12
        let newMonth = (totalMonths % 12) + 1
        let clampedDay = min(day, Self.daysInMonth(year: newYear, month: newMonth))
        return CalendarDate(year: newYear, month: newMonth, day: clampedDay)
    }

    public func addingYears(_ years: Int) -> CalendarDate? {
        let (months, overflow) = years.multipliedReportingOverflow(by: 12)
        guard !overflow else { return nil }
        return addingMonths(months)
    }

    public func days(since other: CalendarDate) -> Int {
        daysSinceEpoch - other.daysSinceEpoch
    }

    public var isoString: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    public var russianString: String {
        String(format: "%02d.%02d.%04d", day, month, year)
    }

    public static func < (lhs: CalendarDate, rhs: CalendarDate) -> Bool {
        lhs.daysSinceEpoch < rhs.daysSinceEpoch
    }
}
