//
//  Lockscreen_Widgets.swift
//  Lockscreen Widgets
//
//  Created by Marco Carandente on 8.5.2024.
//

import WidgetKit
import SwiftUI

// MARK: - Shared App Group Snapshot Models

private struct WidgetActivityItem: Codable, Equatable, Hashable, Identifiable {
    let id: String
    let name: String
    let icon: String
    let colorHex: String
    let meters: Int
    let durationSeconds: Int
    let steps: Int
}

private struct WidgetDailySnapshotPayload: Codable, Equatable {
    let dayKey: String
    let generatedAt: Date
    let lastUpdateTimestamp: Date?
    let statusType: String
    let isStationary: Bool
    let currentPlaceName: String?
    let currentPlaceIcon: String?
    let currentPlaceArrivedAt: Date?
    let currentActivityName: String?
    let currentActivityIcon: String?
    let currentActivityColorHex: String?
    let totalStepsToday: Int
    let totalDistanceMetersToday: Int
    let topActivities: [WidgetActivityItem]
}

// MARK: - Timeline Provider

struct Provider: TimelineProvider {
    private static let suiteName = "group.DeltaCygniLabs.Life2Gpx"
    private static let snapshotKey = "widgetDailySnapshotV1"

    private func loadEntry(for date: Date) -> SimpleEntry {
        let userDefaults = UserDefaults(suiteName: Self.suiteName)

        if let data = userDefaults?.data(forKey: Self.snapshotKey) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            if let payload = try? decoder.decode(WidgetDailySnapshotPayload.self, from: data) {
                return SimpleEntry(
                    date: date,
                    snapshot: payload,
                    legacyTimestamp: userDefaults?.object(forKey: "lastUpdateTimestamp") as? Date,
                    legacyType: userDefaults?.string(forKey: "lastUpdateType")
                )
            }
        }

        return SimpleEntry(
            date: date,
            snapshot: nil,
            legacyTimestamp: userDefaults?.object(forKey: "lastUpdateTimestamp") as? Date,
            legacyType: userDefaults?.string(forKey: "lastUpdateType")
        )
    }

    func placeholder(in context: Context) -> SimpleEntry {
        Self.sampleEntry()
    }

    static func sampleEntry() -> SimpleEntry {
        let now = Date()
        let sample = WidgetDailySnapshotPayload(
            dayKey: Self.dayKey(for: now),
            generatedAt: now,
            lastUpdateTimestamp: now,
            statusType: "Stationary",
            isStationary: true,
            currentPlaceName: "Home",
            currentPlaceIcon: "house.fill",
            currentPlaceArrivedAt: now.addingTimeInterval(-3600),
            currentActivityName: nil,
            currentActivityIcon: nil,
            currentActivityColorHex: nil,
            totalStepsToday: 6420,
            totalDistanceMetersToday: 15_800,
            topActivities: [
                WidgetActivityItem(id: "walking", name: "Walking", icon: "figure.walk", colorHex: "#34C759", meters: 4200, durationSeconds: 3100, steps: 5400),
                WidgetActivityItem(id: "cycling", name: "Cycling", icon: "figure.outdoor.cycle", colorHex: "#FF3B30", meters: 8400, durationSeconds: 1800, steps: 0),
                WidgetActivityItem(id: "automotive", name: "Automotive", icon: "car.fill", colorHex: "#007AFF", meters: 3200, durationSeconds: 420, steps: 0)
            ]
        )
        return SimpleEntry(date: now, snapshot: sample, legacyTimestamp: now, legacyType: "Stationary")
    }

    func getSnapshot(in context: Context, completion: @escaping (SimpleEntry) -> Void) {
        if context.isPreview {
            completion(placeholder(in: context))
            return
        }
        completion(loadEntry(for: Date()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SimpleEntry>) -> Void) {
        let now = Date()
        let cal = Calendar.autoupdatingCurrent
        let currentEntry = loadEntry(for: now)

        var entries: [SimpleEntry] = [currentEntry]

        // Also schedule an entry right after next midnight so yesterday's activity totals reset cleanly
        let nextRefresh: Date
        let fifteenMinsLater = cal.date(byAdding: .minute, value: 15, to: now) ?? now.addingTimeInterval(900)
        if let tomorrowStart = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)) {
            let midnightPlus = tomorrowStart.addingTimeInterval(5)
            if midnightPlus < fifteenMinsLater {
                entries.append(loadEntry(for: midnightPlus))
                nextRefresh = midnightPlus.addingTimeInterval(900)
            } else {
                nextRefresh = fifteenMinsLater
            }
        } else {
            nextRefresh = fifteenMinsLater
        }

        completion(Timeline(entries: entries, policy: .after(nextRefresh)))
    }

    static func dayKey(for date: Date, calendar: Calendar = .autoupdatingCurrent) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }
}

