#if DEBUG
import Foundation
import CloudKit
import UIKit
import AVFoundation

/// An in-memory public database: a dictionary of records keyed by name, the
/// way CloudKit's default zone is (so a name collision between types shows up
/// here too). `user` is who the caller is; tests and the demo swap it to act
/// as someone else, or take a fixed view with `acting(as:)`. Used by
/// `CommunityStoreTests` and by `PREVIEW_FRIENDS=1`, so the tab can be looked
/// at on a simulator with no iCloud account.
///
/// **Security roles, modelled for reading (2026-09-29).** The types in
/// `creatorOnlyRead` (Block, Report) are readable only by whoever created
/// the record, as their Security Roles in `CLOUDKIT_SETUP.md` say: a fetch of
/// someone else's returns nil and a query leaves it out. Writing is NOT
/// modelled (real CloudKit lets only the creator modify a record; this fake
/// lets anyone), and `creatorUserRecordID` stays nil, which `authored`
/// trusts. A record put straight into `records` has no creator, so a
/// creator-only one of those is readable by nobody.
///
/// **Thread-safe.** The store is an actor, but a nonisolated async call into
/// this class runs off it, so two store calls in flight at once (a
/// `Task { await syncPracticeStats() }` beside the caller's own, say) reach
/// the dictionaries from two threads. One lock guards them; before it, that
/// race crashed a test run with SIGSEGV inside `Dictionary` (2026-09-29).
final class MemoryCommunityDatabase: CommunityDatabase {
    var user: String
    private let lock = NSLock()
    private var _records: [String: CKRecord] = [:]
    private var _creators: [String: String] = [:]
    private var _saves = 0

    /// Every record by name, as the server holds it. Tests read and poke this
    /// directly, bypassing the reading rules below, the way the Console would.
    var records: [String: CKRecord] {
        get { lock.withLock { _records } }
        set { lock.withLock { _records = newValue } }
    }
    var saves: Int { lock.withLock { _saves } }
    /// Who first saved each record, by record name: the fake's stand-in for
    /// CloudKit's `creatorUserRecordID`.
    var creators: [String: String] { lock.withLock { _creators } }

    /// Record types whose `_world` role has no Read.
    static let creatorOnlyRead: Set<String> = [CommunityType.block, CommunityType.report]

    init(user: String) { self.user = user }

    /// This database as one fixed iCloud user sees it, whatever `user` is
    /// switched to later. Stores built over a view keep acting as that
    /// person, which the reading rules above need.
    func acting(as caller: String) -> CommunityDatabase { Caller(db: self, caller: caller) }

    // MARK: CommunityDatabase, acting as `user`

    func currentUserRecordName() async throws -> String { user }
    func save(_ record: CKRecord) async throws -> CKRecord { save(record, by: user) }
    func create(_ record: CKRecord) async throws -> CKRecord { try create(record, by: user) }
    func fetch(_ recordName: String) async throws -> CKRecord? { fetch(recordName, by: user) }
    func query(_ query: CommunityQuery) async throws -> [CKRecord] { run(query, by: user) }
    func delete(_ recordName: String) async throws { remove(recordName) }

    // MARK: The storage, for any caller

    fileprivate func save(_ record: CKRecord, by caller: String) -> CKRecord {
        lock.withLock { put(record, by: caller) }
    }

    fileprivate func create(_ record: CKRecord, by caller: String) throws -> CKRecord {
        try lock.withLock {
            guard _records[record.recordID.recordName] == nil else { throw CommunityError.alreadyExists }
            return put(record, by: caller)
        }
    }

    fileprivate func fetch(_ recordName: String, by caller: String) -> CKRecord? {
        lock.withLock {
            guard let record = _records[recordName], readable(record, by: caller) else { return nil }
            return record
        }
    }

