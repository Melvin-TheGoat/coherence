import SwiftUI
import FamilyControls

/// The Block tab (`mockups/block-v1.html`, section 1, approved 2026-09-22):
/// the valley on top with Otto holding his clipboard and saying the title,
/// the blockers as cream cards on the grass, and presets underneath, the way
/// Brainrot lays out its own.
///
/// Mindful day is already here for everyone, set up and waiting (Melvin,
/// 2026-09-22): picking its apps and flipping its switch is the whole setup.
/// Switching a blocker on asks, in order, for what it needs and does not have
/// yet: the paid tier, Screen Time access, notifications, and the apps.
struct BlockTab: View {
    @ObservedObject var block: BlockController
    let entitlements: Entitlements
    /// The free-week offer. Block is paid.
    let onPaywall: () -> Void
    /// "Okay, let's meditate" on the are-you-sure screen: the + screen.
    var onMeditate: () -> Void = {}

    @State private var editing: EditRequest?
    /// Switching an on blocker off asks first (`BlockTurnOffScreen`).
    @State private var turningOff: Blocker?
    @State private var accessDenied = false
    #if DEBUG
    @State private var testShield = false
    #endif

    /// The editor, for an existing blocker or one made from a preset.
    struct EditRequest: Identifiable {
        let blocker: Blocker
        /// Open Apple's app picker straight away: the switch was flipped on a
        /// blocker with no apps yet.
        var pickApps = false
        var id: UUID { blocker.id }
    }

    private static var meadow: Color { ValleyGround.meadow }

    var body: some View {
        GeometryReader { proxy in
            let top = proxy.safeAreaInsets.top
            ScrollView {
                VStack(spacing: 0) {
                    band(top: top)
                    VStack(alignment: .leading, spacing: 14) {
                        #if DEBUG
                        if !StoreShots.on { testCard }
                        #endif
                        if !block.authorized { accessCard }
                        if let problem = block.problem { noticeCard(problem, settings: false) }
                        if block.authorized, !block.notificationsAllowed,
                           block.state.blockers.contains(where: { $0.isOn }) {
                            noticeCard("Notifications are off, so Otto can't answer from a held app. Turn them on for 808 in Settings, or open 808 when an app is held.",
                                       settings: true)
                        }
                        ForEach(block.state.blockers) { blocker in
                            BlockerCard(blocker: blocker, block: block,
                                        onToggle: { toggle(blocker, to: $0) },
                                        onOpen: { editing = EditRequest(blocker: blocker) },
                                        onMeditate: onMeditate)
                        }
                        // One gold thing: until Screen Time is allowed, that
                        // is the Allow button, and adding steps down.
                        if block.authorized {
                            addButton.buttonStyle(PrimaryButtonStyle())
                        } else {
                            addButton.buttonStyle(SecondaryButtonStyle())
                        }
                        presets
                    }
                    .padding(.horizontal, AppMetrics.screenPadding)
                    .padding(.top, 4)
                    .padding(.bottom, 32)
                }
            }
            .ignoresSafeArea(edges: .top)
            .scrollIndicators(.hidden)
            // White status bar over cream cards at night (2026-09-29).
            .modifier(StatusBarScrim(height: top, threshold: 96))
            // On the scroll view, not beside the editor's sheet: two modals
            // on one view is the only-one-presents trap.
            .fullScreenCover(item: $turningOff) { blocker in
                BlockTurnOffScreen(blocker: blocker, action: .turnOff,
                                   holdingNow: block.holds(blocker),
                                   onMeditate: { turningOff = nil; meditateSoon() },
                                   onKeep: { turningOff = nil },
                                   onConfirm: {
                                       block.setOn(blocker.id, false)
                                       turningOff = nil
                                   })
            }
        }
        .background(Self.meadow.ignoresSafeArea())
        .sheet(item: $editing) { request in
            BlockerEditor(original: request.blocker,
                          isNew: block.blocker(request.blocker.id) == nil,
                          pickOnAppear: request.pickApps,
                          block: block,
                          onSave: save,
                          onDelete: { block.delete($0); editing = nil },
                          onMeditate: { editing = nil; meditateSoon() })
        }
        .alert("Screen Time is off for 808", isPresented: $accessDenied) {
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            Button("Not now", role: .cancel) {}
        } message: {
            Text("Otto needs Screen Time to hold your apps. Turn it on for 808 in Settings, under Screen Time.")
        }
        .onAppear {
            block.refresh()
            #if DEBUG
            // PREVIEW_BLOCKER=<kind> opens the editor on that preset.
            if let kind = ProcessInfo.processInfo.environment["PREVIEW_BLOCKER"].flatMap(BlockerKind.init(rawValue:)) {
                editing = EditRequest(blocker: .preset(kind))
            }
            #endif
        }
    }

