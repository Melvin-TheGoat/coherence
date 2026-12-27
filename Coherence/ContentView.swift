import SwiftUI
import SwiftData
import Charts
import StoreKit

/// The app after onboarding: five tabs on a bottom bar (Melvin, 2026-09-12,
/// "the layout most apps use, so people open it and instantly understand").
/// Home is the streak, the proof curve and this month's calendar; Guide is
/// the how-to; the raised gold plus starts a session; Friends is the feed
/// of what friends posted; Profile is the person, their stats, awards and
/// full log.
///
/// This view still owns every app-wide modal (the live session cover, a start
/// failure, an award unlock, the setup sheet, results, settings), exactly as
/// it did when it was only Home. Tabs are content; the modals are the app.
struct ContentView: View {
    @EnvironmentObject private var coordinator: SessionCoordinator
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @Query(sort: \Session.startedAt, order: .reverse) private var sessions: [Session]
    @Query private var users: [User]
    @Query private var reflections: [SessionReflection]
    @Query private var allStats: [MeditationStats]
    /// Oldest first, like the Shop and Otto's figure, so every screen reads
    /// the same row if a second one ever arrives by sync.
    @Query(sort: \Preferences.createdAt) private var prefsRows: [Preferences]
    /// For the "added a photo" award.
    @Query private var photos: [SessionPhoto]
    @EnvironmentObject private var community: CommunityModel
    @EnvironmentObject private var store: Store
    /// Block (2026-09-22): the blockers, the passes, and the "Ask Otto" that
    /// opens one of his screens.
    @ObservedObject private var block = BlockController.shared
    /// For Otto's nudge toward measuring with the Apple Watch.
    @ObservedObject private var watchLink = WatchLink.shared
    /// For Otto's nudge toward the home screen widget.
    @ObservedObject private var widgetPresence = WidgetPresence.shared
    /// Otto's forms (2026-11-12): which he wears, and the rebirths owed.
    @ObservedObject private var companions = CompanionStore.shared
    /// PREVIEW_EVOLVE plays once a launch.
    @State private var evolvePreviewPlayed = false
    @AppStorage(WatchLink.choiceKey) private var sitKindRaw = SitKind.unmeasured.rawValue
    /// "Okay, let's meditate" on one of Otto's screens starts a session the
    /// moment his screen is down, so two covers never overlap. nil: nothing
    /// waiting; 0: open-ended; otherwise a timed session of that many minutes.
    @State private var startAfterOtto: Int?

    @State private var tab: MainTab = .home
    /// The tab the onboarding tour is showing under its dim (`TourHomeScreen`).
    /// While it is set it stands in for `tab`, Otto's Home line steps aside
    /// for the tour's narrator, and this view holds back the modals that could
    /// otherwise open over the tour. Nil everywhere else.
    @Environment(\.tourTab) private var tourTab
    /// Which of Otto's lines is showing on Home; a tap on him advances it.
    @State private var ottoLineIndex = 0
    /// Bumped by every tap on Otto, which jiggles him (`OttoJiggle`).
    #if DEBUG
    /// Settings > Testing > Otto's state: 0 follows the real history, 1 to 13
    /// shows that drawing, so every state can be looked at on a phone.
    @AppStorage(DebugOtto.stageKey) private var debugOttoStage = 0
    #endif
    @State private var ottoPokes = 0
    /// A day tapped on Home's calendar. Profile opens with its log filtered
    /// to it, which is what the old month picker was for.
    @State private var profileDay: Date?
    /// A recent-session row awaiting the delete confirmation.
    @State private var pendingDelete: UUID?

    /// ONE sheet presenter for the whole screen. Stacking several
    /// `.sheet` modifiers on the same view silently breaks all but one of
    /// them (verified on-device: only Begin opened) — so every modal routes
    /// through this enum instead.
    @State private var sheet: HomeSheet?
    /// Where Friends was last opened from, for `friends_opened`: Home's
    /// circle or a goal notification, and whether the circle had a badge.
    @State private var friendsOpening = (source: "home", news: false)
    /// Presented once the current sheet is down. Setting `sheet` while one is
    /// already up drops the new one on the floor.
    @State private var pendingSheet: HomeSheet?
    /// Awards earned but not yet celebrated, oldest first. Announced one at a
    /// time: two unlock screens racing each other would cheapen both.
    @State private var unlockQueue: [AwardEngine.Earned] = []
    /// Awards a landing session earned wait for its reward screen, and open
    /// after Continue (the order of `mockups/reward-v1.html`).
    @State private var holdAwards = false
    /// A session that finished while the app was away (`PendingSave`).
    /// Recomputed on every return to the foreground, because that is the
    /// moment they picked the phone up after sitting.
    @State private var landedWhileAway: UUID?
    /// The glow a landed session just earned, playing on Home.
    @State private var auraGain: AuraGain?
    /// The level the card shows while that plays, counting up to the real
    /// one. nil is the real one.
    @State private var auraCount: Int?
    /// The session the toast above the tab bar is offering to fill in.
    @State private var detailsFor: UUID?
    /// The session whose page opens by itself once the reward screen and any
    /// award unlocks are done (Melvin, 2026-10-13: "have the how'd that go
    /// notes page automatically pop up, instead of being a little banner").
    /// In memory only: if the app goes away first, the toast is the fallback.
    @State private var notesDueFor: UUID?
    /// A session the person ran just landed, so an App Store rating may be
    /// owed (`ReviewPrompt` decides). Asked on Home after the session's page
    /// closes. In memory only: if the app goes away first, the next session
    /// asks instead.
    @State private var ratingDue = false
    /// The same landing may open the founders' note (`FoundersNote` decides),
    /// after the rating ask and never on the same day as Apple's sheet.
    @State private var foundersNoteDue = false
    @Environment(\.requestReview) private var requestReview
    #if DEBUG
    /// `PREVIEW_BREATHING=<seconds elapsed>` opens the sit at that moment, so
    /// the valley's whole arc can be reviewed without waiting ten minutes for
    /// the sun to set. Any non-zero value works; 1 is the arrival frame.
    @State private var sitPreviewElapsed =
        ProcessInfo.processInfo.environment["PREVIEW_BREATHING"].flatMap(Double.init)
    /// `PREVIEW_UNBLOCK_GALLERY=1` opens the unblock-screens gallery, and
    /// `PREVIEW_INTERVENTION_HOWLONG=1` opens the how-long ("Not now")
    /// screen directly, both without a tap: a way to reach either from a
    /// cabled DEBUG install with no Simulator UI automation.
    @State private var unblockPreview: UnblockDebugPreview?
    #endif

    private enum HomeSheet: Identifiable {
        case setup, settings
        /// The how-to guide, opened from its circle under the streak on Home
        /// (Melvin, 2026-09-21: the Guide tab makes way for Block).
        case guide
        case results(UUID)
        /// A saved session, shown (`mockups/session-view.html`, 2026-09-27):
        /// who, when, the title, the numbers, every photo and video, what was
        /// practised, and private notes, with Edit one tap away. What Home's
        /// Recent rows and Profile's week log open now; `.save` is kept for
        /// Edit itself and for the "Add how that felt" toast.
        case view(UUID)
        /// Save session (Friends): opens when a live session lands, then
        /// chains into its results.
        case save(UUID)
        /// A session the Watch ended without a score (too short, unreadable).
        case discarded(SessionCoordinator.Discard)
        /// The offer, after the first meditation (2026-09-15). Opens when a
        /// free user leaves the first results screen.
        case paywall
        /// One of Otto's twenty screens, from "Otto wants a word".
        case intervention(InterventionKind)
        /// The free-week offer, from switching a blocker on. Block is paid.
        case blockPaywall
        /// What a finished session earned (`SessionRewardView`).
        case reward(SessionReward)
        /// Friends, from its circle on Home, when the Store has its tab.
        case friends
        /// The Shop, from its circle on Home, when Friends has the tab
        /// (Melvin, 2026-10-23: "switch friends and store").
        case store
        /// Otto's one-time ask to pick an app for him to hold (2026-10-13),
        /// for members with nothing held (`BlockAppsPrompt`).
        case pickApps
        /// Melvin and Aziz's thank-you, asking for anything to change and a
        /// review (`FoundersNote`, 2026-10-26).
        case foundersNote
        /// Otto reborn into a new form (`EvolutionView`), on a quiet Home.
        /// `preview` (DEBUG PREVIEW_EVOLVE) stores nothing.
        case evolve(Companion, preview: Bool)
        /// Otto's forms: every form he can take, and choosing one.
        case forms

        var id: String {
            switch self {
            case .setup: return "setup"
            case .settings: return "settings"
            case .guide: return "guide"
            case .results(let id): return "results-\(id)"
            case .view(let id): return "view-\(id)"
            case .save(let id): return "save-\(id)"
            case .discarded(let d): return "discarded-\(d.id)"
            case .paywall: return "paywall"
            case .intervention(let kind): return "intervention-\(kind.rawValue)"
            case .blockPaywall: return "blockPaywall"
            case .friends: return "friends"
            case .store: return "store"
            case .reward(let r): return "reward-\(r.id)"
            case .pickApps: return "pickApps"
            case .foundersNote: return "foundersNote"
            case .evolve(let form, _): return "evolve-\(form.rawValue)"
            case .forms: return "forms"
            }
        }
    }

    /// The plan the post-session paywall preselects. Monthly, since the
    /// 7-day trial renews into it.
    @State private var paywallPlan: SubscriptionPlan = SubscriptionPlan.preselected
    @ObservedObject private var firstOffer = FirstSessionOffer.shared

    /// One cover at a time; anything asked for while one is up waits its turn.
    private func present(_ next: HomeSheet) {
        let queued = sheet != nil
        if queued { pendingSheet = next } else { sheet = next }
        if case .intervention = next {
            BlockTrace.step(queued ? "Otto waits behind another cover" : "Otto's cover presenting")
        }
    }

    /// The tab bar's measured height, handed to the tabs as
    /// `tabBarClearance` for the pages pushed inside them.
    @State private var tabBarHeight: CGFloat = 0

    /// The tab on screen: the tour's while it runs, the person's otherwise.
    private var shownTab: MainTab { tourTab ?? tab }

    /// Home with nothing over it, nothing running and nothing queued: the
    /// only moment Otto's one-time app ask may appear.
    private var homeIsQuiet: Bool {
        sheet == nil && pendingSheet == nil && coordinator.active == nil
            && tourTab == nil && unlockQueue.isEmpty && !holdAwards && tab == .home
    }

    /// A member with no apps held who hasn't been asked (`BlockAppsPrompt`).
    private var appsAskEligible: Bool {
        FeatureFlags.block && BlockAppsPrompt.shouldAsk(blockers: block.state.blockers,
                                                        asked: BlockAppsPrompt.wasAsked(),
                                                        allowed: BlockAccess.allowed(store.entitlements))
    }

    /// One of Otto's screens is up or waiting behind another cover.
    private var ottoShowing: Bool {
        for s in [sheet, pendingSheet] {
            if case .some(.intervention) = s { return true }
        }
        return false
    }

