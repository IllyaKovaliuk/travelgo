import ActivityKit
import WidgetKit
import SwiftUI

/// Renders `NomadTripAttributes` on the Lock Screen and Dynamic Island.
/// Uses the real NTColor palette (shared source, no resource bundling
/// needed) but system fonts rather than the app's custom Bricolage/Plex
/// Mono files — those would need duplicating into this extension's own
/// bundle + Info.plist to register reliably, which wasn't worth the
/// fragility for a first pass. `.monospaced`/`.rounded` system designs get
/// close to the same character; can revisit if it reads too generic.
struct NomadTripLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NomadTripAttributes.self) { context in
            LockScreenTripView(mode: context.state.mode, routeName: context.attributes.routeName, plannedLengthKM: context.attributes.plannedLengthKM)
                .activityBackgroundTint(backgroundTint(for: context.state.mode))
                .activitySystemActionForegroundColor(NTColor.milk)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    ExpandedLeading(mode: context.state.mode)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    ExpandedTrailing(mode: context.state.mode)
                }
                DynamicIslandExpandedRegion(.center) {
                    if let routeName = context.attributes.routeName, showsRouteName(context.state.mode) {
                        Text(routeName)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(NTColor.milk(0.8))
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    ExpandedBottom(mode: context.state.mode, plannedLengthKM: context.attributes.plannedLengthKM)
                }
            } compactLeading: {
                CompactLeading(mode: context.state.mode, plannedLengthKM: context.attributes.plannedLengthKM)
            } compactTrailing: {
                CompactTrailing(mode: context.state.mode)
            } minimal: {
                CompactLeading(mode: context.state.mode, plannedLengthKM: context.attributes.plannedLengthKM)
            }
            .keylineTint(tint(for: context.state.mode))
        }
    }
}

// MARK: - Shared color/format helpers

@MainActor
private func tint(for mode: NomadTripAttributes.ContentState.Mode) -> Color {
    switch mode {
    case .recording: return NTColor.accent
    case .navigating(let s): return s.isOffTrail ? NTColor.hardBright : NTColor.accent
    case .sos: return NTColor.hard
    }
}

@MainActor
private func backgroundTint(for mode: NomadTripAttributes.ContentState.Mode) -> Color {
    switch mode {
    case .recording, .navigating: return NTColor.pineDeep
    case .sos: return Color(hex: 0x1A0A07) // matches SOSView's own background
    }
}

/// Recording and navigating both show the real route/segment name in the
/// expanded island's center region; SOS doesn't (no route necessarily
/// involved, and the center region is better spent empty there).
@MainActor
private func showsRouteName(_ mode: NomadTripAttributes.ContentState.Mode) -> Bool {
    switch mode {
    case .recording, .navigating: return true
    case .sos: return false
    }
}

/// The one visual language addition here: a thin capsule progress track,
/// styled to match the rest of this island (NTColor tokens, no default
/// iOS `ProgressView` chrome) — only ever appears when
/// `NomadTripAttributes.plannedLengthKM` is real.
private struct LinearProgressBar: View {
    let progress: Double
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(NTColor.milk(0.14))
                Capsule().fill(NTColor.accent).frame(width: geo.size.width * max(0, min(progress, 1)))
            }
        }
        .frame(height: 4)
    }
}

private func elapsedString(_ seconds: Int) -> String {
    let h = seconds / 3600, m = (seconds % 3600) / 60, s = seconds % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
}

// MARK: - Compact / minimal

/// A generic route-line glyph, not the transport icon — that lives in the
/// expanded view instead (see `ExpandedLeading`), matching how little room
/// compact actually has. Gains a thin circular progress ring around it
/// when `plannedLengthKM` is real (never true for today's freeform-only
/// recording, but the whole point is this doesn't lie when it is).
private struct CompactLeading: View {
    let mode: NomadTripAttributes.ContentState.Mode
    let plannedLengthKM: Double?

