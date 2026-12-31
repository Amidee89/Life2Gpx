//
//  TimelineGroupBuilder.swift
//  Life2Gpx
//
//  Builds the flat display list for TimelineDayView, combining persistent
//  GPX-saved groups (<GroupId> / <GroupName>) with optional automatic
//  duration-based grouping.
//

import Foundation
import SwiftUI
import CoreLocation
import CoreGPX

struct TimelineGroupBuilder {
    /// Produces the ordered `[TimelineDisplayItem]` for a day's timeline objects.
    ///
    /// Rules:
    /// 1. Contiguous items sharing the same non-empty `groupId` (saved in GPX) always form
    ///    a persistent saved group whenever the run has >= 2 items — even when `groupingMinutes == 0`.
    /// 2. When `groupingMinutes > 0`, ungrouped items with `durationInMinutes < groupingMinutes`
    ///    between saved groups are collapsed into automatic groups (when >= 2 consecutive items qualify).
    /// 3. Expansion state is keyed by stable group IDs so timeline refreshes preserve open groups.
    static func buildDisplayItems(
        from objects: [TimelineObject],
        groupingMinutes: Double,
        expandedGroupKeys: Set<String>
    ) -> [TimelineDisplayItem] {
        guard !objects.isEmpty else { return [] }

        var result: [TimelineDisplayItem] = []
        var pendingAuto: [TimelineObject] = []
        var savedRunCounts: [String: Int] = [:]

        func flushAutoGroup() {
            guard !pendingAuto.isEmpty else { return }
            if pendingAuto.count == 1 {
                result.append(.single(pendingAuto[0]))
            } else {
                let stableKey = "auto-\(pendingAuto[0].stableId)"
                let isExpanded = expandedGroupKeys.contains(stableKey)
                result.append(
                    .groupHeader(
                        id: stableKey,
                        uuid: pendingAuto[0].id,
                        source: .automatic,
                        items: pendingAuto,
                        isExpanded: isExpanded
                    )
                )
                if isExpanded {
                    for child in pendingAuto {
                        result.append(.groupChild(child))
                    }
                }
            }
            pendingAuto = []
        }

        var index = 0
        while index < objects.count {
            let item = objects[index]
            let trimmedGroupId = item.groupId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            if !trimmedGroupId.isEmpty {
                // Collect maximal contiguous run with this exact saved groupId
                var runEnd = index + 1
                while runEnd < objects.count {
                    let nextId = objects[runEnd].groupId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if nextId == trimmedGroupId {
                        runEnd += 1
                    } else {
                        break
                    }
                }
                let run = Array(objects[index..<runEnd])
                index = runEnd

                if run.count >= 2 {
                    flushAutoGroup()
                    let runOccurrence = savedRunCounts[trimmedGroupId, default: 0]
                    savedRunCounts[trimmedGroupId] = runOccurrence + 1

                    let resolvedName = run.compactMap { obj -> String? in
                        let n = obj.groupName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        return n.isEmpty ? nil : n
                    }.first

                    let resolvedIcon = run.compactMap { obj -> String? in
                        let ic = obj.groupIcon?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        return ic.isEmpty ? nil : ic
                    }.first

                    let stableKey = runOccurrence == 0
                        ? "saved-\(trimmedGroupId)"
                        : "saved-\(trimmedGroupId)-\(runOccurrence)"
                    let isExpanded = expandedGroupKeys.contains(stableKey)

                    result.append(
                        .groupHeader(
                            id: stableKey,
                            uuid: run[0].id,
                            source: .saved(groupId: trimmedGroupId, name: resolvedName, icon: resolvedIcon),
                            items: run,
                            isExpanded: isExpanded
                        )
                    )
                    if isExpanded {
                        for child in run {
                            result.append(.groupChild(child))
                        }
                    }
                    continue
                } else {
                    // Orphan 1-item saved group: behave as a normal ungrouped item
                    let orphan = run[0]
                    if groupingMinutes > 0 && orphan.durationInMinutes < groupingMinutes {
                        pendingAuto.append(orphan)
                    } else {
                        flushAutoGroup()
                        result.append(.single(orphan))
                    }
                    continue
                }
            }

            index += 1
            if groupingMinutes > 0 && item.durationInMinutes < groupingMinutes {
                pendingAuto.append(item)
            } else {
                flushAutoGroup()
                result.append(.single(item))
            }
        }

        flushAutoGroup()
        return result
    }