    fileprivate func run(_ query: CommunityQuery, by caller: String) -> [CKRecord] {
        var hits = lock.withLock { _records.values.filter { query.matches($0) && readable($0, by: caller) } }
        if let field = query.sortField {
            hits.sort {
                guard let a = $0[field] as? Date, let b = $1[field] as? Date else { return false }
                return query.ascending ? a < b : a > b
            }
        }
        return Array(hits.prefix(query.limit))
    }

    fileprivate func remove(_ recordName: String) {
        lock.withLock {
            _records[recordName] = nil
            _creators[recordName] = nil
        }
    }

    /// Call with the lock held.
    private func put(_ record: CKRecord, by caller: String) -> CKRecord {
        _saves += 1
        let name = record.recordID.recordName
        _records[name] = record
        if _creators[name] == nil { _creators[name] = caller }
        return record
    }

    /// Call with the lock held.
    private func readable(_ record: CKRecord, by caller: String) -> Bool {
        guard Self.creatorOnlyRead.contains(record.recordType) else { return true }
        return _creators[record.recordID.recordName] == caller
    }

    /// One user's view, from `acting(as:)`.
    private final class Caller: CommunityDatabase {
        let db: MemoryCommunityDatabase
        let caller: String
        init(db: MemoryCommunityDatabase, caller: String) { self.db = db; self.caller = caller }
        func currentUserRecordName() async throws -> String { caller }
        func save(_ record: CKRecord) async throws -> CKRecord { db.save(record, by: caller) }
        func create(_ record: CKRecord) async throws -> CKRecord { try db.create(record, by: caller) }
        func fetch(_ recordName: String) async throws -> CKRecord? { db.fetch(recordName, by: caller) }
        func query(_ query: CommunityQuery) async throws -> [CKRecord] { db.run(query, by: caller) }
        func delete(_ recordName: String) async throws { db.remove(recordName) }
    }
}

