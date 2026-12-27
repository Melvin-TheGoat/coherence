import SwiftUI

// Earn screen time on screen (`mockups/earn-reasons.html`, Melvin,
// 2026-12-10): the sentence with two wheels in the blocker editor, and the
// Block tab's card. The rules are `Shared/Block/EarnTime.swift`.

/// "For every [5] [minutes] of meditation, get [1] [hour] of screen time."
/// The numbers are iOS's own wheels, so they spin and tick the way every
/// wheel on the phone does; a unit is a tap.
struct EarnSentence: View {
    @Binding var rate: EarnRate

    var body: some View {
        VStack(spacing: 2) {
            words("For every")
            amount($rate.meditate, unit: $rate.meditateUnit, label: "Meditation")
            words("of meditation, get")
            amount($rate.screen, unit: $rate.screenUnit, label: "Screen time")
            words("of screen time")

            Divider().padding(.vertical, 12)

            HStack {
                Text("Up to, each day")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(AppColor.textSecondary)
                Spacer()
                Menu {
                    Picker("Up to, each day", selection: $rate.capMinutes) {
                        Text("No limit").tag(Int?.none)
                        ForEach(EarnRate.caps, id: \.self) { Text(EarnCopy.short($0 * 60)).tag(Int?.some($0)) }
                    }
                } label: {
                    pill(rate.capMinutes.map { EarnCopy.short($0 * 60) } ?? "No limit")
                }
            }
            // So nobody does the sum.
            Text(example)
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .foregroundStyle(AppColor.accentGoldText)
                .contentTransition(.numericText())
                .animation(.snappy(duration: 0.2), value: rate)
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
                .padding(.top, 12)
        }
        .padding(16)
        .background(AppColor.backgroundSecondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onChange(of: rate.meditateUnit) { _, u in rate.meditate = min(rate.meditate, u.most) }
        .onChange(of: rate.screenUnit) { _, u in rate.screen = min(rate.screen, u.most) }
    }

    private var example: String {
        let earned = min(rate.earned(for: 15 * 60), BlockRules.earnCeiling(rate))
        return "A 15 minute session earns \(EarnCopy.short(earned))."
    }

    private func words(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 17, weight: .bold, design: .rounded))
            .foregroundStyle(AppColor.textPrimary)
    }

    private func amount(_ value: Binding<Int>, unit: Binding<EarnUnit>, label: String) -> some View {
        HStack(spacing: 10) {
            Picker(label, selection: value) {
                ForEach(1...unit.wrappedValue.most, id: \.self) { n in
                    Text("\(n)")
                        .font(.system(size: 26, weight: .heavy, design: .rounded))
                        .foregroundStyle(AppColor.skyDeep)
                        .tag(n)
                }
            }
            .pickerStyle(.wheel)
            .frame(width: 92, height: 112)
            .clipped()
            .contentShape(Rectangle())
            // A wheel keeps the rows it was built with.
            .id(unit.wrappedValue.most)

            Menu {
                Picker(label, selection: unit) {
                    ForEach(EarnUnit.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            } label: {
                pill(unit.wrappedValue.word(value.wrappedValue))
                    .frame(width: 124, alignment: .leading)
            }
            .accessibilityLabel("\(label) unit")
        }
        .frame(maxWidth: .infinity)
    }

    private func pill(_ text: String) -> some View {
        HStack(spacing: 5) {
            Text(text)
            Image(systemName: "chevron.down").font(.system(size: 10, weight: .heavy))
        }
        .font(.system(size: 16, weight: .bold, design: .rounded))
        .foregroundStyle(AppColor.skyDeep)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(AppColor.skyWash, in: Capsule())
        .fixedSize()
    }
}

/// Today's earned time on a blocker's card: what is left, a bar of what was
/// earned with what is used over it, and what the next session adds.
struct EarnToday: View {
    let blocker: Blocker
    let rate: EarnRate
    let state: BlockState
    let onMeditate: () -> Void

    var body: some View {
        let now = Date()
        let earned = BlockRules.earnedSeconds(blocker, in: state, at: now)
        let left = BlockRules.earnedLeft(blocker, in: state, at: now)
        let used = earned - left
        let full = earned >= BlockRules.earnCeiling(rate)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(EarnCopy.short(left))
                    .font(DisplayFont.display(30, .heavy))
                    .foregroundStyle(AppColor.textPrimary)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text("left today")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(AppColor.textSecondary)
            }
            GeometryReader { bar in
                ZStack(alignment: .leading) {
                    Capsule().fill(AppColor.trace)
                    if earned > 0 {
                        Capsule().fill(AppColor.accentGold)
                        Capsule().fill(AppColor.measure)
                            .frame(width: bar.size.width * CGFloat(used) / CGFloat(earned))
                    }
                }
                .clipShape(Capsule())
            }
            .frame(height: 14)
            if earned > 0 {
                HStack(spacing: 14) {
                    key(AppColor.accentGold, "\(EarnCopy.short(earned)) earned")
                    key(AppColor.measure, "\(EarnCopy.short(used)) used")
                }
            }
            HStack(spacing: 10) {
                Text(full ? "That's all of today's \(EarnCopy.short(earned))."
                          : earned > 0 ? "\(rate.meditate) more \(rate.meditateUnit.word(rate.meditate)) adds \(rate.screenText)"
                                     : "\(rate.meditateText) earns \(rate.screenText)")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(AppColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                if !full {
                    Button(action: onMeditate) {
                        Text("Meditate")
                            .font(.system(size: 14, weight: .heavy, design: .rounded))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(OnboardingGreen.fill, in: Capsule())
                            .background(OnboardingGreen.shade, in: Capsule().offset(y: 3))
                    }
                    .buttonStyle(.tactile)
                }
            }
        }
        .padding(.top, 2)
    }

    private func key(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 9, height: 9)
            Text(text)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(AppColor.textSecondary)
                .monospacedDigit()
        }
    }
}

/// The reward screen's line for a session that earned screen time.
struct EarnedTimeRow: View {
    let seconds: Int

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: EarnCopy.symbol)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(AppColor.accentGoldText)
            Text("Screen time earned")
                .font(.system(size: 15, weight: .heavy, design: .rounded))
                .foregroundStyle(AppColor.textPrimary)
            Spacer(minLength: 6)
            Text("+\(EarnCopy.short(seconds))")
                .font(.system(size: 20, weight: .black, design: .rounded))
                .foregroundStyle(AppColor.accentGoldText)
                .monospacedDigit()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(AppColor.backgroundSecondary, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .background(AppColor.hairline, in: RoundedRectangle(cornerRadius: 18, style: .continuous).offset(y: 4))
        .accessibilityElement(children: .combine)
    }
}
