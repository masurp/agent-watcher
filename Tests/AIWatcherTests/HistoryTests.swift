import Foundation
import XCTest
@testable import AIWatcher

/// The history file format, shared with the Python recorder.
final class HistoryRowTests: XCTestCase {
    func testReadsALineTheRecorderWrote() {
        // Written by the recorder on the server: 1.5% CPU, 0.3 W chip power, three Hermes processes.
        let row = HistoryRow(line: "1796933128,1.5,0.0,24.9,36.7,0.3,1,0,0.0,0,0.0,3,0.0")
        XCTAssertEqual(row, HistoryRow(time: 1796933128, cpu: 1.5, gpu: 0, temp: 24.9, mem: 36.7, watts: 0.3,
                                       chipOnly: true, agents: [.hermes: AgentLoad(count: 3, cpu: 0)]))
    }

    func testUnknownValuesStayUnknown() {
        let row = HistoryRow(line: "60,,,,,,0,2,7.5,0,0.0,0,0.0")
        XCTAssertEqual(row, HistoryRow(time: 60, agents: [.claude: AgentLoad(count: 2, cpu: 7.5)]))
        XCTAssertNil(row?.watts)
    }

    func testWritesTheSameFormat() {
        let row = HistoryRow(time: 1796933128.9, cpu: 12.34, gpu: nil, temp: 44.71, mem: 25.2, watts: 7.6,
                             chipOnly: false, agents: [.claude: AgentLoad(count: 7, cpu: 0.1), .pi: AgentLoad(count: 1, cpu: 0)])
        XCTAssertEqual(row.line, "1796933128,12.3,,44.7,25.2,7.6,0,7,0.1,1,0.0,0,0.0")
    }

    func testTornAndForeignLinesAreSkipped() {
        let text = "60,1.0,,,,,0,0,0.0,0,0.0,0,0.0\n1796933128,1.5,0.0,24\nhello\n\n120,2.0,,,,,0,0,0.0,0,0.0,0,0.0\n"
        XCTAssertEqual(HistoryRow.parse(text).map(\.time), [60, 120])
    }
}

final class MinuteAveragerTests: XCTestCase {
    private func sample(_ second: Double, cpu: Double?, watts: Double? = nil) -> MetricSample {
        MetricSample(date: Date(timeIntervalSince1970: second), cpu: cpu, gpu: nil, temp: nil, memUsed: nil, memTotal: nil,
                     power: watts.map { PowerSample(total: $0) })
    }

    func testAMinuteIsAveragedWhenTheNextOneStarts() {
        var a = MinuteAverager()
        // Minute 10 (600..659 s): CPU 10, unknown, 30 -> mean of the known ones, 20. Watts 8 and 12 -> 10.
        XCTAssertNil(a.add(sample(600, cpu: 10, watts: 8), agents: [.claude: AgentLoad(count: 2, cpu: 1)]))
        XCTAssertNil(a.add(sample(620, cpu: nil), agents: [.claude: AgentLoad(count: 3, cpu: 0.5), .pi: AgentLoad(count: 0, cpu: 0)]))
        XCTAssertNil(a.add(sample(659, cpu: 30, watts: 12), agents: nil))
        let row = a.add(sample(660, cpu: 99), agents: nil)
        XCTAssertEqual(row, HistoryRow(time: 600, cpu: 20, watts: 10,
                                       agents: [.claude: AgentLoad(count: 3, cpu: 1)]))
        // The next minute starts clean: only the 99.
        XCTAssertEqual(a.add(sample(725, cpu: 1), agents: nil), HistoryRow(time: 660, cpu: 99))
    }
}

final class HistoryMathTests: XCTestCase {
    func testEnergyCountsOneMinutePerRow() {
        // 60 minutes at 100 W is 0.1 kWh; a row without a reading adds nothing.
        var rows = (0..<60).map { HistoryRow(time: Double($0 * 60), watts: 100) }
        rows.append(HistoryRow(time: 3600))
        XCTAssertEqual(HistoryMath.kWh(rows), 0.1, accuracy: 1e-9)
        XCTAssertEqual(HistoryMath.kWh([]), 0)
    }