    /// The bar reads what is on screen, so the tour's tab shows as selected;
    /// a tap writes the person's own selection.
    private var tabSelection: Binding<MainTab> {
        Binding(get: { shownTab }, set: { tab = $0 })
    }

    var body: some View {
        Group {
            switch shownTab {
            case .home:
                homeTab
            case .guide:
                GuideView(embedded: true) { sheet = .setup }
                    .onAppear { Analytics.track(.guideOpened) }
            case .block:
                BlockTab(block: block, entitlements: store.entitlements,
                         onPaywall: { present(.blockPaywall) },
                         onMeditate: { present(.setup) })
            case .friends:
                if FeatureFlags.friends { FriendsTab(onDecline: { tab = .home }) } else { SearchTab() }
            case .store:
                ShopTab()
            case .profile:
                // Same destination Home's own rows open, through this
                // view's single sheet presenter (Melvin, 2026-09-23: a
                // session opened from Profile's week list must show the
                // same screen Home shows for it).
                ProfileTab(selectedDay: $profileDay,
                           openSession: { id in sheet = .view(id) }) {
                    sheet = .settings
                }
            }
        }
        // On the tabs only, not on the sheets presented further down this
        // chain: a sheet covers the bar, so its pages need no clearance.
        .environment(\.tabBarClearance, tabBarHeight)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                // The Watch announced End; the payload is seconds behind. The
                // live screen is already down — this is the handoff's face.
                if coordinator.receivingFromWatch {
                    HStack(spacing: 9) {
                        ProgressView().controlSize(.small).tint(AppColor.calmAccent)
                        Text("Receiving from your Watch…")
                            .font(AppFont.caption)
                            .foregroundStyle(AppColor.textSecondary)
                    }
                    .padding(.horizontal, 15)
                    .padding(.vertical, 9)
                    .background(AppColor.backgroundSecondary.opacity(0.92), in: Capsule())
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if shownTab == .home, let id = detailsFor, auraGain == nil, notesDueFor == nil {
                    detailsToast(id).environment(\.tileDim, Self.tileDim)
                }
                MainTabBar(selection: tabSelection) { sheet = .setup }
                    .environment(\.friendsUnread, FeatureFlags.friendsCircle ? 0 : community.unseenCount)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tabBarHeight = $0 }
            }
            .animation(.easeOut(duration: 0.25), value: coordinator.receivingFromWatch)
            .animation(.easeOut(duration: 0.25), value: detailsFor)
        }
        // The bar stays on the floor whatever the keyboard does. A keyboard
        // inset that outlived its keyboard is the likeliest reason it was
        // once seen floating too high (Melvin, 2026-11-18).
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .screenBackground()
        .fullScreenCover(item: Binding(
            get: { tourTab == nil && !holdAwards ? unlockQueue.first : nil },
            set: { _ in })) { item in
            AwardUnlockView(item: item) {
                AwardsInbox.markAnnounced(item.award.id)
                // Sent once, as it is announced: the inbox never announces an
                // award twice. Score awards are never sent (`awardUnlocked`).
                if let event = Analytics.awardUnlocked(item.award) { Analytics.track(event) }
                unlockQueue.removeFirst()
            }
        }
        .onAppear {
            refreshAwards()
            companions.refresh()
            #if DEBUG
            // PREVIEW_FORMS=1 opens Otto's forms.
            if ProcessInfo.processInfo.environment["PREVIEW_FORMS"] != nil { present(.forms) }
            #endif
            // A goal push tapped from a cold launch: the post went out before
            // this view existed (2026-10-18 review).
            if FriendsPush.pending { openFriendsFromPush() }
        }
        // A rebirth or a form chosen: the widget and the Watch follow.
        .onChange(of: companions.chosen) { _, _ in
            OttoWidgetPublisher.publish(context: context, member: true)
            ReminderScheduler.replan()
        }
        .onChange(of: sessions.count) { _, _ in
            refreshAwards(); readDetailsPrompt()
            // A session landed or was deleted: Otto's glow and the streak on
            // the home screen widget move with it, and so do the reminders.
            OttoWidgetPublisher.publish(context: context, member: true)
            ReminderScheduler.replan()
        }
        // The widget's tap (`coherence808://home`).
        .onReceive(NotificationCenter.default.publisher(for: WidgetLink.openHome)) { _ in tab = .home }
        // "Meditate now" on a goal page: Friends closes and the plus opens.
        .onReceive(NotificationCenter.default.publisher(for: .openMeditate)) { _ in
            if case .friends? = sheet { pendingSheet = .setup; sheet = nil } else { present(.setup) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openFriends)) { _ in openFriendsFromPush() }
        .modifier(DiscardHook(discard: coordinator.lastDiscard,
                              sessionActive: coordinator.active != nil) { d in
            if sheet == nil { sheet = .discarded(d) } else { pendingSheet = .discarded(d) }
        })
        .modifier(QuietHomeHooks(quiet: homeIsQuiet, evolveDue: evolveDue,
                                 notesDue: notesDueFor, ratingDue: ratingDue,
                                 noteDue: foundersNoteDue, appsEligible: appsAskEligible,
                                 openEvolve: { form in
                                     let preview = CompanionStore.previewEvolve == form && !evolvePreviewPlayed
                                         && !owedForms.contains(form)
                                     if preview { evolvePreviewPlayed = true }
                                     present(.evolve(form, preview: preview))
                                 },
                                 openNotes: { id in
                                     notesDueFor = nil
                                     guard sessions.contains(where: { $0.id == id }) else { return }
                                     present(.save(id))
                                 },
                                 askForRating: askForRating,
                                 askForNote: askForFoundersNote,
                                 askForApps: { present(.pickApps) }))
        .firstSessionHooks(offer: firstOffer, paid: store.entitlements.paid,
                           onOpenSetup: { present(.setup) },
                           onPaywallDue: { present(.paywall) })
        .modifier(RootHooks(community: community, users: users,
                            sessionActive: coordinator.active != nil,
                            awardShowing: !unlockQueue.isEmpty && !holdAwards,
                            coverShowing: sheet != nil,
                            touring: tourTab != nil,
                            lastSessionID: coordinator.lastSessionID,
                            resumedID: landedWhileAway,
                            holdAwards: $holdAwards,
                            onLanded: celebrate))
        .modifier(BlockHooks(block: block,
                             sessionActive: coordinator.active != nil,
                             awardShowing: !unlockQueue.isEmpty,
                             ottoShowing: ottoShowing,
                             lastSessionID: coordinator.lastSessionID,
                             sessions: sessions,
                             scenePhase: scenePhase,
                             pick: { InterventionPicker.pick(interventionContext, recent: block.recentInterventions) },
                             present: { present(.intervention($0)) }))
        // Picking the phone up after a sit IS the moment to grade it, and by
        // then the app has usually been suspended or killed, so nothing is
        // left in memory to act on. Read the waiting session off disk instead.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { readLandedSession(); readDetailsPrompt() }
        }
        .onAppear { readLandedSession(); readDetailsPrompt() }
        .onChange(of: prefsRows.compactMap(\.evidenceGrantSince).min()) { _, _ in refreshAwards() }
        // A friend added, a goal started, a week finished (2026-10-27).
        .onChange(of: community.friendFacts) { _, _ in refreshAwards() }
        #if DEBUG
        .fullScreenCover(item: Binding(get: { sitPreviewElapsed.map { SitPreview(elapsed: $0) } },
                                       set: { _ in sitPreviewElapsed = nil })) { preview in
            SessionActiveView(startedAt: Date().addingTimeInterval(-preview.elapsed),
                              plannedDurationSec: 600,
                              planChip: "10 min · Silence") { sitPreviewElapsed = nil }
        }
        .modifier(UnblockPreviewHook(which: $unblockPreview, block: block))
        .onAppear(perform: debugPreviewHooks)
        #endif
        // A session is running on the Watch — take over the phone for every mode.
        // Not while the Ready screen is up: a sit begun there runs over it
        // (`SessionSetupView.hosting`), so there is no second cover to slide.
        .fullScreenCover(item: Binding(get: { () -> SessionCoordinator.ActiveSession? in
                                           if case .setup = sheet { return nil }
                                           return coordinator.active },
                                       set: { _ in })) { session in
            SessionActiveView(startedAt: session.startedAt,
                              plannedDurationSec: session.plannedDurationSec,
                              planChip: planChip(session)) {
                coordinator.endActiveSession()
            }
        }
        // The Watch refused to start — explain what to fix before anything else.
        .fullScreenCover(item: $coordinator.startFailure) { failure in
            PermissionBlockedView(failure: failure) { coordinator.startFailure = nil }
        }
        // Full-screen, not a sheet: a sheet keeps the presenting screen visible
        // in the strip above it, and on a dark theme that strip reads as a
        // rendering glitch (Melvin hit it while screenshotting). Every
        // destination carries its own Done or Cancel, so nothing needs the
        // swipe-down affordance.
        .fullScreenCover(item: $sheet, onDismiss: {
            // "Okay, let's meditate" opens the + screen (Aziz, 2026-09-30),
            // not a session already running: the timer, sound and Begin are
            // the person's to choose. It used to start at once (Melvin,
            // 2026-09-22).
            if startAfterOtto != nil {
                startAfterOtto = nil
                sheet = .setup
                return
            }
            if let next = pendingSheet {
                pendingSheet = nil
                // Otto asks only while something is held: a session that
                // ended behind another cover may have opened the apps.
                if case .intervention = next {
                    if block.holding().isEmpty { return }
                    BlockTrace.step("Otto's cover presenting, after the one before it")
                }
                sheet = next
            }
        }) { which in
            switch which {
            case .setup:
                SessionSetupView()
            case .settings:
                SettingsView()
            case .guide:
                GuideView { pendingSheet = .setup; sheet = nil }
                    .onAppear { Analytics.track(.guideOpened) }
            case .results(let id):
                SessionResultsView(sessionID: id)
            case .view(let id):
                SessionView(sessionID: id)
            case .save(let id):
                SaveSessionView(sessionID: id, mode: .edit) {
                    SessionDetails.clear(id)
                    detailsFor = nil
                    sheet = nil
                }
            case .discarded(let discard):
                SessionTooShortView(discard: discard,
                                    onStartAgain: { pendingSheet = .setup; sheet = nil },
                                    onDone: { sheet = nil })
            case .paywall:
                // The same screen and ladder onboarding used to end on. Both
                // exits (bought, or declined down to free) close the grant:
                // from here the free tier applies, including to the session
                // they just left.
                PaywallScreen(placement: "first_session", plan: $paywallPlan) { _ in
                    firstOffer.markShown()
                    sheet = nil
                }
            case .intervention(let kind):
                InterventionView(kind: kind, context: interventionContext, block: block,
                                 onMeditate: { minutes in
                                     startAfterOtto = minutes ?? 0
                                     sheet = nil
                                 },
                                 onClose: {
                                     BlockTrace.step("Otto closed (a pass taken)")
                                     sheet = nil
                                 })
                    .onAppear { block.noteInterventionShown(kind) }
                    .onDisappear { BlockTrace.step("Otto's \(kind.rawValue) screen is gone") }
            case .blockPaywall:
                PaywallScreen(placement: "block", plan: $paywallPlan) { _ in sheet = nil }
            case .friends:
                FriendsTab(onClose: { sheet = nil },
                           openedFrom: friendsOpening.source, hadNews: friendsOpening.news)
            case .store:
                ShopTab(onClose: { sheet = nil })
            case .pickApps:
                BlockAppsAskView { sheet = nil }
            case .foundersNote:
                FoundersNoteView { sheet = nil }
            case .evolve(let form, let preview):
                EvolutionView(from: preview ? .otto : companions.chosen, fromStage: auraStage, to: form,
                              lifetime: lifetimePoints,
                              index: preview ? 1 : companions.playedThisLaunch + 1,
                              total: preview ? 1 : companions.playedThisLaunch + max(1, owedForms.count),
                              wearsHat: (OttoAuraFigure.previewHat ?? prefsRows.first?.wornHatIDValue) != nil,
                              onRevealed: {
                                  guard !preview else { return }
                                  companions.announce(form)
                              },
                              onMeditate: { pendingSheet = .setup; sheet = nil },
                              onDone: { sheet = nil })
            case .forms:
                OttoFormsView(lifetime: lifetimePoints, stage: auraStage) { sheet = nil }
            case .reward(let reward):
                SessionRewardView(reward: reward) {
                    holdAwards = false
                    sheet = nil
                }
                .onAppear {
                    // Judged from sessions alone, never the glow on screen,
                    // which counts Block's "Not now" windows (see
                    // `sessionOnlyStages`).
                    let stages = sessionOnlyStages(landing: reward.id)
                    Analytics.track(.rewardViewed(stageUp: stages.map { $0.after > $0.before } ?? false,
                                                  goals: reward.countedFor.count))
                }
            }
        }
    }

    /// What Otto knows when he asks: the hour, the streak, his own glow, and
    /// a friend who meditated today, so each of his screens only says what is
    /// true.
    private var interventionContext: InterventionContext {
        let dates = sessions.map(\.startedAt)
        let friend: String? = {
            guard FeatureFlags.friends else { return nil }
            // From the practice stats friends publish, not the feed, which is
            // no longer loaded (posting was removed 2026-09-27).
            let today = community.friends.compactMap { community.person($0) }.first {
                $0.practice.lastSessionAt.map(Calendar.current.isDateInToday) ?? false
            }
            guard let name = today?.displayName,
                  let first = name.split(separator: " ").first else { return nil }
            return String(first)
        }()
        return InterventionContext(hour: Calendar.current.component(.hour, from: Date()),
                                   streak: StreakCalculator.streak(from: dates).current,
                                   aura: auraStage,
                                   friendWhoSat: friend,
                                   meditatedToday: dates.contains(where: Calendar.current.isDateInToday))
    }


    #if DEBUG
    /// The simulator review hooks (`PREVIEW_*`, `DEMO_*`). A function rather
    /// than an inline closure: as one expression on the body's chain it sent
    /// the type checker over its time limit (2026-09-15).
    private func debugPreviewHooks() {
            // PREVIEW_RATING=1 marks a rating ask due, as a landed session
            // does, so Apple's sheet appears once Home is quiet (`ReviewPrompt`
            // still decides; pair with PREVIEW_HISTORY=1 so there is a session).
            if ProcessInfo.processInfo.environment["PREVIEW_RATING"] == "1" { ratingDue = true }
            // PREVIEW_FOUNDERS_NOTE=1 opens the founders' note over Home.
            if ProcessInfo.processInfo.environment["PREVIEW_FOUNDERS_NOTE"] == "1", sheet == nil {
                sheet = .foundersNote
            }
            // PREVIEW_GUIDE=1 opens the guide.
            if ProcessInfo.processInfo.environment["PREVIEW_GUIDE"] == "1", sheet == nil { sheet = .guide }
            // PREVIEW_SETTINGS=1 opens Settings, to review its rows (the
            // Sound card, 2026-10-09) without the gear.
            if ProcessInfo.processInfo.environment["PREVIEW_SETTINGS"] == "1", sheet == nil {
                sheet = .settings
            }
            // PREVIEW_REWARD=<from>:<to> opens the reward screen with a
            // demo session (18 minutes, streak 4 to 5) and that glow.
            if let raw = ProcessInfo.processInfo.environment["PREVIEW_REWARD"], sheet == nil {
                let parts = raw.split(separator: ":").compactMap { Int($0) }
                // With a stored session, its page opens after Continue, as
                // after a real one (the auto-open, 2026-10-13).
                if let newest = sessions.max(by: { $0.startedAt < $1.startedAt }), FeatureFlags.friends {
                    notesDueFor = newest.id
                }
                // And the rating ask after it, as after a real one.
                ratingDue = true
                // PREVIEW_WEEKDONE=Aziz: the "Week done with" line, and its points.
                let weekDone = (ProcessInfo.processInfo.environment["PREVIEW_WEEKDONE"] ?? "")
                    .split(separator: ",").map(String.init)
                sheet = .reward(SessionReward(id: UUID(), seconds: 18 * 60, streakBefore: 4, streakAfter: 5,
                                              points: 18 + weekDone.count * FriendsLedger.pointsPerWeek,
                                              bankBefore: 124,
                                              glowBefore: parts.first ?? OttoAura.startLevel,
                                              glowAfter: parts.count > 1 ? parts[1] : 50,
                                              // PREVIEW_COUNTED=Ana,Daniel: the "Counted for" line.
                                              countedFor: (ProcessInfo.processInfo.environment["PREVIEW_COUNTED"] ?? "")
                                                  .split(separator: ",").map(String.init),
                                              weekDoneWith: weekDone,
                                              // With PREVIEW_BLOCK=earn.
                                              screenTimeEarned: BlockRules.earned(byWorth: 18 * 60, endingAt: Date(),
                                                                                  in: block.state)))
            }
            // PREVIEW_AURA=<from>:<to> replays a landed session's glow on
            // Home, without waiting a day for a real one to earn it.
            if let raw = ProcessInfo.processInfo.environment["PREVIEW_AURA"] {
                let parts = raw.split(separator: ":").compactMap { Int($0) }
                let from = parts.first ?? OttoAura.startLevel
                let to = parts.count > 1 ? parts[1] : from + 10
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(700))
                    tab = .home
                    ottoLineIndex = 0
                    ottoPokes += 1
                    auraGain = AuraGain(sessionID: UUID(), from: from, to: to)
                    // The toast the real flow raises, on the newest session.
                    if FeatureFlags.friends, let newest = sessions.first {
                        SessionDetails.set(newest.id)
                        detailsFor = newest.id
                    }
                    await countGlow(from: from, to: to)
                }
            }
            if let name = ProcessInfo.processInfo.environment["DEMO_NAME"] {
                let u = SessionStore.currentUser(in: context)
                // Replaces whatever is there, so store and website shots never
                // carry a founder's name (Aziz, 2026-09-28).
                if u.displayName != name { u.displayName = name; try? context.save() }
            }
            // Store screenshots of the Profile tab: the handle is optional in
            // onboarding, so a seeded profile has none unless asked for here.
            if let handle = ProcessInfo.processInfo.environment["DEMO_USERNAME"] {
                let u = SessionStore.currentUser(in: context)
                let normalized = Username.normalize(handle)
                if u.username != normalized { u.username = normalized; try? context.save() }
            }
            if ProcessInfo.processInfo.environment["PREVIEW_BLOCKED"] == "1" {
                coordinator.startFailure = .heartRateUnavailable
            }
            if ProcessInfo.processInfo.environment["PREVIEW_HISTORY"] == "1" {
                DemoData.seedHistory(in: context)
            }
            if ProcessInfo.processInfo.environment["PREVIEW_NOISY"] == "1" {
                DemoData.seedNoisyBad(in: context)
            }
            if ProcessInfo.processInfo.environment["PREVIEW_RESULTS"] == "1", sheet == nil {
                sheet = .results(DemoData.seedResults(in: context))
            }
            // PREVIEW_SETUP=1 opens the Ready screen, so its layout can be
            // checked on any simulator without tapping the plus; `=sound`
            // opens it on the sound list.
            if ["1", "sound"].contains(ProcessInfo.processInfo.environment["PREVIEW_SETUP"]), sheet == nil {
                sheet = .setup
            }
            // PREVIEW_AWARD=<award id> (e.g. streak-3) announces that award,
            // so the unlock screen can be reviewed without earning it.
            if let id = ProcessInfo.processInfo.environment["PREVIEW_AWARD"],
               let award = Award.all.first(where: { $0.id == id }) ?? Award.all.first,
               unlockQueue.isEmpty {
                unlockQueue = [AwardEngine.Earned(award: award, earnedAt: Date(),
                                                  progress: 1, progressText: nil)]
            }
            if let secs = ProcessInfo.processInfo.environment["PREVIEW_TOO_SHORT"].flatMap(Int.init), sheet == nil {
                sheet = .discarded(.init(id: UUID(), durationSec: secs))
            }
            if ProcessInfo.processInfo.environment["PREVIEW_SAVE"] == "1", sheet == nil {
                sheet = .save(DemoData.seedResults(in: context))
            }
            // PREVIEW_SAVE=new: a session that was never saved, as the page
            // opens after a real one (Friends preset, the big photo button).
            if ProcessInfo.processInfo.environment["PREVIEW_SAVE"] == "new", sheet == nil {
                let id = DemoData.seedResults(in: context)
                if let r = SessionStore.reflection(for: id, in: context) { context.delete(r) }
                for p in SessionStore.photos(for: id, in: context) { SessionStore.removePhotoItem(id: p.id, in: context) }
                try? context.save()
                sheet = .save(id)
            }
            // PREVIEW_SESSION=1 opens a demo session's own page (`SessionView`,
            // 2026-09-27), the way Home's Recent rows and Profile's week log do.
            if ProcessInfo.processInfo.environment["PREVIEW_SESSION"] == "1", sheet == nil {
                sheet = .view(DemoData.seedResults(in: context))
            }
            if ProcessInfo.processInfo.environment["PREVIEW_FIRST_PAYWALL"] == "1", sheet == nil {
                sheet = .paywall
            }
            // PREVIEW_INTERVENTION=<kind> (e.g. faceTime) opens that one of
            // Otto's screens; any other value opens a picked one.
            if let raw = ProcessInfo.processInfo.environment["PREVIEW_INTERVENTION"], sheet == nil {
                sheet = .intervention(InterventionKind(rawValue: raw)
                                      ?? InterventionPicker.pick(interventionContext, recent: []))
            }
            // PREVIEW_UNBLOCK_GALLERY=1 opens the unblock-screens gallery
            // (Settings > DEBUG) directly; PREVIEW_INTERVENTION_HOWLONG=1
            // opens the how-long ("Not now") screen directly. Both a way in
            // with no tap, for a cabled DEBUG install with no UI automation.
            if ProcessInfo.processInfo.environment["PREVIEW_UNBLOCK_GALLERY"] == "1", unblockPreview == nil {
                unblockPreview = .gallery
            }
            if ProcessInfo.processInfo.environment["PREVIEW_INTERVENTION_HOWLONG"] == "1", unblockPreview == nil {
                unblockPreview = .howLong
            }
            // PREVIEW_UNBLOCK_KIND=<kind> opens that kind exactly as tapping
            // its row in the gallery would (rehearsal mode): a way to prove
            // any one of the twenty renders correctly with no tap.
            if let raw = ProcessInfo.processInfo.environment["PREVIEW_UNBLOCK_KIND"], unblockPreview == nil,
               let kind = InterventionKind(rawValue: raw) {
                unblockPreview = .kind(kind)
            }
            if let v = ProcessInfo.processInfo.environment["PREVIEW_TURNOFF"], unblockPreview == nil {
                unblockPreview = .turnOff(v)
            }
            if let which = ProcessInfo.processInfo.environment["PREVIEW_TAB"] {
                switch which {
                case "block": tab = FeatureFlags.block ? .block : .guide
                case "guide": tab = .guide
                // Whichever of Friends and the Shop is the Home circle opens
                // as its cover, so the preview opens that too.
                case "friends", "search":
                    if FeatureFlags.friendsCircle { if sheet == nil { sheet = .friends } } else { tab = .friends }
                case "store", "shop":
                    if FeatureFlags.shopHasTab { tab = .store }
                    else if FeatureFlags.shopCircle { if sheet == nil { sheet = .store } }
                    else { tab = .home }
                case "profile": tab = .profile
                default: tab = .home
                }
            }
        
    }
    #endif

    // MARK: - Home

    /// Home is the valley (Melvin, 2026-09-21, with Brainrot's home screen as
    /// the reference and Aziz's sit and Ready screens as the theme): Otto in
    /// the middle of the meadow at his aura stage, what he has to say in a
    /// bubble over his head, the streak in the corner, and everything else on
    /// cream cards resting on the grass below him.
    ///
    /// **It is Aziz's `ValleyScene`, not a copy of it**, at the top of its
    /// day, so Home, Ready and the sit are one place and Otto never changes
    /// picture between them. The page under the scene is the meadow's own
    /// bottom colour, so the grass runs on behind the cards.
    private var homeTab: some View {
        GeometryReader { proxy in
            // 80 percent, not 74 (Melvin, 2026-09-23): the bubble has to start
            // below the guide circle, so Otto sits lower to leave it room,
            // and the cards under him move down with him.
            let sceneHeight = proxy.safeAreaInsets.top + proxy.size.height * 0.80
            ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: 0) {
                    homeScene(width: proxy.size.width, height: sceneHeight,
                              topInset: proxy.safeAreaInsets.top)
                    VStack(alignment: .leading, spacing: 16) {
                        auraCard
                            .anchorPreference(key: TourTargetKey.self, value: .bounds) { [.glow: $0] }
                            .contentShape(Rectangle())
                            .onTapGesture { Tactile.tap(); present(.forms) }
                        statTiles
                        // Under the three tiles (Melvin, 2026-11-13).
                        formRow
                            .id("homeFormRow")
                        calendarCard
                        proofSection
                        #if DEBUG
                        debugButtons
                        #endif
                    }
                    .padding(.horizontal, AppMetrics.screenPadding)
                    // The cards rise onto the near meadow, just under his
                    // cushion, rather than waiting below a field of empty
                    // grass: Brainrot puts its number straight under the brain.
                    .padding(.top, -sceneHeight * 0.17)
                    .padding(.bottom, 24)
                }
            }
            .scrollIndicators(.hidden)
            .ignoresSafeArea(edges: .top)
            // The cards reach the top once the valley has scrolled away, and
            // at night the status bar is white over cream (2026-09-29).
            .modifier(StatusBarScrim(height: proxy.safeAreaInsets.top,
                                     threshold: sceneHeight - proxy.safeAreaInsets.top - 60))
            .environment(\.tileDim, Self.tileDim)
            // The page is grass. The sky that shows when the top is pulled
            // down scrolls WITH the scene (see `homeScene`): a background
            // pinned half sky and half grass showed a band of sky behind the
            // cards as soon as the page moved.
            .background(Self.meadow.ignoresSafeArea())
            #if DEBUG
            // PREVIEW_HOME_SCROLL=<0...1>: scrolls Home so the "Otto's next
            // form" row sits that far down the screen (store screenshots).
            .task {
                guard let y = ProcessInfo.processInfo.environment["PREVIEW_HOME_SCROLL"].flatMap(Double.init) else { return }
                try? await Task.sleep(for: .seconds(1.5))
                reader.scrollTo("homeFormRow", anchor: UnitPoint(x: 0.5, y: y))
            }
            #endif
            }
        }
    }

    /// Home follows the real time of day (Melvin, 2026-09-23), so its
    /// greeting's ink and the grass under the cards follow it too.
    private static var homeDay: DayLight { DayLight.now }
    /// The meadow's colour at its near edge, which the page continues.
    private static var meadow: Color { homeDay.field[1] }
    /// How much Home's tiles dim for the hour (Melvin, 2026-09-26: the white
    /// "stands out a lot very boldly" on a night valley): nothing by day, 6
    /// percent under the night sky, eased in on the sky's own clock. Six is
    /// as far as the caption inks were darkened to stay readable on it.
    static var tileDim: Double {
        let t = min(max((DayLight.clockProgress() - 0.32) / (0.65 - 0.32), 0), 1)
        return 0.06 * t * t * (3 - 2 * t)
    }

    /// The valley with Otto in it, and the three things laid on the sky.
    private func homeScene(width: CGFloat, height: CGFloat, topInset: CGFloat) -> some View {
        let size = CGSize(width: width, height: height)
        let ottoTop = SitLayout.ottoTop(in: size)
        let ottoSize = 186 * SitLayout.scale(in: size)
        return ZStack(alignment: .top) {
            ValleyScene(progress: 0, aura: auraStage, auraLook: auraLook, jiggle: ottoPokes, clock: true)
                .frame(width: width, height: height)
                .fadesIntoMeadow(Self.meadow)

            // The greeting, centred, where Brainrot writes its name. The
            // streak sits in the corner beside it, a flame and a number.
            VStack(spacing: 2) {
                Text(greeting)
                    .font(DisplayFont.display(24, .heavy))
                    .onValley()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(Date().formatted(.dateTime.weekday(.wide).day().month(.wide)))
                    .font(AppFont.caption)
                    .onValley(soft: true)
            }
            .padding(.horizontal, 84)
            .frame(maxWidth: .infinity)
            .padding(.top, topInset + 10)

            // The streak, top left, bare on the sky: a bigger flame and its
            // number, no circle (Aziz, 2026-09-29).
            streakBadge
                .anchorPreference(key: TourTargetKey.self, value: .bounds) { [.streak: $0] }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, AppMetrics.screenPadding)
                .padding(.top, topInset + 2)

            // Top right: whichever of Friends and the Shop has no tab (Friends
            // 2026-09-27 to 10-23, "make friends a button"; moved from the
            // left, Aziz, 2026-09-29; the Shop since Melvin's swap,
            // 2026-10-23), and under it the guide (Melvin, 2026-09-21: the
            // Guide leaves the tab bar for Block).
            VStack(spacing: 10) {
                if FeatureFlags.friendsCircle {
                    friendsBadge
                        .anchorPreference(key: TourTargetKey.self, value: .bounds) { [.friendsCircle: $0] }
                } else if FeatureFlags.shopCircle {
                    shopBadge
                        .anchorPreference(key: TourTargetKey.self, value: .bounds) { [.shopCircle: $0] }
                }
                guideBadge
                    .anchorPreference(key: TourTargetKey.self, value: .bounds) { [.guide: $0] }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.trailing, AppMetrics.screenPadding)
            .padding(.top, topInset + 6)

            // The glow a landed session just earned. Under his bubble, so
            // the sparks pass behind the words rather than across them.
            if let gain = auraGain {
                AuraGainBurst(gain: max(0, gain.to - gain.from), size: ottoSize)
                    .position(x: width / 2, y: ottoTop + ottoSize * 0.42)
                    .id(gain.sessionID)
            }

            // What he says, pinned by its bottom to just above his head, the
            // way the Ready screen pins its line, so the tail lands on him on
            // every phone. Not during the onboarding tour, where he is the one
            // walking the reader through, and two of his bubbles would talk
            // over each other. Its TOP is held below the streak and guide
            // circles (6 + 54 + 10 + 54, and 8 of air): a long line used to
            // grow up into the corner and cover the guide (Melvin,
            // 2026-09-23).
            // A hat takes the room above his head, so the bubble rises by as
            // much as the hat does. It narrows too, to pass between the corner
            // circles, which lets it climb to just under the date.
            let hat = OttoAuraFigure.previewHat ?? prefsRows.first?.wornHatIDValue
            let hatRise = OttoAuraFigure.hatRise(hat, size: 186 * SitLayout.scale(in: size) * 1.17,
                                                 form: CompanionStore.shared.effective)
            let bubbleTop = topInset + (hatRise > 0 ? 66 : 132)
            let bubbleWidth = hatRise > 0 ? min(width - 152, 330) : min(width - 56, 330)
            if tourTab == nil {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    // Made of the same sand as the cards below it, and dimmed
                    // with them at night (`SpeechBubbleStyle`).
                    OttoSpeech(text: ottoLines[ottoLineIndex % ottoLines.count],
                               tail: .bottom, size: 17,
                               alignment: .center,
                               speaking: .constant(false))
                }
                .frame(width: bubbleWidth, height: max(0, ottoTop - 8 - hatRise - bubbleTop))
                .padding(.top, bubbleTop)
            }

            // Tapping him jiggles him and changes what he says.
            Color.clear
                .contentShape(Rectangle())
                .frame(width: ottoSize, height: ottoSize)
                .position(x: width / 2, y: ottoTop + ottoSize / 2)
                .tactileTap {
                    ottoLineIndex += 1
                    ottoPokes += 1
                }
                .accessibilityElement()
                .accessibilityLabel("Otto")
                .accessibilityHint("Says something new")
                .accessibilityAddTraits(.isButton)
        }
        .frame(width: width, height: height)
        // Sky above the scene for a pull past the top.
        .background(alignment: .top) {
            Self.homeDay.sky[0]
                .frame(height: 1000)
                .offset(y: -1000)
        }
    }

    /// What Otto says, written by rules from the same facts the pill and the
    /// nudge read, never generated. The first line is the one that matters
    /// today; a tap cycles through the rest, then through `OttoSayings`,
    /// twenty-five lines of his own and of famous meditators, started at a
    /// different one each day.
    ///
    /// Nothing here mentions a score or a doorway (Melvin, 2026-09-22): a
    /// session on the phone is the product, and there are endless ways to
    /// meditate, so he never prescribes one. The one exception is the Apple
    /// Watch (Aziz, 2026-09-29): with a Watch paired and not yet measuring,
    /// he nudges toward it. Never without a paired Watch, so nobody is told
    /// about hardware they do not own.
    private var ottoLines: [String] {
        let cal = Calendar.current
        let streak = StreakCalculator.streak(from: sessions.map(\.startedAt))
        let practicedToday = sessions.contains { cal.isDateInToday($0.startedAt) }
        var lines: [String] = []
        // A sit has just landed and his glow is climbing: that is the news.
        if let gain = auraGain {
            if sessions.count <= 1 {
                lines.append("That's your first one. Look what it did to me.")
            } else if gain.to > gain.from {
                lines.append(OttoAura.Stage(level: gain.to) > OttoAura.Stage(level: gain.from)
                             ? "Look at me now. That's what showing up does."
                             : "That's today done. I'm brighter for it.")
            } else {
                lines.append("Twice in one day. I'm already glowing from the first.")
            }
        }
        // Holding apps is the most useful thing he can say (Block, 2026-09-22).
        if FeatureFlags.block, !block.holding().isEmpty {
            let held = block.holding()
            lines.append(held.allSatisfy { $0.earn != nil }
                         ? "I'm holding your apps. Meditate with me to earn some time."
                         : "I'm holding your apps. A short session and they're yours.")
        }
        // The Apple Watch, periodically (Aziz, 2026-09-30: "make sure otto
        // periodically reminds the people that they can use the apple
        // watch"): his opening line every other day, unless a session just
        // landed or apps are held, and in his rotation every day.
        let watchLeads = Calendar.current.ordinality(of: .day, in: .era, for: Date()).map { $0 % 2 == 0 } ?? false
        if let nudge = watchNudge, watchLeads { lines.append(nudge) }
        // The home screen widget, the same way on the other days (Melvin,
        // 2026-10-07), and only while none is on the home screen.
        if let nudge = widgetNudge, !watchLeads { lines.append(nudge) }
        // His mood leads when it is the news, then where today stands. Both
        // are `OttoLines`, which the home screen widget reads too.
        if let mood = OttoLines.mood(auraStage, practicedToday: practicedToday) { lines.append(mood) }
        lines += OttoLines.today(hasSessions: !sessions.isEmpty, practicedToday: practicedToday, streak: streak)
        if let nudge = watchNudge, !watchLeads { lines.append(nudge) }
        if let nudge = widgetNudge, watchLeads { lines.append(nudge) }
        return lines + OttoSayings.forDay(Date())
    }

    /// Otto pointing at the widget, until one is on the home screen. Silent
    /// until WidgetCenter has answered, so he never suggests one already there.
    private var widgetNudge: String? {
        #if DEBUG
        // Store screenshots lead with his mood, not a how-to.
        if StoreShots.on { return nil }
        #endif
        return widgetPresence.sizes?.isEmpty == true ? OttoLines.widgetNudge : nil
    }

    /// Otto pointing at the Apple Watch, until it is measuring. Said to
    /// everyone, phrased as an offer rather than as something missing:
    /// someone without a Watch hears that 808 can use one (2026-09-30).
    private var watchNudge: String? {
        #if DEBUG
        if StoreShots.on { return nil }
        #endif
        switch watchLink.status {
        case .noWatch:
            return "Got an Apple Watch? Put 808 on it and I'll show how your body settled."
        case .notInstalled:
            return "Put 808 on your Apple Watch to see how your body settled."
        case .connected:
            return sitKindRaw == SitKind.watch.rawValue ? nil
                : "Turn on your Apple Watch in Settings to see how you settled."
        }
    }

    /// The level the card is showing: the real one, or the one climbing to it
    /// after a sit.
    private var shownAuraLevel: Int { auraCount ?? auraLevel }

    /// The prompt that replaces the screen a session used to open into
    /// (Melvin, 2026-09-22, picking B from `mockups/after-session.html`):
    /// above the tab bar, and **it never fades**. The only ways out are the
    /// X and filling the session in, because a toast that disappears is one
    /// most people would never once use.
    private func detailsToast(_ id: UUID) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Add how that felt")
                    .font(.system(size: 14.5, weight: .bold))
                    .foregroundStyle(AppColor.textPrimary)
                Text("Photos, notes, and who can see it")
                    .font(AppFont.caption)
                    .foregroundStyle(AppColor.textSecondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(AppColor.accentGoldText)
        }
        .padding(.leading, 16)
        .padding(.trailing, 14)
        .padding(.vertical, 11)
        .background(TileFill(shape: RoundedRectangle(cornerRadius: 18, style: .continuous)))
        .shadow(color: .black.opacity(0.16), radius: 10, y: 4)
        .overlay(alignment: .topLeading) {
            Button {
                SessionDetails.clear(id)
                detailsFor = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(AppColor.textSecondary)
                    .frame(width: 22, height: 22)
                    .background(AppColor.backgroundSecondary, in: Circle())
                    .overlay(Circle().strokeBorder(AppColor.backgroundPrimary, lineWidth: 2))
            }
            .buttonStyle(.tactile)
            .offset(x: -7, y: -7)
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, AppMetrics.screenPadding)
        .contentShape(Rectangle())
        .tactileTap { present(.save(id)) }
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    /// Otto's stage today, from the same session dates as the streak. It
    /// follows the climbing level during a celebration, so he brightens as
    /// the bar fills rather than a moment later.
    /// Every point ever earned (`OttoPoints.lifetime`): what Otto's forms follow.
    private var lifetimePoints: Int {
        #if DEBUG
        // PREVIEW_LIFETIME=<points>: Otto's forms as a long-time member sees
        // them (store screenshots; pair with companion.announced.v1).
        if let n = ProcessInfo.processInfo.environment["PREVIEW_LIFETIME"].flatMap(Int.init) { return n }
        #endif
        return OttoPoints.lifetime(sessions: sessions, bonus: community.togetherBonus)
    }

    /// Rebirths these points have earned that have not played, in order.
    private var owedForms: [Companion] {
        companions.pending(lifetime: lifetimePoints)
    }

    /// The rebirth to play next on a quiet Home.
    private var evolveDue: Companion? {
        if let owed = owedForms.first { return owed }
        if let preview = CompanionStore.previewEvolve, !evolvePreviewPlayed { return preview }
        return nil
    }

    private var auraStage: OttoAura.Stage {
        #if DEBUG
        // OTTO_AURA=<0...100> shows a stage on a simulator with no history.
        if let raw = ProcessInfo.processInfo.environment["OTTO_AURA"], let level = Int(raw) {
            return OttoAura.Stage(level: level)
        }
        #endif
        return OttoAura.Stage(level: shownAuraLevel)
    }

    /// Which of the rig's thirteen drawings shows at that level. Follows the
    /// climbing level during a celebration, like the stage.
    private var auraLook: Int { OttoAura.look(level: shownAuraLevel) }

    /// Otto's level today, 0 to 100, for the bar under his name.
    private var auraLevel: Int {
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["OTTO_AURA"], let level = Int(raw) {
            return min(max(level, 0), 100)
        }
        // Settings > Testing > Otto's state (one of the thirteen drawings),
        // for a phone with a real history.
        if (1...13).contains(debugOttoStage) { return DebugOtto.level(forLook: debugOttoStage) }
        #endif
        // A "Not now" that went unanswered costs glow (Melvin, 2026-09-22).
        // The windows come from the phone's own Screen Time state and are
        // never sent anywhere.
        return OttoAura.level(from: sessions.map { OttoAura.Sit(date: $0.startedAt, seconds: $0.durationSec) },
                              notNow: FeatureFlags.block ? block.notNowWindows : [],
                              since: OttoAura.glowStart(), restart: OttoAura.glowRestart())
    }

    /// The streak in the top-left corner, Brainrot's flame and number, bare
    /// on the sky (Aziz, 2026-09-29: no circle, bigger). The number takes
    /// the sky's ink for the hour, like the greeting, with a soft shadow so
    /// it holds on a bright sky and a dark one.
    private var streakBadge: some View {
        let streak = StreakCalculator.streak(from: sessions.map(\.startedAt))
        return VStack(spacing: -2) {
            SitArt(name: "home-streak", size: 44)
                .shadow(color: .black.opacity(0.18), radius: 4, y: 1)
            Text("\(streak.current)")
                .font(DisplayFont.display(26, .heavy))
                .onValley()
                .monospacedDigit()
        }
        .frame(minWidth: 54)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(streak.current) day streak")
    }

    /// The how-to guide, in a circle under Friends.
    private var guideBadge: some View {
        Button { sheet = .guide } label: {
            // No label under it (Melvin, 2026-09-27): the book says it, and
            // VoiceOver still reads the name.
            SitArt(name: "home-guide", size: 32)
            .frame(width: 54, height: 54)
            .background(TileFill(shape: Circle(), opacity: 0.9))
            .shadow(color: .black.opacity(0.10), radius: 5, y: 2)
        }
        .buttonStyle(.tactile)
        .accessibilityLabel("How to meditate guide")
    }

    /// Friends, in a circle, top right: the two sloths from the tab bar.
    private var friendsBadge: some View {
        Button {
            friendsOpening = ("home", community.unseenCount > 0)
            sheet = .friends
        } label: {
            // No label under it, like the guide's circle.
            SitArt(name: "sloth-friends", size: 44)
            .frame(width: 54, height: 54)
            .background(TileFill(shape: Circle(), opacity: 0.9))
            .shadow(color: .black.opacity(0.10), radius: 5, y: 2)
            // Anything new in Friends, like an unread message (Aziz,
            // 2026-10-14): a request, a goal invite or answer, a nudge.
            // Clears when Friends opens (`CommunityModel.markNewsSeen`).
            .overlay(alignment: .topTrailing) {
                if community.unseenCount > 0 {
                    UnreadBadge(count: community.unseenCount).offset(x: 4, y: -4)
                }
            }
        }
        .buttonStyle(.tactile)
        .accessibilityLabel(community.unseenCount > 0 ? "Friends, \(community.unseenCount) new" : "Friends")
    }

    /// The Shop, in a circle, top right, once Friends has the tab back: the
    /// bag from the tab bar.
    private var shopBadge: some View {
        Button { sheet = .store } label: {
            SitArt(name: "sloth-store", size: 40)
                .frame(width: 54, height: 54)
                .background(TileFill(shape: Circle(), opacity: 0.9))
                .shadow(color: .black.opacity(0.10), radius: 5, y: 2)
        }
        .buttonStyle(.tactile)
        .accessibilityLabel("Shop")
    }

    /// How bright Otto is, as a percentage, and the bar that fills as the
    /// practice keeps up.
    ///
    /// **A percentage, not a mood** (Melvin, 2026-09-22: "Otto is curious"
    /// did not say anything). It carried no number at first so it could not
    /// be read as a session's score; the score is on its way out, and a
    /// number says plainly how much glow there is to keep. The stage names
    /// still steer what he says and what VoiceOver calls him.
    private var auraCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Otto's glow")
                    .font(DisplayFont.display(20, .heavy))
                    .foregroundStyle(AppColor.textPrimary)
                Spacer(minLength: 8)
                Text("\(shownAuraLevel)%")
                    .font(DisplayFont.display(22, .heavy))
                    .foregroundStyle(AppColor.textPrimary)
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(AppColor.trace)
                    Capsule()
                        .fill(LinearGradient(colors: [AppColor.auraGlow, AppColor.auraRing],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(14, geo.size.width * CGFloat(shownAuraLevel) / 100))
                        .animation(.easeOut(duration: 0.12), value: shownAuraLevel)
                }
            }
            .frame(height: 12)
            .accessibilityHidden(true)
            Text(nudge ?? "Each day you meditate, his glow grows.")
                .font(AppFont.caption)
                .foregroundStyle(AppColor.textSecondary)
        }
        .card(padding: 18)
        .accessibilityElement(children: .combine)
    }

    /// Under the glow, one more row (`mockups/level-up.html`): how far Otto is
    /// from his next form. Two rows because they are two rules: the glow is
    /// today's consistency and can fall, his form only moves forward. Opens
    /// Otto's forms.
    private var formRow: some View {
        let lifetime = lifetimePoints
        let next = Companion.next(lifetime: lifetime)
        let left = next.map { $0.threshold - lifetime } ?? 0
        let previous = next.flatMap { n in Companion.allCases.last { $0.threshold < n.threshold } }?.threshold ?? 0
        let span = max(1, (next?.threshold ?? 1) - previous)
        let nearlyThere = next != nil && left * 10 <= span
        return Button { present(.forms) } label: {
            HStack(spacing: 14) {
                Group {
                    if let next {
                        Image(next.stillName(stage: OttoAura.Stage.steady.rawValue))
                            .resizable().renderingMode(.template).scaledToFit()
                            .foregroundStyle(AppColor.textPrimary.opacity(nearlyThere ? 0.55 : 0.28))
                    } else {
                        Image(companions.effective.stillName(stage: auraStage.rawValue))
                            .resizable().scaledToFit()
                    }
                }
                .frame(width: 46, height: 52)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(next == nil ? "Otto's forms" : "Otto's next form")
                            .font(DisplayFont.display(18, .heavy))
                            .foregroundStyle(AppColor.textPrimary)
                        Spacer(minLength: 8)
                        Text(next == nil ? "All five" : nearlyThere ? "\(left) to go"
                             : "\(lifetime.formatted()) / \(next!.threshold.formatted())")
                            .font(DisplayFont.display(16, .heavy))
                            .foregroundStyle(AppColor.textPrimary)
                            .monospacedDigit()
                    }
                    if let next {
                        GeometryReader { bar in
                            ZStack(alignment: .leading) {
                                Capsule().fill(AppColor.trace)
                                Capsule().fill(AppColor.auraRing)
                                    .frame(width: max(10, bar.size.width
                                        * CGFloat(min(1, Double(lifetime - previous) / Double(max(1, next.threshold - previous))))))
                            }
                        }
                        .frame(height: 8)
                        Text(nearlyThere ? "One \(left) minute session gets him there"
                             : "At \(next.threshold.formatted()) lifetime points")
                            .font(AppFont.caption)
                            .foregroundStyle(AppColor.textSecondary)
                    } else {
                        Text("Every form is his. Choose any of them.")
                            .font(AppFont.caption)
                            .foregroundStyle(AppColor.textSecondary)
                    }
                }
            }
            .card(padding: 16)
            .overlay(RoundedRectangle(cornerRadius: AppMetrics.cardRadius, style: .continuous)
                .strokeBorder(nearlyThere ? AppColor.auraRing.opacity(0.7) : .clear, lineWidth: 2))
        }
        .buttonStyle(.tactile)
        .accessibilityLabel(next.map { "Otto's next form, \(lifetime) of \($0.threshold) lifetime points" }
                            ?? "Otto's forms, all five unlocked")
    }

    /// Brainrot's three tiles, in 808's facts: the best streak (the current
    /// one is in the corner), the sessions, and the time sat.
    private var statTiles: some View {
        let streak = StreakCalculator.streak(from: sessions.map(\.startedAt))
        let seconds = sessions.reduce(0) { $0 + $1.durationSec }
        return HStack(spacing: 10) {
            statTile(art: "home-best",
                     value: "\(streak.longest)", label: streak.longest == 1 ? "best day" : "best streak")
            statTile(art: "home-sessions",
                     value: "\(sessions.count)", label: sessions.count == 1 ? "session" : "sessions")
            statTile(art: "home-time",
                     value: Self.sat(seconds), label: "meditated")
        }
    }

    private func statTile(art: String, value: String, label: String) -> some View {
        VStack(spacing: 6) {
            SitArt(name: art, size: 32)
                .frame(height: 32)
            Text(value)
                .font(DisplayFont.display(22, .heavy))
                .foregroundStyle(AppColor.textPrimary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(AppFont.caption)
                .foregroundStyle(AppColor.textSecondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(
            TileFill(shape: RoundedRectangle(cornerRadius: AppMetrics.cardRadius, style: .continuous))
                .shadow(color: AppColor.hairline, radius: 0, y: 2)
        )
        .accessibilityElement(children: .combine)
    }

    /// "45m", "2h 10m": the time sat, in the fewest characters that read.
    static func sat(_ seconds: Int) -> String {
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m" }
        let h = minutes / 60, m = minutes % 60
        return m == 0 ? "\(h)h" : "\(h)h \(m)m"
    }

    // MARK: - Awards

    /// Derived from history on every check, so nothing needs backfilling: a
    /// user with months of sessions simply has the awards those sessions earned.
    /// A session that landed while 808 was closed, if it is still there. A
    /// session can be deleted, so the stored id is checked against storage
    /// first; a dangling id clears itself.
    private func readLandedSession() {
        guard let id = PendingSave.read() else { landedWhileAway = nil; return }
        guard sessions.contains(where: { $0.id == id }) else {
            PendingSave.clear()
            landedWhileAway = nil
            return
        }
        landedWhileAway = id
    }

    // MARK: - A session landed

    /// What happens after a sit (Melvin, 2026-09-22): Home, and Otto's glow
    /// rising, with no screen to fill in first. The Save session screen and
    /// the results screen used to open here, one after the other.
    private func celebrate(_ id: UUID) {
        PendingSave.clear()
        landedWhileAway = nil
        tab = .home
        guard let landed = sessions.first(where: { $0.id == id }) else { holdAwards = false; return }
        // A session typed in by hand is not a meditation in the app; a
        // rating ask waits for one that was.
        if !landed.isLogged { ratingDue = true; foundersNoteDue = true }
        // The prompt to fill it in waits for the glow to finish; the toast
        // itself is hidden while `auraGain` is set.
        if FeatureFlags.friends {
            SessionDetails.set(id)
            detailsFor = id
            notesDueFor = id
        }
        let windows = FeatureFlags.block ? block.notNowWindows : []
        let dates = sessions.map(\.startedAt)
        let others = dates.filter { $0 != landed.startedAt }
        // Before is the level WITHOUT the landed session, after is WITH it,
        // so a second session on the same day shows only its marginal gain
        // (Melvin, 2026-09-28: a day's gain is summed once, not per session).
        let sits = sessions.map { OttoAura.Sit(date: $0.startedAt, seconds: $0.durationSec) }
        let otherSits = sits.filter { $0.date != landed.startedAt }
        let satDown = Self.beforeMoment(of: landed)
        let before = OttoAura.level(from: otherSits, notNow: windows, since: OttoAura.glowStart(), restart: OttoAura.glowRestart(),
                                    today: satDown)
        let after = OttoAura.level(from: sits, notNow: windows, since: OttoAura.glowStart(), restart: OttoAura.glowRestart())
        // Derived from session dates and lengths ONLY, never from anything
        // measured and never from the Not-now windows the glow on screen
        // uses (`sessionOnlyStages`). Once per landed session: `celebrate`
        // runs once per session (PendingSave is cleared above).
        if let stages = sessionOnlyStages(landing: id), stages.before != stages.after {
            Analytics.track(.glowStageChanged(from: String(describing: stages.before),
                                              to: String(describing: stages.after)))
        }
        ottoLineIndex = 0
        // The reward screen, not a glow on Home (Melvin, 2026-09-27).
        let owned = prefsRows.first?.ownedHatIDList ?? []
        // The bank either side of the session from the SAME function the Shop
        // reads, so the reward lands on the number the Shop then shows. The
        // balance is floored at zero, so after a deleted session paid for a
        // hat the bank can gain less than the session earned; the points
        // shown are then what actually reached it.
        //
        // A week this session finished with a friend is filed now, from the
        // sessions on this phone, so the reward says it and pays its points
        // (Melvin, 2026-10-27: "nothing happened when aziz and i just
        // finished a full week together").
        community.noteFinishedWeeks()
        let landedEnd = landed.startedAt.addingTimeInterval(TimeInterval(landed.durationSec))
        let weeksDone = landed.isLogged ? []
            : community.weeksFinished(bySessionStartedAt: landed.startedAt, endedAt: landedEnd)
        community.rewardAnnounced.formUnion(weeksDone.map(\.id))
        let weekPoints = weeksDone.count * FriendsLedger.pointsPerWeek
        let bonus = community.togetherBonus
        let bankBefore = OttoPoints.balance(sessions: sessions.filter { $0.id != id }, ownedHatIDs: owned,
                                            bonus: bonus - weekPoints)
        let bankAfter = OttoPoints.balance(sessions: sessions, ownedHatIDs: owned, bonus: bonus)
        let earned = (landed.isLogged ? 0 : landed.durationSec / 60) + weekPoints
        let points = bankBefore + earned == bankAfter ? earned : bankAfter - bankBefore
        let reward = SessionReward(
            id: id,
            seconds: landed.durationSec,
            streakBefore: StreakCalculator.streak(from: others, today: satDown).current,
            streakAfter: StreakCalculator.streak(from: dates).current,
            points: points,
            bankBefore: bankBefore,
            glowBefore: before, glowAfter: after,
            // "Counted for Ana and Daniel": one session counts for every
            // shared goal (Aziz, 2026-10-14).
            countedFor: community.countedFor(seconds: landed.durationSec, logged: landed.isLogged,
                                              startedAt: landed.startedAt),
            weekDoneWith: weeksDone.map(\.partnerName),
            screenTimeEarned: landed.isLogged || !FeatureFlags.block ? 0
                : BlockRules.earned(byWorth: landed.durationSec, endingAt: landedEnd, in: block.state))
        if sheet == nil { sheet = .reward(reward) } else { pendingSheet = .reward(reward) }
    }

    /// A tapped goal push opens Friends: never twice, and never over
    /// something already queued (a reward waiting behind setup stays queued).
    private func openFriendsFromPush() {
        FriendsPush.pending = false
        guard FeatureFlags.friends else { return }
        // Friends is a tab: switch to it. Anything open stays open over it.
        guard FeatureFlags.friendsCircle else { tab = .friends; return }
        if case .friends? = sheet { return }
        if case .friends? = pendingSheet { return }
        friendsOpening = ("push", true)
        if sheet == nil { sheet = .friends } else if pendingSheet == nil { pendingSheet = .friends }
    }

    /// Apple's rating sheet, if one is owed (`ReviewPrompt`: the first
    /// session, the first seven-day streak, then about every four months).
    /// Returns whether it asked. Never reads how the session went.
    private func askForRating() -> Bool {
        ratingDue = false
        let ask = ReviewPrompt.due(
            sessionCount: sessions.count,
            longestStreak: StreakCalculator.streak(from: sessions.map(\.startedAt)).longest,
            onboardingComplete: prefsRows.contains { $0.onboardingComplete },
            asked: ReviewPrompt.askedMoments(),
            lastAskedAt: ReviewPrompt.lastAskedAt())
        guard let ask else { return false }
        ReviewPrompt.record(ask)
        Analytics.track(.ratingPrompted(placement: ask.moment.rawValue))
        requestReview()
        return true
    }

    /// The founders' note, if `FoundersNote` says it is owed. Returns whether
    /// it opened.
    private func askForFoundersNote() -> Bool {
        foundersNoteDue = false
        guard FoundersNote.due(sessionsRun: sessions.filter { !$0.isLogged }.count,
                               onboardingComplete: prefsRows.contains { $0.onboardingComplete },
                               shown: FoundersNote.shownAt(),
                               done: FoundersNote.isDone(),
                               lastRatingAskAt: ReviewPrompt.lastAskedAt()) else { return false }
        present(.foundersNote)
        return true
    }

    /// Otto's stage either side of a landed session, for ANALYTICS, worked
    /// out from the sessions alone with no Block "Not now" windows (Melvin,
    /// 2026-09-29). The glow on screen does count those windows, and they
    /// come from Screen Time. NEVER SEND SCREEN TIME DATA OFF THE PHONE
    /// (Apple's Family Controls terms, CLAUDE.md): a stage change reported
    /// from the on-screen level would leak whether somebody skipped a Block
    /// window, so analytics reads this instead, even while Block is off in
    /// Release. nil for a session that is not in the store (a DEBUG preview).
    /// Where "before" is measured for the reward: when the session began,
    /// which is what Home showed as they sat down. Measured at the end, a
    /// session started at 11:55 pm and finished after midnight would read the
    /// day it was saving as already missed, and the reward would show the
    /// streak at 0 climbing back (Melvin, 2026-10-27: "they definitely should
    /// not lose their streak"). The session counts for the day it started.
    /// A session typed in by hand can be from any day, so it is measured now.
    static func beforeMoment(of landed: Session, now: Date = Date()) -> Date {
        landed.isLogged ? now : min(landed.startedAt, now)
    }

    private func sessionOnlyStages(landing id: UUID) -> (before: OttoAura.Stage, after: OttoAura.Stage)? {
        guard let landed = sessions.first(where: { $0.id == id }) else { return nil }
        let sits = sessions.map { OttoAura.Sit(date: $0.startedAt, seconds: $0.durationSec) }
        let before = OttoAura.level(from: sits.filter { $0.date != landed.startedAt },
                                    since: OttoAura.glowStart(), restart: OttoAura.glowRestart(), today: Self.beforeMoment(of: landed))
        let after = OttoAura.level(from: sits, since: OttoAura.glowStart(), restart: OttoAura.glowRestart())
        return (OttoAura.Stage(level: before), OttoAura.Stage(level: after))
    }

    /// The bar and its number climb to what the sit earned, then the card
    /// goes back to reading the real level.
    @MainActor private func countGlow(from: Int, to: Int) async {
        auraCount = from
        try? await Task.sleep(for: .milliseconds(260))
        let steps = 22
        for step in 1...steps {
            try? await Task.sleep(for: .milliseconds(45))
            guard !Task.isCancelled else { return }
            auraCount = from + Int((Double(to - from) * Double(step) / Double(steps)).rounded())
        }
        try? await Task.sleep(for: .milliseconds(1800))
        guard !Task.isCancelled else { return }
        auraCount = nil
        auraGain = nil
    }

    /// The toast's session, if there still is one. A deleted session clears
    /// it, the same check `readLandedSession` does.
    private func readDetailsPrompt() {
        guard FeatureFlags.friends, let id = SessionDetails.read() else { detailsFor = nil; return }
        guard sessions.contains(where: { $0.id == id }) else {
            SessionDetails.clear(id)
            detailsFor = nil
            return
        }
        detailsFor = id
    }

    private func refreshAwards() {
        #if DEBUG
        // PREVIEW_NO_AWARDS=1: no unlock screens over a screen under review.
        if ProcessInfo.processInfo.environment["PREVIEW_NO_AWARDS"] == "1" { return }
        #endif
        let earned = AwardEngine.evaluate(
            sessions: AwardFacts.build(sessions: sessions, stats: allStats,
                                       reflections: reflections, photos: photos),
            accountCreatedAt: users.first?.createdAt,
            friendBroughtAt: prefsRows.compactMap(\.evidenceGrantSince).min(),
            social: community.friendFacts)
            .filter { !FeatureFlags.hiddenAwardIDs.contains($0.award.id) }

        // First run swallows everything already earned. Melvin and Aziz have
        // months of history and would otherwise meet a dozen unlock screens in
        // a row, which would cheapen the one that matters.
        AwardsInbox.seedIfNeeded(with: earned)
        // And the same problem again whenever the CATALOG grows: an existing
        // device's watermark is already old, so a batch of newly-added
        // awards that its OLD history already satisfies would otherwise
        // queue up as breaking news the moment this build first runs.
        AwardsInbox.catchUpCatalogIfNeeded(with: earned)
        unlockQueue = AwardsInbox.pending(from: earned)
    }

    // MARK: - Header
    //
    // There isn't one any more. The greeting and the 808 mark used to stack
    // above the streak; the greeting moved into the scene and the mark left
    // Home altogether (2026-09-19). A mark identifies a company and a face
    // greets a person, and this is the screen somebody opens before they are
    // properly awake. The flower is gone from the product entirely as of
    // 2026-09-19: Otto's head signs onboarding, the share card, the Watch and
    // the one award whose face is the mark, and `LogoMark` is deleted.

    // MARK: - Streak

    private func statLine(value: String, label: String) -> some View {
        HStack(spacing: 5) {
            Text(label).font(AppFont.caption).foregroundStyle(AppColor.textSecondary)
            Text(value).font(AppFont.caption.weight(.bold)).foregroundStyle(AppColor.accentGoldText)
                .monospacedDigit()
        }
    }

    // The practice sparkline lived here and is gone with the old home. It
    // drew seven scores at 46 points tall directly above a calendar drawing
    // thirty days, so two objects were telling the same story at different
    // resolutions and the smaller one won the better position. The calendar is
    // the one people read without a label. Score history still lives on
    // Profile, where somebody has gone looking for it.

    /// The line under the pill on a day with nothing measured yet. It shows
    /// only when there IS something to lose, so it can never read as a scold
    /// on somebody's first morning.
    private var nudge: String? {
        let cal = Calendar.current
        let practicedToday = sessions.contains { cal.isDateInToday($0.startedAt) }
        guard !practicedToday else { return nil }
        let streak = StreakCalculator.streak(from: sessions.map(\.startedAt))
        if streak.restDayUsed {
            return "Rest day yesterday. Meditate today and your \(streak.current)-day streak carries on."
        }
        if streak.current > 1 {
            return "Meditate today and your \(streak.current)-day streak keeps going."
        }
        return nil
    }

    /// The garden: a plant per day, a leaf per session, for the rolling seven
    /// days ending today (`WeekCairns`, which the header's totals read too,
    /// so the numbers and the plants can never disagree).
    private var calendarCard: some View {
        let week = WeekCairns.week(from: sessions.map {
            WeekCairns.SessionFact(startedAt: $0.startedAt, durationSec: $0.durationSec)
        })
        let summary = WeekCairns.summary(week)
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                // The rolling seven days ending today, never the calendar
                // week (Profile's "This week"), so it says what it counts.
                SectionHeader(title: "Last 7 days")
                Spacer()
                Text("\(summary.sessions) session\(summary.sessions == 1 ? "" : "s") · \(week.filter { $0.sessionCount > 0 }.count) of 7 days")
                    .font(AppFont.caption.weight(.semibold))
                    .foregroundStyle(AppColor.textSecondary)
                    .monospacedDigit()
            }
            WeekStrip(days: week) { day in
                profileDay = day
                tab = .profile
            }
        }
        .card(padding: 18)
    }

    // MARK: - The proof

    private var proofSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SectionHeader(title: "Recent")
                Spacer()
                if !sessions.isEmpty {
                    Button { profileDay = nil; tab = .profile } label: {
                        Text("See all")
                            .font(AppFont.caption.weight(.semibold))
                            .foregroundStyle(OnboardingGreen.shade)
                            .padding(.horizontal, 8).padding(.vertical, 6)
                    }
                    .buttonStyle(CardButtonStyle())
                }
            }
            if sessions.isEmpty {
                Text("No sessions yet. Your evidence starts with the first one.")
                    .font(AppFont.callout)
                    .foregroundStyle(AppColor.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 14)
            } else {
                let scores = SessionListSupport.scoreMap(allStats)
                let ratings = SessionListSupport.ratingMap(reflections)
                VStack(spacing: 12) {
                    ForEach(Array(sessions.prefix(3).enumerated()), id: \.element.id) { _, session in
                        // The session's own page, which is where everything
                        // about it is said now. Its measurements, when a
                        // Watch took any, are one tap further in.
                        Button { sheet = .view(session.id) } label: {
                            EvidenceRow(session: session,
                                        score: scores[session.id],
                                        rating: ratings[session.id])
                        }
                        .buttonStyle(CardButtonStyle())
                        .contextMenu {
                            Button(role: .destructive) { pendingDelete = session.id } label: {
                                Label("Delete session", systemImage: "trash")
                            }
                        }
                    }
                }
                .deleteSessionDialog(pending: $pendingDelete)
            }
        }
        // One card for the header and the rows: on the grass a bare header
        // and a gold "See all" would be text on a painting.
        .card(padding: 18)
    }

    // MARK: - DEBUG

    #if DEBUG
    private var debugButtons: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button("Preview the sit") { sitPreviewElapsed = 1 }
                .font(AppFont.caption).onValley(soft: true)
        }
    }
    #endif

    // MARK: - Helpers

    /// "Belly · 10 min · Deep Meditation" for the mid-session plan chip.
    /// The chip on the sit's arrival frame. It states the two facts somebody
    /// might doubt at the moment they close their eyes: how long this runs,
    /// and what is about to play.
    ///
    /// nil when there is nothing worth saying. An open-ended silent sit is
    /// the default, and a chip reading "Open" over a valley is jargon in a
    /// gold capsule.
    private func planChip(_ session: SessionCoordinator.ActiveSession) -> String? { session.planChip }

    private var greeting: String {
        let base: String
        var hour = Calendar.current.component(.hour, from: Date())
        #if DEBUG
        // VALLEY_HOUR (store shots) sets the greeting's hour too, so the
        // words agree with the sky and the 9:41 status bar.
        if let forced = ProcessInfo.processInfo.environment["VALLEY_HOUR"].flatMap(Double.init) { hour = Int(forced) }
        #endif
        switch hour {
        // Title case, all four (Melvin, 2026-09-26: "capitalize Night").
        case 5..<12: base = "Good Morning"
        case 12..<17: base = "Good Afternoon"
        case 17..<22: base = "Good Evening"
        default: base = "Good Night"
        }
        return firstName.map { "\(base), \($0)" } ?? base
    }

    private var firstName: String? {
        let name = users.first { $0.appleUserID != "" && $0.deletedAt == nil }?.displayName
            ?? users.first?.displayName
        guard let name, !name.isEmpty else { return nil }
        return name.split(separator: " ").first.map(String.init)
    }
}


