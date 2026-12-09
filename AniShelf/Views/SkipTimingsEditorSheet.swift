import SwiftUI

struct SkipTimingsEditorSheet: View {
    enum OverrideScope: String, CaseIterable, Identifiable {
        case episode = "Для этой серии"
        case dub = "Для всей озвучки"
        var id: String { rawValue }
    }

    @ObservedObject var playback: PlaybackController
    let onDismiss: () -> Void

    @State private var scope: OverrideScope = .episode
    @State private var openingEnabled: Bool = false
    @State private var openingStart: Double = 0
    @State private var openingStop: Double = 90
    @State private var endingEnabled: Bool = false
    @State private var endingStart: Double = 1290
    @State private var endingStop: Double = 1380

    private var maxDuration: Double {
        max(playback.duration, Double(playback.episode.safeDuration ?? 1440), 120)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Picker("Область", selection: $scope) {
                        ForEach(OverrideScope.allCases) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)

                    zoneCard(
                        title: "Опенинг (OP)",
                        sourceLabel: playback.resolvedTimings.openingSource.displayTitle,
                        tint: ShelfStyle.accent,
                        enabled: $openingEnabled,
                        start: $openingStart,
                        stop: $openingStop
                    )

                    zoneCard(
                        title: "Эндинг (ED)",
                        sourceLabel: playback.resolvedTimings.endingSource.displayTitle,
                        tint: .orange,
                        enabled: $endingEnabled,
                        start: $endingStart,
                        stop: $endingStop
                    )

                    HStack(spacing: 12) {
                        Button(role: .destructive) {
                            ShelfHaptics.impact(.light)
                            playback.clearManualSkipOverride(forDub: scope == .dub)
                            loadCurrentValues()
                        } label: {
                            Text("Сбросить")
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
                                CustomSkipOverride(opening: op, ending: ed),
                                forDub: scope == .dub
                            )
                            onDismiss()
                        } label: {
                            Text("Сохранить")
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
            .navigationTitle("Тайминги OP / ED")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { onDismiss() }
                }
            }
            .onAppear { loadCurrentValues() }
        }
        .tint(ShelfStyle.accent)
        .preferredColorScheme(.dark)
    }

    private func loadCurrentValues() {
        let resolved = playback.resolvedTimings
        if let op = resolved.opening?.validRange {
            openingEnabled = true
            openingStart = min(op.start, maxDuration)
            openingStop = min(op.stop, maxDuration)
        } else {
            openingEnabled = false
            openingStart = 0
            openingStop = min(90, maxDuration)
        }

        if let ed = resolved.ending, let start = ed.start, start.isFinite, start >= 0 {
            endingEnabled = true
            endingStart = min(start, maxDuration)
            endingStop = min(ed.stop ?? maxDuration, maxDuration)
        } else {
            endingEnabled = false
            endingStart = max(0, maxDuration - 105)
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
                    Text("Источник: \(sourceLabel)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: enabled)
                    .labelsHidden()
                    .tint(tint)
            }

            if enabled.wrappedValue {
                boundControl(label: "Начало", value: start, minVal: 0, maxVal: max(0, stop.wrappedValue - 5), tint: tint)
                boundControl(label: "Конец", value: stop, minVal: min(maxDuration, start.wrappedValue + 5), maxVal: maxDuration, tint: tint)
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
                Button("Текущее") {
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