// MARK: - Timeline Entry

struct SimpleEntry: TimelineEntry {
    let date: Date
    fileprivate let snapshot: WidgetDailySnapshotPayload?
    let legacyTimestamp: Date?
    let legacyType: String?

    var isSnapshotForEntryDay: Bool {
        guard let snapshot else { return false }
        return snapshot.dayKey == Provider.dayKey(for: date)
    }

    var lastUpdateTimestamp: Date? {
        snapshot?.lastUpdateTimestamp ?? legacyTimestamp
    }

    var isStationary: Bool {
        if let snapshot { return snapshot.isStationary }
        return (legacyType ?? "Stationary").lowercased() != "moving"
    }

    var currentPlaceName: String? {
        guard let name = snapshot?.currentPlaceName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else {
            return nil
        }
        return name
    }

    var primaryTitle: String {
        if isStationary {
            return currentPlaceName ?? snapshot?.statusType ?? legacyType ?? "Stationary"
        } else {
            return snapshot?.currentActivityName ?? snapshot?.statusType ?? legacyType ?? "Moving"
        }
    }

    var primaryIcon: String {
        if isStationary {
            return snapshot?.currentPlaceIcon ?? (currentPlaceName != nil ? "mappin.circle.fill" : "figure.stand")
        } else {
            return snapshot?.currentActivityIcon ?? "location.fill"
        }
    }

    var primaryAccentColor: Color {
        if isStationary {
            return currentPlaceName != nil ? .orange : .blue
        } else if let hex = snapshot?.currentActivityColorHex {
            return Color(widgetHex: hex) ?? .blue
        }
        return .blue
    }

    fileprivate var todayTopActivities: [WidgetActivityItem] {
        guard isSnapshotForEntryDay, let snapshot else { return [] }
        return snapshot.topActivities
    }

    var todaySteps: Int {
        guard isSnapshotForEntryDay, let snapshot else { return 0 }
        return snapshot.totalStepsToday
    }

    var todayDistanceMeters: Int {
        guard isSnapshotForEntryDay, let snapshot else { return 0 }
        return snapshot.totalDistanceMetersToday
    }
}

// MARK: - Entry View

struct Lockscreen_WidgetsEntryView: View {
    @Environment(\.widgetFamily) var widgetFamily
    var entry: Provider.Entry

    var body: some View {
        switch widgetFamily {
        case .accessoryInline:
            inlineView
        case .accessoryCircular:
            circularView
        case .accessoryRectangular:
            rectangularView
        case .systemSmall:
            smallHomeView
        case .systemMedium:
            mediumHomeView
        default:
            rectangularView
        }
    }

    // MARK: Lock Screen — Inline

    private var inlineView: some View {
        let metric = inlineMetricText
        let title = entry.primaryTitle
        let icon = entry.primaryIcon

        return Group {
            if WidgetIconView.isEmoji(icon) {
                Text(metric.isEmpty ? "\(icon) \(title)" : "\(icon) \(title) · \(metric)")
            } else {
                Label {
                    Text(metric.isEmpty ? title : "\(title) · \(metric)")
                } icon: {
                    Image(systemName: icon)
                }
            }
        }
    }

    private var inlineMetricText: String {
        if let top = entry.todayTopActivities.first {
            return formatShortDistance(top.meters)
        }
        if entry.todaySteps > 0 {
            return "\(formatCompactNumber(entry.todaySteps)) steps"
        }
        if let ts = entry.lastUpdateTimestamp {
            return formattedTimestamp(ts)
        }
        return ""
    }

    // MARK: Lock Screen — Circular