/// Everything Friends adds to the app's root, in one modifier so the root
/// view's chain stays small enough to type-check, and so a switched-off
/// Friends is one `guard` away from nothing.
private struct FriendsHooks: ViewModifier {
    @ObservedObject var community: CommunityModel
    let users: [User]
    let sessionActive: Bool
    let awardShowing: Bool
    /// One of ContentView's own covers (setup, settings, results...) is up.
    let coverShowing: Bool
    /// The onboarding tour is showing this screen. Both of these wait for it
    /// to finish: the tour's Friends stop loads the tab, and a reward or the
    /// profile prompt opening then would cover the tour.
    let touring: Bool

    /// `PREVIEW_GOAL_SCREEN` (DEBUG): a Meditating together screen on review,
    /// with the demo seed's invite reward kept out of the way.
    #if DEBUG
    static var previewingGoals: Bool { ProcessInfo.processInfo.environment["PREVIEW_GOAL_SCREEN"] != nil }
    #else
    static let previewingGoals = false
    #endif

    /// The intro has been shown (or declined on Create your profile). Set by
    /// `FriendsIntroView` itself, once it is actually on screen.
    @AppStorage(FriendsIntroView.shownKey) private var introShown = false
    @State private var showIntro = false

    /// Something else has the screen.
    private var busy: Bool { sessionActive || awardShowing || coverShowing || touring }

