import Foundation
import CryptoKit
import DeviceActivity
import FamilyControls

/// Tells Screen Time when to wake the monitor extension: when each blocker's
/// window opens and closes, when a "Not now" pass runs out, and when a daily
/// limit is used up. The monitor then calls `BlockShields.reconcile`, so the
/// apps close and open on time even when 808 is not running.
///
/// One daily schedule per blocker, whatever its days: the weekday rule lives
/// in `BlockRules`, which the monitor asks on every wake, so a weekend simply
/// wakes it to find nothing to hold. That keeps each blocker to one activity
/// plus its pass (Screen Time caps how many an app may monitor).
enum BlockSchedule {
    static let windowPrefix = "808.window."
    static let passPrefix = "808.pass."
    static let limitPrefix = "808.limit."
    static let earnPrefix = "808.earn."

    static func windowName(_ id: UUID) -> DeviceActivityName { .init(windowPrefix + id.uuidString) }
    static func passName(_ id: UUID) -> DeviceActivityName { .init(passPrefix + id.uuidString) }
    static func limitEventName(_ id: UUID) -> DeviceActivityEvent.Name { .init(limitPrefix + id.uuidString) }

    /// "808.earn.<blocker>.<minutes>", read back by the monitor.
    static func earnEventName(_ id: UUID, _ minutes: Int) -> DeviceActivityEvent.Name {
        .init("\(earnPrefix)\(id.uuidString).\(minutes)")
    }

    static func earnStep(_ raw: String) -> (id: UUID, minutes: Int)? {
        guard raw.hasPrefix(earnPrefix) else { return nil }
        let parts = raw.dropFirst(earnPrefix.count).split(separator: ".")
        guard parts.count == 2, let id = UUID(uuidString: String(parts[0])), let minutes = Int(parts[1]) else { return nil }
        return (id, minutes)
    }

    /// Registers what changed and stops what is gone. Returns the names of
    /// blockers Screen Time refused, for the Block tab to say so.
    ///
    /// **Only what changed is restarted** (the review of 2026-09-22):
    /// restarting a window restarts its daily limit's count, so editing one
    /// blocker used to hand every daily limit a fresh allowance.
    @discardableResult
    static func sync(_ state: BlockState) -> [String] {
        let center = DeviceActivityCenter()
        var signatures = BlockStore.scheduleSignatures()
        let wanted = state.blockers.filter { $0.isOn && $0.hasApps && $0.windowProblem == nil }
        let wantedIDs = Set(wanted.map(\.id.uuidString))
        let existing = Set(state.blockers.map(\.id.uuidString))

        // Windows of blockers that are gone or off, and passes of blockers
        // that are gone.
        let stale = center.activities.filter { activity in
            let raw = activity.rawValue
            if raw.hasPrefix(windowPrefix) { return !wantedIDs.contains(String(raw.dropFirst(windowPrefix.count))) }
            if raw.hasPrefix(passPrefix) { return !existing.contains(String(raw.dropFirst(passPrefix.count))) }
            return false
        }
        if !stale.isEmpty { center.stopMonitoring(stale) }
        for key in signatures.keys where !wantedIDs.contains(key) { signatures[key] = nil }

        let running = Set(center.activities.map(\.rawValue))
        var refused: [String] = []
        for blocker in wanted {
            let key = blocker.id.uuidString
            let signature = self.signature(blocker)
            let name = windowName(blocker.id)
            if signatures[key] == signature && running.contains(name.rawValue) { continue }
            let (start, end) = components(blocker.window)
            let schedule = DeviceActivitySchedule(intervalStart: start, intervalEnd: end, repeats: true)
            var events: [DeviceActivityEvent.Name: DeviceActivityEvent] = [:]
            if let minutes = blocker.dailyLimitMinutes {
                events[limitEventName(blocker.id)] = limitEvent(for: blocker.id, minutes: minutes)
            }
            if blocker.earn != nil {
                events = earnEvents(for: blocker.id, steps: BlockRules.earnSteps)
                // Screen Time counts from here, so what is already used today
                // is written down first: its first step can fire at once.
                let now = Date()
                BlockStore.setEarnCount(EarnCount(day: Calendar.current.startOfDay(for: now),
                                                  offset: BlockRules.usedMinutes(blocker.id, in: BlockStore.load(), at: now),
                                                  since: now), for: blocker.id)
            }
            center.stopMonitoring([name])
            do {
                do {
                    try center.startMonitoring(name, during: schedule, events: events)
                } catch where blocker.earn != nil {
                    // Apple documents no limit on steps. A phone that has one
                    // gets a shorter ladder rather than no blocker.
                    NSLog("Block: the full earn ladder was refused: %@", String(describing: error))
                    try center.startMonitoring(name, during: schedule,
                                               events: earnEvents(for: blocker.id, steps: BlockRules.earnCoarseSteps))
                }
                signatures[key] = signature
            } catch {
                NSLog("Block: could not schedule %@: %@", blocker.name, String(describing: error))
                signatures[key] = nil
                refused.append(blocker.name)
            }
        }
        BlockStore.setScheduleSignatures(signatures)
        return refused
    }

