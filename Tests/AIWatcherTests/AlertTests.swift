import Foundation
import XCTest
@testable import AIWatcher

final class PlanAlertTests: XCTestCase {
    private func due(_ percent: Double, resets: Double = 100_000, _ marks: inout [String: PlanAlerts.Mark]) -> [Int] {
        PlanAlerts.due([PlanLimit(id: "s", label: "Session (5 h)", percent: percent, resetsAt: Date(timeIntervalSince1970: resets))],
                       marks: &marks).map(\.level)
    }

    func testEachLevelIsAnnouncedOnce() {
        var marks: [String: PlanAlerts.Mark] = [:]
        XCTAssertEqual(due(79.9, &marks), [])
        XCTAssertEqual(due(80, &marks), [80])
        XCTAssertEqual(due(90, resets: 100_000.4, &marks), [])     // the reset time shifts a little between readings
        XCTAssertEqual(due(95, &marks), [95])
        XCTAssertEqual(due(99, &marks), [])
    }

    func testAJumpPastBothLevelsIsOneAlert() {
        var marks: [String: PlanAlerts.Mark] = [:]
        XCTAssertEqual(due(97, &marks), [95])
        XCTAssertEqual(due(97, &marks), [])
    }

    func testANewWindowStartsOver() {
        var marks: [String: PlanAlerts.Mark] = [:]
        XCTAssertEqual(due(85, &marks), [80])
        XCTAssertEqual(due(85, resets: 118_000, &marks), [80])     // five hours later
    }
}

final class RepoClashTests: XCTestCase {
    private func group(_ states: [RawState]) -> SessionGroup {
        SessionGroup(id: "g", name: "repo", host: nil, sessions: states.map {
            (Session(host: nil, kind: .claude, sessionId: UUID().uuidString, cwd: "/r", project: "/r", title: "t", model: nil,
                     contextTokens: nil, contextWindow: nil, pid: nil, memoryMB: nil, preview: nil, state: $0,
                     updatedAt: Date(), startedAt: Date()), .working)
        })
    }

    func testOnlyAgentsInTheMiddleOfATurnCount() {
        XCTAssertNil(group([.busy, .idle, .idle]).clash)
        XCTAssertEqual(group([.busy, .waiting, .idle]).clash, "2 agents active in this repo")
    }
}

final class HotKeyTests: XCTestCase {
    func testChoicesMapToCarbonModifiers() {
        // Carbon's masks: command 256, option 2048, control 4096.
        XCTAssertEqual(["⌃⌥D", "⌥⌘A", "⌃⌥⌘D"].map(HotKey.modifiers), [6144, 2304, 6400])
    }
}
