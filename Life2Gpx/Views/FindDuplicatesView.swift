//
//  FindDuplicatesView.swift
//  Life2Gpx
//
//  Created by Marco Carandente on 18.11.2024.
//

import SwiftUI
import MapKit
import CoreLocation

struct FindDuplicatesView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.duoLayoutMetrics) private var duoMetrics
    @Environment(\.duoDismiss) private var duoDismiss

    var isPresentedAsSheet: Bool = false
    var onDidModifyPlaces: (() -> Void)? = nil

    @State private var allConflicts: [PlaceConflict] = []
    @State private var selectedCategory: PlaceConflictCategory = .all
    @State private var showIgnored: Bool = false
    @State private var includeInactiveOverlaps: Bool = false
    @State private var selectedConflictId: String?
    @State private var cameraPosition: MapCameraPosition = .automatic
    @State private var isScanning: Bool = false

    // Action sheets & alerts
    @State private var mergeTargetConflict: PlaceConflict?
    @State private var editingPlace: Place?
    @State private var placeToDelete: Place?
    @State private var showDeleteConfirmation: Bool = false
    @State private var errorMessage: String = ""
    @State private var showError: Bool = false

    // MARK: - Derived Collections

    private var visibleByIgnoreFilter: [PlaceConflict] {
        showIgnored ? allConflicts : allConflicts.filter { !$0.isIgnored }
    }

    private var ignoredCount: Int {
        allConflicts.filter(\.isIgnored).count
    }

    private var duplicatesCount: Int {
        visibleByIgnoreFilter.filter(\.isDuplicate).count
    }

    private var overlapsCount: Int {
        visibleByIgnoreFilter.filter(\.isOverlap).count
    }

    private var displayedConflicts: [PlaceConflict] {
        visibleByIgnoreFilter.filter { $0.matches(category: selectedCategory) }
    }

    private var selectedConflict: PlaceConflict? {
        if let id = selectedConflictId,
           let match = displayedConflicts.first(where: { $0.id == id }) {
            return match
        }
        return displayedConflicts.first
    }

    // MARK: - Body

    private func dismissView() {
        if let duoDismiss {
            duoDismiss()
        } else {
            dismiss()
        }
    }

    var body: some View {
        ZStack {
            if duoMetrics.isSideBySide {
                DuoMapSplitView(mapIgnoresTopSafeArea: true) {
                    if let conflict = selectedConflict {
                        conflictMapPreview(for: conflict, fillHeight: true)
                    } else {
                        ZStack {
                            Color(.systemGroupedBackground)
                                .ignoresSafeArea()
                            VStack(spacing: 12) {
                                Image(systemName: isScanning ? "map" : "checkmark.seal.fill")
                                    .font(.system(size: 48))
                                    .foregroundColor(isScanning ? .secondary : .green)
                                Text(isScanning ? "Scanning places…" : "No Map Conflicts")
                                    .font(.headline)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                } content: {
                    NavigationStack {
                        VStack(spacing: 0) {
                            filterHeader

                            if isScanning && allConflicts.isEmpty {
                                Spacer()
                                ProgressView("Scanning places…")
                                Spacer()
                            } else if displayedConflicts.isEmpty {
                                emptyStateView
                            } else {
                                if let conflict = selectedConflict {
                                    selectedConflictActionBar(for: conflict)
                                    Divider()
                                }

                                conflictsList
                            }
                        }
                        .navigationTitle("Duplicates & Overlaps")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            findDuplicatesToolbarContent(showLeadingDismiss: true)
                        }
                    }
                }
            } else {
                VStack(spacing: 0) {
                    filterHeader

                    if isScanning && allConflicts.isEmpty {
                        Spacer()
                        ProgressView("Scanning places…")
                        Spacer()
                    } else if displayedConflicts.isEmpty {
                        emptyStateView
                    } else {
                        if let conflict = selectedConflict {
                            conflictMapPreview(for: conflict, fillHeight: false)
                            selectedConflictActionBar(for: conflict)
                            Divider()
                        }

                        conflictsList
                    }
                }
                .navigationTitle("Duplicates & Overlaps")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    findDuplicatesToolbarContent(showLeadingDismiss: isPresentedAsSheet)
                }
            }
        }
        .onAppear {
            scanConflicts()
        }
        .onChange(of: includeInactiveOverlaps) { _, _ in
            scanConflicts()
        }
        .onChange(of: selectedCategory) { _, _ in
            syncSelectionAndCamera()
        }
        .onChange(of: showIgnored) { _, _ in
            syncSelectionAndCamera()
        }
        .duoSheet(item: $mergeTargetConflict, style: .rightPane) { conflict in
            MergePlacesSheet(conflict: conflict) { primary, secondary, strategy in
                performMerge(primary: primary, secondary: secondary, strategy: strategy)
            }
        }
        .duoSheet(item: $editingPlace, style: .fullDuoSplit) { place in
            EditPlaceView(place: place)
                .onDisappear {
                    scanConflicts()
                    onDidModifyPlaces?()
                }
        }
        .alert("Delete Place?", isPresented: $showDeleteConfirmation) {
            Button("Delete", role: .destructive) {
                if let place = placeToDelete {
                    performDelete(place)
                }
                placeToDelete = nil
            }
            Button("Cancel", role: .cancel) {
                placeToDelete = nil
            }
        } message: {
            if let place = placeToDelete {
                Text("Are you sure you want to delete \"\(place.name)\"? Existing GPX files referencing this place won't be modified.")
            }
        }
        .alert("Action Failed", isPresented: $showError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    @ToolbarContentBuilder
    private func findDuplicatesToolbarContent(showLeadingDismiss: Bool) -> some ToolbarContent {
        if showLeadingDismiss {
            ToolbarItem(placement: .navigationBarLeading) {
                if isPresentedAsSheet {
                    Button("Done") {
                        dismissView()
                    }
                } else {
                    Button(action: {
                        dismissView()
                    }) {
                        Image(systemName: "chevron.backward")
                    }
                    .accessibilityLabel("Back")
                }
            }
        }

        ToolbarItem(placement: .navigationBarTrailing) {
            Menu {
                Toggle("Show Ignored (\(ignoredCount))", isOn: $showIgnored)
                Toggle("Include Inactive Overlaps", isOn: $includeInactiveOverlaps)
                Divider()
                Button {
                    scanConflicts()
                } label: {
                    Label("Rescan", systemImage: "arrow.clockwise")
                }
                if ignoredCount > 0 {
                    Button(role: .destructive) {
                        PlaceManager.shared.clearIgnoredConflictPairs()
                        scanConflicts()
                        onDidModifyPlaces?()
                    } label: {
                        Label("Reset Ignored Pairs", systemImage: "eye")
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
        }
    }

    // MARK: - Filter Header

    private var filterHeader: some View {
        VStack(spacing: 6) {
            Picker("Filter", selection: $selectedCategory) {
                Text("All (\(visibleByIgnoreFilter.count))").tag(PlaceConflictCategory.all)
                Text("Duplicates (\(duplicatesCount))").tag(PlaceConflictCategory.duplicates)
                Text("Overlaps (\(overlapsCount))").tag(PlaceConflictCategory.overlaps)
            }
            .pickerStyle(.segmented)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemBackground).opacity(0.6))
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 44))
                .foregroundColor(.green)
            Text(emptyTitle)
                .font(.headline)
            Text(emptySubtitle)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            if ignoredCount > 0 && !showIgnored {
                Button("Show \(ignoredCount) Ignored \(ignoredCount == 1 ? "Pair" : "Pairs")") {
                    showIgnored = true
                }
                .buttonStyle(.bordered)
                .padding(.top, 4)
            }
            Spacer()
        }
    }

    private var emptyTitle: String {
        switch selectedCategory {
        case .all: return "No Duplicates or Overlaps"
        case .duplicates: return "No Duplicate Places Found"
        case .overlaps: return "No Radius or Polygon Overlaps"
        }
    }

    private var emptySubtitle: String {
        switch selectedCategory {
        case .all:
            return "Your Places library has no conflicting IDs, nearby duplicates, or overlapping areas."
        case .duplicates:
            return "No places share IDs, provider IDs, or matching nearby names."
        case .overlaps:
            return "No active places have overlapping circles or polygons."
        }
    }

    // MARK: - Map Preview

    @ViewBuilder
    private func conflictMapPreview(for conflict: PlaceConflict, fillHeight: Bool) -> some View {
        let coordA = CoordinateConverter.forMapDisplay(conflict.placeA.coordinate)
        let coordB = CoordinateConverter.forMapDisplay(conflict.placeB.coordinate)
        let polyA = PlaceConflictDetector.validPolygon(for: conflict.placeA)?.map {
            CoordinateConverter.forMapDisplay(CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon))
        }
        let polyB = PlaceConflictDetector.validPolygon(for: conflict.placeB)?.map {
            CoordinateConverter.forMapDisplay(CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon))
        }

        Map(position: $cameraPosition, interactionModes: [.pan, .zoom]) {
            // Place A shape
            if let polyA {
                MapPolygon(coordinates: polyA)
                    .stroke(Color.blue, lineWidth: 2)
                    .foregroundStyle(Color.blue.opacity(0.22))
            } else {
                MapCircle(center: coordA, radius: conflict.placeA.radius)
                    .stroke(Color.blue, lineWidth: 2)
                    .foregroundStyle(Color.blue.opacity(0.22))
            }

            // Place B shape
            if let polyB {
                MapPolygon(coordinates: polyB)
                    .stroke(Color.green, lineWidth: 2)
                    .foregroundStyle(Color.green.opacity(0.22))
            } else {
                MapCircle(center: coordB, radius: conflict.placeB.radius)
                    .stroke(Color.green, lineWidth: 2)
                    .foregroundStyle(Color.green.opacity(0.22))
            }

            // Place A marker
            Annotation(conflict.placeA.name, coordinate: coordA) {
                conflictPin(letter: "A", color: .blue)
            }

            // Place B marker
            Annotation(conflict.placeB.name, coordinate: coordB) {
                conflictPin(letter: "B", color: .green)
            }
        }
        .mapStyle(.standard)
        .mapControls {
            MapScaleView()
        }
        .frame(height: fillHeight ? nil : 220)
        .frame(maxHeight: fillHeight ? .infinity : nil)
        .overlay(alignment: .topTrailing) {
            Text(formattedDistance(conflict.distanceMeters) + " apart")
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.ultraThinMaterial)
                .clipShape(Capsule())
                .padding(.top, fillHeight ? max(8, duoMetrics.safeAreaInsets.top + 8) : 8)
                .padding(.trailing, 8)
        }
    }

    private func conflictPin(letter: String, color: Color) -> some View {
        ZStack {
            Circle()
                .fill(color)
                .frame(width: 22, height: 22)
                .overlay(Circle().stroke(Color.white, lineWidth: 2))
                .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
            Text(letter)
                .font(.caption2.bold())
                .foregroundColor(.white)
        }
    }

    // MARK: - Selected Conflict Action Bar

    private func selectedConflictActionBar(for conflict: PlaceConflict) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            // Place A & B legend rows
            VStack(alignment: .leading, spacing: 4) {
                placeSummaryLine(letter: "A", color: .blue, place: conflict.placeA)
                placeSummaryLine(letter: "B", color: .green, place: conflict.placeB)
            }

            // Reason badges
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(conflict.reasons, id: \.self) { reason in
                        reasonBadge(reason)
                    }
                    if conflict.isIgnored {
                        Text("Ignored")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.secondary.opacity(0.2))
                            .foregroundColor(.secondary)
                            .clipShape(Capsule())
                    }
                }
            }

            // Action controls
            HStack(spacing: 8) {
                Button {
                    mergeTargetConflict = conflict
                } label: {
                    Label("Merge", systemImage: "arrow.triangle.merge")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Menu {
                    Button {
                        editingPlace = conflict.placeA
                    } label: {
                        Label("Edit A: \(conflict.placeA.name)", systemImage: "pencil")
                    }
                    Button {
                        editingPlace = conflict.placeB
                    } label: {
                        Label("Edit B: \(conflict.placeB.name)", systemImage: "pencil")
                    }
                } label: {
                    Label("Edit", systemImage: "pencil")
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    toggleIgnore(conflict)
                } label: {
                    Label(conflict.isIgnored ? "Unignore" : "Ignore", systemImage: conflict.isIgnored ? "eye" : "eye.slash")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Menu {
                    Button(role: .destructive) {
                        placeToDelete = conflict.placeA
                        showDeleteConfirmation = true
                    } label: {
                        Label("Delete A: \(conflict.placeA.name)", systemImage: "trash")
                    }
                    Button(role: .destructive) {
                        placeToDelete = conflict.placeB
                        showDeleteConfirmation = true
                    } label: {
                        Label("Delete B: \(conflict.placeB.name)", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "trash")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .tint(.red)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(.systemBackground))
    }

    private func placeSummaryLine(letter: String, color: Color, place: Place) -> some View {
        HStack(spacing: 6) {
            Text(letter)
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(.white)
                .frame(width: 16, height: 16)
                .background(Circle().fill(color))

            Text(place.name)
                .font(.caption.weight(.semibold))
                .lineLimit(1)

            Spacer(minLength: 4)

            Text(areaDescription(for: place))
                .font(.caption2)
                .foregroundColor(.secondary)
        }
    }

    // MARK: - Conflict List

    private var conflictsList: some View {
        List {
            ForEach(displayedConflicts) { conflict in
                let isSelected = selectedConflict?.id == conflict.id
                Button {
                    selectedConflictId = conflict.id
                    updateCamera(for: conflict)
                } label: {
                    conflictRow(conflict, isSelected: isSelected)
                }
                .buttonStyle(.plain)
                .listRowBackground(isSelected ? Color.accentColor.opacity(0.10) : Color.clear)
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    Button {
                        toggleIgnore(conflict)
                    } label: {
                        Label(conflict.isIgnored ? "Unignore" : "Ignore", systemImage: conflict.isIgnored ? "eye" : "eye.slash")
                    }
                    .tint(conflict.isIgnored ? .blue : .gray)
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button {
                        mergeTargetConflict = conflict
                    } label: {
                        Label("Merge", systemImage: "arrow.triangle.merge")
                    }
                    .tint(.blue)
                }
            }
        }
        .listStyle(.plain)
    }

    private func conflictRow(_ conflict: PlaceConflict, isSelected: Bool) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Circle().fill(Color.blue).frame(width: 8, height: 8)
                    Text(conflict.placeA.name)
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    Text("(\(areaDescription(for: conflict.placeA)))")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                HStack(spacing: 5) {
                    Circle().fill(Color.green).frame(width: 8, height: 8)
                    Text(conflict.placeB.name)
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    Text("(\(areaDescription(for: conflict.placeB)))")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                HStack(spacing: 5) {
                    reasonBadge(conflict.primaryReason)
                    if conflict.reasons.count > 1 {
                        Text("+\(conflict.reasons.count - 1)")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.secondary)
                    }
                    if conflict.isIgnored {
                        Text("Ignored")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
                .padding(.top, 2)
            }

            Spacer(minLength: 4)

            VStack(alignment: .trailing, spacing: 4) {
                Text(formattedDistance(conflict.distanceMeters))
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundColor(.accentColor)
                }
            }
        }
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .opacity(conflict.isIgnored ? 0.65 : 1.0)
    }

    private func reasonBadge(_ reason: PlaceConflictReason) -> some View {
        let color: Color
        switch reason {
        case .duplicatePlaceId, .sharedProviderId:
            color = .red
        case .duplicateNameNearby, .similarNameNearby:
            color = .orange
        case .areaCollision:
            color = .purple
        }

        return Text(reason.shortBadgeText)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color.opacity(0.15))
            .foregroundColor(color)
            .clipShape(Capsule())
    }

    // MARK: - Actions & Scanning

    private func scanConflicts() {
        isScanning = true
        let includeInactive = includeInactiveOverlaps
        let results = PlaceManager.shared.findPlaceConflicts(
            includeIgnored: true,
            includeInactiveOverlaps: includeInactive
        )
        allConflicts = results
        isScanning = false
        syncSelectionAndCamera()
    }

    private func syncSelectionAndCamera() {
        if let current = selectedConflict {
            selectedConflictId = current.id
            updateCamera(for: current)
        } else {
            selectedConflictId = nil
        }
    }

    private func toggleIgnore(_ conflict: PlaceConflict) {
        if conflict.isIgnored {
            PlaceManager.shared.unignoreConflictPair(
                placeIdA: conflict.placeA.placeId,
                placeIdB: conflict.placeB.placeId
            )
        } else {
            PlaceManager.shared.ignoreConflictPair(
                placeIdA: conflict.placeA.placeId,
                placeIdB: conflict.placeB.placeId
            )
        }
        scanConflicts()
        onDidModifyPlaces?()
    }

    private func performMerge(primary: Place, secondary: Place, strategy: PlaceMergeGeometryStrategy) {
        do {
            try PlaceManager.shared.mergePlaces(
                primary: primary,
                secondary: secondary,
                geometryStrategy: strategy
            )
            NotificationCenter.default.post(name: .gpxDataDidChange, object: nil)
            mergeTargetConflict = nil
            scanConflicts()
            onDidModifyPlaces?()
        } catch {
            errorMessage = error.localizedDescription
            showError = true
        }
    }

    private func performDelete(_ place: Place) {
        do {
            try PlaceManager.shared.deletePlace(place)
            NotificationCenter.default.post(name: .gpxDataDidChange, object: nil)
            scanConflicts()
            onDidModifyPlaces?()
        } catch {
            errorMessage = error.localizedDescription
            showError = true
        }
    }

    // MARK: - Geometry & Formatting Helpers

    private func updateCamera(for conflict: PlaceConflict) {
        let region = regionFraming(conflict: conflict)
        withAnimation(.easeInOut(duration: 0.25)) {
            cameraPosition = .region(region)
        }
    }

    private func regionFraming(conflict: PlaceConflict) -> MKCoordinateRegion {
        var minLat = Double.greatestFiniteMagnitude
        var maxLat = -Double.greatestFiniteMagnitude
        var minLon = Double.greatestFiniteMagnitude
        var maxLon = -Double.greatestFiniteMagnitude

        func include(_ coord: CLLocationCoordinate2D) {
            minLat = min(minLat, coord.latitude)
            maxLat = max(maxLat, coord.latitude)
            minLon = min(minLon, coord.longitude)
            maxLon = max(maxLon, coord.longitude)
        }

        for place in [conflict.placeA, conflict.placeB] {
            let center = CoordinateConverter.forMapDisplay(place.coordinate)
            include(center)
            if let poly = PlaceConflictDetector.validPolygon(for: place) {
                for pt in poly {
                    include(CoordinateConverter.forMapDisplay(CLLocationCoordinate2D(latitude: pt.lat, longitude: pt.lon)))
                }
            } else {
                let rDegLat = max(place.radius, 10.0) / 111_320.0
                let cosLat = max(1e-6, abs(cos(center.latitude * .pi / 180.0)))
                let rDegLon = rDegLat / cosLat
                include(CLLocationCoordinate2D(latitude: center.latitude - rDegLat, longitude: center.longitude - rDegLon))
                include(CLLocationCoordinate2D(latitude: center.latitude + rDegLat, longitude: center.longitude + rDegLon))
            }
        }

        let centerLat = (minLat + maxLat) * 0.5
        let centerLon = (minLon + maxLon) * 0.5
        let minSpan = 0.0009 // ~100 m
        let latDelta = min(180.0, max((maxLat - minLat) * 1.45, minSpan))
        let lonDelta = min(360.0, max((maxLon - minLon) * 1.45, minSpan))

        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: centerLat, longitude: centerLon),
            span: MKCoordinateSpan(latitudeDelta: latDelta, longitudeDelta: lonDelta)
        )
    }

    private func areaDescription(for place: Place) -> String {
        if let poly = PlaceConflictDetector.validPolygon(for: place) {
            return "Polygon · \(poly.count) pts"
        }
        return "\(Int(round(place.radius))) m"
    }

    private func formattedDistance(_ meters: Double) -> String {
        if meters < 10 {
            return String(format: "%.1f m", meters)
        } else if meters < 1000 {
            return "\(Int(round(meters))) m"
        } else {
            return String(format: "%.2f km", meters / 1000.0)
        }
    }
}

