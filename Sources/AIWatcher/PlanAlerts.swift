import Foundation

/// Decides when a Claude plan limit is worth a notification: once at 80% and once at 95%
/// of each limit, for each of its windows.
enum PlanAlerts {
    static let levels = [80, 95]

    /// The highest level already announced for a limit, in the window that ends at `resetsAt`.
    struct Mark: Codable, Equatable {
        var resetsAt: Double
        var level: Int
    }

    /// The limits to announce now. `marks` is updated so each is announced once.
    static func due(_ limits: [PlanLimit], marks: inout [String: Mark]) -> [(limit: PlanLimit, level: Int)] {
        var out: [(limit: PlanLimit, level: Int)] = []
        for limit in limits {
            let ends = limit.resetsAt?.timeIntervalSince1970 ?? 0
            // The reset time shifts by fractions of a second between readings; a new window is hours away.
            if let mark = marks[limit.label], abs(mark.resetsAt - ends) > 1800 { marks[limit.label] = nil }
            guard let level = levels.last(where: { limit.percent >= Double($0) }),
                  level > marks[limit.label]?.level ?? 0 else { continue }
            marks[limit.label] = Mark(resetsAt: ends, level: level)
            out.append((limit, level))
        }
        return out
    }

    static func text(_ limit: PlanLimit) -> String {
        var text = "\(Int(limit.percent.rounded()))% used."
        if let date = limit.resetsAt {
            let day = Calendar.current.isDateInToday(date) ? "" : date.formatted(.dateTime.weekday(.wide)) + " "
            text += " Resets \(day)at \(date.formatted(date: .omitted, time: .shortened))."
        }
        return text
    }
}