    /// Somebody with no profile, nothing else on screen, and no intro yet.
    private var introDue: Bool {
        community.phase == .needsUsername && !introShown && !busy
    }

    func body(content: Content) -> some View {
        if FeatureFlags.friends {
            content
                // The invite reward landing: a brought friend sat once.
                .sheet(item: Binding(get: { touring || Self.previewingGoals ? nil : community.rewardNews },
                                     set: { community.rewardNews = $0 })) { news in
                    InviteRewardSheet(news: news).presentationDetents([.medium])
                }
                // People who finished onboarding before Friends: ONE prompt,
                // ever, and "Not now" closes it (Melvin, 2026-09-29). It used
                // to be required and came back on every launch while iCloud
                // said there was no profile; App Review 5.1.1 does not let an
                // app require a public profile its core function does not
                // need.
                //
                // Marked shown by the intro itself when it appears (or is
                // dismissed), not here when it is asked for: a cover asked
                // for while one of ContentView's covers is up never appears,
                // and marking it then spent the one showing on nothing. It
                // also waits for those covers now (`coverShowing`).
                .fullScreenCover(isPresented: $showIntro) {
                    FriendsIntroView(model: community,
                                     suggested: users.first?.username ?? "",
                                     nickname: users.first?.displayName ?? "") {
                        introShown = true
                        showIntro = false
                    }
                }
                .onChange(of: introDue, initial: true) { _, due in
                    if due { showIntro = true }
                }
                // Something else has the screen now; the intro yields. If it
                // had appeared it is marked shown and does not return; if it
                // never did, it is asked for again once the screen is free.
                .onChange(of: busy) { _, busy in
                    if busy { showIntro = false }
                }
                // A profile claimed from inside the intro closes it too.
                .onChange(of: community.phase) { _, phase in
                    if phase == .ready { showIntro = false }
                }
        } else {
            content
        }
    }
}

