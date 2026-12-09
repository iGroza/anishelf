import SwiftUI

struct SkipTimingsEditorSheet: View {
    @ObservedObject var playback: PlaybackController
    let onDismiss: () -> Void

    @State private var openingEnabled: Bool = true
    @State private var openingStart: Double = 0
    @State private var openingStop: Double = 90
    @State private var endingEnabled: Bool = true
    @State private var endingStart: Double = 1350
    @State private var endingStop: Double = 1440

    private var maxDuration: Double {
        max(playback.duration, Double(playback.episode.safeDuration ?? 1440), 120)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    zoneCard(
                        title: L10n.t("Опенинг (OP)", "Opening (OP)"),
                        sourceLabel: playback.resolvedTimings.openingSource.displayTitle,
                        tint: ShelfStyle.accent,
                        enabled: $openingEnabled,
                        start: $openingStart,
                        stop: $openingStop
                    )

                    zoneCard(
                        title: L10n.t("Эндинг (ED)", "Ending (ED)"),
                        sourceLabel: playback.resolvedTimings.endingSource.displayTitle,
                        tint: .orange,
                        enabled: $endingEnabled,
                        start: $endingStart,
                        stop: $endingStop
                    )

                    HStack(spacing: 12) {
                        Button(role: .destructive) {
                            ShelfHaptics.impact(.light)
                            playback.clearManualSkipOverride()
                            loadCurrentValues()
                        } label: {
                            Text(L10n.t("Сбросить", "Reset"))
                                .frame(maxWidth: .infinity)
                        }
                        .shelfGlassButton()

                        Button {
                            ShelfHaptics.success()
                            let op = openingEnabled && openingStop > openingStart
                                ? SkipInterval(start: openingStart, stop: openingStop)
                                : nil
                            let ed = endingEnabled && endingStop > endingStart
                                ? SkipInterval(start: endingStart, stop: endingStop)
                                : nil
                            playback.applyManualSkipOverride(
                                CustomSkipOverride(opening: op, ending: ed)
                            )
                            onDismiss()
                        } label: {
                            Text(L10n.t("Сохранить", "Save"))
                                .fontWeight(.semibold)
                                .frame(maxWidth: .infinity)
                        }
                        .shelfGlassButton(prominent: true)
                        .tint(ShelfStyle.accent)
                        .foregroundStyle(ShelfStyle.background)
                    }
                }
                .padding(18)
            }
            .shelfBackground()
            .navigationTitle(L10n.t("Тайминги OP / ED", "OP / ED Timings"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("Закрыть", "Close")) { onDismiss() }
                }
            }
            .onAppear { loadCurrentValues() }
        }
        .tint(ShelfStyle.accent)
        .preferredColorScheme(.dark)
    }

    private func loadCurrentValues() {
        let resolved = playback.resolvedTimings
        openingEnabled = true
        if let op = resolved.opening?.validRange {
            openingStart = min(op.start, maxDuration)
            openingStop = min(op.stop, maxDuration)
        } else {
            openingStart = 0
            openingStop = min(90, maxDuration)
        }

        endingEnabled = true
        if let ed = resolved.ending, let start = ed.start, start.isFinite, start >= 0 {
            endingStart = min(start, maxDuration)
            endingStop = min(ed.stop ?? maxDuration, maxDuration)
        } else {
            endingStart = max(0, maxDuration - 90)
            endingStop = maxDuration
        }
    }

    private func zoneCard(
        title: String,
        sourceLabel: String,
        tint: Color,
        enabled: Binding<Bool>,
        start: Binding<Double>,
        stop: Binding<Double>
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(L10n.t("Источник: \(sourceLabel)", "Source: \(sourceLabel)"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: enabled)
                    .labelsHidden()
                    .tint(tint)
            }

            if enabled.wrappedValue {
                boundControl(label: L10n.t("Начало", "Start"), value: start, minVal: 0, maxVal: max(0, stop.wrappedValue - 5), tint: tint)
                boundControl(label: L10n.t("Конец", "End"), value: stop, minVal: min(maxDuration, start.wrappedValue + 5), maxVal: maxDuration, tint: tint)
            }
        }
        .padding(15)
        .background(ShelfStyle.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(tint.opacity(enabled.wrappedValue ? 0.35 : 0.08), lineWidth: 1)
        )
    }

    private func boundControl(
        label: String,
        value: Binding<Double>,
        minVal: Double,
        maxVal: Double,
        tint: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(formatSeconds(value.wrappedValue))
                    .font(.caption.monospacedDigit().weight(.bold))
                    .foregroundStyle(.white)
                Button(L10n.t("Текущее", "Current")) {
                    let clamped = min(max(playback.time, minVal), maxVal)
                    value.wrappedValue = clamped
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(tint)
                .buttonStyle(.plain)
            }

            Slider(value: value, in: minVal...max(minVal + 1, maxVal))
                .tint(tint)

            HStack(spacing: 8) {
                ForEach([-5.0, -1.0, 1.0, 5.0], id: \.self) { delta in
                    Button(delta > 0 ? "+\(Int(delta))с" : "\(Int(delta))с") {
                        value.wrappedValue = min(max(value.wrappedValue + delta, minVal), maxVal)
                    }
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .shelfGlass(.clear, in: Capsule())
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func formatSeconds(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