    static func summaryDescription(for items: [TimelineObject]) -> String {
        let tracks = items.filter { $0.type == .track }.count
        let stops = items.filter { $0.type == .waypoint }.count
        var parts: [String] = []
        if tracks > 0 {
            parts.append("\(tracks) track\(tracks == 1 ? "" : "s")")
        }
        if stops > 0 {
            parts.append("\(stops) stop\(stops == 1 ? "" : "s")")
        }
        return parts.joined(separator: " and ")
    }

    /// Generates a short, human-friendly default group name based on dominant place or activities.
    static func suggestedGroupName(for items: [TimelineObject]) -> String {
        let namedPlaces = items.compactMap { item -> String? in
            guard item.type == .waypoint, !item.isUnknownPlace else { return nil }
            let n = item.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return n.isEmpty ? nil : n
        }
        if let firstPlace = namedPlaces.first {
            let uniquePlaces = Set(namedPlaces)
            if uniquePlaces.count == 1 {
                return firstPlace
            }
            return "\(firstPlace) & nearby"
        }
        return summaryDescription(for: items)
    }
}

// MARK: - Group Editor Sheet (Name + Icon)

struct GroupEditorContext: Identifiable {
    let id = UUID()
    let existingGroupId: String?
    let items: [TimelineObject]
    let fileDate: Date
    let initialName: String
    let initialIcon: String
}

struct EditGroupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.duoDismiss) private var duoDismiss

    let context: GroupEditorContext
    let onSave: (_ name: String?, _ icon: String?) -> Void

    @State private var name: String
    @State private var selectedIcon: String
    @State private var showingIconPicker = false

    init(context: GroupEditorContext, onSave: @escaping (_ name: String?, _ icon: String?) -> Void) {
        self.context = context
        self.onSave = onSave
        _name = State(initialValue: context.initialName)
        _selectedIcon = State(initialValue: context.initialIcon)
    }

    private func dismissView() {
        if let duoDismiss {
            duoDismiss()
        } else {
            dismiss()
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Group Details") {
                    TextField("Group name (optional)", text: $name)

                    HStack(spacing: 12) {
                        PlaceIconView(
                            icon: selectedIcon.isEmpty ? "rectangle.stack.fill" : selectedIcon,
                            font: .title2,
                            fallbackColor: .indigo
                        )
                        .frame(width: 32, height: 32)
                        .background(Color.indigo.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 8))

                        Button(selectedIcon.isEmpty ? "Choose Icon" : "Change Icon") {
                            showingIconPicker = true
                        }
                        .buttonStyle(.borderless)

                        Spacer()

                        if !selectedIcon.isEmpty {
                            Button("Clear") {
                                selectedIcon = ""
                            }
                            .font(.subheadline)
                            .foregroundColor(.red)
                            .buttonStyle(.borderless)
                        }
                    }
                }

                if !context.items.isEmpty {
                    Section {
                        LabeledContent("Items", value: "\(context.items.count)")
                        LabeledContent("Contents", value: TimelineGroupBuilder.summaryDescription(for: context.items))
                    } footer: {
                        Text("Group metadata (name and icon) is stored at the GPX root level so grouped items stay collapsed even when auto-grouping is off.")
                    }
                }
            }
            .navigationTitle(context.existingGroupId == nil ? "Save Group" : "Edit Group")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismissView() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        let trimmedIcon = selectedIcon.trimmingCharacters(in: .whitespacesAndNewlines)
                        onSave(
                            trimmedName.isEmpty ? nil : trimmedName,
                            trimmedIcon.isEmpty ? nil : trimmedIcon
                        )
                        dismissView()
                    }
                    .bold()
                }
            }
            .duoSheet(isPresented: $showingIconPicker, style: .rightPane) {
                IconPickerView(selectedIcon: $selectedIcon)
            }
        }
    }
}

// MARK: - New Visit / Track Draft Builders (Edit Mode Creation)

enum TimelineDraftBuilder {
    static func defaultCoordinate(
        from timelineObjects: [TimelineObject],
        fallbackLocation: CLLocationCoordinate2D?
    ) -> CLLocationCoordinate2D {
        if let lastCoord = timelineObjects.last?.identifiableCoordinates.last?.coordinates.last,
           lastCoord.latitude.isFinite, lastCoord.longitude.isFinite {
            return lastCoord
        }
        if let fallbackLocation,
           fallbackLocation.latitude.isFinite, fallbackLocation.longitude.isFinite {
            return fallbackLocation
        }
        return CLLocationCoordinate2D(latitude: 37.7749, longitude: -122.4194)
    }