/// Friends and the end of a session, in ONE modifier on the root.
///
/// Not two: ContentView's chain is at the type checker's limit, and adding a
/// second `.modifier(...)` to it is what tipped it over (2026-09-22).
private struct RootHooks: ViewModifier {
    @ObservedObject var community: CommunityModel
    let users: [User]
    let sessionActive: Bool
    let awardShowing: Bool
    /// One of ContentView's own covers is up (`ContentView.sheet`).
    let coverShowing: Bool
    /// The onboarding tour is on screen (`ContentView.tourTab`).
    let touring: Bool
    let lastSessionID: UUID?
    let resumedID: UUID?
    @Binding var holdAwards: Bool
    let onLanded: (UUID) -> Void

    func body(content: Content) -> some View {
        content
            // A session has landed: its awards wait for its reward screen.
            .onChange(of: lastSessionID) { _, id in if id != nil, !touring { holdAwards = true } }
            .modifier(FriendsHooks(community: community, users: users,
                                   sessionActive: sessionActive, awardShowing: awardShowing,
                                   coverShowing: coverShowing, touring: touring))
            .modifier(SessionLandedHooks(sessionActive: sessionActive,
                                         awardShowing: awardShowing || touring,
                                         lastSessionID: lastSessionID,
                                         resumedID: resumedID,
                                         onLanded: onLanded))
    }
}