/// A seeded tab for design review: me (@aziz, claimed), Melvin as a friend
/// with two posts, one incoming request, one sent request.
enum DemoCommunity {
    /// A soft two-tone image standing in for a selfie or a video's poster
    /// frame, so seeded posts have something to draw. `aspect` (width /
    /// height) varies across the demo media, so the strip's "keep the
    /// original aspect ratio" rule is actually exercised on review rather
    /// than every tile happening to be the same shape.
    static func fakeSelfie(_ top: UIColor, _ bottom: UIColor, aspect: Double = 0.75) -> URL? {
        let size = CGSize(width: 900, height: (900 / aspect).rounded())
        let format = UIGraphicsImageRendererFormat.default(); format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let colors = [top.cgColor, bottom.cgColor] as CFArray
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
            ctx.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
        }
        return PostPhoto.prepare(image)
    }

    /// A real photo for a seeded post, so reviewing the feed shows what posts
    /// will look like rather than blank gradients (Melvin, 2026-09-25: "can
    /// we use actual pictures instead of these weird like blank photos").
    /// From `Coherence/Community/DemoPhotos`, each cropped to its post's
    /// shape: Unsplash License photos by Caleb George (roof), Chris Liu-Beers
    /// (window), Kenneth Thewissen (field), Dominik Martin (tea), Ilham
    /// Rahmansyah (feet), Philipp Reiner (sunrise) and Schicka (lily), via
    /// Lorem Picsum. The files ship in every build (about 350 KB); only this
    /// DEBUG seed reads them.
    static func demoPhoto(_ name: String) -> UIImage? {
        Bundle.main.url(forResource: name, withExtension: "jpg").flatMap { UIImage(contentsOfFile: $0.path) }
    }

    /// A real three-second clip: the photo slowly zooming in, or when there
    /// is no photo, the gradient with a light drifting across it. It used
    /// to be four bytes, which the viewer showed as a broken video, so a
    /// review of the demo read as a playback bug.
    private static func fakeVideo(_ top: UIColor, _ bottom: UIColor, aspect: Double,
                                  photo: CGImage? = nil) async -> URL? {
        let width = 480, height = Int((480 / aspect / 2).rounded()) * 2
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("demo-video-\(UUID().uuidString).mp4")
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return nil }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        guard writer.canAdd(input) else { return nil }
        writer.add(input)
        guard writer.startWriting() else { return nil }
        writer.startSession(atSourceTime: .zero)

        let space = CGColorSpaceCreateDeviceRGB()
        let ground = CGGradient(colorsSpace: space, colors: [top.cgColor, bottom.cgColor] as CFArray, locations: [0, 1])!
        let light = CGGradient(colorsSpace: space, colors: [UIColor(white: 1, alpha: 0.3).cgColor,
                                                            UIColor(white: 1, alpha: 0).cgColor] as CFArray, locations: [0, 1])!
        let frames = 45, fps: Int32 = 15
        for i in 0..<frames {
            // A writer that failed never becomes ready again: give up rather
            // than spin, which left Friends loading forever on a simulator
            // whose encoder refused (2026-11-18).
            var waits = 0
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, waits < 400 else { writer.cancelWriting(); return nil }
                waits += 1
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
            var buffer: CVPixelBuffer?
            guard let pool = adaptor.pixelBufferPool,
                  CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
                  let buffer else { return nil }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                                   bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
                let t = CGFloat(i) / CGFloat(frames - 1)
                if let photo {
                    let zoom = 1 + 0.08 * t
                    let w = CGFloat(width) * zoom, h = CGFloat(height) * zoom
                    ctx.draw(photo, in: CGRect(x: (CGFloat(width) - w) / 2, y: (CGFloat(height) - h) / 2,
                                               width: w, height: h))
                } else {
                    // Quartz's y runs up, so the top colour starts at y = height.
                    ctx.drawLinearGradient(ground, start: CGPoint(x: 0, y: height), end: .zero, options: [])
                    let centre = CGPoint(x: CGFloat(width) * (0.15 + 0.7 * t), y: CGFloat(height) * 0.5)
                    ctx.drawRadialGradient(light, startCenter: centre, startRadius: 0, endCenter: centre,
                                           endRadius: CGFloat(min(width, height)) * 0.45, options: [])
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: fps))
        }
        input.markAsFinished()
        await writer.finishWriting()
        return writer.status == .completed ? url : nil
    }

    /// One or several items for a seeded post, mixing photos and videos so
    /// the feed's strip can be reviewed with 1, 3, and a mixed set (Melvin,
    /// 2026-09-23). `spec` is (demo photo, top colour, bottom colour, aspect, isVideo); the
    /// gradient only stands in when the photo cannot load.
    static func media(_ spec: [(String?, UIColor, UIColor, Double, Bool)]) async -> [CommunityStore.DraftMedia] {
        var items: [CommunityStore.DraftMedia] = []
        for (name, top, bottom, aspect, isVideo) in spec {
            let photo = name.flatMap(demoPhoto)
            guard let poster = photo.flatMap(PostPhoto.prepare) ?? fakeSelfie(top, bottom, aspect: aspect) else { continue }
            if isVideo {
                guard let video = await fakeVideo(top, bottom, aspect: aspect, photo: photo?.cgImage) else { continue }
                items.append(.init(kind: .video, aspect: aspect, fileURL: video, posterURL: poster))
            } else {
                items.append(.init(kind: .photo, aspect: aspect, fileURL: poster, posterURL: poster))
            }
        }
        return items
    }

    /// Gives a demo person one of the bundled preset pictures (2026-10-19,
    /// Melvin: "no profile photo should be empty" in a store screenshot, and
    /// test mode is the better for looking like the real thing).
    private static func picture(_ store: CommunityStore, _ preset: String) async {
        guard let image = UIImage(named: "avatar-\(preset).jpg"), let url = PostPhoto.prepare(image) else { return }
        _ = try? await store.setAvatar(url)
    }

    static func store() async -> CommunityStore {
        let db = MemoryCommunityDatabase(user: "_demo_me")
        let me = CommunityStore(database: db)
        // PREVIEW_FRIENDS=claim leaves me unclaimed so the first-run screen shows.
        if ProcessInfo.processInfo.environment["PREVIEW_FRIENDS"] != "claim" {
            // DEMO_USERNAME / DEMO_NAME override it, so screenshots never
            // carry a founder's handle.
            let env = ProcessInfo.processInfo.environment
            try? await me.claimUsername(env["DEMO_USERNAME"] ?? "aziz",
                                        displayName: env["DEMO_NAME"] ?? "Aziz")
            // My own picture only in store screenshots: everywhere else test
            // mode leaves it empty, so Friends' picture prompt can be reviewed.
            if StoreShots.on { await picture(me, "form-redpanda") }
        }

        // STORE_SHOTS=1: no founder's name in a store screenshot.
        let shots = StoreShots.on
        db.user = "_demo_melvin"
        let melvin = CommunityStore(database: db)
        try? await melvin.claimUsername(shots ? "priya" : "melvin", displayName: shots ? "Priya" : "Melvin")
        await picture(melvin, "mountains")
        try? await melvin.markFirstSession(at: Date().addingTimeInterval(-86_400 * 40))
        try? await melvin.sendRequest(to: CommunityNames.profile(user: "_demo_me"))
        // How often Melvin meditates, so the friends list and his page have
        // something real to show (Melvin, 2026-09-27: practice stats).
        try? await melvin.updatePracticeStats(.init(sessions7d: 4, minutes7d: 62, currentStreak: 9,
                                                     totalSessions: 41, lastSessionAt: Date().addingTimeInterval(-3_600))
            .withOtto(.dragon, 92, "wizardhat"))
        // One photo (the ordinary case).
        let melvinPost = try? await melvin.post(.init(minutes: 14, streak: 9, technique: "Slow breathing",
                                                       caption: "Cold enough to see my breath.",
                                                       media: media([("demo-feed-roof", UIColor(red: 0.24, green: 0.35, blue: 0.42, alpha: 1), UIColor(red: 0.54, green: 0.42, blue: 0.29, alpha: 1), 0.75, false)]),
                                                       practicedAt: Date().addingTimeInterval(-3_600),
                                                       title: "Roof before work", sound: "Rain"))
        // Three photos, different aspect ratios, so the strip's "shrink to
        // one height, never crop" rule is exercised across shapes.
        _ = try? await melvin.post(.init(minutes: 25, streak: 8, technique: "Guided",
                                          caption: "", media: media([
                                            ("demo-feed-window", UIColor(red: 0.17, green: 0.14, blue: 0.10, alpha: 1), UIColor(red: 0.42, green: 0.31, blue: 0.13, alpha: 1), 0.75, false),
                                            ("demo-feed-field", UIColor(red: 0.20, green: 0.24, blue: 0.28, alpha: 1), UIColor(red: 0.10, green: 0.12, blue: 0.16, alpha: 1), 1.33, false),
                                            ("demo-feed-tea", UIColor(red: 0.30, green: 0.28, blue: 0.20, alpha: 1), UIColor(red: 0.55, green: 0.48, blue: 0.32, alpha: 1), 1.0, false),
                                          ]),
                                          practicedAt: Date().addingTimeInterval(-86_400 - 1_800),
                                          title: "Evening meditation", sound: "Guided"))

        db.user = "_demo_jordan"
        let jordan = CommunityStore(database: db)
        try? await jordan.claimUsername("jordan.k", displayName: "Jordan")
        await picture(jordan, "waterfall")
        try? await jordan.sendRequest(to: CommunityNames.profile(user: "_demo_me"))
        // Jordan asked but has never sat: the "No sessions yet" case.

        db.user = "_demo_lena"
        let lena = CommunityStore(database: db)
        try? await lena.claimUsername("lena", displayName: "Lena")
        await picture(lena, "moon-lake")
        try? await lena.updatePracticeStats(.init(sessions7d: 0, minutes7d: 0, currentStreak: 0,
                                                   totalSessions: 15, lastSessionAt: Date().addingTimeInterval(-86_400 * 4)))

        // Sam: I asked, Sam accepted, Sam sat. The reward case.
        db.user = "_demo_sam"
        let sam = CommunityStore(database: db)
        try? await sam.claimUsername("sam_p", displayName: "Sam")
        await picture(sam, "lotus")

        db.user = "_demo_me"
        try? await me.sendRequest(to: CommunityNames.profile(user: "_demo_sam"))
        db.user = "_demo_sam"
        try? await sam.accept(CommunityNames.profile(user: "_demo_me"))
        try? await sam.markFirstSession(at: Date().addingTimeInterval(1))
        try? await sam.updatePracticeStats(.init(sessions7d: 1, minutes7d: 8, currentStreak: 1,
                                                  totalSessions: 2, lastSessionAt: Date().addingTimeInterval(-7_200))
            .withOtto(.otto, 55, nil))
        // A phone sit: no media, so the feed reviews "a post with no media
        // shows no strip".
        _ = try? await sam.post(.init(minutes: 8, streak: 1, technique: "Silence",
                                      caption: "", practicedAt: Date().addingTimeInterval(-7_200),
                                      title: "Morning class at the studio", sound: "Own audio", logged: true))

        db.user = "_demo_me"
        try? await me.accept(CommunityNames.profile(user: "_demo_melvin"))
        try? await me.sendRequest(to: CommunityNames.profile(user: "_demo_lena"))
        if let melvinPost {
            try? await me.react(to: melvinPost.id)
            // More kudos, of more than one kind, so the row has chips to count.
            db.user = "_demo_sam"
            try? await sam.react(to: melvinPost.id, emoji: "✨")
            db.user = "_demo_me"
        }
        // A mix of photos and a video, so the strip's play glyph and the
        // viewer's mixed paging both get a real post to open.
        _ = try? await me.post(.init(minutes: 18, streak: 4, technique: "Counting",
                                      caption: "", media: media([
                                        ("demo-feed-feet", UIColor(red: 0.30, green: 0.22, blue: 0.24, alpha: 1), UIColor(red: 0.12, green: 0.10, blue: 0.09, alpha: 1), 0.75, false),
                                        ("demo-feed-sunrise", UIColor(red: 0.18, green: 0.26, blue: 0.22, alpha: 1), UIColor(red: 0.08, green: 0.14, blue: 0.11, alpha: 1), 1.78, true),
                                        ("demo-feed-lily", UIColor(red: 0.34, green: 0.28, blue: 0.40, alpha: 1), UIColor(red: 0.14, green: 0.11, blue: 0.20, alpha: 1), 0.75, false),
                                      ]),
                                      practicedAt: Date().addingTimeInterval(-86_400 * 2),
                                      title: "Morning session", sound: "Silence"))
        // Meditating together (2026-10-14): a running goal with Melvin, in
        // its second day, and an invite from Sam waiting for an answer.
        // `PREVIEW_GOALS=none` leaves them out. In store screenshots since 1.4
        // ships the feature (2026-10-19), with Priya and Maya in place of the
        // founders' names.
        if ProcessInfo.processInfo.environment["PREVIEW_GOALS"] != "none" {
            let today = DayKey.key(Date())
            // PREVIEW_GOAL_WEEKS=<n>: the goal began n weeks earlier, so the
            // goal page's "Weeks together" has a history to show (2026-10-27).
            let pastWeeks = Int(ProcessInfo.processInfo.environment["PREVIEW_GOAL_WEEKS"] ?? "") ?? 0
            let start = DayKey.adding(-2 - 7 * pastWeeks, to: today)
            db.user = "_demo_me"
            let myName = shots ? (ProcessInfo.processInfo.environment["DEMO_NAME"] ?? "Maya") : "Aziz"
            let goal = try? await me.inviteGoal(to: CommunityNames.profile(user: "_demo_melvin"), target: 4, myName: myName)
            db.user = "_demo_melvin"
            if let goal, let pair = try? await melvin.goals(friends: [CommunityNames.profile(user: "_demo_me")])
                .first(where: { $0.id == goal }) {
                try? await melvin.acceptGoal(pair, today: start, myName: shots ? "Priya" : "Melvin")
                // Each past week: four days, except the second to last (two).
                let past: [GoalDay] = (0..<pastWeeks).flatMap { w -> [GoalDay] in
                    let first = DayKey.adding(7 * w, to: start)
                    let count = w == pastWeeks - 2 ? 2 : 4
                    return (0..<count).map { GoalDay(day: DayKey.adding($0, to: first), minutes: 12 + $0) }
                }
                let current = DayKey.adding(7 * pastWeeks, to: start)
                try? await melvin.publishGoalDays(goal: goal, days: past + [
                    GoalDay(day: current, minutes: 14), GoalDay(day: DayKey.adding(1, to: current), minutes: 22),
                    GoalDay(day: today, minutes: 11),
                ])
            }
            db.user = "_demo_sam"
            try? await sam.inviteGoal(to: CommunityNames.profile(user: "_demo_me"), target: 3, myName: "Sam")
            db.user = "_demo_me"
        }
        // STORE_SHOTS=1: six more friends, so the list reads as a circle.
        if shots {
            let pictures = ["_demo_theo": "bonsai", "_demo_ana": "dunes", "_demo_dan": "cairn",
                            "_demo_jonas": "wave", "_demo_mei": "lotus", "_demo_noah": "misty-pines"]
            let more: [(String, String, String, PracticeStats)] = [
                ("_demo_theo", "theo", "Theo", .init(sessions7d: 7, minutes7d: 118, currentStreak: 21,
                                                     totalSessions: 64, lastSessionAt: Date().addingTimeInterval(-5_400))
                                                     .withOtto(.phoenix, 80, "sunhat")),
                ("_demo_ana", "ana.m", "Ana", .init(sessions7d: 5, minutes7d: 70, currentStreak: 5,
                                                   totalSessions: 23, lastSessionAt: Date().addingTimeInterval(-10_800))),
                ("_demo_dan", "dan.r", "Daniel", .init(sessions7d: 3, minutes7d: 36, currentStreak: 2,
                                                       totalSessions: 12, lastSessionAt: Date().addingTimeInterval(-86_400))),
                ("_demo_jonas", "jonas", "Jonas", .init(sessions7d: 6, minutes7d: 95, currentStreak: 12,
                                                       totalSessions: 48, lastSessionAt: Date().addingTimeInterval(-3_000))),
                ("_demo_mei", "mei.l", "Mei", .init(sessions7d: 4, minutes7d: 52, currentStreak: 4,
                                                   totalSessions: 19, lastSessionAt: Date().addingTimeInterval(-14_400))),
                ("_demo_noah", "noah.b", "Noah", .init(sessions7d: 2, minutes7d: 25, currentStreak: 1,
                                                      totalSessions: 7, lastSessionAt: Date().addingTimeInterval(-20_000))),
            ]
            for (user, handle, name, stats) in more {
                db.user = user
                let friend = CommunityStore(database: db)
                try? await friend.claimUsername(handle, displayName: name)
                if let preset = pictures[user] { await picture(friend, preset) }
                try? await friend.markFirstSession(at: Date().addingTimeInterval(-86_400 * 30))
                try? await friend.sendRequest(to: CommunityNames.profile(user: "_demo_me"))
                try? await friend.updatePracticeStats(stats)
                db.user = "_demo_me"
                try? await me.accept(CommunityNames.profile(user: user))
            }
            db.user = "_demo_me"
        }
        return me
    }
}
#endif


#if DEBUG
extension PracticeStats {
    /// A demo person's Otto, for reviewing the person page.
    func withOtto(_ form: Companion, _ level: Int, _ hat: String?) -> PracticeStats {
        var s = self
        s.ottoForm = form.rawValue; s.ottoLevel = level; s.ottoHat = hat
        s.ottoAt = Calendar.current.startOfDay(for: Date())
        return s
    }
}
#endif
