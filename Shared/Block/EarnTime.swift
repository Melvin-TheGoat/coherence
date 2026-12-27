import Foundation

// Earn screen time (Melvin, 2026-12-10/27; `mockups/earn-reasons.html`):
// meditating earns time on the apps a blocker holds. "For every 5 minutes of
// meditation, get 1 hour of screen time." The apps stay held until there is
// earned time, open while it lasts, and close again when it is used up. It
// starts from zero at midnight.
//
// Pure Foundation, compiled into the app and all three Block extensions like
// `BlockModel.swift`, and tested in `EarnTimeTests`.

enum EarnUnit: String, Codable, CaseIterable {
    case seconds, minutes, hours

    var seconds: Int {
        switch self {
        case .seconds: return 1
        case .minutes: return 60
        case .hours: return 3600
        }
    }

    /// How far its wheel goes.
    var most: Int { self == .hours ? 12 : 60 }

    /// "min", for a line with no room.
    var abbreviation: String {
        switch self {
        case .seconds: return "s"
        case .minutes: return "min"
        case .hours: return "h"
        }
    }

    /// "minute", "minutes".
    func word(_ amount: Int) -> String { amount == 1 ? String(rawValue.dropLast()) : rawValue }
}

/// The deal: this much meditation gets this much screen time.
struct EarnRate: Codable, Equatable, Hashable {
    var meditate = 5
    var meditateUnit = EarnUnit.minutes
    var screen = 1
    var screenUnit = EarnUnit.hours
    /// The most a day can earn, in minutes. nil is no limit (Melvin's pick),
    /// which in practice is `BlockRules.earnTopMinutes`.
    var capMinutes: Int?

    /// 5 minutes for 1 hour (Melvin, 2026-12-10).
    static let standard = EarnRate()
    /// The choices under "Up to, each day".
    static let caps: [Int] = [30, 60, 120, 180, 240, 360, 480]

    var meditateSeconds: Int { max(1, meditate) * meditateUnit.seconds }
    var screenSeconds: Int { max(1, screen) * screenUnit.seconds }

    /// Screen time earned by this many seconds of meditation, before any cap.
    /// Proportional: seven minutes at 5 for 1 h is 1 h 24 min.
    func earned(for seconds: Int) -> Int {
        Int((Double(max(0, seconds)) / Double(meditateSeconds) * Double(screenSeconds)).rounded())
    }

    /// "5 minutes", "1 hour".
    var meditateText: String { "\(meditate) \(meditateUnit.word(meditate))" }
    var screenText: String { "\(screen) \(screenUnit.word(screen))" }
}

/// One session's meditation, counted toward screen time. Every Earn blocker
/// reads the same list, so changing the deal reprices the day honestly.
struct EarnCredit: Codable, Equatable {
    /// When the session ended, which is also the day it counts for: one that
    /// ran past midnight is worth something only on the new day.
    var end: Date
    var seconds: Int
}

/// How long a blocker's apps have been used on a day, as far as Screen Time
/// has said. It never gives a number, only "past this many minutes", so this
/// is the last step passed. Written by the monitor alone.
struct EarnUse: Codable, Equatable {
    var blockerID: UUID
    var day: Date
    var minutes: Int
}

/// Where a blocker's count stood when it was last handed to Screen Time,
/// which counts from there. Written by whoever registers it (the app).
struct EarnCount: Codable, Equatable {
    var day: Date
    /// Minutes already used that day.
    var offset: Int
    var since: Date
}

extension BlockRules {
    /// "No limit" stops here: Screen Time has to be told every step ahead.
    static let earnTopMinutes = 16 * 60

    /// The minutes of use Screen Time wakes the monitor at: each of the first
    /// few, every 5 to four hours, then every 15. So an app closes within 5
    /// minutes of its time running out, never before.
    static let earnSteps: [Int] = [1, 2, 3, 4] + Array(stride(from: 5, through: 240, by: 5))
        + Array(stride(from: 255, through: earnTopMinutes, by: 15))

    /// A shorter ladder, for a phone that refuses the full one.
    static let earnCoarseSteps: [Int] = [5, 10, 15, 20, 30, 45] + Array(stride(from: 60, through: earnTopMinutes, by: 30))

    private static func day(_ date: Date, _ calendar: Calendar) -> Date { calendar.startOfDay(for: date) }

    /// Screen time earned on `now`'s day, in seconds, after the cap.
    static func earnedSeconds(_ blocker: Blocker, in state: BlockState, at now: Date,
                              without excluded: Date? = nil, calendar: Calendar = .current) -> Int {
        guard let rate = blocker.earn else { return 0 }
        let meditated = state.credits
            .filter { credit in
                day(credit.end, calendar) == day(now, calendar)
                    && excluded.map { abs(credit.end.timeIntervalSince($0)) >= 2 } ?? true
            }
            .reduce(0) { $0 + $1.seconds }
        return min(rate.earned(for: meditated), earnCeiling(rate))
    }

    /// The most a day can earn, in seconds.
    static func earnCeiling(_ rate: EarnRate) -> Int {
        min(rate.capMinutes ?? earnTopMinutes, earnTopMinutes) * 60
    }

    static func usedMinutes(_ id: UUID, in state: BlockState, at now: Date, calendar: Calendar = .current) -> Int {
        state.earnUse.filter { $0.blockerID == id && $0.day == day(now, calendar) }.map(\.minutes).max() ?? 0
    }