/// What a landed session earned, while Home is showing it.
struct AuraGain: Equatable {
    let sessionID: UUID
    let from: Int
    let to: Int
}

/// A sit has landed and the screen is free: Home, and Otto's glow rising
/// (Melvin, 2026-09-22). Nothing opens after a session any more. The Save
/// session screen and the results screen used to, one behind the other, which
/// put two forms between a person and the thing they just did.
///
/// **It waits for the covers.** Acting while the live-session cover is still
/// animating away, or while an award unlock (which fires on the same new
/// session) is up, means the celebration plays behind a full-screen cover
/// where nobody sees it.
private struct SessionLandedHooks: ViewModifier {
    let sessionActive: Bool
    let awardShowing: Bool
    let lastSessionID: UUID?
    /// A session read back off disk because the app was not running when it
    /// landed. Same destination, different road in.
    let resumedID: UUID?
    let onLanded: (UUID) -> Void

    @State private var pending: UUID?

    private struct Gate: Equatable { let pending: UUID?; let busy: Bool }

    func body(content: Content) -> some View {
        content
            .onChange(of: lastSessionID) { _, id in if let id { pending = id } }
            .onChange(of: resumedID) { _, id in if let id { pending = id } }
            .onAppear { if let resumedID { pending = resumedID } }
            .task(id: Gate(pending: pending, busy: sessionActive || awardShowing)) {
                guard let id = pending, !sessionActive, !awardShowing else { return }
                try? await Task.sleep(nanoseconds: 700_000_000)
                guard !Task.isCancelled, pending == id else { return }
                pending = nil
                onLanded(id)
            }
    }
}