    private var circularView: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 1) {
                WidgetIconView(icon: entry.primaryIcon, size: 17, fallbackColor: .primary)
                if let top = entry.todayTopActivities.first {
                    Text(formatCompactDistance(top.meters))
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .minimumScaleFactor(0.75)
                        .lineLimit(1)
                } else if entry.todaySteps > 0 {
                    Text(formatCompactNumber(entry.todaySteps))
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .minimumScaleFactor(0.75)
                        .lineLimit(1)
                } else if let ts = entry.lastUpdateTimestamp {
                    Text(timeOnlyFormatter.string(from: ts))
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .minimumScaleFactor(0.75)
                        .lineLimit(1)
                } else {
                    Text("—")
                        .font(.caption2)
                }
            }
            .padding(4)
        }
    }

    // MARK: Lock Screen — Rectangular

    private var rectangularView: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                WidgetIconView(icon: entry.primaryIcon, size: 12, fallbackColor: .primary)
                Text(entry.primaryTitle)
                    .font(.headline)
                    .lineLimit(1)
            }

            if !entry.todayTopActivities.isEmpty {
                HStack(spacing: 6) {
                    ForEach(entry.todayTopActivities.prefix(2)) { act in
                        HStack(spacing: 2) {
                            WidgetIconView(icon: act.icon, size: 10, fallbackColor: .secondary)
                            Text(formatShortDistance(act.meters))
                                .font(.caption2.weight(.medium))
                                .lineLimit(1)
                        }
                    }
                }
            } else if entry.todaySteps > 0 {
                HStack(spacing: 3) {
                    Image(systemName: "figure.walk")
                        .font(.caption2)
                    Text("\(entry.todaySteps.formatted()) steps")
                        .font(.caption2.weight(.medium))
                }
            } else {
                Text("No activities yet today")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if let ts = entry.lastUpdateTimestamp {
                HStack(spacing: 4) {
                    Text(entry.isStationary ? "Updated \(formattedTimestamp(ts))" : "Moving · \(formattedTimestamp(ts))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            } else {
                Text("Waiting for data")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Home Screen — Small

    private var smallHomeView: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Top status row
            HStack(spacing: 4) {
                Circle()
                    .fill(entry.isStationary ? Color.green : Color.blue)
                    .frame(width: 7, height: 7)
                Text(entry.isStationary ? "At Place" : "Moving")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 2)
                if let ts = entry.lastUpdateTimestamp {
                    Text(formattedTimestamp(ts))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            // Hero Place / Activity
            HStack(alignment: .center, spacing: 6) {
                WidgetIconView(icon: entry.primaryIcon, size: 18, fallbackColor: entry.primaryAccentColor)
                    .frame(width: 26, height: 26)
                    .background(entry.primaryAccentColor.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 7))

                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.primaryTitle)
                        .font(.subheadline.weight(.bold))
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                    if !entry.isStationary, let lastPlace = entry.currentPlaceName {
                        Text("Last: \(lastPlace)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 2)

            // Bottom Top Activities / Steps
            if !entry.todayTopActivities.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(entry.todayTopActivities.prefix(2)) { act in
                        let tint = Color(widgetHex: act.colorHex) ?? .blue
                        HStack(spacing: 5) {
                            WidgetIconView(icon: act.icon, size: 11, fallbackColor: tint)
                                .frame(width: 14)
                            Text(act.name)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            Text(formatShortDistance(act.meters))
                                .font(.caption2.weight(.semibold))
                                .monospacedDigit()
                        }
                    }
                }
            } else if entry.todaySteps > 0 {
                HStack(spacing: 4) {
                    Image(systemName: "figure.walk")
                        .font(.caption2)
                        .foregroundColor(.green)
                    Text("\(entry.todaySteps.formatted()) steps")
                        .font(.caption2.weight(.semibold))
                }
            } else {
                Text("No activities yet today")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    // MARK: Home Screen — Medium

    private var mediumHomeView: some View {
        HStack(spacing: 12) {
            // Left Column: Place & Status
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(entry.isStationary ? Color.green : Color.blue)
                        .frame(width: 7, height: 7)
                    Text(entry.isStationary ? "At Place" : "Moving")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 2)
                    if let ts = entry.lastUpdateTimestamp {
                        Text(formattedTimestamp(ts))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                HStack(alignment: .top, spacing: 8) {
                    WidgetIconView(icon: entry.primaryIcon, size: 20, fallbackColor: entry.primaryAccentColor)
                        .frame(width: 32, height: 32)
                        .background(entry.primaryAccentColor.opacity(0.15))
                        .clipShape(RoundedRectangle(cornerRadius: 8))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.primaryTitle)
                            .font(.headline)
                            .lineLimit(2)
                            .minimumScaleFactor(0.85)
                        if !entry.isStationary, let lastPlace = entry.currentPlaceName {
                            Text("Last: \(lastPlace)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } else if entry.isStationary, let arrived = entry.snapshot?.currentPlaceArrivedAt,
                                  Calendar.autoupdatingCurrent.isDate(arrived, inSameDayAs: entry.date) {
                            Text("Since \(timeOnlyFormatter.string(from: arrived))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }

                Spacer(minLength: 2)

                // Daily totals strip
                HStack(spacing: 8) {
                    if entry.todaySteps > 0 {
                        HStack(spacing: 3) {
                            Image(systemName: "shoeprints.fill")
                                .font(.system(size: 10))
                                .foregroundColor(.orange)
                            Text(entry.todaySteps.formatted())
                                .font(.caption2.weight(.semibold))
                                .monospacedDigit()
                        }
                    }
                    if entry.todayDistanceMeters > 0 {
                        HStack(spacing: 3) {
                            Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                                .font(.system(size: 10))
                                .foregroundColor(.blue)
                            Text(formatShortDistance(entry.todayDistanceMeters))
                                .font(.caption2.weight(.semibold))
                                .monospacedDigit()
                        }
                    }
                    if entry.todaySteps == 0 && entry.todayDistanceMeters == 0 {
                        Text("Ready to track")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)

            Divider()

            // Right Column: Top Activities Today
            VStack(alignment: .leading, spacing: 6) {
                Text("TOP ACTIVITIES")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)

                if entry.todayTopActivities.isEmpty {
                    Spacer()
                    Text("No activities yet today")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                } else {
                    let maxMeters = max(entry.todayTopActivities.first?.meters ?? 1, 1)
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(entry.todayTopActivities.prefix(3)) { act in
                            let tint = Color(widgetHex: act.colorHex) ?? .blue
                            let fraction = max(0.08, min(1.0, Double(act.meters) / Double(maxMeters)))
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    WidgetIconView(icon: act.icon, size: 11, fallbackColor: tint)
                                        .frame(width: 14)
                                    Text(act.name)
                                        .font(.caption2.weight(.medium))
                                        .lineLimit(1)
                                    Spacer(minLength: 2)
                                    Text(formatShortDistance(act.meters))
                                        .font(.caption2.weight(.semibold))
                                        .monospacedDigit()
                                }
                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule()
                                            .fill(tint.opacity(0.18))
                                        Capsule()
                                            .fill(tint)
                                            .frame(width: geo.size.width * fraction)
                                    }
                                }
                                .frame(height: 4)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }

    // MARK: Formatting Helpers

    private func formattedTimestamp(_ timestamp: Date) -> String {
        if Calendar.autoupdatingCurrent.isDate(timestamp, inSameDayAs: entry.date) {
            return timeOnlyFormatter.string(from: timestamp)
        } else {
            return dateAndTimeFormatter.string(from: timestamp)
        }
    }

    private func formatShortDistance(_ meters: Int) -> String {
        if meters < 1000 {
            return "\(meters) m"
        } else if meters < 100_000 {
            return String(format: "%.1f km", Double(meters) / 1000.0)
        } else {
            return "\(meters / 1000) km"
        }
    }

    private func formatCompactDistance(_ meters: Int) -> String {
        if meters < 1000 {
            return "\(meters)m"
        } else {
            return String(format: "%.1fk", Double(meters) / 1000.0)
        }
    }

    private func formatCompactNumber(_ count: Int) -> String {
        if count >= 1000 {
            return String(format: "%.1fk", Double(count) / 1000.0)
        }
        return "\(count)"
    }
}

// MARK: - Widget Icon & Color Helpers

private struct WidgetIconView: View {
    let icon: String
    let size: CGFloat
    let fallbackColor: Color

    var body: some View {
        if Self.isEmoji(icon) {
            Text(icon)
                .font(.system(size: size))
        } else {
            Image(systemName: icon)
                .font(.system(size: size, weight: .semibold))
                .foregroundColor(fallbackColor)
        }
    }

    static func isEmoji(_ string: String) -> Bool {
        guard !string.isEmpty else { return false }
        let scalars = string.unicodeScalars
        let hasEmojiScalar = scalars.contains { scalar in
            (scalar.properties.isEmojiPresentation || scalar.properties.isEmoji) && !scalar.isASCII
        }
        return hasEmojiScalar
    }
}

private extension Color {
    init?(widgetHex: String) {
        var cleaned = widgetHex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        guard cleaned.count == 6, let rgb = UInt64(cleaned, radix: 16) else { return nil }
        let r = Double((rgb & 0xFF0000) >> 16) / 255.0
        let g = Double((rgb & 0x00FF00) >> 8) / 255.0
        let b = Double(rgb & 0x0000FF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}

// MARK: - Widget Configuration

struct Lockscreen_Widgets: Widget {
    let kind: String = "Lockscreen_Widgets"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: Provider()) { entry in
            Lockscreen_WidgetsEntryView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Life2Gpx Status")
        .description("Shows your current place, tracking state, steps, and top activities today.")
        .supportedFamilies([
            .accessoryRectangular,
            .accessoryCircular,
            .accessoryInline,
            .systemSmall,
            .systemMedium
        ])
    }
}

private let timeOnlyFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateStyle = .none
    formatter.timeStyle = .short
    return formatter
}()

private let dateAndTimeFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateStyle = .short
    formatter.timeStyle = .short
    return formatter
}()

#Preview("Lock Screen Rectangular", as: .accessoryRectangular) {
    Lockscreen_Widgets()
} timeline: {
    Provider.sampleEntry()
}

#Preview("Home Screen Medium", as: .systemMedium) {
    Lockscreen_Widgets()
} timeline: {
    Provider.sampleEntry()
}