// MARK: - Merge Places Sheet

private struct MergePlacesSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.duoDismiss) private var duoDismiss

    let conflict: PlaceConflict
    let onConfirmMerge: (_ primary: Place, _ secondary: Place, _ strategy: PlaceMergeGeometryStrategy) -> Void

    @State private var keepPlaceAAsPrimary: Bool = true
    @State private var geometryStrategy: PlaceMergeGeometryStrategy = .keepPrimary

    private var primary: Place { keepPlaceAAsPrimary ? conflict.placeA : conflict.placeB }
    private var secondary: Place { keepPlaceAAsPrimary ? conflict.placeB : conflict.placeA }
    private var primaryIsPolygon: Bool { PlaceConflictDetector.validPolygon(for: primary) != nil }

    private var previewMerged: Place {
        PlaceConflictDetector.mergedPlace(
            primary: primary,
            secondary: secondary,
            geometryStrategy: primaryIsPolygon ? .keepPrimary : geometryStrategy
        )
    }

    private var inheritedProviders: [String] {
        let primaryProviders = Set(PlaceConflictDetector.externalProviderIds(for: primary).map(\.provider))
        return PlaceConflictDetector.externalProviderIds(for: secondary)
            .map(\.provider)
            .filter { !primaryProviders.contains($0) }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Keep as Primary Place") {
                    placeChoiceRow(
                        letter: "A",
                        color: .blue,
                        place: conflict.placeA,
                        isSelected: keepPlaceAAsPrimary
                    ) {
                        keepPlaceAAsPrimary = true
                    }

                    placeChoiceRow(
                        letter: "B",
                        color: .green,
                        place: conflict.placeB,
                        isSelected: !keepPlaceAAsPrimary
                    ) {
                        keepPlaceAAsPrimary = false
                    }
                }

                if !primaryIsPolygon {
                    Section("Area Handling") {
                        Picker("Geometry", selection: $geometryStrategy) {
                            Text("Keep \(Int(round(primary.radius))) m radius").tag(PlaceMergeGeometryStrategy.keepPrimary)
                            Text("Expand to \(Int(round(PlaceConflictDetector.mergedPlace(primary: primary, secondary: secondary, geometryStrategy: .expandToCoverBoth).radius))) m to cover both")
                                .tag(PlaceMergeGeometryStrategy.expandToCoverBoth)
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    }
                }

                Section("What Will Happen") {
                    LabeledContent("Kept Name", value: previewMerged.name)
                    LabeledContent("Absorbed Place", value: secondary.name)
                    LabeledContent("Preserved Previous IDs", value: "\((previewMerged.previousIds ?? []).compactMap { $0 }.count)")
                    if !inheritedProviders.isEmpty {
                        LabeledContent("Copied Provider IDs", value: inheritedProviders.joined(separator: ", "))
                    }
                    if (primary.streetAddress?.isEmpty ?? true), let addr = secondary.streetAddress, !addr.isEmpty {
                        LabeledContent("Copied Address", value: addr)
                    }
                    Text("The absorbed place's ID will be saved in Previous IDs so existing GPX visits stay linked to \"\(previewMerged.name)\".")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("Merge Places")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if let duoDismiss {
                            duoDismiss()
                        } else {
                            dismiss()
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Merge") {
                        onConfirmMerge(
                            primary,
                            secondary,
                            primaryIsPolygon ? .keepPrimary : geometryStrategy
                        )
                    }
                    .bold()
                }
            }
        }
    }

    private func placeChoiceRow(
        letter: String,
        color: Color,
        place: Place,
        isSelected: Bool,
        onTap: @escaping () -> Void
    ) -> some View {
        Button(action: onTap) {
            HStack(spacing: 10) {
                Text(letter)
                    .font(.caption.bold())
                    .foregroundColor(.white)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(color))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(place.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.primary)
                        if place.isFavorite == true {
                            Image(systemName: "star.fill")
                                .font(.caption2)
                                .foregroundColor(.orange)
                        }
                    }
                    if let addr = place.streetAddress, !addr.isEmpty {
                        Text(addr)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    let providerCount = PlaceConflictDetector.externalProviderIds(for: place).count
                    let areaLabel = PlaceConflictDetector.validPolygon(for: place) != nil
                        ? "Polygon"
                        : "\(Int(round(place.radius))) m"
                    Text("\(areaLabel) · \(providerCount) provider \(providerCount == 1 ? "ID" : "IDs")")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

                Spacer()

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundColor(isSelected ? .accentColor : .secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct FindDuplicatesView_Previews: PreviewProvider {
    static var previews: some View {
        NavigationStack {
            FindDuplicatesView()
        }
    }
}