/// What opens on Home by itself once nothing else is on it, in this order:
/// the page of the session that just landed ("How did that feel", photos,
/// notes, who can see it), after the reward screen and any award unlocks;
/// then Apple's rating sheet, when `ReviewPrompt` says one is owed; then
/// the founders' note, when `FoundersNote` says it is (never the same day as
/// Apple's sheet); then Otto's one-time app ask (`BlockAppsPrompt`). Never on
/// top of a session, an award or the tour, and never two in the same breath.
private struct QuietHomeHooks: ViewModifier {
    let quiet: Bool
    /// A rebirth owed (`CompanionStore.pending`): first of all, so it plays
    /// straight after the reward screen, the slot an award unlock uses.
    let evolveDue: Companion?
    let notesDue: UUID?
    let ratingDue: Bool
    let noteDue: Bool
    let appsEligible: Bool
    let openEvolve: (Companion) -> Void
    let openNotes: (UUID) -> Void
    /// Returns whether Apple's sheet was asked for.
    let askForRating: () -> Bool
    /// Returns whether the founders' note opened.
    let askForNote: () -> Bool
    let askForApps: () -> Void

    /// When the rating sheet was asked for. Apple draws it in its own window,
    /// which nothing here can see, so Otto's app ask keeps clear of it by time.
    @State private var ratingAskedAt: Date?
    /// When the founders' note opened, so Otto's app ask does not follow it
    /// straight away.
    @State private var noteShownAt: Date?