    func testBucketsAverageAndLeaveGaps() {
        let rows = [HistoryRow(time: 0, cpu: 10, watts: 4), HistoryRow(time: 60, cpu: 30),
                    HistoryRow(time: 900, cpu: 50, watts: 6)]
        let buckets = HistoryMath.buckets(rows, seconds: 300)
        // 0..299 s holds two rows; 300..899 holds none and is left out; 900.. holds one.
        XCTAssertEqual(buckets, [
            HistoryBucket(start: Date(timeIntervalSince1970: 0), cpu: 20, watts: 4, minutes: 2),
            HistoryBucket(start: Date(timeIntervalSince1970: 900), cpu: 50, watts: 6, minutes: 1),
        ])
        XCTAssertEqual(HistoryMath.buckets(rows, seconds: 0), [])
    }

    func testRunningHoursCountAMinuteOnceAcrossMachines() {
        let hermes: [AgentKind: AgentLoad] = [.hermes: AgentLoad(count: 1, cpu: 0)]
        // Hermes on the server for minutes 0..29, and on the Mac for minutes 20..39: 40 different minutes.
        let server = (0..<30).map { HistoryRow(time: Double($0 * 60), agents: hermes) }
        let mac = (20..<40).map { HistoryRow(time: Double($0 * 60 + 5), agents: hermes) }
        XCTAssertEqual(HistoryMath.runningHours([server, mac]), [.hermes: 40.0 / 60])
    }
}

final class HistoryStoreTests: XCTestCase {
    func testAppendedRowsComeBackSortedAndSinceTheDate() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HistoryStore(folder: folder)
        for t in [120.0, 60.0, 180.0] { store.append(HistoryRow(time: t, cpu: t), key: "") }
        store.append(HistoryRow(time: 60, cpu: 1), key: "server")
        XCTAssertEqual(store.load(key: "", since: Date(timeIntervalSince1970: 100)).map(\.time), [120, 180])
        XCTAssertEqual(store.load(key: "server", since: .distantPast).map(\.cpu), [1])
        XCTAssertEqual(store.load(key: "other", since: .distantPast), [])
    }
}

final class DashboardSummaryTests: XCTestCase {
    private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    // 2026-12-10 12:00 UTC = day 20797 after 1970-01-01, plus 12 hours.
    private let now = Date(timeIntervalSince1970: 20797 * 86400 + 12 * 3600)
    private func day(_ back: Int, hour: Int = 9) -> Double { Double((20797 - back) * 86400 + hour * 3600) }

    private func event(_ agent: AgentKind, _ session: String, _ hour: Double, model: String, project: String = "p",
                       input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0, messages: Int = 1) -> UsageEvent {
        UsageEvent(host: "", agent: agent, session: session, project: project,
                   row: UsageRow(hour: hour, model: model, input: input, output: output, cacheRead: cacheRead,
                                 cacheWrite: cacheWrite, messages: messages))
    }

    private func summary(_ events: [UsageEvent], rows: [String: [HistoryRow]] = [:], agents: Set<AgentKind> = [.claude, .pi, .hermes],
                         split: TokenSplit = .agent) -> DashboardSummary {
        DashboardSummary.make(events: events, rows: rows, keys: ["", "server"], range: .week, now: now,
                              agents: agents, split: split, price: 0.5, calendar: utc)
    }

    func testTotalsFilterByAgentAndTime() {
        let events = [
            event(.claude, "a", day(0), model: "opus", input: 100, output: 20, cacheRead: 1000, cacheWrite: 5, messages: 3),
            event(.claude, "a", day(1), model: "opus", input: 10, messages: 1),
            event(.pi, "b", day(1), model: "qwen", input: 7, output: 3, messages: 2),
            event(.claude, "old", day(30), model: "opus", input: 999_999),          // before the week
        ]
        let all = summary(events)
        XCTAssertEqual(all.billed, 125 + 10 + 10)           // cache reads are not billed
        XCTAssertEqual(all.cacheRead, 1000)
        XCTAssertEqual(all.replies, 6)
        XCTAssertEqual(all.sessions, 2)
        let pi = summary(events, agents: [.pi])
        XCTAssertEqual([pi.billed, pi.replies, pi.sessions], [10, 2, 1])
        XCTAssertEqual(pi.models, [Ranked(name: "qwen", value: 10)])
    }