    var body: some View {
        switch mode {
        case .recording(let s):
            if let planned = plannedLengthKM, planned > 0 {
                Gauge(value: min(s.distanceKM / planned, 1)) {
                    Image(systemName: "point.topleft.down.curvedto.point.bottomright.up")
                }
                .gaugeStyle(.accessoryCircularCapacity)
                .tint(NTColor.accent)
            } else {
                Image(systemName: s.isPaused ? "pause.fill" : "point.topleft.down.curvedto.point.bottomright.up")
                    .foregroundStyle(NTColor.accent)
            }
        case .navigating(let s):
            Gauge(value: max(0, min(s.progressFraction, 1))) {
                Image(systemName: s.isOffTrail ? "exclamationmark.triangle.fill" : "location.north.line.fill")
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .tint(s.isOffTrail ? NTColor.hardBright : NTColor.accent)
        case .sos:
            Image(systemName: "sos").foregroundStyle(NTColor.hardBright)
        }
    }
}

private struct CompactTrailing: View {
    let mode: NomadTripAttributes.ContentState.Mode
    var body: some View {
        switch mode {
        case .recording(let s):
            Text(Units.distance(km: s.distanceKM))
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(NTColor.milk)
        case .navigating(let s):
            Text(Units.distance(km: s.remainingKM))
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(s.isOffTrail ? NTColor.hardBright : NTColor.milk)
        case .sos(let snapshot):
            Text(snapshot.triggeredAt, style: .timer)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(NTColor.hardBright)
                .frame(width: 46)
        }
    }
}

// MARK: - Expanded regions

private struct ExpandedLeading: View {
    let mode: NomadTripAttributes.ContentState.Mode
    var body: some View {
        switch mode {
        case .recording(let s):
            HStack(spacing: 8) {
                Image(systemName: s.transportIcon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color(hex: s.transportColorHex))
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color(hex: s.transportColorHex).opacity(0.16)))

                VStack(alignment: .leading, spacing: 3) {
                    Text(s.isPaused ? "PAUSED" : "RECORDING")
                        .font(.system(size: 9, weight: .semibold)).tracking(1)
                        .foregroundStyle(s.isPaused ? NTColor.hardBright : NTColor.milk(0.55))
                    Text(elapsedString(s.elapsedSeconds))
                        .font(.system(size: 22, weight: .semibold, design: .monospaced))
                        .foregroundStyle(NTColor.milk)
                }
            }
        case .navigating(let s):
            HStack(spacing: 8) {
                Image(systemName: s.isOffTrail ? "exclamationmark.triangle.fill" : "location.north.line.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(s.isOffTrail ? NTColor.hardBright : NTColor.accent)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill((s.isOffTrail ? NTColor.hardBright : NTColor.accent).opacity(0.16)))

                VStack(alignment: .leading, spacing: 3) {
                    Text(s.isOffTrail ? "OFF TRAIL" : "NAVIGATING")
                        .font(.system(size: 9, weight: .semibold)).tracking(1)
                        .foregroundStyle(s.isOffTrail ? NTColor.hardBright : NTColor.milk(0.55))
                    // Not a ternary with one dynamic branch — that infers
                    // Text(String) and silently skips localizing "On
                    // route" (same trap documented in CompassView).
                    if s.waypointName.isEmpty {
                        Text("On route")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(NTColor.milk)
                            .lineLimit(1)
                    } else {
                        Text(s.waypointName)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(NTColor.milk)
                            .lineLimit(1)
                    }
                }
            }
        case .sos(let snapshot):
            VStack(alignment: .leading, spacing: 3) {
                // "SOS ACTIVE" the instant the dial was held — before
                // anyone had sent anything — read as "already sent" at a
                // glance. Real state now: distinct caption for "triggered,
                // nothing sent yet" vs. "a message genuinely went."
                Text(snapshot.messageSent ? "MESSAGE SENT" : "SOS — NOT SENT YET")
                    .font(.system(size: 9, weight: .bold)).tracking(1)
                    .foregroundStyle(NTColor.hardBright)
                Text(snapshot.messageSent ? "Contacts notified" : "Message your contacts")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(NTColor.milk(0.7))
            }
        }
    }
}