    private struct Gate: Equatable {
        let quiet: Bool; let evolveDue: Companion?; let notesDue: UUID?; let ratingDue: Bool; let noteDue: Bool
        let appsEligible: Bool
    }

    func body(content: Content) -> some View {
        content.task(id: Gate(quiet: quiet, evolveDue: evolveDue, notesDue: notesDue, ratingDue: ratingDue,
                              noteDue: noteDue, appsEligible: appsEligible)) {
            guard quiet else { return }
            if let form = evolveDue {
                // A beat after the reward closes (or after the last rebirth,
                // when a member catches up on several), so it reads as the
                // next thing.
                try? await Task.sleep(for: .milliseconds(700))
                guard !Task.isCancelled else { return }
                openEvolve(form)
                return
            }
            if let id = notesDue {
                // A beat after the last celebration closes, so the page
                // arrives as the next thing rather than as a flicker.
                try? await Task.sleep(for: .milliseconds(600))
                // A cancelled sleep throws and falls through; Home changed.
                guard !Task.isCancelled else { return }
                openNotes(id)
                return
            }
            if ratingDue {
                // Once the page has gone and Home has settled.
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                if askForRating() { ratingAskedAt = Date() }
                return
            }
            if noteDue {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                if askForNote() { noteShownAt = Date() }
                return
            }
            guard appsEligible else { return }
            if let asked = ratingAskedAt, Date().timeIntervalSince(asked) < 60 { return }
            if let shown = noteShownAt, Date().timeIntervalSince(shown) < 600 { return }
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, !BlockAppsPrompt.wasAsked() else { return }
            BlockAppsPrompt.markAsked()
            askForApps()
        }
    }
}

/// Opens "Too short to score" once the live-session cover has gone. The payload
/// that says so arrives the same moment the cover is torn down, and presenting
/// during that animation is the dropped-presentation trap (see FriendsHooks).
private struct DiscardHook: ViewModifier {
    let discard: SessionCoordinator.Discard?
    let sessionActive: Bool
    let open: (SessionCoordinator.Discard) -> Void

    @State private var shown: UUID?

    private struct Gate: Equatable { let id: UUID?; let busy: Bool }

    func body(content: Content) -> some View {
        content.task(id: Gate(id: discard?.id, busy: sessionActive)) {
            guard let d = discard, d.id != shown, !sessionActive else { return }
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            shown = d.id
            open(d)
        }
    }
}

#if DEBUG
/// Identifies one moment of the sit for the simulator preview hook.
struct SitPreview: Identifiable {
    let elapsed: Double
    var id: Double { elapsed }
}

#endif