    func testBarsPerDayAndSeries() {
        let events = [
            event(.claude, "a", day(1, hour: 9), model: "opus", input: 100),
            event(.claude, "a", day(1, hour: 15), model: "opus", output: 50),
            event(.pi, "b", day(1, hour: 9), model: "qwen", input: 7),
            event(.claude, "c", day(0, hour: 3), model: "haiku", cacheRead: 40, cacheWrite: 2),
        ]
        let yesterday = Date(timeIntervalSince1970: day(1, hour: 0)), today = Date(timeIntervalSince1970: day(0, hour: 0))
        XCTAssertEqual(summary(events).tokens, [
            SeriesPoint(date: yesterday, series: "Claude", value: 150), SeriesPoint(date: yesterday, series: "pi", value: 7),
            SeriesPoint(date: today, series: "Claude", value: 2),
        ])
        // By type, cache reads appear as their own series.
        XCTAssertEqual(summary(events, split: .type).tokens.filter { $0.date == today }, [
            SeriesPoint(date: today, series: "Cache write", value: 2), SeriesPoint(date: today, series: "Cache read", value: 40),
        ])
        // Sessions: two different ones yesterday for Claude? No: "a" twice is one session.
        XCTAssertEqual(summary(events).sessionPoints.first, SeriesPoint(date: yesterday, series: "Claude", value: 1))
    }

    func testEnergyCostAndRunningHours() {
        let hermes: [AgentKind: AgentLoad] = [.hermes: AgentLoad(count: 3, cpu: 0)]
        // The Mac: 120 minutes at 50 W = 0.1 kWh. The server: 60 minutes at 10 W chip power = 0.01 kWh.
        let mac = (0..<120).map { HistoryRow(time: day(1) + Double($0 * 60), watts: 50) }
        let server = (0..<60).map { HistoryRow(time: day(1) + Double($0 * 60), watts: 10, chipOnly: true, agents: hermes) }
        let s = summary([], rows: ["": mac, "server": server])
        XCTAssertEqual(s.kWh, 0.11, accuracy: 1e-9)
        XCTAssertEqual(s.cost, 0.055, accuracy: 1e-9)        // at 0.50 per kWh
        XCTAssertEqual(s.chipOnly, ["server"])
        XCTAssertEqual(s.runningHours, [.hermes: 1])
        XCTAssertEqual(s.energy.map(\.value).reduce(0, +), 0.11, accuracy: 1e-9)
        // With Hermes filtered out, its running time is gone; the machines' energy is not.
        let noHermes = summary([], rows: ["": mac, "server": server], agents: [.claude])
        XCTAssertEqual(noHermes.runningHours, [:])
        XCTAssertEqual(noHermes.kWh, 0.11, accuracy: 1e-9)
    }
}

final class UsageHistoryTests: XCTestCase {
    func testARescannedFileReplacesItsOldRowsAndOthersAreKept() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        let history = UsageHistory(url: url)
        let first = UsageFile(id: "s1.jsonl", agent: "claude", project: "p", rows: [UsageRow(hour: 3600, model: "opus", input: 10, messages: 1)])
        let gone = UsageFile(id: "deleted-later.jsonl", agent: "pi", project: "q", rows: [UsageRow(hour: 0, model: "qwen", input: 5, messages: 1)])
        history.merge([first, gone], host: "", now: 100)
        // s1 grew: the new scan holds its full content again, so it replaces, not adds.
        let grown = UsageFile(id: "s1.jsonl", agent: "claude", project: "p", rows: [UsageRow(hour: 3600, model: "opus", input: 25, messages: 2)])
        history.merge([grown], host: "", now: 200)
        // The same file name on another machine is a different file.
        history.merge([first], host: "server", now: 50)
        let events = history.events()
        XCTAssertEqual(events.count, 3)
        XCTAssertEqual(events.filter { $0.host == "" }.map(\.row.input).sorted(), [5, 25])
        XCTAssertEqual(events.filter { $0.host == "server" }.map(\.row.input), [10])
    }

    func testRowsDecodeFromTheScannersArrays() throws {
        let json = #"{"now": 5, "files": [{"id": "a", "agent": "pi", "project": "p", "rows": [[3600, "qwen", 1, 2, 3, 4, 5]]}]}"#
        struct Output: Decodable { let files: [UsageFile] }
        let file = try JSONDecoder().decode(Output.self, from: Data(json.utf8)).files[0]
        XCTAssertEqual(file.rows, [UsageRow(hour: 3600, model: "qwen", input: 1, output: 2, cacheRead: 3, cacheWrite: 4, messages: 5)])
        XCTAssertEqual(file.rows[0].billed, 1 + 2 + 4)
        XCTAssertEqual(try JSONDecoder().decode(UsageFile.self, from: JSONEncoder().encode(file)), file)
    }
}