    static func defaultTimestamp(
        for selectedDate: Date,
        timelineObjects: [TimelineObject],
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> Date {
        if calendar.isDate(selectedDate, inSameDayAs: now) {
            return now
        }
        let dayStart = calendar.startOfDay(for: selectedDate)
        let dayEnd = calendar.date(byAdding: DateComponents(day: 1, second: -60), to: dayStart) ?? selectedDate

        if let lastStart = timelineObjects.compactMap(\.startDate).max() {
            let candidate = lastStart.addingTimeInterval(600)
            return min(max(candidate, dayStart), dayEnd)
        }
        return calendar.date(byAdding: .hour, value: 12, to: dayStart) ?? selectedDate
    }

    static func makeDraftVisit(
        forDate selectedDate: Date,
        timelineObjects: [TimelineObject],
        fallbackLocation: CLLocationCoordinate2D?,
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> TimelineObject {
        let coord = defaultCoordinate(from: timelineObjects, fallbackLocation: fallbackLocation)
        let timestamp = defaultTimestamp(for: selectedDate, timelineObjects: timelineObjects, now: now, calendar: calendar)
        let tz = TimeZoneResolver.shared.resolve(latitude: coord.latitude, longitude: coord.longitude) ?? calendar.timeZone

        let waypoint = GPXWaypoint(latitude: coord.latitude, longitude: coord.longitude)
        waypoint.time = timestamp
        GPXUtils.updateExtension(for: waypoint, with: [
            GPXExtensionKey.timezoneOffset.rawValue: String(tz.secondsFromGMT(for: timestamp))
        ])

        return TimelineObject(
            type: .waypoint,
            startDate: timestamp,
            endDate: timestamp,
            name: nil,
            coordinates: [IdentifiableCoordinates(coordinates: [coord])],
            points: [waypoint]
        )
    }

    static func makeDraftTrack(
        forDate selectedDate: Date,
        timelineObjects: [TimelineObject],
        fallbackLocation: CLLocationCoordinate2D?,
        defaultTrackType: String = "walking",
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> TimelineObject {
        let startCoord = defaultCoordinate(from: timelineObjects, fallbackLocation: fallbackLocation)
        let endCoord = CLLocationCoordinate2D(
            latitude: min(89.9, startCoord.latitude + 0.0004), // ~44 m north so initial polyline is visible & tappable
            longitude: startCoord.longitude
        )
        let startTime = defaultTimestamp(for: selectedDate, timelineObjects: timelineObjects, now: now, calendar: calendar)
        let dayEnd = calendar.date(byAdding: DateComponents(day: 1, second: -10), to: calendar.startOfDay(for: selectedDate)) ?? startTime.addingTimeInterval(300)
        let endTime = min(startTime.addingTimeInterval(300), max(startTime.addingTimeInterval(60), dayEnd))
        let tz = TimeZoneResolver.shared.resolve(latitude: startCoord.latitude, longitude: startCoord.longitude) ?? calendar.timeZone
        let tzOffsetStr = String(tz.secondsFromGMT(for: startTime))

        let p1 = GPXTrackPoint(latitude: startCoord.latitude, longitude: startCoord.longitude)
        p1.time = startTime
        GPXUtils.updateExtension(for: p1, with: [GPXExtensionKey.timezoneOffset.rawValue: tzOffsetStr])

        let p2 = GPXTrackPoint(latitude: endCoord.latitude, longitude: endCoord.longitude)
        p2.time = endTime
        GPXUtils.updateExtension(for: p2, with: [GPXExtensionKey.timezoneOffset.rawValue: tzOffsetStr])

        let segment = GPXTrackSegment()
        segment.add(trackpoints: [p1, p2])

        let track = GPXTrack()
        track.type = defaultTrackType
        track.add(trackSegment: segment)

        return TimelineObject(
            type: .track,
            startDate: startTime,
            endDate: endTime,
            trackType: defaultTrackType,
            duration: calculateDuration(from: startTime, to: endTime),
            meters: Int(calculateDistance(from: p1, to: p2)),
            numberOfPoints: 2,
            coordinates: [IdentifiableCoordinates(coordinates: [startCoord, endCoord])],
            points: [p1, p2],
            track: track
        )
    }
}
