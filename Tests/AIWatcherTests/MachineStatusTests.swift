import Foundation
import XCTest
@testable import AIWatcher

/// Thresholds that decide when the machine page turns yellow or red.
/// Expected values follow the stated rules, checked at and either side of each boundary.
final class LevelTests: XCTestCase {
    func testStorageThresholds() {
        // Rule: yellow below 15% free, red below 5%. Total 1000 GB, so 150 and 50 GB are the lines.
        XCTAssertEqual(Level.storage(free: 151, total: 1000), .ok)
        XCTAssertEqual(Level.storage(free: 150, total: 1000), .ok)        // exactly 15%: not below
        XCTAssertEqual(Level.storage(free: 149, total: 1000), .warn)
        XCTAssertEqual(Level.storage(free: 50, total: 1000), .warn)       // exactly 5%: not below
        XCTAssertEqual(Level.storage(free: 49, total: 1000), .critical)
        XCTAssertEqual(Level.storage(free: 0, total: 1000), .critical)
    }

    func testStorageWithoutATotalIsNotAnAlarm() {
        // An unreadable volume must not show as a full disk.
        XCTAssertEqual(Level.storage(free: 0, total: 0), .ok)
    }

    func testPressureNames() {
        // The three names the script emits, plus a missing reading.
        XCTAssertEqual(Level.pressure("normal"), .ok)
        XCTAssertEqual(Level.pressure("warning"), .warn)
        XCTAssertEqual(Level.pressure("critical"), .critical)
        XCTAssertEqual(Level.pressure(nil), .ok)
    }

    func testBatteryThresholds() {
        // Rule: on battery, yellow below 20%, red below 10%; plugged in is always fine.
        XCTAssertEqual(Level.battery(BatteryState(percent: 20, onBattery: true)), .ok)
        XCTAssertEqual(Level.battery(BatteryState(percent: 19, onBattery: true)), .warn)
        XCTAssertEqual(Level.battery(BatteryState(percent: 10, onBattery: true)), .warn)
        XCTAssertEqual(Level.battery(BatteryState(percent: 9, onBattery: true)), .critical)
        XCTAssertEqual(Level.battery(BatteryState(percent: 3, onBattery: false)), .ok)
    }
}

final class UptimeTextTests: XCTestCase {
    func testLargestWholeUnit() {
        // Hand-converted: 59 s -> 0m, 3599 s -> 59m, 3600 s -> 1h, 86399 s -> 23h, 86400 s -> 1d,
        // 18 days 5 hours -> 18d.
        XCTAssertEqual(uptimeText(59), "0m")
        XCTAssertEqual(uptimeText(3599), "59m")
        XCTAssertEqual(uptimeText(3600), "1h")
        XCTAssertEqual(uptimeText(86399), "23h")
        XCTAssertEqual(uptimeText(86400), "1d")
        XCTAssertEqual(uptimeText(18 * 86400 + 5 * 3600), "18d")
    }

    func testNegativeIsClampedToZero() {
        // A boot time in the future (clock change) must not print "-120m".
        XCTAssertEqual(uptimeText(-7200), "0m")
    }
}

/// The real entry point: the app's own reader runs the shipped script on this Mac and
/// decodes it. Values are live, so only relationships that hold on any machine are checked.
final class MetricsReadEndToEndTests: XCTestCase {
    func testDecodesMachineStatusAndProcesses() throws {
        let reading = try XCTUnwrap(Metrics.read(host: nil, processes: true), "script failed or did not decode")

        let memory = try XCTUnwrap(reading.memory)
        let parts = [memory.app, memory.wired, memory.compressed, memory.cached, memory.free]
        XCTAssertTrue(parts.allSatisfy { $0 >= 0 })
        XCTAssertEqual(parts.reduce(0, +), memory.total, accuracy: 1e-6)
        // Installed RAM from the OS directly, not from the script.
        XCTAssertEqual(memory.total, Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824, accuracy: 1e-6)

        let groups = try XCTUnwrap(reading.processes)
        XCTAssertFalse(groups.isEmpty)
        XCTAssertLessThanOrEqual(groups.count, 10)
        XCTAssertEqual(groups.map(\.memGB), groups.map(\.memGB).sorted(by: >))

        let disk = try XCTUnwrap(reading.disk)
        XCTAssertGreaterThan(disk.total, 0)
        XCTAssertLessThanOrEqual(disk.free, disk.total)
        XCTAssertNotNil(reading.uptime)
        XCTAssertEqual(reading.status.memory, memory)
    }