final class EnergyOverviewTests: XCTestCase {
    private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    // 2026-12-10 12:00 UTC, as in DashboardSummaryTests.
    private let now = Date(timeIntervalSince1970: 20797 * 86400 + 12 * 3600)

    func testSpansCoverageAndPace() {
        let end = now.timeIntervalSince1970
        // The Mac: 60 minutes at 60 W ending now = 0.06 kWh, all inside the last 24 hours.
        let mac = (1...60).map { HistoryRow(time: end - Double($0 * 60), watts: 60) }
        // The server: 10 W chip power every minute for the last 2 days = 2880 minutes = 0.48 kWh.
        let server = (1...2880).map { HistoryRow(time: end - Double($0 * 60), watts: 10, chipOnly: true) }
        let o = EnergyOverview.make(rows: ["": mac, "server": server], keys: ["", "server"], now: now, price: 0.5, calendar: utc)
        XCTAssertEqual(o.chipOnly, ["server"])
        let day = o.spans[0], all = o.spans[3]
        XCTAssertEqual(day.kWh["This Mac"]!, 0.06, accuracy: 1e-9)
        XCTAssertEqual(day.kWh["server"]!, 0.24, accuracy: 1e-9)       // 1440 minutes of the 2880
        XCTAssertEqual(day.measuredHours["This Mac"]!, 1, accuracy: 1e-9)
        XCTAssertEqual(all.kWh["server"]!, 0.48, accuracy: 1e-9)
        XCTAssertEqual(all.total, 0.54, accuracy: 1e-9)
        XCTAssertEqual(o.averageWatts["server"]!, 10, accuracy: 1e-9)
        // Pace: 0.48 kWh over (2880 - 1) minutes of history, about 2 days -> 0.24 kWh a day -> ~87.6 kWh a year.
        XCTAssertEqual(o.perYear["server"]!, 0.48 / (2879.0 / 1440) * 365, accuracy: 1e-6)
        // Weekly totals add up to everything in the last 12 weeks.
        XCTAssertEqual(o.weeks.map(\.value).reduce(0, +), 0.54, accuracy: 1e-9)
    }

    func testAnOccasionalChipReadingDoesNotMakeAMachineChipOnly() {
        let rows = (0..<10).map { HistoryRow(time: Double($0 * 60), watts: 12, chipOnly: $0 < 3) }
        XCTAssertFalse(HistoryMath.mostlyChipOnly(rows))                // 3 of 10
        XCTAssertTrue(HistoryMath.mostlyChipOnly(rows.map { var r = $0; r.chipOnly = true; return r }))
        XCTAssertFalse(HistoryMath.mostlyChipOnly([HistoryRow(time: 0, chipOnly: true)]))   // no watts at all
    }
}

final class ModelSplitTests: XCTestCase {
    func testEachAgentKeepsItsLargestModels() {
        let now = Date(timeIntervalSince1970: 20797 * 86400 + 12 * 3600)
        let hour = Double(20797 * 86400)
        func e(_ agent: AgentKind, _ model: String, _ tokens: Int) -> UsageEvent {
            UsageEvent(host: "", agent: agent, session: model, project: "p",
                       row: UsageRow(hour: hour, model: model, input: tokens, messages: 1))
        }
        // Claude's three models all dwarf pi's: pi's two largest must still get their own series.
        let events = [e(.claude, "fable", 9_000_000), e(.claude, "opus", 5_000_000), e(.claude, "haiku", 100_000),
                      e(.pi, "inkling", 900_000), e(.pi, "qwen4", 190_000), e(.pi, "gemma", 40_000),
                      e(.claude, "<synthetic>", 0)]
        let s = DashboardSummary.make(events: events, rows: [:], keys: [""], range: .week, now: now,
                                      agents: [.claude, .pi], split: .model, price: 0.3)
        XCTAssertEqual(s.tokenSeries, ["fable", "opus", "haiku", "inkling", "qwen4", "gemma"])
        XCTAssertEqual(s.models.map(\.name), ["fable", "opus", "inkling", "qwen4", "haiku", "gemma"])
        XCTAssertEqual(s.models.first { $0.name == "qwen4" }?.agent, .pi)
        // Only pi selected: its three models are all there.
        let pi = DashboardSummary.make(events: events, rows: [:], keys: [""], range: .week, now: now,
                                       agents: [.pi], split: .model, price: 0.3)
        XCTAssertEqual(pi.tokenSeries, ["inkling", "qwen4", "gemma"])
    }