    /// What Screen Time was told about a blocker: its hours, its limit, and
    /// its apps (by a hash of the selection, which is opaque tokens). Days and
    /// passes are the rules' business, not Screen Time's.
    static func signature(_ blocker: Blocker) -> String {
        let picked = (try? JSONEncoder().encode(BlockStore.selection(for: blocker.id))) ?? Data()
        let digest = SHA256.hash(data: picked).map { String(format: "%02x", $0) }.joined()
        // The deal and the cap are the rules' business: the steps are the same
        // whatever they are, so changing them never restarts the count.
        if blocker.earn != nil { return "earn|\(digest)" }
        return "\(blocker.window)|\(blocker.dailyLimitMinutes ?? -1)|\(digest)"
    }

    /// One wake per step of use over the picked apps, counted from when they
    /// are registered. **Never the day's earlier use**: somebody who spent the
    /// morning in an app and then sets this up has used none of what they earn.
    private static func earnEvents(for id: UUID, steps: [Int]) -> [DeviceActivityEvent.Name: DeviceActivityEvent] {
        let picked = BlockStore.selection(for: id)
        var events: [DeviceActivityEvent.Name: DeviceActivityEvent] = [:]
        for step in steps {
            let threshold = DateComponents(hour: step / 60, minute: step % 60)
            if #available(iOS 17.4, *) {
                events[earnEventName(id, step)] = DeviceActivityEvent(
                    applications: picked.applicationTokens, categories: picked.categoryTokens,
                    webDomains: picked.webDomainTokens, threshold: threshold, includesPastActivity: false)
            } else {
                events[earnEventName(id, step)] = DeviceActivityEvent(
                    applications: picked.applicationTokens, categories: picked.categoryTokens,
                    webDomains: picked.webDomainTokens, threshold: threshold)
            }
        }
        return events
    }

    /// The daily limit's threshold over the picked apps. From iOS 17.4 it
    /// counts time already spent in the window, so a schedule registered
    /// mid-day does not grant the day's allowance a second time.
    private static func limitEvent(for id: UUID, minutes: Int) -> DeviceActivityEvent {
        let picked = BlockStore.selection(for: id)
        let threshold = DateComponents(minute: minutes)
        if #available(iOS 17.4, *) {
            return DeviceActivityEvent(applications: picked.applicationTokens,
                                       categories: picked.categoryTokens,
                                       webDomains: picked.webDomainTokens,
                                       threshold: threshold,
                                       includesPastActivity: true)
        }
        return DeviceActivityEvent(applications: picked.applicationTokens,
                                   categories: picked.categoryTokens,
                                   webDomains: picked.webDomainTokens,
                                   threshold: threshold)
    }

    /// The hours of a window as Screen Time wants them. All day is midnight
    /// to one second before the next; an end at or before the start crosses
    /// midnight, which Screen Time reads the same way.
    static func components(_ window: BlockWindow) -> (DateComponents, DateComponents) {
        switch window {
        case .allDay:
            return (DateComponents(hour: 0, minute: 0, second: 0),
                    DateComponents(hour: 23, minute: 59, second: 59))
        case .hours(let start, let end):
            let open = DateComponents(hour: (start / 60) % 24, minute: start % 60)
            let close = end % 1440 == 0
                ? DateComponents(hour: 23, minute: 59, second: 59)
                : DateComponents(hour: (end / 60) % 24, minute: end % 60)
            return (open, close)
        }
    }

    /// Wakes the monitor when a pass ends, so the apps close again on time.
    /// Returns when it will actually end, or nil if Screen Time refused both
    /// ways of asking, in which case the pass must not be taken.
    ///
    /// **Screen Time refuses an interval shorter than fifteen minutes**, so a
    /// five minute pass first asks with its interval starting in the past,
    /// sixteen minutes before its end. If that is refused it runs sixteen
    /// minutes from now instead: longer than asked, never open all day.
    /// Which of the two a phone accepts is the first thing to check on one.
    static func schedulePassEnd(for id: UUID, at end: Date, now: Date = Date()) -> Date? {
        let center = DeviceActivityCenter()
        let name = passName(id)
        center.stopMonitoring([name])
        let margin: TimeInterval = 16 * 60
        // Whole seconds, so the end Screen Time is told is the end the rules
        // read (it drops fractions of a second).
        let end = BlockRules.wholeSecond(end)
        let exact = DateInterval(start: min(now, end.addingTimeInterval(-margin)), end: end)
        if start(name, exact, in: center) { return end }
        let longer = BlockRules.wholeSecond(max(end, now.addingTimeInterval(margin)))
        if start(name, DateInterval(start: now, end: longer), in: center) { return longer }
        return nil
    }

    private static func start(_ name: DeviceActivityName, _ interval: DateInterval,
                              in center: DeviceActivityCenter) -> Bool {
        let fields: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second]
        let calendar = Calendar.current
        let schedule = DeviceActivitySchedule(
            intervalStart: calendar.dateComponents(fields, from: interval.start),
            intervalEnd: calendar.dateComponents(fields, from: interval.end),
            repeats: false)
        do {
            try center.startMonitoring(name, during: schedule)
            return true
        } catch {
            NSLog("Block: a pass end was refused: %@", String(describing: error))
            return false
        }
    }

    /// Everything off: Screen Time access was withdrawn.
    static func stopAll() {
        let center = DeviceActivityCenter()
        let ours = center.activities.filter { $0.rawValue.hasPrefix("808.") }
        if !ours.isEmpty { center.stopMonitoring(ours) }
        BlockStore.setScheduleSignatures([:])
    }
}