    func testProcessesOnlyWhenAskedFor() throws {
        let reading = try XCTUnwrap(Metrics.read(host: nil))
        XCTAssertNil(reading.processes)
        XCTAssertNotNil(reading.memory)
    }
}

/// Keeping the menu bar panel attached under the menu bar when its height changes.
final class WindowPinTests: XCTestCase {
    func testTopRightCornerStaysPutWhateverTheHeight() {
        // Usable screen area 1512 x 945 from the origin: the right edge is 1512, the menu bar's
        // lower edge 945. A 400-wide panel ends 6 points from the right edge: x = 1512 - 6 - 400.
        let visible = NSRect(x: 0, y: 0, width: 1512, height: 945)
        XCTAssertEqual(pinnedFrame(size: NSSize(width: 400, height: 300), visible: visible),
                       NSRect(x: 1106, y: 645, width: 400, height: 300))
        XCTAssertEqual(pinnedFrame(size: NSSize(width: 400, height: 683), visible: visible),
                       NSRect(x: 1106, y: 262, width: 400, height: 683))
        // A second screen to the right, starting at x = 1512 and 100 points higher.
        let second = NSRect(x: 1512, y: 100, width: 1920, height: 1055)
        XCTAssertEqual(pinnedFrame(size: NSSize(width: 400, height: 300), visible: second),
                       NSRect(x: 3026, y: 855, width: 400, height: 300))
    }
}

/// Turning the script's power report into watts.
final class PowerSampleTests: XCTestCase {
    func testEnergyCountersBecomeWatts() {
        // 10 J more CPU energy over 2 s is 5 W; 3 J GPU over 2 s is 1.5 W; ANE 0.5 W; DRAM 1 W.
        let old = ["cpu": 100.0, "gpu": 50.0, "ane": 1.0, "dram": 20.0]
        let new = PowerReading(total: 14, energy: ["cpu": 110, "gpu": 53, "ane": 2, "dram": 22], watts: nil)
        let p = PowerSample.from(new, previous: old, seconds: 2)
        XCTAssertEqual(p, PowerSample(total: 14, soc: 7, cpu: 5, gpu: 1.5, dram: 1))
        XCTAssertEqual(p?.headline, 14)          // the whole machine wins over the chip
        XCTAssertEqual(p?.isChipOnly, false)
    }

    func testFirstReadingHasOnlyTheTotal() {
        let r = PowerReading(total: 9.5, energy: ["cpu": 110], watts: nil)
        XCTAssertEqual(PowerSample.from(r, previous: nil, seconds: 0),
                       PowerSample(total: 9.5, soc: nil, cpu: nil, gpu: nil, dram: nil))
    }

    func testFrozenCountersAreNoReading() {
        // Some Macs keep these counters still unless read as root: that is not 0 W.
        let r = PowerReading(total: nil, energy: ["cpu": 110, "gpu": 53], watts: nil)
        XCTAssertNil(PowerSample.from(r, previous: ["cpu": 110, "gpu": 53], seconds: 10))
    }

    func testACounterResetIsSkipped() {
        // CPU went backwards (counter reset): no CPU figure; GPU 4 J over 2 s is still 2 W.
        let r = PowerReading(total: nil, energy: ["cpu": 5, "gpu": 54], watts: nil)
        let p = PowerSample.from(r, previous: ["cpu": 110, "gpu": 50], seconds: 2)
        XCTAssertEqual(p, PowerSample(total: nil, soc: 2, cpu: nil, gpu: 2, dram: nil))
        XCTAssertEqual(p?.isChipOnly, true)
    }

    func testPowermetricsWattsAreUsedAsTheyAre() {
        // With sudo, powermetrics gives watts directly, including its own chip total.
        let r = PowerReading(total: nil, energy: ["cpu": 1], watts: ["cpu": 4, "gpu": 18, "ane": 0, "soc": 22.5])
        let p = PowerSample.from(r, previous: ["cpu": 1], seconds: 2)
        XCTAssertEqual(p, PowerSample(total: nil, soc: 22.5, cpu: 4, gpu: 18, dram: nil))
        XCTAssertEqual(p?.headline, 22.5)
        XCTAssertEqual(p?.isChipOnly, true)
    }

    func testNothingReadableIsNil() {
        XCTAssertNil(PowerSample.from(PowerReading(total: nil, energy: nil, watts: nil), previous: nil, seconds: 0))
    }
}