/// Mirrors `RecordTrackView.statsCard`'s three-up (distance/ascent/speed)
/// exactly, at island scale — the same stats the user already reads in-app,
/// not a different subset.
private struct ExpandedTrailing: View {
    let mode: NomadTripAttributes.ContentState.Mode
    var body: some View {
        switch mode {
        case .recording(let s):
            VStack(alignment: .trailing, spacing: 4) {
                stat(Units.distanceValue(km: s.distanceKM, decimals: 2), Units.distanceUnit)
                stat(String(format: "%.0f", s.ascentM), "M ASCENT")
                stat(Units.speedValue(kmh: s.avgSpeedKMH, decimals: 1), Units.speedUnit)
            }
        case .navigating(let s):
            VStack(alignment: .trailing, spacing: 4) {
                if let d = s.distanceToWaypointKM {
                    stat(String(format: "%.2f", d), "TO WAYPOINT")
                }
                stat(Units.distanceValue(km: s.remainingKM), "\(Units.distanceUnit) LEFT")
                if let eta = s.etaMinutes {
                    stat("\(eta)", "MIN ETA")
                }
            }
        case .sos(let snapshot):
            Text(snapshot.triggeredAt, style: .relative)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(NTColor.hardBright)
        }
    }

    private func stat(_ value: String, _ unit: String) -> some View {
        HStack(spacing: 4) {
            Text(value).font(.system(size: 13, weight: .semibold, design: .monospaced)).foregroundStyle(NTColor.milk)
            Text(unit).font(.system(size: 9, weight: .medium)).foregroundStyle(NTColor.milk(0.55))
        }
    }
}

