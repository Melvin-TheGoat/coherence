import XCTest

/// Earn screen time (`Shared/Block/EarnTime.swift`). A fixed UTC calendar;
/// 10 March 2026 is a Tuesday.
final class EarnTimeTests: XCTestCase {

    private let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    private func at(_ d: Int, _ h: Int, _ m: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 3, day: d, hour: h, minute: m))!
    }

    private func earner(_ rate: EarnRate = .standard) -> Blocker {
        var b = Blocker.preset(.earn)
        b.isOn = true
        b.hasApps = true
        b.earn = rate
        return b
    }

    private func meditate(_ minutes: Int, until end: Date, in s: inout BlockState) {
        BlockRules.recordSession(endingAt: end, durationSec: minutes * 60, in: &s, calendar: cal)
    }

    func test_fiveMinutesIsAnHourByDefault() {
        XCTAssertEqual(EarnRate.standard.earned(for: 5 * 60), 3600)
        XCTAssertEqual(EarnRate.standard.earned(for: 15 * 60), 3 * 3600)
        XCTAssertEqual(EarnRate(meditate: 30, meditateUnit: .seconds, screen: 90, screenUnit: .seconds).earned(for: 60), 180)
    }

    func test_heldUntilEarned_openWhileItLasts_heldWhenItIsUsed() {
        let b = earner()
        var s = BlockState(blockers: [b])
        XCTAssertTrue(BlockRules.holds(b, in: s, at: at(10, 8), calendar: cal))
        meditate(5, until: at(10, 9), in: &s)
        XCTAssertFalse(BlockRules.holds(b, in: s, at: at(10, 9), calendar: cal))
        XCTAssertTrue(BlockRules.recordUse(b.id, step: 55, count: nil, at: at(10, 10), in: &s, calendar: cal))
        XCTAssertEqual(BlockRules.earnedLeft(b, in: s, at: at(10, 10), calendar: cal), 300)
        XCTAssertTrue(BlockRules.recordUse(b.id, step: 60, count: nil, at: at(10, 11), in: &s, calendar: cal))
        XCTAssertTrue(BlockRules.holds(b, in: s, at: at(10, 11), calendar: cal))
        // Another session opens them again.
        meditate(5, until: at(10, 12), in: &s)
        XCTAssertFalse(BlockRules.holds(b, in: s, at: at(10, 12), calendar: cal))
    }

    func test_startsOverAtMidnight_andASessionPastItCountsForTheNewDay() {
        let b = earner()
        var s = BlockState(blockers: [b])
        meditate(5, until: at(10, 22), in: &s)
        XCTAssertTrue(BlockRules.holds(b, in: s, at: at(11, 0), calendar: cal))
        meditate(10, until: at(11, 0, 5), in: &s)
        XCTAssertEqual(BlockRules.earnedSeconds(b, in: s, at: at(11, 1), calendar: cal), 2 * 3600)
    }

    func test_theCapHolds() {
        let b = earner(EarnRate(capMinutes: 120))
        var s = BlockState(blockers: [b])
        meditate(30, until: at(10, 9), in: &s)
        XCTAssertEqual(BlockRules.earnedSeconds(b, in: s, at: at(10, 9), calendar: cal), 2 * 3600)
        // A session past the cap was worth nothing more.
        XCTAssertEqual(BlockRules.earned(byWorth: 600, endingAt: at(10, 10), in: s, calendar: cal), 0)
    }

    func test_oneSessionIsCountedOnce_andADeletedOneIsTakenBack() {
        let b = earner()
        var s = BlockState(blockers: [b])
        meditate(5, until: at(10, 9), in: &s)
        meditate(5, until: at(10, 9), in: &s)
        XCTAssertEqual(s.credits.count, 1)
        XCTAssertTrue(BlockRules.forgetReleases(withoutSessionsEnding: [], since: at(9, 0), in: &s))
        XCTAssertTrue(BlockRules.holds(b, in: s, at: at(10, 10), calendar: cal))
    }

    /// The controller saves only when a session changed something.
    func test_aSecondSessionStillSaysItChangedSomething() {
        let b = earner()
        var s = BlockState(blockers: [b])
        meditate(5, until: at(10, 9), in: &s)
        XCTAssertEqual(BlockRules.recordSession(endingAt: at(10, 15), durationSec: 300, in: &s, calendar: cal), [b.id])
    }

    func test_otherBlockersKeepTheirOwnRule() {
        let earn = earner()
        var day = Blocker.preset(.mindfulDay)
        day.isOn = true
        day.hasApps = true
        var s = BlockState(blockers: [earn, day])
        meditate(1, until: at(10, 9), in: &s)
        BlockRules.recordUse(earn.id, step: 15, count: nil, at: at(10, 9, 30), in: &s, calendar: cal)
        XCTAssertEqual(BlockRules.holding(s, at: at(10, 10), calendar: cal).map(\.id), [earn.id])
    }

    /// Apple's thresholds can fire with nothing used (iOS 26).
    func test_impossibleUseIsRefused() {
        let b = earner()
        var s = BlockState(blockers: [b])
        XCTAssertFalse(BlockRules.recordUse(b.id, step: 5, count: nil, at: at(10, 8), in: &s, calendar: cal),
                       "nothing has opened the apps today")
        meditate(5, until: at(10, 9), in: &s)
        XCTAssertFalse(BlockRules.recordUse(b.id, step: 60, count: nil, at: at(10, 9, 10), in: &s, calendar: cal))
        XCTAssertFalse(BlockRules.holds(b, in: s, at: at(10, 9, 10), calendar: cal))
        XCTAssertTrue(BlockRules.recordUse(b.id, step: 10, count: nil, at: at(10, 9, 10), in: &s, calendar: cal))
    }

    func test_registeringAgainCarriesOnFromWhatWasUsed() {
        let b = earner()
        var s = BlockState(blockers: [b])
        meditate(5, until: at(10, 9), in: &s)
        BlockRules.recordUse(b.id, step: 30, count: nil, at: at(10, 10), in: &s, calendar: cal)
        let count = EarnCount(day: at(10, 0), offset: 30, since: at(10, 10))
        BlockRules.recordUse(b.id, step: 10, count: count, at: at(10, 10, 20), in: &s, calendar: cal)
        XCTAssertEqual(BlockRules.usedMinutes(b.id, in: s, at: at(10, 11), calendar: cal), 40)
        // Yesterday's offset means nothing today.
        meditate(5, until: at(11, 9), in: &s)
        BlockRules.recordUse(b.id, step: 5, count: count, at: at(11, 10), in: &s, calendar: cal)
        XCTAssertEqual(BlockRules.usedMinutes(b.id, in: s, at: at(11, 10), calendar: cal), 5)
    }

    func test_notNowOpensThemForAWhile() {
        let b = earner()
        var s = BlockState(blockers: [b])
        XCTAssertEqual(BlockRules.takePass(minutes: 10, in: &s, at: at(10, 9), calendar: cal), [b.id])
        XCTAssertFalse(BlockRules.holds(b, in: s, at: at(10, 9, 5), calendar: cal))
        XCTAssertTrue(BlockRules.holds(b, in: s, at: at(10, 9, 10), calendar: cal))
    }

    func test_theLadderClimbsAndReachesTheTop() {
        for steps in [BlockRules.earnSteps, BlockRules.earnCoarseSteps] {
            XCTAssertEqual(steps, steps.sorted())
            XCTAssertEqual(Set(steps).count, steps.count)
            XCTAssertEqual(steps.last, BlockRules.earnTopMinutes)
        }
    }

    func test_survivesASave_andOldBlockersAreNotEarn() throws {
        let b = earner(EarnRate(meditate: 10, screen: 45, screenUnit: .minutes, capMinutes: 90))
        XCTAssertEqual(try JSONDecoder().decode(Blocker.self, from: JSONEncoder().encode(b)).earn, b.earn)
        var plain = b
        plain.earn = nil
        XCTAssertNil(try JSONDecoder().decode(Blocker.self, from: JSONEncoder().encode(plain)).earn)
    }

    func test_words() {
        XCTAssertEqual(EarnCopy.deal(.standard), "5 min of meditation = 1 h")
        XCTAssertEqual(EarnCopy.short(6600), "1 h 50 min")
        XCTAssertEqual(EarnCopy.opens([earner()]), "Meditate for 5 minutes to get 1 hour on your apps")
        XCTAssertEqual(EarnCopy.opens([earner(), .preset(.mindfulDay)]), BlockCopy.opensApps)
        for earned in [0, 3600, BlockRules.earnTopMinutes * 60] {
            let s = EarnCopy.shield(rate: .standard, earned: earned, app: "Instagram")
            XCTAssertFalse((s.title + s.subtitle).contains("\u{2014}"))
        }
    }
}