    private var addButton: some View {
        Button {
            // All day, until I meditate, in one click (Melvin, 2026-09-27):
            // the editor's own default, so a new blocker opens already set to
            // the choice it will save with if nobody touches anything.
            var blocker = Blocker.preset(.custom)
            blocker.apply(.allDay, hours: BlockHours())
            editing = EditRequest(blocker: blocker)
        } label: {
            Label("Add a blocker", systemImage: "plus")
        }
    }

    // MARK: - The band

    /// A short band of valley with the title on its sky, as Settings and
    /// Friends have. Otto and his line are gone from this tab (Melvin,
    /// 2026-09-27: "I dont like how otto looks in the lock screen. Just get
    /// rid of him"), and the blockers moved up into the room he took; the
    /// cards already say what is being held.
    ///
    /// The rule sits under the title (Melvin, 2026-10-27: a member
    /// meditated for a minute and could not find how long it had to be; "it
    /// should specify somewhere").
    private func band(top: CGFloat) -> some View {
        FriendsSky(height: top + 112, sceneHeight: (top + 112) / 0.62) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Block")
                    .font(DisplayFont.display(30, .heavy))
                    .onValley()
                Text(EarnCopy.rule(for: block.state.blockers))
                    .font(AppFont.callout.weight(.semibold))
                    .onValley(soft: true)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, AppMetrics.screenPadding)
            .padding(.top, top + 10)
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    // MARK: - Cards