    /// Earned and not yet used, in seconds. Zero holds the apps.
    static func earnedLeft(_ blocker: Blocker, in state: BlockState, at now: Date,
                           calendar: Calendar = .current) -> Int {
        max(0, earnedSeconds(blocker, in: state, at: now, calendar: calendar)
            - usedMinutes(blocker.id, in: state, at: now, calendar: calendar) * 60)
    }

    /// What one session was worth, for the reward screen: the day with it
    /// less the day without it, so a full day's cap reads as nothing more.
    /// Works before or after the session itself has been counted. The most
    /// generous blocker speaks when there are two.
    static func earned(byWorth seconds: Int, endingAt end: Date, in state: BlockState,
                       calendar: Calendar = .current) -> Int {
        guard seconds >= Blocker.sessionMinutes * 60 else { return 0 }
        var with = state
        with.credits.removeAll { abs($0.end.timeIntervalSince(end)) < 2 }
        with.credits.append(EarnCredit(end: end, seconds: seconds))
        return state.blockers.filter { $0.isOn && $0.hasApps && $0.earn != nil }.map {
            earnedSeconds($0, in: with, at: end, calendar: calendar)
                - earnedSeconds($0, in: with, at: end, without: end, calendar: calendar)
        }.max() ?? 0
    }

    /// Counts a session toward screen time. Says whether it was new.
    static func recordCredit(endingAt end: Date, durationSec: Int, in state: inout BlockState) -> Bool {
        guard !state.credits.contains(where: { abs($0.end.timeIntervalSince(end)) < 2 }) else { return false }
        state.credits.append(EarnCredit(end: end, seconds: durationSec))
        return true
    }

    /// Screen Time says a blocker's apps passed `step` minutes of use. Files
    /// it and returns true, or refuses it.
    ///
    /// **Refused when it could not have happened.** Apple's thresholds are
    /// known to fire early on iOS 26, sometimes with nothing used at all, and
    /// a false one here takes back time somebody earned. The apps are only
    /// open from the day's first session or "Not now", so a step longer than
    /// the time since then is not real. The next step catches up.
    @discardableResult
    static func recordUse(_ id: UUID, step: Int, count: EarnCount?, at now: Date, in state: inout BlockState,
                          calendar: Calendar = .current) -> Bool {
        let today = day(now, calendar)
        let openings = state.credits.map(\.end).filter { day($0, calendar) == today && $0 <= now }
            + state.passes.filter { $0.blockerID == id && $0.start <= now && $0.end > today }.map { max($0.start, today) }
        guard let firstOpen = openings.min() else { return false }
        let since = max(today, count?.since ?? today, firstOpen)
        guard Double(step) <= now.timeIntervalSince(since) / 60 + 1.5 else { return false }
        let total = (count.map { $0.day == today ? $0.offset : 0 } ?? 0) + step
        guard total > usedMinutes(id, in: state, at: now, calendar: calendar) else { return false }
        state.earnUse.removeAll { $0.blockerID == id && $0.day == today }
        state.earnUse.append(EarnUse(blockerID: id, day: today, minutes: total))
        return true
    }
}

/// Earn's words, in one place, so the shield, the sit and the tab agree.
enum EarnCopy {
    static let name = "Earn screen time"
    static let symbol = "hourglass"

    /// "1 h 50 min", "3 h", "45 min", "30 s".
    static func short(_ seconds: Int) -> String {
        if seconds <= 0 { return "0 min" }
        if seconds < 60 { return "\(seconds) s" }
        let minutes = seconds / 60
        let h = minutes / 60, m = minutes % 60
        if h == 0 { return "\(m) min" }
        return m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }

    /// Under the blocker's name.
    static func deal(_ rate: EarnRate) -> String {
        let deal = "\(rate.meditate) \(rate.meditateUnit.abbreviation) of meditation = "
            + "\(rate.screen) \(rate.screenUnit.abbreviation)"
        return rate.capMinutes.map { "\(deal), up to \(short($0 * 60)) a day" } ?? deal
    }

    /// "Meditate for 5 minutes to get 1 hour on your apps".
    static func invite(_ rate: EarnRate) -> String {
        "Meditate for \(rate.meditateText) to get \(rate.screenText) on your apps"
    }

    /// Under the Block tab's title, for the blockers that are on.
    static func rule(for blockers: [Blocker]) -> String {
        let on = blockers.filter(\.isOn)
        guard on.contains(where: { $0.earn != nil }) else { return BlockCopy.rule }
        return on.allSatisfy { $0.earn != nil }
            ? "Meditate to earn time on your apps."
            : "Meditate to open your apps, or to earn time on them."
    }

    /// What opens the apps held right now, in one line with no full stop.
    /// Earn speaks only when it is all that is holding.
    static func opens(_ held: [Blocker]) -> String {
        let rates = held.compactMap(\.earn)
        guard let rate = rates.first, rates.count == held.count else { return BlockCopy.opensApps }
        return invite(rate)
    }

    /// The shield of an app only an Earn blocker holds.
    static func shield(rate: EarnRate, earned: Int, app: String?) -> (title: String, subtitle: String) {
        let app = app ?? "This app"
        guard earned > 0 else {
            return ("\(app) is waiting ⏳", "Meditate for \(rate.meditateText) to get \(rate.screenText).")
        }
        if earned >= BlockRules.earnCeiling(rate) {
            return ("that's your \(short(earned)) ⏳", "All of today's screen time is used. It starts again at midnight.")
        }
        return ("that's your \(short(earned)) ⏳", "Meditate for \(rate.meditateText) and get \(rate.screenText) more.")
    }
}
