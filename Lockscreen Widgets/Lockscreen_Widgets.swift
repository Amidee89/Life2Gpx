//
//  Lockscreen_Widgets.swift
//  Lockscreen Widgets
//
//  Created by Marco Carandente on 8.5.2024.
//

import WidgetKit
import SwiftUI

struct Provider: TimelineProvider {
    let userDefaults = UserDefaults(suiteName: "group.DeltaCygniLabs.Life2Gpx")

    func placeholder(in context: Context) -> SimpleEntry {
        SimpleEntry(date: Date(), lastUpdateTimestamp: Date(), lastUpdateType: "Stationary")
    }
    
    func getSnapshot(in context: Context, completion: @escaping (SimpleEntry) -> Void) {
        if context.isPreview {
            completion(placeholder(in: context))
            return
        }
        let entry = SimpleEntry(
            date: Date(),
            lastUpdateTimestamp: userDefaults?.object(forKey: "lastUpdateTimestamp") as? Date,
            lastUpdateType: userDefaults?.string(forKey: "lastUpdateType")
        )
        completion(entry)
    }
    
    func getTimeline(in context: Context, completion: @escaping (Timeline<SimpleEntry>) -> Void) {
        let currentDate = Date()
        let refreshDate = Calendar.autoupdatingCurrent.date(byAdding: .minute, value: 15, to: currentDate) ?? currentDate.addingTimeInterval(900)
        let entry = SimpleEntry(
            date: currentDate,
            lastUpdateTimestamp: userDefaults?.object(forKey: "lastUpdateTimestamp") as? Date,
            lastUpdateType: userDefaults?.string(forKey: "lastUpdateType")
        )

        let timeline = Timeline(entries: [entry], policy: .after(refreshDate))
        completion(timeline)
    }
}

struct SimpleEntry: TimelineEntry {
    let date: Date
    let lastUpdateTimestamp: Date?
    let lastUpdateType: String?
}

struct Lockscreen_WidgetsEntryView : View {
    @Environment(\.widgetFamily) var widgetFamily
    var entry: Provider.Entry
    
    var body: some View {
        switch widgetFamily
        {
        case .accessoryRectangular:
            VStack {
               if let timestamp = entry.lastUpdateTimestamp {
                   if let lastUpdateType = entry.lastUpdateType{
                       Text("\(lastUpdateType)")
                           .font(.caption)
                   }
                   Text(formattedTimestamp(timestamp))
                       .font(.caption)
               } else {
                   Text("Last update not available")
               }
           }
        default:
            Text("Not implemented")
        }
    }

    private func formattedTimestamp(_ timestamp: Date) -> String {
        if Calendar.autoupdatingCurrent.isDateInToday(timestamp) {
            return timeOnlyFormatter.string(from: timestamp)
        } else {
            return dateAndTimeFormatter.string(from: timestamp)
        }
    }
}
struct Lockscreen_Widgets: Widget {
    let kind: String = "Lockscreen_Widgets"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: Provider()) { entry in
            Lockscreen_WidgetsEntryView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Life2Gpx Status")
        .description("Shows your latest tracking state and last recorded update time.")
        .supportedFamilies([.accessoryRectangular])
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

#Preview(as: .accessoryRectangular) {
    Lockscreen_Widgets()
} timeline: {
    SimpleEntry(date: .now, lastUpdateTimestamp: .now, lastUpdateType: "Cycling")
}