/// The one region with real, tappable functionality — Pause/Resume and
/// Finish reach `RecordTrackView` via `LiveActivityIntent` +
/// `NotificationCenter` (see `RecordingControlIntents.swift`), so they work
/// straight from the island without opening the app. SOS's Cancel button
/// works the same way through `CancelSOSIntent`.
private struct ExpandedBottom: View {
    let mode: NomadTripAttributes.ContentState.Mode
    let plannedLengthKM: Double?
    var body: some View {
        switch mode {
        case .recording(let s):
            VStack(spacing: 8) {
                if let planned = plannedLengthKM, planned > 0 {
                    LinearProgressBar(progress: s.distanceKM / planned)
                }
                HStack(spacing: 10) {
                    Button(intent: ToggleRecordingPauseIntent()) {
                        Label(s.isPaused ? "Resume" : "Pause", systemImage: s.isPaused ? "play.fill" : "pause.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(NTColor.milk)
                            .frame(maxWidth: .infinity)
                            .frame(height: 34)
                            .background(NTColor.milk(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button(intent: FinishRecordingIntent()) {
                        Label("Finish", systemImage: "checkmark")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(NTColor.pine)
                            .frame(maxWidth: .infinity)
                            .frame(height: 34)
                            .background(NTColor.milk, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        case .navigating(let s):
            // Read-only — no real "end navigation" intent reaching
            // CompassView exists (unlike recording's NotificationCenter
            // bridge), so this doesn't offer a button pretending to be one.
            VStack(spacing: 6) {
                LinearProgressBar(progress: s.progressFraction)
                HStack {
                    Text(s.isOffTrail ? "Off trail — head back" : "On route")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(s.isOffTrail ? NTColor.hardBright : NTColor.milk(0.55))
                    Spacer()
                }
            }
        case .sos:
            Button(intent: CancelSOSIntent()) {
                Text("Cancel SOS")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(NTColor.milk)
                    .frame(maxWidth: .infinity)
                    .frame(height: 34)
                    .background(NTColor.hard, in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - Lock screen

private struct LockScreenTripView: View {
    let mode: NomadTripAttributes.ContentState.Mode
    let routeName: String?
    let plannedLengthKM: Double?

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(iconColor)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(NTColor.milk(0.08)))

                VStack(alignment: .leading, spacing: 3) {
                    Text(caption)
                        .font(.system(size: 10, weight: .bold)).tracking(1)
                        .foregroundStyle(iconColor)
                    // `headline` is String-typed (mixes dynamic elapsed-
                    // time/waypoint-name content with the static "On
                    // route" fallback) — wrap at the display point so the
                    // static fallback still gets looked up, same safe
                    // "translate if it matches, else show itself" pattern
                    // used throughout the main app target.
                    Text(LocalizedStringKey(headline))
                        .font(.system(size: 17, weight: .semibold, design: .monospaced))
                        .foregroundStyle(NTColor.milk)
                    if let routeName, showsRouteName(mode) {
                        Text(routeName)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(NTColor.milk(0.6))
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                if case .recording(let s) = mode {
                    VStack(alignment: .trailing, spacing: 3) {
                        Text(Units.distance(km: s.distanceKM, decimals: 2))
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .foregroundStyle(NTColor.milk)
                        Text("\(Units.elevation(m: s.ascentM)) · \(Units.speed(kmh: s.avgSpeedKMH, decimals: 1))")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(NTColor.milk(0.55))
                    }
                } else if case .navigating(let s) = mode {
                    VStack(alignment: .trailing, spacing: 3) {
                        Text("\(Units.distance(km: s.remainingKM)) LEFT")
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .foregroundStyle(s.isOffTrail ? NTColor.hardBright : NTColor.milk)
                        if let eta = s.etaMinutes {
                            Text("\(eta) MIN ETA")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(NTColor.milk(0.55))
                        }
                    }
                }
            }

            if case .recording(let s) = mode, let planned = plannedLengthKM, planned > 0 {
                LinearProgressBar(progress: s.distanceKM / planned)
            } else if case .navigating(let s) = mode {
                LinearProgressBar(progress: s.progressFraction)
            }

            HStack(spacing: 10) {
                switch mode {
                case .recording(let s):
                    Button(intent: ToggleRecordingPauseIntent()) {
                        Label(s.isPaused ? "Resume" : "Pause", systemImage: s.isPaused ? "play.fill" : "pause.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(NTColor.milk)
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .background(NTColor.milk(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    Button(intent: FinishRecordingIntent()) {
                        Label("Finish", systemImage: "checkmark")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(NTColor.pine)
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .background(NTColor.milk, in: Capsule())
                    }
                    .buttonStyle(.plain)
                case .navigating(let s):
                    // Read-only, same reasoning as the expanded island's
                    // bottom region — no real "end navigation" intent exists.
                    HStack {
                        Text(s.isOffTrail ? "Off trail — head back" : "On route")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(s.isOffTrail ? NTColor.hardBright : NTColor.milk(0.55))
                        Spacer()
                    }
                case .sos:
                    Button(intent: CancelSOSIntent()) {
                        Text("Cancel SOS")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(NTColor.milk)
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .background(NTColor.hard, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(16)
    }

    private var icon: String {
        switch mode {
        case .recording(let s): return s.isPaused ? "pause.fill" : s.transportIcon
        case .navigating(let s): return s.isOffTrail ? "exclamationmark.triangle.fill" : "location.north.line.fill"
        case .sos: return "sos"
        }
    }
    private var iconColor: Color {
        switch mode {
        case .recording(let s): return s.isPaused ? NTColor.milk(0.55) : Color(hex: s.transportColorHex)
        case .navigating(let s): return s.isOffTrail ? NTColor.hardBright : NTColor.accent
        case .sos: return NTColor.hardBright
        }
    }
    private var caption: LocalizedStringKey {
        switch mode {
        case .recording(let s): return s.isPaused ? "PAUSED" : "RECORDING"
        case .navigating(let s): return s.isOffTrail ? "OFF TRAIL" : "NAVIGATING"
        // Same "ACTIVE" ≠ "sent" fix as the expanded island — real state,
        // not the moment the dial was held.
        case .sos(let snapshot): return snapshot.messageSent ? "MESSAGE SENT" : "SOS — NOT SENT YET"
        }
    }
    private var headline: String {
        switch mode {
        case .recording(let s): return elapsedString(s.elapsedSeconds)
        case .navigating(let s): return s.waypointName.isEmpty ? "On route" : s.waypointName
        case .sos(let snapshot): return elapsedString(Int(Date.now.timeIntervalSince(snapshot.triggeredAt)))
        }
    }
}