    private var accessCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Let Otto hold your apps")
                .font(DisplayFont.display(18))
                .foregroundStyle(AppColor.textPrimary)
            Text("808 uses Screen Time to hold the apps you pick. You choose them, and nothing about them leaves your phone.")
                .font(AppFont.callout)
                .foregroundStyle(AppColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Allow Screen Time") {
                Task {
                    if !(await block.requestAuthorization()) { accessDenied = true }
                }
            }
            .buttonStyle(PrimaryButtonStyle())
        }
        .card()
    }

    private func noticeCard(_ text: String, settings: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text)
                .font(AppFont.callout)
                .foregroundStyle(AppColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if settings {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(.tactile)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(AppColor.accentGoldText)
            }
        }
        .card()
    }

    private var presets: some View {
        // Daily Limit is out (Melvin, 2026-09-27): the editor that could set
        // one is gone, so nothing new should be able to make one either. A
        // blocker saved with a limit before this change keeps holding on it.
        let kinds: [BlockerKind] = [.earn, .mindfulDay, .mindfulMorning, .windDown, .focusHours]
            .filter { kind in kind != .mindfulDay || !block.state.blockers.contains { $0.kind == .mindfulDay } }
        return VStack(alignment: .leading, spacing: 10) {
            Text("Presets")
                .font(DisplayFont.display(17))
                .onValley()
                .padding(.top, 8)
            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    ForEach(kinds, id: \.self) { kind in
                        let preset = Blocker.preset(kind)
                        Button {
                            editing = EditRequest(blocker: preset)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(preset.name)
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(AppColor.textPrimary)
                                Text(preset.scheduleLine())
                                    .font(.system(size: 12))
                                    .foregroundStyle(AppColor.textSecondary)
                                    .lineLimit(2)
                            }
                            .frame(width: 150, height: 58, alignment: .topLeading)
                            .padding(14)
                            .background(AppColor.backgroundPrimary.opacity(0.92),
                                        in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        }
                        .buttonStyle(.tactile)
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    // MARK: - Turning on

    /// Everything a blocker needs to hold, asked for in order, only when
    /// missing: the paid tier, Screen Time, notifications, then the apps.
    /// The + screen, once the cover asking has gone: ContentView presents
    /// it, and a cover presented while another is leaving can be dropped.
    private func meditateSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { onMeditate() }
    }

    private func toggle(_ blocker: Blocker, to on: Bool) {
        // Off asks first, holding apps right now or not (Melvin,
        // 2026-10-07). The switch reads the stored state, so it stays on
        // until the answer is "Turn it off".
        guard on else { turningOff = blocker; return }
        guard BlockAccess.allowed(entitlements) else { onPaywall(); return }
        Task {
            if !block.authorized {
                guard await block.requestAuthorization() else { accessDenied = true; return }
            }
            await block.requestNotificationsIfNeeded()
            #if DEBUG
            // The simulator's picker has no real apps to offer, so test mode
            // skips it and holds the stand-in.
            if block.testMode { block.setOn(blocker.id, true); return }
            #endif
            if blocker.hasApps {
                block.setOn(blocker.id, true)
            } else {
                var draft = blocker
                draft.isOn = true
                editing = EditRequest(blocker: draft, pickApps: true)
            }
        }
    }

    private func save(_ draft: Blocker, _ selection: FamilyActivitySelection?) {
        var saved = draft
        if saved.isOn && !BlockAccess.allowed(entitlements) {
            saved.isOn = false
            block.save(saved, selection: selection)
            editing = nil
            onPaywall()
            return
        }
        block.save(saved, selection: selection)
        editing = nil
        if saved.isOn {
            Task { await block.requestNotificationsIfNeeded() }
        }
    }
}

#if DEBUG
extension BlockTab {
    /// Block on a simulator, where Screen Time cannot be granted (it asks for
    /// a passcode) and a shield cannot be drawn. Development builds only.
    var testCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: Binding(get: { block.testMode }, set: { block.setTestMode($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Test mode")
                        .font(DisplayFont.display(17))
                        .foregroundStyle(AppColor.textPrimary)
                    Text("Development builds only. Screen Time is skipped, so Block runs on a simulator.")
                        .font(.system(size: 12))
                        .foregroundStyle(AppColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(AppColor.accentGold)
            if block.testMode {
                if block.holding().isEmpty {
                    Text(block.state.blockers.contains(where: { $0.isOn })
                         ? "Nothing is held right now. Hold again to try it."
                         : "Switch a blocker on, then open a held app.")
                        .font(.system(size: 12))
                        .foregroundStyle(AppColor.textSecondary)
                    Button("Hold again") { block.holdAgain() }
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(!block.state.blockers.contains { $0.isOn })
                } else {
                    Button("Open a held app") { testShield = true }
                        .buttonStyle(SecondaryButtonStyle())
                }
            }
        }
        .card()
        .fullScreenCover(isPresented: $testShield) {
            BlockTestShield(block: block) { testShield = false }
        }
    }
}

/// What a held app looks like, for a simulator that cannot draw the real
/// shield. The words and the notification are the shield's own
/// (`BlockShieldWords`, `BlockAsk`), so a rehearsal here is the phone's flow:
/// Ask Otto, the notification, then one of Otto's screens.
private struct BlockTestShield: View {
    @ObservedObject var block: BlockController
    let onClose: () -> Void

    @State private var asked = false
    @State private var look = BlockShieldWords.look(remember: false)

    var body: some View {
        // Built the way iOS builds the real one (ShieldReplica), so what
        // reads here reads on a phone, in either appearance.
        ShieldReplica(look: look, app: "Instagram", asked: asked,
                      notificationsAllowed: block.notificationsAllowed,
                      onPrimary: askOtto, onSecondary: onClose)
            .ignoresSafeArea()
            .overlay(alignment: .top) {
                Text("Stand-in shield, test mode")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(shieldHex: look.palette.soft).opacity(0.6))
                    .padding(.top, 8)
            }
    }

    private func askOtto() {
        asked = true
        BlockAsk.post {
            Task { @MainActor in
                // With notifications off there is no banner to tap,
                // and the phone's answer is to open 808 by hand.
                if !block.notificationsAllowed { block.requestIntervention() }
            }
        }
        // The real shield stays up behind the notification; this one
        // steps aside so the banner can be tapped.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(900))
            onClose()
        }
    }
}

extension Color {
    /// A `ShieldLines.Palette` colour (0xRRGGBB), for the shield stand-ins.
    init(shieldHex hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}
#endif

/// One blocker on the grass: its name, when it holds, its apps, a switch, and
/// what it is doing right now.
private struct BlockerCard: View {
    let blocker: Blocker
    @ObservedObject var block: BlockController
    let onToggle: (Bool) -> Void
    let onOpen: () -> Void
    let onMeditate: () -> Void

    var body: some View {
        // Not a Button: a switch inside a button's label loses its taps to
        // the button. The card opens on a tap anywhere but the switch.
        VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    // The symbol picked under the editor's pencil, so a
                    // blocker is recognisable in the list before its name
                    // is read.
                    Image(systemName: blocker.displaySymbol)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(AppColor.skyDeep)
                        .frame(width: 42, height: 42)
                        .background(AppColor.skyWash, in: Circle())
                    VStack(alignment: .leading, spacing: 3) {
                        Text(blocker.name)
                            .font(DisplayFont.display(18))
                            .foregroundStyle(AppColor.textPrimary)
                        Text(blocker.scheduleLine())
                            .font(.system(size: 13))
                            .foregroundStyle(AppColor.textSecondary)
                    }
                    Spacer(minLength: 8)
                    Toggle("", isOn: Binding(get: { blocker.isOn }, set: onToggle))
                        .labelsHidden()
                        .tint(AppColor.accentGold)
                }
                HStack(spacing: 8) {
                    PickedApps(selection: block.selection(for: blocker.id), hasApps: blocker.hasApps)
                    Spacer(minLength: 8)
                    Text(status)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(statusColor)
                        .multilineTextAlignment(.trailing)
                }
                if let rate = blocker.earn, blocker.isOn, blocker.hasApps {
                    EarnToday(blocker: blocker, rate: rate, state: block.state, onMeditate: onMeditate)
                }
            }
            .card()
            .contentShape(Rectangle())
            .tactileTap(perform: onOpen)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Opens this blocker's settings")
    }

    private var status: String {
        let now = Date()
        guard blocker.hasApps else { return "Pick your apps" }
        guard blocker.isOn else { return "Off" }
        if blocker.earn != nil, BlockRules.activePass(blocker.id, in: block.state, at: now) == nil {
            guard block.holds(blocker, at: now) else { return "Open" }
            return BlockRules.earnedSeconds(blocker, in: block.state, at: now) > 0
                ? "Time's up" : "Holding until you meditate"
        }
        if block.holds(blocker, at: now) { return "Holding until you meditate" }
        if let pass = BlockRules.activePass(blocker.id, in: block.state, at: now) {
            let minutes = max(1, Int((pass.end.timeIntervalSince(now) / 60).rounded(.up)))
            return "Open for \(minutes) more min"
        }
        if let window = blocker.openWindow(at: now) {
            if BlockRules.released(blocker.id, window: window, in: block.state) {
                return "Open, you meditated"
            }
            if blocker.dailyLimitMinutes != nil { return "Counting today's minutes" }
        }
        // A session earlier today opened tonight's window before it started.
        if BlockRules.openedAheadToday(blocker, in: block.state, at: now) { return "Open today, you meditated" }
        return "Waiting for its window"
    }

    private var statusColor: Color {
        block.holds(blocker, at: Date()) ? AppColor.accentGoldText : AppColor.textSecondary
    }
}

/// The picked apps as their own icons. Screen Time draws these from tokens
/// on the phone; 808 never learns what they are.
struct PickedApps: View {
    let selection: FamilyActivitySelection
    let hasApps: Bool

    var body: some View {
        let apps = Array(selection.applicationTokens.prefix(5))
        let categories = Array(selection.categoryTokens.prefix(max(0, 5 - apps.count)))
        let shown = apps.count + categories.count
        let more = selection.pickedCount - shown
        HStack(spacing: 6) {
            if selection.isEmptySelection {
                Image(systemName: hasApps ? "app.badge.checkmark" : "plus.app")
                    .font(.system(size: 22))
                    .foregroundStyle(AppColor.textSecondary)
                Text(hasApps ? "Your apps" : "No apps yet")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(AppColor.textSecondary)
            } else {
                ForEach(apps, id: \.self) { token in
                    Label(token).labelStyle(.iconOnly).font(.system(size: 26))
                }
                ForEach(categories, id: \.self) { token in
                    Label(token).labelStyle(.iconOnly).font(.system(size: 26))
                }
                if more > 0 {
                    Text("+\(more)")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(AppColor.textSecondary)
                }
            }
        }
    }
}