    func testTokensFollowTheMachineChoice() {
        let now = Date(timeIntervalSince1970: 20797 * 86400 + 12 * 3600)
        func e(_ host: String, _ tokens: Int) -> UsageEvent {
            UsageEvent(host: host, agent: .pi, session: host, project: "p",
                       row: UsageRow(hour: Double(20797 * 86400), model: "m", input: tokens, messages: 1))
        }
        func billed(_ machine: String?) -> Int {
            DashboardSummary.make(events: [e("", 10), e("server", 200), e("old-host", 3000)], rows: [:], keys: [""], range: .week,
                                  now: now, agents: [.pi], split: .agent, price: 0.3, machine: machine).billed
        }
        XCTAssertEqual([billed(""), billed("server"), billed(nil)], [10, 200, 3210])
    }

    func testNewestModelIsNamedThoughSmall() {
        let now = Date(timeIntervalSince1970: 20797 * 86400 + 12 * 3600)
        func e(_ model: String, _ tokens: Int, daysAgo: Int) -> UsageEvent {
            UsageEvent(host: "", agent: .claude, session: model, project: "p",
                       row: UsageRow(hour: Double((20797 - daysAgo) * 86400), model: model, input: tokens, messages: 1))
        }
        let events = [e("a", 9000, daysAgo: 5), e("b", 8000, daysAgo: 5), e("c", 7000, daysAgo: 5),
                      e("d", 6000, daysAgo: 5), e("e", 5000, daysAgo: 5), e("new", 10, daysAgo: 0)]
        let s = DashboardSummary.make(events: events, rows: [:], keys: [""], range: .week, now: now,
                                      agents: [.claude], split: .model, price: 0.3)
        XCTAssertEqual(s.tokenSeries, ["a", "b", "c", "new", DashboardSummary.otherModels])
    }
}

final class PlanLimitsTests: XCTestCase {
    private let now = ISO8601DateFormatter().date(from: "2026-12-16T12:00:00Z")!

    func testReadsLimitsArray() throws {
        let json = """
        {"cachedUsageUtilization":{"fetchedAtMs":1797418906139,"utilization":{"limits":[
          {"kind":"session","percent":53,"percent_precise":52.4,"resets_at":"2026-12-16T13:10:00.091579+00:00","scope":null},
          {"kind":"weekly_all","percent":7,"resets_at":"2026-12-23T02:00:00+00:00","scope":null},
          {"kind":"weekly_scoped","percent":13,"percent_precise":12.7,"resets_at":"2026-12-23T02:00:00+00:00",
           "scope":{"model":{"display_name":"Fable"}}}]}}}
        """
        let l = try XCTUnwrap(PlanLimitsReader.parse(Data(json.utf8), now: now))
        XCTAssertEqual(l.items.map(\.label), ["Session (5 h)", "Week · all models", "Week · Fable"])
        XCTAssertEqual(l.items.map(\.percent), [52.4, 7, 12.7])
        XCTAssertEqual(l.fetched.timeIntervalSince1970, 1797418906.139, accuracy: 0.01)
    }

    func testResetWindowCountsAsZero() throws {
        let json = """
        {"cachedUsageUtilization":{"utilization":{"five_hour":{"utilization":80,"resets_at":"2026-12-16T11:00:00+00:00"},
          "seven_day":{"utilization":30,"resets_at":"2026-12-20T11:00:00+00:00"}}}}
        """
        let l = try XCTUnwrap(PlanLimitsReader.parse(Data(json.utf8), now: now))
        XCTAssertEqual(l.items.map(\.percent), [0, 30])
    }

    func testNoCacheGivesNil() {
        XCTAssertNil(PlanLimitsReader.parse(Data(#"{"other":1}"#.utf8), now: now))
    }
}
