//
//  ContentView.swift
//  Life2Gpx
//
//  Created by Marco Carandente on 28.1.2024.
//
import SwiftUI
import MapKit
import CoreGPX
import UIKit

private let mapAutoZoomPaddingFactor: Double = 1.15
private let mapSelectionPaddingFactor: Double = 1.4

struct ContentView: View {
    @EnvironmentObject var locationManager: LocationManager
    @Environment(\.scenePhase) private var scenePhase

    @State private var selectedDate = Date()
    @State private var cameraPosition: MapCameraPosition = MapCameraPosition.region(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 0, longitude: 0), span: MKCoordinateSpan(latitudeDelta: 180, longitudeDelta: 360)))
    @State private var minDate: Date = Calendar.autoupdatingCurrent.startOfDay(for: Date())
    @State private var maxDate: Date = Calendar.autoupdatingCurrent.startOfDay(for: Date())
    @State private var availableDayKeys: Set<String> = []
    @State private var showCalendarPicker = false
    @State private var lastBackgroundTime: Date? = nil
    @State private var timelineObjects: [TimelineObject] = []
    @State private var selectedTimelineObjectID: UUID?
    @State private var selectedGroupIDs: Set<UUID> = []
    @State private var showSettings = false
    @State private var showOnboarding = !SettingsManager.shared.hasCompletedOnboarding
    @State private var onboardingPage: Int = 0
    @AppStorage("disableTracking") private var disableTracking: Bool = SettingsManager.shared.disableTracking
    @State private var showOrganizePrompt = false
    @State private var rootGpxCount = 0
    @State private var groupingMinutes: Double = 0
    @State private var showGroupingSlider = false
    @State private var currentGpxShareURL: URL?
    @State private var showSharePopover = false
    @State private var pendingShareURLs: [URL]?
    @State private var activeShareBundle: ShareActivityItemsBundle?
    @AppStorage("mapPanelHeightProportion") private var mapPanelHeightProportion: Double = -1.0
    @State private var mapPanelHeight: CGFloat?
    @State private var mapPanelDragOffset: CGFloat?
    @State private var lastMapSize: CGSize = .zero
    @State private var scrollPositions: [String: String] = [:]
    @State private var bulkApplyContext: BulkApplyContext?

    // Edit mode state
    @State private var isEditMode: Bool = false
    @State private var selectedEditItems: Set<UUID> = []
    @State private var showDeleteConfirmation = false
    @State private var showMergeError = false
    @State private var mergeErrorMessage = ""
    @State private var showSaveError = false
    @State private var saveErrorMessage = ""
    @State private var showMergeTypePicker = false
    @State private var pendingSplitItem: TimelineObject?
    @State private var showMergeVisitLocationPicker = false
    @State private var pendingActionSnapshotItems: [TimelineObject] = []
    @State private var pendingActionFileDate: Date = Date()
    @State private var mergedTrackTimelineObject: TimelineObject?
    @State private var mergedVisitTimelineObject: TimelineObject?
    @State private var draftNewVisitObject: TimelineObject?
    @State private var draftNewTrackObject: TimelineObject?
    @State private var editingWaypointFromNotification: TimelineObject? = nil
    @State private var editingTrackFromNotification: TimelineObject? = nil
    @State private var notificationEditFileDate: Date = Date()
    @State private var mergeItemsContiguous: Bool = true
    @State private var groupEditorContext: GroupEditorContext? = nil

    let defaults = UserDefaults.standard
    let calendar = Calendar.current
    let settingsManager = SettingsManager.shared

    private let maxTimelineGroupingMinutes: Double = 60
    private let timelineGroupingStep: Double = 1
    private let unknownPlaceDeepLinkTimeThreshold: TimeInterval = 2.0

    private let mapTimelineHandleHeight: CGFloat = 36
    private let mapCollapseSafeZoneHeight: CGFloat = 72
    private let minimumBottomPanelHeight: CGFloat = 220
    private let mapTimelineSplitCoordinateSpace = "mapTimelineSplit"
    private let mapButtonInset: CGFloat = 80

    var body: some View {
        DuoWorkspaceRoot { metrics in
            ZStack {
                if metrics.isSideBySide {
                    duoSideBySideBody(metrics: metrics)
                } else {
                    compactVerticalBody(metrics: metrics)
                }
            }
            .onReceive(locationManager.$dataHasBeenUpdated) { needsRefresh in
                if needsRefresh {
                    locationManager.dataHasBeenUpdated = false
                    let today = Date()
                    TimelineDataStore.shared.invalidate(for: today)
                    let isEditingSheetActive = showMergeTypePicker || pendingSplitItem != nil || showMergeVisitLocationPicker || mergedTrackTimelineObject != nil || mergedVisitTimelineObject != nil || draftNewVisitObject != nil || draftNewTrackObject != nil || editingWaypointFromNotification != nil || editingTrackFromNotification != nil
                    if Calendar.autoupdatingCurrent.isDateInToday(selectedDate) && !isEditingSheetActive {
                        refreshData()
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .loadTodayData)) { _ in
                if editingWaypointFromNotification != nil || editingTrackFromNotification != nil || NotificationManager.shared.hasRecentOrPendingNotificationNavigation {
                    LogManager.shared.logData(context: "ContentView", content: "Ignoring loadTodayData because a notification navigation/edit is active.", verbosity: 2)
                    return
                }
                let currentTime = Date()
                LogManager.shared.logData(context: "ContentView", content: "🔔 Received loadTodayData notification at \(currentTime). Current selectedDate: \(selectedDate), switching to today's date.", verbosity: 1)
                logContentSnapshot("Before handling loadTodayData notification")
                selectedDate = Date()
                scrollPositions.removeAll()
                showSettings = false
                showOrganizePrompt = false
                showCalendarPicker = false
                groupEditorContext = nil
                draftNewVisitObject = nil
                draftNewTrackObject = nil
                pendingSplitItem = nil
                showMergeTypePicker = false
                showMergeVisitLocationPicker = false
                exitEditMode()
                refreshData()
                centerAllData()
                WidgetSnapshotManager.shared.refreshTodayFromDiskIfNeeded()
                logContentSnapshot("After handling loadTodayData notification")
                LogManager.shared.logData(context: "ContentView", content: "✅ Completed loading today's data.", verbosity: 1)
            }
            .onAppear {
                _ = FileManagerUtil.shared
                logContentSnapshot("ContentView appeared")
                WidgetSnapshotManager.shared.refreshTodayFromDiskIfNeeded()
                let handledNotification = checkPendingNotification()
                if !handledNotification {
                    refreshData()
                    centerAllData()
                    checkForRootGpxFiles()
                } else {
                    refreshDateRangeOnly()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .openEditVisitForUnknownPlace)) { _ in
                _ = checkPendingNotification()
            }
            .onReceive(NotificationCenter.default.publisher(for: .openEditTrackForUnknownTrack)) { _ in
                _ = checkPendingNotification()
            }
            .onReceive(NotificationCenter.default.publisher(for: .openDayFromNotification)) { _ in
                _ = checkPendingNotification()
            }
            .onReceive(NotificationCenter.default.publisher(for: .gpxSaveFailed)) { notification in
                if let message = notification.userInfo?["message"] as? String {
                    self.saveErrorMessage = message
                    self.showSaveError = true
                }
            }
            .onChange(of: selectedDate) { oldDate, newDate in
                let calendar = Calendar.autoupdatingCurrent
                let normalizedOld = calendar.startOfDay(for: oldDate)
                let normalizedNew = calendar.startOfDay(for: newDate)
                guard normalizedOld != normalizedNew else { return }

                updateCurrentGpxShareURL()
                if let cached = TimelineDataStore.shared.timeline(for: normalizedNew) {
                    self.timelineObjects = cached
                    centerAllData()
                } else {
                    TimelineDataStore.shared.loadTimeline(for: normalizedNew) { objects in
                        guard calendar.isDate(self.selectedDate, inSameDayAs: normalizedNew) else { return }
                        self.timelineObjects = objects
                        self.centerAllData()
                    }
                }
                TimelineDataStore.shared.preloadSurroundingDays(for: normalizedNew, minDate: minDate, maxDate: maxDate, range: 1)
            }
            .onChange(of: scenePhase) { oldPhase, newPhase in
                logContentSnapshot("ContentView scene phase \(oldPhase) -> \(newPhase)")
                if newPhase == .active {
                    locationManager.refreshAuthorizationStatus()
                }
            }
            .duoSheet(
                isPresented: $showOnboarding,
                style: .rightPane,
                compactStyle: .fullScreenCover,
                allowsBackdropDismiss: false
            ) {
                OnboardingView(
                    currentPage: $onboardingPage,
                    onFinish: {
                        showOnboarding = false
                        onboardingPage = 0
                        locationManager.refreshAuthorizationStatus()
                    }
                )
                .environmentObject(locationManager)
            }
            .onReceive(NotificationCenter.default.publisher(for: .gpxDataDidChange)) { _ in
                TimelineDataStore.shared.invalidateAll()
                refreshData()
            }
            .duoSheet(
                isPresented: $showSettings,
                style: .rightPane,
                compactStyle: .fullScreenCover,
                onDismiss: {
                    TimelineDataStore.shared.invalidateAll()
                    refreshData()
                }
            ) {
                ManagementView(currentDate: selectedDate)
                    .environmentObject(locationManager)
            }
            .onChange(of: selectedEditItems) { _, newSelection in
                guard isEditMode else { return }
                syncEditSelectionToMap(newSelection)
            }
            .duoSheet(item: $bulkApplyContext, style: .fullDuoSplit) { context in
                BulkApplyPlaceView(context: context) { selectedObjects in
                    for object in selectedObjects {
                        if let originalWaypoint = object.points.first {
                            // Create updated waypoint from a deep copy so we don't mutate the original before matching
                            let workingCopy = GPXUtils.deepCopyPoint(originalWaypoint)
                            let updated = GPXUtils.updateWaypointMetadataFromPlace(updatedWaypoint: workingCopy, place: context.place)
                            GPXManager.shared.updateWaypoint(originalWaypoint: originalWaypoint, updatedWaypoint: updated, forDate: selectedDate)
                        }
                    }
                    TimelineDataStore.shared.invalidateAll()
                    refreshData()
                    centerAllData()
                }
            }
            .duoSheet(isPresented: $showOrganizePrompt, style: .rightPane, detent: .compact) {
                GpxOrganizePromptView(
                    fileCount: rootGpxCount,
                    onOrganize: { rememberChoice in
                        _ = FileManagerUtil.shared.organizeGpxFiles(
                            conflictResolution: SettingsManager.shared.effectiveGpxConflictResolution
                        )
                        if rememberChoice {
                            SettingsManager.shared.askToOrganizeGpxFiles = false
                        }
                        refreshData()
                    },
                    onDismiss: { rememberChoice in
                        if rememberChoice {
                            SettingsManager.shared.askToOrganizeGpxFiles = false
                        }
                    }
                )
                .presentationDetents([.height(280)])
            }
            .alert("Delete \(selectedEditItems.count) item\(selectedEditItems.count == 1 ? "" : "s")?", isPresented: $showDeleteConfirmation) {
                Button("Delete", role: .destructive) {
                    performBulkDelete()
                }
                Button("Cancel", role: .cancel) { }
            } message: {
                Text("This will permanently delete the selected items. A backup will be created first.")
            }
            .sheet(item: $activeShareBundle) { bundle in
                TimelinePhotoActivityView(items: bundle.urls)
            }
            .duoSheet(isPresented: $showCalendarPicker, style: .rightPane, detent: .medium) {
                AvailableDaysCalendarSheet(
                    selectedDate: $selectedDate,
                    minDate: minDate,
                    maxDate: maxDate,
                    availableDayKeys: availableDayKeys
                )
                .presentationDetents([.fraction(0.66), .large])
                .presentationDragIndicator(.visible)
            }
            .duoSheet(item: $groupEditorContext, style: .rightPane, detent: .medium) { context in
                EditGroupSheet(context: context) { newName, newIcon in
                    commitGroupEdit(context: context, name: newName, icon: newIcon)
                }
                .presentationDetents([.medium])
            }
            .errorBanner(isPresented: $showMergeError, message: mergeErrorMessage)
            .errorBanner(isPresented: $showSaveError, message: saveErrorMessage)
            .duoSheet(isPresented: $showMergeTypePicker, style: .rightPane, detent: .medium) {
                MergeTypePickerView(
                    isContiguous: mergeItemsContiguous,
                    onSelect: { mergeType in
                        showMergeTypePicker = false
                        let selectedItems = pendingActionSnapshotItems
                        switch mergeType {
                        case .track:
                            let mergedObject = MergeHelpers.buildMergedTrackTimelineObject(from: selectedItems)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                mergedTrackTimelineObject = mergedObject
                            }
                        case .visit:
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                showMergeVisitLocationPicker = true
                            }
                        }
                    }
                )
                .presentationDetents([.medium])
            }
            .duoSheet(item: $mergedTrackTimelineObject, style: .fullDuoSplit, onDismiss: {
                mergedTrackTimelineObject = nil
            }) { mergedObject in
                EditTrackView(
                    timelineObject: mergedObject,
                    fileDate: pendingActionFileDate,
                    onSaveChanges: {},
                    customSaveAction: { updatedTrack in
                        performMergeTrackSave(updatedTrack: updatedTrack)
                    }
                )
            }
            .duoSheet(
                item: $pendingSplitItem,
                styleProvider: { $0.type == .track ? .fullDuoSplit : .rightPane },
                onDismiss: {
                    pendingSplitItem = nil
                }
            ) { selectedItem in
                SplitItemView(timelineObject: selectedItem, fileDate: pendingActionFileDate) {
                    pendingSplitItem = nil
                    selectedEditItems.removeAll()
                    isEditMode = false
                    TimelineDataStore.shared.invalidate(for: pendingActionFileDate)
                    refreshData()
                }
            }
            .duoSheet(isPresented: $showMergeVisitLocationPicker, style: .fullDuoSplit) {
                let selectedItems = pendingActionSnapshotItems
                MergeLocationPickerView(
                    items: selectedItems,
                    onSelect: { selectedPoint in
                        showMergeVisitLocationPicker = false
                        let mergedObject = MergeHelpers.buildMergedVisitTimelineObject(at: selectedPoint, from: selectedItems)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            mergedVisitTimelineObject = mergedObject
                        }
                    }
                )
            }
            .duoSheet(item: $mergedVisitTimelineObject, style: .fullDuoSplit, onDismiss: {
                mergedVisitTimelineObject = nil
            }) { mergedObject in
                EditVisitView(
                    timelineObject: mergedObject,
                    fileDate: pendingActionFileDate,
                    onSave: { _, _ in },
                    customSaveAction: { updatedWaypoint, place, wasUnknown in
                        performMergeVisitSave(updatedWaypoint: updatedWaypoint)
                    }
                )
            }
            .duoSheet(item: $draftNewVisitObject, style: .fullDuoSplit, onDismiss: {
                draftNewVisitObject = nil
            }) { draftVisit in
                let targetDate = pendingActionFileDate
                EditVisitView(
                    timelineObject: draftVisit,
                    fileDate: targetDate,
                    navigationTitleText: "Add Visit",
                    onSave: { _, _ in },
                    customSaveAction: { newWaypoint, _, _ in
                        performAddVisitSave(newWaypoint: newWaypoint, forDate: targetDate)
                    }
                )
            }
            .duoSheet(item: $draftNewTrackObject, style: .fullDuoSplit, onDismiss: {
                draftNewTrackObject = nil
            }) { draftTrack in
                let targetDate = pendingActionFileDate
                EditTrackView(
                    timelineObject: draftTrack,
                    fileDate: targetDate,
                    navigationTitleText: "Add Track",
                    onSaveChanges: {},
                    customSaveAction: { newTrack in
                        performAddTrackSave(newTrack: newTrack, forDate: targetDate)
                    }
                )
            }
            .duoSheet(item: $editingWaypointFromNotification, style: .fullDuoSplit, onDismiss: {
                editingWaypointFromNotification = nil
            }) { timelineObject in
                let fileDate = notificationEditFileDate
                EditVisitView(
                    timelineObject: timelineObject,
                    fileDate: fileDate,
                    onSave: { place, wasUnknown in
                        handleVisitEdit(timelineObject: timelineObject, place: place, wasUnknown: wasUnknown, forDate: fileDate)
                    }
                )
            }
            .duoSheet(item: $editingTrackFromNotification, style: .fullDuoSplit, onDismiss: {
                editingTrackFromNotification = nil
            }) { timelineObject in
                let fileDate = notificationEditFileDate
                EditTrackView(
                    timelineObject: timelineObject,
                    fileDate: fileDate,
                    onSaveChanges: {
                        TimelineDataStore.shared.invalidate(for: fileDate)
                        refreshData()
                        centerAllData()
                        NotificationManager.shared.updateOrCancelUnknownTrackNotification(forDate: fileDate)
                    }
                )
            }
        }
    }

    @ViewBuilder
    private func duoSideBySideBody(metrics: DuoLayoutMetrics) -> some View {
        DuoMapSplitView(
            mapIgnoresTopSafeArea: true,
            rightBackground: Color(.systemBackground)
        ) {
            MapView(
                timelineObjects: $timelineObjects,
                selectedTimelineObjectID: $selectedTimelineObjectID,
                selectedGroupIDs: $selectedGroupIDs,
                cameraPosition: $cameraPosition,
                selectedDate: $selectedDate,
                safeAreaTop: metrics.safeAreaInsets.top
            )
            .overlay(
                MapControlsView(
                    onCenter: centerAllData,
                    onSelectToday: { selectedDate = Date() },
                    selectedDate: $selectedDate,
                    timelineObjects: $timelineObjects,
                    safeAreaTop: metrics.safeAreaInsets.top
                )
            )
            .onAppear {
                lastMapSize = CGSize(width: metrics.leftPaneWidth, height: metrics.containerSize.height)
                if !timelineObjects.isEmpty {
                    centerAllData()
                }
                DiagnosticsStateStore.shared.update(
                    section: "MapLayout",
                    detail: "Duo map pane appeared. leftWidth=\(Int(metrics.leftPaneWidth)), rightWidth=\(Int(metrics.rightPaneWidth)), divider=\(Int(metrics.dividerWidth)), lastMapSize=\(sizeDescription(lastMapSize)), scenePhase=\(scenePhase)"
                )
            }
            .onChange(of: metrics.leftPaneWidth) { _, newWidth in
                lastMapSize = CGSize(width: newWidth, height: metrics.containerSize.height)
            }
            .onChange(of: metrics.containerSize.height) { _, newHeight in
                lastMapSize = CGSize(width: metrics.leftPaneWidth, height: newHeight)
            }
        } content: {
            VStack(spacing: 0) {
                if !disableTracking && !locationManager.hasBasicLocationPermission {
                    locationPermissionBanner
                        .padding(.top, 6)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                timelinePaneContent
            }
        }
    }

    @ViewBuilder
    private func compactVerticalBody(metrics: DuoLayoutMetrics) -> some View {
        GeometryReader { geometry in
            let currentMapHeight = resolvedMapHeight(in: geometry, metrics: metrics)
            let isMapCollapsed = currentMapHeight <= 0
            let safeAreaTop = geometry.safeAreaInsets.top
            let topSlotHeight = isMapCollapsed ? safeAreaTop + mapTimelineHandleHeight : currentMapHeight
            let handleCenterY = topSlotHeight - safeAreaTop - 10
            let mapFrameHeight = isMapCollapsed ? 1 : currentMapHeight
            let isMapVisible = !isMapCollapsed

            ZStack(alignment: .top) {
                VStack(spacing: 0) {
                    ZStack(alignment: .top) {
                        MapView(timelineObjects: $timelineObjects, selectedTimelineObjectID: $selectedTimelineObjectID,
                                selectedGroupIDs: $selectedGroupIDs,
                                cameraPosition: $cameraPosition,
                                selectedDate: $selectedDate,
                                safeAreaTop: safeAreaTop
                        )
                        .overlay(
                            MapControlsView(
                                onCenter: centerAllData,
                                onSelectToday: { selectedDate = Date() },
                                selectedDate: $selectedDate,
                                timelineObjects: $timelineObjects,
                                safeAreaTop: safeAreaTop
                            )
                        )
                        .onChange(of: isMapVisible) { _, newValue in
                            let detail = "Map visibility changed. visible=\(newValue), scenePhase=\(scenePhase), isMapCollapsed=\(isMapCollapsed), currentMapHeight=\(optionalCGFloatDescription(currentMapHeight)), mapFrameHeight=\(optionalCGFloatDescription(mapFrameHeight)), topSlotHeight=\(optionalCGFloatDescription(topSlotHeight))"
                            DiagnosticsStateStore.shared.update(section: "MapRender", detail: detail)
                            LogManager.shared.logData(
                                context: "ContentView",
                                content: detail,
                                verbosity: 4
                            )
                        }
                        .frame(height: mapFrameHeight)
                        .clipped()
                        .opacity(isMapVisible ? 1 : 0)
                        .allowsHitTesting(isMapVisible)
                        .ignoresSafeArea(.container, edges: .top)
                        .zIndex(0)
                        .onChange(of: currentMapHeight) {
                            if isMapVisible {
                                lastMapSize = CGSize(width: geometry.size.width, height: currentMapHeight)
                            }
                            DiagnosticsStateStore.shared.update(
                                section: "MapLayout",
                                detail: "currentMapHeight=\(optionalCGFloatDescription(currentMapHeight)), mapFrameHeight=\(optionalCGFloatDescription(mapFrameHeight)), topSlotHeight=\(optionalCGFloatDescription(topSlotHeight)), lastMapSize=\(sizeDescription(lastMapSize)), isMapVisible=\(isMapVisible), scenePhase=\(scenePhase)"
                            )
                        }
                        .onAppear {
                            if isMapVisible {
                                lastMapSize = CGSize(width: geometry.size.width, height: currentMapHeight)
                                if !timelineObjects.isEmpty {
                                    centerAllData()
                                }
                            }
                            DiagnosticsStateStore.shared.update(
                                section: "MapLayout",
                                detail: "Map container appeared. currentMapHeight=\(optionalCGFloatDescription(currentMapHeight)), mapFrameHeight=\(optionalCGFloatDescription(mapFrameHeight)), topSlotHeight=\(optionalCGFloatDescription(topSlotHeight)), lastMapSize=\(sizeDescription(lastMapSize)), isMapVisible=\(isMapVisible), scenePhase=\(scenePhase)"
                            )
                        }
                    }
                    .frame(height: topSlotHeight)

                    timelinePaneContent
                }
                .ignoresSafeArea(.container, edges: .top)

                MapTimelineHandleView(isMapCollapsed: isMapCollapsed)
                    .frame(width: geometry.size.width, height: mapTimelineHandleHeight)
                    .position(x: geometry.size.width / 2, y: handleCenterY)
                    .zIndex(1)
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named(mapTimelineSplitCoordinateSpace))
                            .onChanged { value in
                                updateMapPanelHeight(for: value.location.y, in: geometry, metrics: metrics)
                            }
                            .onEnded { value in
                                finishMapPanelHeightDrag(at: value.location.y, in: geometry, metrics: metrics)
                            }
                    )

                if !disableTracking && !locationManager.hasBasicLocationPermission {
                    locationPermissionBanner
                        .padding(.top, safeAreaTop + 6)
                        .zIndex(2)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .coordinateSpace(name: mapTimelineSplitCoordinateSpace)
        }
    }

    private var locationPermissionBanner: some View {
        MissingLocationPermissionBanner(status: locationManager.authorizationStatus) {
            if locationManager.authorizationStatus == .notDetermined {
                locationManager.requestWhenInUseAuthorization()
            } else if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
        }
    }

    @ViewBuilder
    private var timelinePaneContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                Spacer(minLength: 0)
                Button(action: {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        showGroupingSlider.toggle()
                    }
                }) {
                    Image(systemName: "line.3.horizontal.decrease")
                        .frame(minWidth: 32, minHeight: 32)
                        .contentShape(Rectangle())
                        .foregroundColor(groupingMinutes > 0 ? .orange : .blue)
                }

                Button(action: {
                    toggleEditMode()
                }) {
                    Image(systemName: "square.and.pencil")
                        .frame(minWidth: 32, minHeight: 32)
                        .contentShape(Rectangle())
                        .foregroundColor(isEditMode ? .orange : .blue)
                }
                
                let currentDayStart = Calendar.autoupdatingCurrent.startOfDay(for: selectedDate)
                let minDayStart = Calendar.autoupdatingCurrent.startOfDay(for: minDate)
                let maxDayStart = Calendar.autoupdatingCurrent.startOfDay(for: maxDate)
                let isAtOrBeforeMin = currentDayStart <= minDayStart
                let isAtOrAfterMax = currentDayStart >= maxDayStart

                Button(action: {
                    if let prev = Calendar.autoupdatingCurrent.date(byAdding: .day, value: -1, to: self.selectedDate) {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            self.selectedDate = prev
                        }
                    }
                }) {
                    Image(systemName: "chevron.left")
                        .frame(minWidth: 32, minHeight: 32)
                        .contentShape(Rectangle())
                        .foregroundColor(isAtOrBeforeMin ? .gray : .blue)
                }
                .disabled(isAtOrBeforeMin || isEditMode)
                .opacity(isEditMode ? 0.4 : 1)
                
                if isEditMode {
                    Text("\(selectedEditItems.count) selected")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .frame(minWidth: 100)
                        .multilineTextAlignment(.center)
                } else {
                    Button(action: {
                        showCalendarPicker = true
                    }) {
                        Text(selectedDate, format: .dateTime.day().month(.abbreviated).year())
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color(.tertiarySystemFill))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Select date")
                }
                
                Button(action: {
                    if let next = Calendar.autoupdatingCurrent.date(byAdding: .day, value: 1, to: self.selectedDate) {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            self.selectedDate = next
                        }
                    }
                }) {
                    Image(systemName: "chevron.right")
                        .frame(minWidth: 32, minHeight: 32)
                        .contentShape(Rectangle())
                        .foregroundColor(isAtOrAfterMax ? .gray : .blue)
                }
                .disabled(isAtOrAfterMax || isEditMode)
                .opacity(isEditMode ? 0.4 : 1)

                Button(action: {
                    self.showSettings = true
                }) {
                    Image(systemName: "gearshape")
                        .frame(minWidth: 32, minHeight: 32)
                        .contentShape(Rectangle())
                        .foregroundColor(.blue)
                }
                .disabled(isEditMode)
                .opacity(isEditMode ? 0.4 : 1)
                
                let canShareAnyData = currentGpxShareURL != nil || !availableDayKeys.isEmpty
                Button(action: {
                    showSharePopover = true
                }) {
                    Image(systemName: "square.and.arrow.up")
                        .frame(minWidth: 32, minHeight: 32)
                        .contentShape(Rectangle())
                        .foregroundColor(!canShareAnyData ? .gray : .blue)
                }
                .disabled(!canShareAnyData || isEditMode)
                .opacity(isEditMode ? 0.4 : 1)
                .accessibilityLabel(canShareAnyData ? "Share timeline" : "Share unavailable")
                .popover(isPresented: $showSharePopover, arrowEdge: .top) {
                    ShareTimelinePopoverView(
                        selectedDate: selectedDate,
                        minDate: minDate,
                        maxDate: maxDate,
                        hasCurrentDayData: currentGpxShareURL != nil,
                        onExportCompleted: { exportedURLs in
                            pendingShareURLs = exportedURLs
                            showSharePopover = false
                        }
                    )
                    .onDisappear {
                        if let urls = pendingShareURLs, !urls.isEmpty {
                            pendingShareURLs = nil
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                                activeShareBundle = ShareActivityItemsBundle(urls: urls)
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            if showGroupingSlider {
                HStack(spacing: 8) {
                    Image(systemName: "line.3.horizontal")
                        .foregroundColor(.secondary)
                        .font(.caption)
                    Slider(value: $groupingMinutes, in: 0...maxTimelineGroupingMinutes, step: timelineGroupingStep)
                    Image(systemName: "line.3.horizontal.decrease")
                        .foregroundColor(.secondary)
                        .font(.caption)
                    Text("\(Int(groupingMinutes))m")
                        .font(.caption)
                        .monospacedDigit()
                        .frame(width: 30)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
                .transition(.asymmetric(
                    insertion: .push(from: .top),
                    removal: .push(from: .bottom)
                ))
            }
            TimelineView(
                timelineObjects: $timelineObjects,
                selectedTimelineObjectID: $selectedTimelineObjectID,
                scrollPositions: $scrollPositions,
                minDate: minDate,
                maxDate: maxDate,
                groupingMinutes: groupingMinutes,
                onRefresh: refreshData,
                onSelectItem: { item in
                    selectedTimelineObjectID = item.id
                    selectAndCenter(item)
                },
                onSelectGroup: { items in
                    selectAndCenterGroup(items)
                },
                selectedDate: $selectedDate,
                onEditVisit: { obj, place, wasUnknown in
                    handleVisitEdit(timelineObject: obj, place: place, wasUnknown: wasUnknown)
                },
                onRecenter: centerAllData,
                isEditMode: isEditMode,
                selectedEditItems: $selectedEditItems
            )

            // Bottom action bar for edit mode
            if isEditMode && selectedEditItems.isEmpty {
                HStack(spacing: 12) {
                    Button(action: {
                        pendingActionFileDate = selectedDate
                        let fallbackLoc = (locationManager.currentFilteredLocation ?? locationManager.currentRawLocation)?.coordinate
                        draftNewVisitObject = TimelineDraftBuilder.makeDraftVisit(
                            forDate: selectedDate,
                            timelineObjects: timelineObjects,
                            fallbackLocation: fallbackLoc
                        )
                    }) {
                        VStack(spacing: 4) {
                            Image(systemName: "mappin.and.ellipse")
                            Text("Add Visit")
                                .font(.caption)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Color.blue)
                        .foregroundColor(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }

                    Button(action: {
                        pendingActionFileDate = selectedDate
                        let fallbackLoc = (locationManager.currentFilteredLocation ?? locationManager.currentRawLocation)?.coordinate
                        draftNewTrackObject = TimelineDraftBuilder.makeDraftTrack(
                            forDate: selectedDate,
                            timelineObjects: timelineObjects,
                            fallbackLocation: fallbackLoc
                        )
                    }) {
                        VStack(spacing: 4) {
                            Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                            Text("Add Track")
                                .font(.caption)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Color.indigo)
                        .foregroundColor(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color(.systemBackground).shadow(color: .black.opacity(0.1), radius: 4, y: -2))
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if isEditMode && !selectedEditItems.isEmpty {
                HStack(spacing: 10) {
                    let isSingleItem = selectedEditItems.count == 1
                    let selectedItem = isSingleItem ? timelineObjects.first(where: { $0.id == selectedEditItems.first }) : nil
                    let canConvert = selectedItem?.type == .track
                    let singleItemInGroup = !(selectedItem?.groupId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)

                    if isSingleItem, let selectedItem {
                        if canConvert {
                            Button(action: {
                                pendingActionSnapshotItems = [selectedItem]
                                pendingActionFileDate = selectedDate
                                showMergeVisitLocationPicker = true
                            }) {
                                VStack {
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                    Text("Convert")
                                        .font(.caption)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(Color.blue)
                                .foregroundColor(.white)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                        }
                        
                        Button(action: {
                            pendingActionFileDate = selectedDate
                            pendingSplitItem = selectedItem
                        }) {
                            VStack {
                                Image(systemName: "scissors")
                                Text("Split")
                                    .font(.caption)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(Color.blue)
                            .foregroundColor(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        }

                        if singleItemInGroup {
                            Button(action: {
                                performRemoveFromGroup(items: [selectedItem], forDate: selectedDate)
                            }) {
                                VStack {
                                    Image(systemName: "rectangle.stack.badge.minus")
                                    Text("Ungroup")
                                        .font(.caption)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(Color.indigo)
                                .foregroundColor(.white)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                        }
                        
                        Button(action: {
                            pendingActionSnapshotItems = [selectedItem]
                            pendingActionFileDate = selectedDate
                            showDeleteConfirmation = true
                        }) {
                            VStack {
                                Image(systemName: "trash")
                                Text("Delete")
                                    .font(.caption)
                            }
                            .frame(maxWidth: (canConvert || singleItemInGroup) ? 62 : .infinity)
                            .padding(.vertical, 8)
                            .background(Color.red)
                            .foregroundColor(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                    } else {
                        let selectedItems = timelineObjects.filter { selectedEditItems.contains($0.id) }
                        let isContiguousSelection = MergeHelpers.areItemsContiguous(
                            selectedIDs: selectedEditItems,
                            allItems: timelineObjects
                        )
                        let selectedGroupIds = Set(
                            selectedItems
                                .compactMap { $0.groupId?.trimmingCharacters(in: .whitespacesAndNewlines) }
                                .filter { !$0.isEmpty }
                        )
                        let allInSameSavedGroup = selectedGroupIds.count == 1 && selectedItems.allSatisfy {
                            !($0.groupId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                        }
                        let sharedSavedGroupId = allInSameSavedGroup ? selectedGroupIds.first : nil
                        let anyInSavedGroup = !selectedGroupIds.isEmpty

                        Button(action: {
                            pendingActionSnapshotItems = selectedItems
                            pendingActionFileDate = selectedDate
                            mergeItemsContiguous = isContiguousSelection
                            showMergeTypePicker = true
                        }) {
                            VStack {
                                Image(systemName: "arrow.triangle.merge")
                                Text("Merge")
                                    .font(.caption)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(Color.blue)
                            .foregroundColor(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        .disabled(selectedEditItems.count < 2)

                        if let groupId = sharedSavedGroupId {
                            let currentName = selectedItems.compactMap(\.groupName).first(where: { !$0.isEmpty }) ?? ""
                            let currentIcon = selectedItems.compactMap(\.groupIcon).first(where: { !$0.isEmpty }) ?? ""

                            Button(action: {
                                groupEditorContext = GroupEditorContext(
                                    existingGroupId: groupId,
                                    items: selectedItems,
                                    fileDate: selectedDate,
                                    initialName: currentName,
                                    initialIcon: currentIcon
                                )
                            }) {
                                VStack {
                                    Image(systemName: "folder.badge.gearshape")
                                    Text("Edit Group")
                                        .font(.caption)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.85)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(Color.teal)
                                .foregroundColor(.white)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                            }

                            Button(action: {
                                performRemoveFromGroup(items: selectedItems, forDate: selectedDate)
                            }) {
                                VStack {
                                    Image(systemName: "rectangle.stack.badge.minus")
                                    Text("Ungroup")
                                        .font(.caption)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(Color.indigo)
                                .foregroundColor(.white)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                        } else if anyInSavedGroup {
                            Button(action: {
                                performRemoveFromGroup(items: selectedItems, forDate: selectedDate)
                            }) {
                                VStack {
                                    Image(systemName: "rectangle.stack.badge.minus")
                                    Text("Ungroup")
                                        .font(.caption)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(Color.indigo)
                                .foregroundColor(.white)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                        } else {
                            Button(action: {
                                if !isContiguousSelection {
                                    mergeErrorMessage = "Select contiguous items to save them as a group."
                                    showMergeError = true
                                } else {
                                    groupEditorContext = GroupEditorContext(
                                        existingGroupId: nil,
                                        items: selectedItems,
                                        fileDate: selectedDate,
                                        initialName: TimelineGroupBuilder.suggestedGroupName(for: selectedItems),
                                        initialIcon: ""
                                    )
                                }
                            }) {
                                VStack {
                                    Image(systemName: "rectangle.stack.badge.plus")
                                    Text("Group")
                                        .font(.caption)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(isContiguousSelection ? Color.indigo : Color.gray.opacity(0.6))
                                .foregroundColor(.white)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                            .disabled(selectedEditItems.count < 2)
                        }

                        Button(action: {
                            pendingActionSnapshotItems = selectedItems
                            pendingActionFileDate = selectedDate
                            showDeleteConfirmation = true
                        }) {
                            VStack {
                                Image(systemName: "trash")
                                Text("Delete")
                                    .font(.caption)
                            }
                            .frame(maxWidth: 62)
                            .padding(.vertical, 8)
                            .background(Color.red)
                            .foregroundColor(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color(.systemBackground).shadow(color: .black.opacity(0.1), radius: 4, y: -2))
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    private func resolvedMapHeight(in geometry: GeometryProxy, metrics: DuoLayoutMetrics = .compact) -> CGFloat {
        let maxHeight = maximumMapPanelHeight(in: geometry)
        guard maxHeight > 0 else { return 0 }

        let effectiveHeight: CGFloat
        if let mapPanelHeight {
            effectiveHeight = mapPanelHeight
        } else if mapPanelHeightProportion >= 0 {
            effectiveHeight = maxHeight * CGFloat(mapPanelHeightProportion)
        } else if let horizontalDivisionY = metrics.horizontalDivisionY, horizontalDivisionY > mapCollapseThreshold(in: geometry) {
            effectiveHeight = horizontalDivisionY + geometry.safeAreaInsets.top
        } else {
            effectiveHeight = geometry.size.height * 0.45
        }

        if effectiveHeight <= mapCollapseThreshold(in: geometry) {
            return 0
        }

        return min(effectiveHeight, maxHeight)
    }

    private func updateMapPanelHeight(for fingerY: CGFloat, in geometry: GeometryProxy, metrics: DuoLayoutMetrics = .compact) {
        beginMapPanelDragIfNeeded(at: fingerY, in: geometry, metrics: metrics)
        mapPanelHeight = clampedMapPanelHeight(adjustedMapPanelSplitY(for: fingerY), in: geometry)
    }

    private func finishMapPanelHeightDrag(at fingerY: CGFloat, in geometry: GeometryProxy, metrics: DuoLayoutMetrics = .compact) {
        beginMapPanelDragIfNeeded(at: fingerY, in: geometry, metrics: metrics)
        let clamped = clampedMapPanelHeight(adjustedMapPanelSplitY(for: fingerY), in: geometry)
        mapPanelDragOffset = nil
        let maxHeight = maximumMapPanelHeight(in: geometry)
        let proportion = maxHeight > 0 ? Double(clamped / maxHeight) : -1.0
        
        if clamped <= 0 {
            // Skip animation when collapsing to avoid mid-animation layout conflicts
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                mapPanelHeight = clamped
                mapPanelHeightProportion = proportion
            }
        } else {
            withAnimation(.easeOut(duration: 0.18)) {
                mapPanelHeight = clamped
                mapPanelHeightProportion = proportion
            }
        }
    }

    private func beginMapPanelDragIfNeeded(at fingerY: CGFloat, in geometry: GeometryProxy, metrics: DuoLayoutMetrics = .compact) {
        guard mapPanelDragOffset == nil else { return }
        mapPanelDragOffset = resolvedMapHeight(in: geometry, metrics: metrics) - fingerY
    }

    private func adjustedMapPanelSplitY(for fingerY: CGFloat) -> CGFloat {
        fingerY + (mapPanelDragOffset ?? 0)
    }

    private func clampedMapPanelHeight(_ proposedHeight: CGFloat, in geometry: GeometryProxy) -> CGFloat {
        let maxHeight = maximumMapPanelHeight(in: geometry)
        guard maxHeight > 0 else { return 0 }

        if proposedHeight <= mapCollapseThreshold(in: geometry) {
            return 0
        }

        return min(proposedHeight, maxHeight)
    }

    private func maximumMapPanelHeight(in geometry: GeometryProxy) -> CGFloat {
        max(0, geometry.size.height - minimumBottomPanelHeight)
    }

    private func mapCollapseThreshold(in geometry: GeometryProxy) -> CGFloat {
        max(mapCollapseSafeZoneHeight, geometry.safeAreaInsets.top + 44)
    }

    private func centerAllData() {
        let allCoordinates = timelineObjects.flatMap { $0.identifiableCoordinates.flatMap { $0.coordinates } }
        LogManager.shared.logData(
            context: "ContentView",
            content: "centerAllData called. coordinateCount=\(allCoordinates.count), lastMapSize=\(sizeDescription(lastMapSize)), network={\(NetworkDiagnostics.shared.snapshot())}",
            verbosity: 5
        )
        if !allCoordinates.isEmpty {
            withAnimation(.easeInOut(duration: 0.5)) {
                recenterOn(coordinates: allCoordinates, mapSize: lastMapSize)
            }
            self.selectedTimelineObjectID = nil
            self.selectedGroupIDs = []
        } else if let userLocation = (locationManager.currentFilteredLocation ?? locationManager.currentRawLocation)?.coordinate {
            withAnimation(.easeInOut(duration: 0.5)) {
                cameraPosition = MapCameraPosition.region(
                    MKCoordinateRegion(
                        center: userLocation,
                        span: MKCoordinateSpan(latitudeDelta: 0.02, longitudeDelta: 0.02)
                    )
                )
            }
        }
    }
    
    private func selectAndCenter(_ item: TimelineObject) {
         for index in timelineObjects.indices {
             timelineObjects[index].selected = false
         }
         if let index = timelineObjects.firstIndex(where: { $0.id == item.id }) {
             timelineObjects[index].selected = true
             selectedTimelineObjectID = item.id
             selectedGroupIDs = []
             withAnimation (.easeInOut(duration: 0.5)){
                 recenterOn(coordinates: timelineObjects[index].identifiableCoordinates.flatMap { $0.coordinates }, mapSize: lastMapSize)
             }
         }
     }
    
    private func selectAndCenterGroup(_ items: [TimelineObject]) {
        let groupIDs = Set(items.map { $0.id })
        for index in timelineObjects.indices {
            timelineObjects[index].selected = groupIDs.contains(timelineObjects[index].id)
        }
        selectedTimelineObjectID = nil
        selectedGroupIDs = groupIDs
        let allCoordinates = items.flatMap { $0.identifiableCoordinates.flatMap { $0.coordinates } }
        if !allCoordinates.isEmpty {
            withAnimation(.easeInOut(duration: 0.5)) {
                recenterOn(coordinates: allCoordinates, mapSize: lastMapSize)
            }
        }
    }
    
    private func recenterOn(coordinates: [CLLocationCoordinate2D], mapSize: CGSize) {
        guard !coordinates.isEmpty else { return }
        let displayCoords = CoordinateConverter.forMapDisplay(coordinates)

        if MapGeometryUtils.isHugeGlobalRange(for: displayCoords),
           let mapRect = MapGeometryUtils.boundingMapRect(for: displayCoords, paddingFactor: 1.25) {
            cameraPosition = MapCameraPosition.rect(mapRect)
            LogManager.shared.logData(
                context: "ContentView",
                content: "Map recentered using global MKMapRect. coordinateCount=\(coordinates.count), mapSize=\(sizeDescription(mapSize))",
                verbosity: 5
            )
            return
        }

        guard let baseRegion = MapGeometryUtils.boundingRegion(
            for: displayCoords,
            paddingFactor: 1.0,
            minLatitudeDelta: 0.001,
            minLongitudeDelta: 0.001,
            singlePointLatitudeDelta: 0.005,
            singlePointLongitudeDelta: 0.005
        ) else { return }

        let span = calculateSpan(for: displayCoords, mapSize: mapSize, buttonInset: mapButtonInset)
        let safeLatDelta = min(MapGeometryUtils.maxSafeLatitudeDelta, max(0.001, span.latitudeDelta))
        let safeLonDelta = min(MapGeometryUtils.maxSafeLongitudeDelta, max(0.001, span.longitudeDelta))
        let maxCenterLat = max(0.0, 90.0 - (safeLatDelta / 2.0) - 0.1)
        let safeCenterLat = min(maxCenterLat, max(-maxCenterLat, baseRegion.center.latitude))
        let centerCoordinate = CLLocationCoordinate2D(latitude: safeCenterLat, longitude: baseRegion.center.longitude)
        let safeSpan = MKCoordinateSpan(latitudeDelta: safeLatDelta, longitudeDelta: safeLonDelta)

        cameraPosition = MapCameraPosition.region(MKCoordinateRegion(center: centerCoordinate, span: safeSpan))
        LogManager.shared.logData(
            context: "ContentView",
            content: "Map recentered. coordinateCount=\(coordinates.count), center=(\(centerCoordinate.latitude),\(centerCoordinate.longitude)), span=(\(safeSpan.latitudeDelta),\(safeSpan.longitudeDelta)), mapSize=\(sizeDescription(mapSize))",
            verbosity: 5
        )
    }

    
    
    private func refreshDateRangeOnly() {
        let cal = Calendar.autoupdatingCurrent
        GPXManager.shared.getAvailableDates { availableKeys, earliest, latest in
            self.availableDayKeys = availableKeys
            if let earliestDate = earliest, let latestDate = latest {
                let normEarliest = cal.startOfDay(for: earliestDate)
                let normLatest = max(cal.startOfDay(for: latestDate), cal.startOfDay(for: self.selectedDate))
                self.minDate = min(normEarliest, cal.startOfDay(for: self.selectedDate))
                self.maxDate = normLatest
                TimelineDataStore.shared.maintainThreeDayBuffer(for: self.selectedDate, minDate: self.minDate, maxDate: self.maxDate)
            }
        }
    }

    private func refreshData() {
        let cal = Calendar.autoupdatingCurrent
        let requestedDate = cal.startOfDay(for: selectedDate)
        let startedAt = Date()
        logContentSnapshot("refreshData started for \(requestedDate)")
        updateCurrentGpxShareURL()
        GPXManager.shared.getAvailableDates { availableKeys, earliest, latest in
            self.availableDayKeys = availableKeys
            if let earliestDate = earliest, let latestDate = latest {
                let normEarliest = cal.startOfDay(for: earliestDate)
                let normLatest = cal.startOfDay(for: latestDate)
                self.minDate = min(normEarliest, cal.startOfDay(for: self.selectedDate))
                self.maxDate = max(normLatest, cal.startOfDay(for: self.selectedDate))
                TimelineDataStore.shared.maintainThreeDayBuffer(for: cal.startOfDay(for: self.selectedDate), minDate: self.minDate, maxDate: self.maxDate)
                LogManager.shared.logData(
                    context: "ContentView",
                    content: "Date range refreshed for \(requestedDate). availableDays=\(availableKeys.count), minDate=\(earliestDate), maxDate=\(latestDate)",
                    verbosity: 5
                )
            } else {
                LogManager.shared.logData(
                    context: "ContentView",
                    content: "Date range refresh returned empty range for \(requestedDate).",
                    verbosity: 5
                )
            }
        }
        TimelineDataStore.shared.loadTimeline(for: requestedDate, forceRefresh: true) { loadedObjects in
            guard cal.isDate(self.selectedDate, inSameDayAs: requestedDate) else {
                LogManager.shared.logData(
                    context: "ContentView",
                    content: "Discarded stale refreshData callback for \(requestedDate); current selectedDate is \(self.selectedDate).",
                    verbosity: 4
                )
                return
            }
            self.timelineObjects = loadedObjects
            self.centerAllData()
            let elapsed = Date().timeIntervalSince(startedAt)
            let trackCount = loadedObjects.filter { $0.type == .track }.count
            let waypointCount = loadedObjects.filter { $0.type == .waypoint }.count
            let totalTrackPoints = loadedObjects
                .filter { $0.type == .track }
                .flatMap(\.identifiableCoordinates)
                .reduce(0) { $0 + $1.coordinates.count }
            LogManager.shared.logData(
                context: "ContentView",
                content: "refreshData finished for \(requestedDate) in \(String(format: "%.3f", elapsed))s. objects=\(loadedObjects.count), tracks=\(trackCount), waypoints=\(waypointCount), totalTrackPoints=\(totalTrackPoints), currentSelectedDate=\(selectedDate), \(ResourceDiagnostics.memorySnapshot()), network={\(NetworkDiagnostics.shared.snapshot())}",
                verbosity: 4
            )
        }
        TimelineDataStore.shared.maintainThreeDayBuffer(for: requestedDate, minDate: minDate, maxDate: maxDate)
    }

    private func logContentSnapshot(_ reason: String, verbosity: Int = 4) {
        let trackCount = timelineObjects.filter { $0.type == .track }.count
        let waypointCount = timelineObjects.filter { $0.type == .waypoint }.count
        let totalTrackPoints = timelineObjects
            .filter { $0.type == .track }
            .flatMap(\.identifiableCoordinates)
            .reduce(0) { $0 + $1.coordinates.count }

        let snapshot = "\(reason). scenePhase=\(scenePhase), selectedDate=\(selectedDate), objects=\(timelineObjects.count), tracks=\(trackCount), waypoints=\(waypointCount), totalTrackPoints=\(totalTrackPoints), selectedObject=\(selectedTimelineObjectID?.uuidString ?? "nil"), selectedGroups=\(selectedGroupIDs.count), settingsSheet=\(showSettings), organizePrompt=\(showOrganizePrompt), editMode=\(isEditMode), selectedEditItems=\(selectedEditItems.count), mapPanelHeight=\(optionalCGFloatDescription(mapPanelHeight)), lastMapSize=\(sizeDescription(lastMapSize)), \(ResourceDiagnostics.memorySnapshot()), network={\(NetworkDiagnostics.shared.snapshot())}"
        DiagnosticsStateStore.shared.update(section: "ContentView", detail: snapshot)
        LogManager.shared.logData(
            context: "ContentView",
            content: snapshot,
            verbosity: verbosity
        )
    }

    private func optionalCGFloatDescription(_ value: CGFloat?) -> String {
        guard let value else { return "nil" }
        return String(format: "%.1f", value)
    }

    private func sizeDescription(_ size: CGSize) -> String {
        "\(String(format: "%.1f", size.width))x\(String(format: "%.1f", size.height))"
    }
    
    private func handleVisitEdit(timelineObject: TimelineObject, place: Place?, wasUnknown: Bool, forDate editDate: Date? = nil) {
        let targetDate = editDate ?? selectedDate
        if wasUnknown, let place = place {
            let matchingObjects = timelineObjects.filter { obj in
                guard obj.type == .waypoint, obj.id != timelineObject.id else { return false }
                
                if let objPoint = obj.points.first, let targetPoint = timelineObject.points.first,
                   GPXUtils.arePointsTheSame(objPoint, targetPoint, confidenceLevel: 3) {
                    return false
                }
                
                guard obj.isUnknownPlace else { return false }
                
                if let coord = obj.identifiableCoordinates.first?.coordinates.first {
                    if let polygonPoints = place.perimeterPolygonPoints, polygonPoints.count >= 3 {
                        let polygon = polygonPoints.map { ($0.latitude, $0.longitude) }
                        return CoordinateConverter.pointInPolygon(lat: coord.latitude, lng: coord.longitude, polygon: polygon)
                    }
                    let clCoord = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
                    let clPlaceCoord = CLLocation(latitude: place.centerCoordinate.latitude, longitude: place.centerCoordinate.longitude)
                    return clCoord.distance(from: clPlaceCoord) <= place.radius
                }
                return false
            }
            
            if SettingsManager.shared.suggestApplyToOtherPlaces && !matchingObjects.isEmpty {
                bulkApplyContext = BulkApplyContext(place: place, originalObject: timelineObject, matchingObjects: matchingObjects)
            }
        }
        
        TimelineDataStore.shared.invalidate(for: targetDate)
        refreshData()
        centerAllData()
    }
    
    private func checkForRootGpxFiles() {
        guard SettingsManager.shared.askToOrganizeGpxFiles else { return }
        let files = FileManagerUtil.shared.gpxFilesInRoot()
        if !files.isEmpty {
            rootGpxCount = files.count
            showOrganizePrompt = true
        }
    }

    private func updateCurrentGpxShareURL() {
        let resolvedURL = GPXManager.shared.resolvedFileURL(forDate: selectedDate)
        currentGpxShareURL = FileManager.default.fileExists(atPath: resolvedURL.path) ? resolvedURL : nil
    }

    // MARK: - Group Actions (Edit Mode: Save, Edit Metadata, Ungroup)

    private func commitGroupEdit(context: GroupEditorContext, name: String?, icon: String?) {
        let targetDate = context.fileDate

        if let groupId = context.existingGroupId {
            GPXManager.shared.updateSavedGroupMetadata(
                groupId: groupId,
                newName: name,
                newIcon: icon,
                forDate: targetDate
            ) { success in
                DispatchQueue.main.async {
                    self.exitEditMode()
                    if !success {
                        self.mergeErrorMessage = "Failed to update group details in GPX file."
                        self.showMergeError = true
                    }
                    TimelineDataStore.shared.invalidate(for: targetDate)
                    self.refreshData()
                }
            }
        } else {
            guard context.items.count >= 2 else { return }
            let (waypoints, tracks) = MergeHelpers.collectItemsForDeletion(from: context.items)
            let newGroupId = String(UUID().uuidString.prefix(8))
            GPXManager.shared.updateGroupMembership(
                groupId: newGroupId,
                groupName: name,
                groupIcon: icon,
                waypoints: waypoints,
                tracks: tracks,
                forDate: targetDate
            ) { success in
                DispatchQueue.main.async {
                    self.exitEditMode()
                    if !success {
                        self.mergeErrorMessage = "Failed to save group into GPX file."
                        self.showMergeError = true
                    }
                    TimelineDataStore.shared.invalidate(for: targetDate)
                    self.refreshData()
                }
            }
        }
    }

    private func performRemoveFromGroup(items: [TimelineObject], forDate date: Date) {
        let groupedItems = items.filter { !($0.groupId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) }
        guard !groupedItems.isEmpty else { return }
        let (waypoints, tracks) = MergeHelpers.collectItemsForDeletion(from: groupedItems)
        GPXManager.shared.removeItemsFromGroup(waypoints: waypoints, tracks: tracks, forDate: date) { success in
            DispatchQueue.main.async {
                self.exitEditMode()
                if !success {
                    self.mergeErrorMessage = "Failed to ungroup selected item(s) in GPX file."
                    self.showMergeError = true
                }
                TimelineDataStore.shared.invalidate(for: date)
                self.refreshData()
            }
        }
    }

    private func performAddVisitSave(newWaypoint: GPXWaypoint, forDate targetDate: Date) {
        GPXManager.shared.addWaypoint(newWaypoint, forDate: targetDate) { success in
            DispatchQueue.main.async {
                self.exitEditMode()
                if success {
                    self.draftNewVisitObject = nil
                } else {
                    self.saveErrorMessage = "Failed to add visit to GPX file."
                    self.showSaveError = true
                }
                TimelineDataStore.shared.invalidate(for: targetDate)
                self.refreshData()
                self.centerAllData()
            }
        }
    }

    private func performAddTrackSave(newTrack: GPXTrack, forDate targetDate: Date) {
        GPXManager.shared.addTrack(newTrack, forDate: targetDate) { success in
            DispatchQueue.main.async {
                self.exitEditMode()
                if success {
                    self.draftNewTrackObject = nil
                    NotificationManager.shared.updateOrCancelUnknownTrackNotification(forDate: targetDate)
                } else {
                    self.saveErrorMessage = "Failed to add track to GPX file."
                    self.showSaveError = true
                }
                TimelineDataStore.shared.invalidate(for: targetDate)
                self.refreshData()
                self.centerAllData()
            }
        }
    }

    // MARK: - Edit Mode

    private func toggleEditMode() {
        withAnimation(.easeInOut(duration: 0.25)) {
            if isEditMode {
                exitEditMode()
            } else {
                isEditMode = true
                selectedEditItems.removeAll()
                selectedTimelineObjectID = nil
                selectedGroupIDs = []
                for idx in timelineObjects.indices {
                    timelineObjects[idx].selected = false
                }
            }
        }
    }

    private func exitEditMode() {
        isEditMode = false
        selectedEditItems.removeAll()
        selectedTimelineObjectID = nil
        selectedGroupIDs = []
        for idx in timelineObjects.indices {
            timelineObjects[idx].selected = false
        }
    }

    private func syncEditSelectionToMap(_ selection: Set<UUID>) {
        selectedTimelineObjectID = nil
        selectedGroupIDs = selection
        for idx in timelineObjects.indices {
            timelineObjects[idx].selected = selection.contains(timelineObjects[idx].id)
        }

        if selection.isEmpty {
            centerAllData()
            return
        }

        let allCoordinates = timelineObjects
            .filter { selection.contains($0.id) }
            .flatMap { $0.identifiableCoordinates.flatMap { $0.coordinates } }
        if !allCoordinates.isEmpty {
            withAnimation(.easeInOut(duration: 0.4)) {
                recenterOn(coordinates: allCoordinates, mapSize: lastMapSize)
            }
        }
    }

    private func performBulkDelete() {
        let selectedItems = pendingActionSnapshotItems.isEmpty
            ? timelineObjects.filter { selectedEditItems.contains($0.id) }
            : pendingActionSnapshotItems
        let targetDate = pendingActionFileDate
        guard !selectedItems.isEmpty else { return }

        let (waypoints, tracks) = MergeHelpers.collectItemsForDeletion(from: selectedItems)
        pendingActionSnapshotItems = []
        GPXManager.shared.deleteItems(waypointsToDelete: waypoints, tracksToDelete: tracks, forDate: targetDate) { success in
            DispatchQueue.main.async {
                self.exitEditMode()
                if !success {
                    self.mergeErrorMessage = "Failed to match the selected items in the file. The file may have been modified. Please refresh and try again."
                    self.showMergeError = true
                }
                TimelineDataStore.shared.invalidate(for: targetDate)
                self.refreshData()
                self.centerAllData()
            }
        }
    }

    private func performMergeTrackSave(updatedTrack: GPXTrack) {
        let selectedItems = pendingActionSnapshotItems
        let targetDate = pendingActionFileDate
        guard !selectedItems.isEmpty else {
            self.mergeErrorMessage = "Merge aborted because the original selection could not be found."
            self.showMergeError = true
            return
        }
        let (waypoints, tracks) = MergeHelpers.collectItemsForDeletion(from: selectedItems)
        pendingActionSnapshotItems = []

        GPXManager.shared.replaceItems(
            deleteWaypoints: waypoints,
            deleteTracks: tracks,
            addWaypoint: nil,
            addTrack: updatedTrack,
            forDate: targetDate
        ) { success in
            DispatchQueue.main.async {
                self.exitEditMode()
                if success {
                    self.mergedTrackTimelineObject = nil
                    NotificationManager.shared.updateOrCancelUnknownTrackNotification(forDate: targetDate)
                } else {
                    self.mergeErrorMessage = "Merge failed. The selected items could not be reliably matched in the file. This usually happens if the file was modified in the background. Please refresh and try again."
                    self.showMergeError = true
                }
                TimelineDataStore.shared.invalidate(for: targetDate)
                self.refreshData()
                self.centerAllData()
            }
        }
    }

    private func performMergeVisitSave(updatedWaypoint: GPXWaypoint) {
        let selectedItems = pendingActionSnapshotItems
        let targetDate = pendingActionFileDate
        guard !selectedItems.isEmpty else {
            self.mergeErrorMessage = "Merge aborted because the original selection could not be found."
            self.showMergeError = true
            return
        }
        let (waypoints, tracks) = MergeHelpers.collectItemsForDeletion(from: selectedItems)
        pendingActionSnapshotItems = []

        GPXManager.shared.replaceItems(
            deleteWaypoints: waypoints,
            deleteTracks: tracks,
            addWaypoint: updatedWaypoint,
            addTrack: nil,
            forDate: targetDate
        ) { success in
            DispatchQueue.main.async {
                self.exitEditMode()
                if success {
                    self.mergedVisitTimelineObject = nil
                } else {
                    self.mergeErrorMessage = "Merge failed. The selected items could not be reliably matched in the file. This usually happens if the file was modified in the background. Please refresh and try again."
                    self.showMergeError = true
                }
                TimelineDataStore.shared.invalidate(for: targetDate)
                self.refreshData()
                self.centerAllData()
            }
        }
    }

    @discardableResult
    private func checkPendingNotification() -> Bool {
        if let userInfo = NotificationManager.shared.pendingUnknownPlaceUserInfo {
            NotificationManager.shared.pendingUnknownPlaceUserInfo = nil
            handleIncomingUnknownPlaceNotification(userInfo: userInfo)
            return true
        }
        if let userInfo = NotificationManager.shared.pendingUnknownTrackUserInfo {
            NotificationManager.shared.pendingUnknownTrackUserInfo = nil
            handleIncomingUnknownTrackNotification(userInfo: userInfo)
            return true
        }
        if let recapDate = NotificationManager.shared.pendingDailyRecapDate {
            NotificationManager.shared.pendingDailyRecapDate = nil
            handleIncomingDailyRecapNotification(date: recapDate)
            return true
        }
        return false
    }

    private func prepareForNotificationNavigation(to targetDate: Date) -> Date {
        let cal = Calendar.autoupdatingCurrent
        let targetDay = cal.startOfDay(for: targetDate)
        showSettings = false
        showOrganizePrompt = false
        showCalendarPicker = false
        groupEditorContext = nil
        showMergeTypePicker = false
        showMergeVisitLocationPicker = false
        pendingSplitItem = nil
        exitEditMode()

        if targetDay < cal.startOfDay(for: minDate) {
            minDate = targetDay
        }
        if targetDay > cal.startOfDay(for: maxDate) {
            maxDate = targetDay
        }
        selectedDate = targetDay
        updateCurrentGpxShareURL()
        return targetDay
    }

    private func handleIncomingDailyRecapNotification(date: Date) {
        let targetDay = prepareForNotificationNavigation(to: date)
        LogManager.shared.logData(context: "ContentView", content: "Handling daily recap notification for date: \(targetDay)", verbosity: 3)

        TimelineDataStore.shared.loadTimeline(for: targetDay, forceRefresh: true) { loadedObjects in
            guard Calendar.autoupdatingCurrent.isDate(self.selectedDate, inSameDayAs: targetDay) else { return }
            self.timelineObjects = loadedObjects
            self.centerAllData()
        }
        TimelineDataStore.shared.maintainThreeDayBuffer(for: targetDay, minDate: minDate, maxDate: maxDate)
    }

    private func handleIncomingUnknownPlaceNotification(userInfo: [AnyHashable: Any]) {
        guard let timestampVal = userInfo["waypointTimestamp"] as? TimeInterval else { return }
        let targetDate = Date(timeIntervalSince1970: timestampVal)
        let targetDay = prepareForNotificationNavigation(to: targetDate)
        
        LogManager.shared.logData(context: "ContentView", content: "Handling unknown place notification for timestamp: \(targetDate)", verbosity: 3)
        
        TimelineDataStore.shared.loadTimeline(for: targetDay, forceRefresh: true) { loadedObjects in
            guard Calendar.autoupdatingCurrent.isDate(self.selectedDate, inSameDayAs: targetDay) else { return }
            self.timelineObjects = loadedObjects
            self.centerAllData()
            
            let matchingObj = loadedObjects.first(where: { obj in
                guard obj.type == .waypoint, let start = obj.startDate else { return false }
                return abs(start.timeIntervalSince(targetDate)) < unknownPlaceDeepLinkTimeThreshold
            }) ?? loadedObjects.first(where: { obj in
                guard obj.type == .waypoint, let start = obj.startDate else { return false }
                return abs(start.timeIntervalSince(targetDate)) < 60.0 && obj.isUnknownPlace
            })
            
            if let matchingObj {
                self.notificationEditFileDate = targetDay
                self.editingWaypointFromNotification = matchingObj
                LogManager.shared.logData(context: "ContentView", content: "Deep-linked to EditVisitView for waypoint: \(matchingObj.id)", verbosity: 3)
            } else {
                LogManager.shared.logData(context: "ContentView", content: "Failed to find matching waypoint in loaded timeline for \(targetDate)", verbosity: 2)
            }
        }
        TimelineDataStore.shared.maintainThreeDayBuffer(for: targetDay, minDate: minDate, maxDate: maxDate)
    }

    private func handleIncomingUnknownTrackNotification(userInfo: [AnyHashable: Any]) {
        let targetDate: Date
        if let fileTimestamp = userInfo["fileDateTimestamp"] as? TimeInterval {
            targetDate = Date(timeIntervalSince1970: fileTimestamp)
        } else if let trackTimestamp = userInfo["trackTimestamp"] as? TimeInterval {
            targetDate = Date(timeIntervalSince1970: trackTimestamp)
        } else {
            targetDate = Date()
        }
        
        let trackTimestamp = userInfo["trackTimestamp"] as? TimeInterval
        let targetDay = prepareForNotificationNavigation(to: targetDate)
        
        LogManager.shared.logData(context: "ContentView", content: "Handling unknown track notification for date: \(targetDay), trackTimestamp: \(String(describing: trackTimestamp))", verbosity: 3)
        
        TimelineDataStore.shared.loadTimeline(for: targetDay, forceRefresh: true) { loadedObjects in
            guard Calendar.autoupdatingCurrent.isDate(self.selectedDate, inSameDayAs: targetDay) else { return }
            self.timelineObjects = loadedObjects
            self.centerAllData()
            
            let unknownTracks = loadedObjects.filter { obj in
                guard obj.type == .track else { return false }
                let type = obj.trackType?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return type.isEmpty || type.caseInsensitiveCompare("unknown") == .orderedSame
            }
            
            var matchingTrack: TimelineObject? = nil
            if let trackTimestamp = trackTimestamp {
                let trackDate = Date(timeIntervalSince1970: trackTimestamp)
                matchingTrack = unknownTracks.first(where: { obj in
                    guard let start = obj.startDate else { return false }
                    return abs(start.timeIntervalSince(trackDate)) < 60.0
                })
            }
            
            if matchingTrack == nil {
                matchingTrack = unknownTracks.first
            }
            
            if let targetTrack = matchingTrack {
                self.notificationEditFileDate = targetDay
                self.editingTrackFromNotification = targetTrack
                LogManager.shared.logData(context: "ContentView", content: "Deep-linked to EditTrackView for track: \(targetTrack.id)", verbosity: 3)
            } else {
                LogManager.shared.logData(context: "ContentView", content: "Failed to find matching unknown track in loaded timeline for \(targetDay)", verbosity: 2)
            }
        }
        TimelineDataStore.shared.maintainThreeDayBuffer(for: targetDay, minDate: minDate, maxDate: maxDate)
    }
}

private struct MapTimelineHandleView: View {
    let isMapCollapsed: Bool

    var body: some View {
        ZStack {
            Color.clear

            VStack(spacing: 2) {
                Capsule()
                    .fill(Color.primary.opacity(0.55))
                    .frame(width: 44, height: 5)
                    .shadow(color: .black.opacity(0.22), radius: 2, x: 0, y: 1)

                if isMapCollapsed {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
        .contentShape(Rectangle())
        .accessibilityElement()
        .accessibilityLabel(isMapCollapsed ? "Show map" : "Resize map and timeline")
        .accessibilityHint("Drag vertically to adjust the map and timeline split")
    }
}

public func formatDateToHoursMinutes(_ date: Date, timeZone: TimeZone = .current) -> String {
    let formatter = DateFormatter()
    formatter.dateFormat = "HH:mm"
    formatter.timeZone = timeZone
    return formatter.string(from: date)
}

public func calculateSpan(for coordinates: [CLLocationCoordinate2D], mapSize: CGSize = .zero, buttonInset: CGFloat = 0) -> MKCoordinateSpan {
    guard let baseRegion = MapGeometryUtils.boundingRegion(
        for: coordinates,
        paddingFactor: 1.0,
        minLatitudeDelta: 0.001,
        minLongitudeDelta: 0.001,
        singlePointLatitudeDelta: 0.005,
        singlePointLongitudeDelta: 0.005
    ) else {
        return MKCoordinateSpan(latitudeDelta: 0.05, longitudeDelta: 0.05)
    }

    let rawLatDelta = max(baseRegion.span.latitudeDelta, 0.001)
    let rawLonDelta = max(baseRegion.span.longitudeDelta, 0.001)

    // If we know the map size, scale to account for button insets on all edges
    if mapSize.width > 0, mapSize.height > 0, buttonInset > 0 {
        let normalPadding = buttonInset * 2
        
        // Determine horizontal and vertical padding dynamically
        let verticalPadding: CGFloat
        let hStart = normalPadding * 2.0
        let hEnd = normalPadding
        if mapSize.height >= hStart {
            verticalPadding = normalPadding
        } else if mapSize.height <= hEnd {
            verticalPadding = 0
        } else {
            verticalPadding = mapSize.height - normalPadding
        }

        let horizontalPadding: CGFloat
        if mapSize.width >= hStart {
            horizontalPadding = normalPadding
        } else if mapSize.width <= hEnd {
            horizontalPadding = 0
        } else {
            horizontalPadding = mapSize.width - normalPadding
        }

        let usableWidth = max(mapSize.width - horizontalPadding, 1)
        let usableHeight = max(mapSize.height - verticalPadding, 1)
        let lonScale = mapSize.width / usableWidth
        let latScale = mapSize.height / usableHeight
        return MKCoordinateSpan(
            latitudeDelta: min(MapGeometryUtils.maxSafeLatitudeDelta, rawLatDelta * latScale * mapAutoZoomPaddingFactor),
            longitudeDelta: min(MapGeometryUtils.maxSafeLongitudeDelta, rawLonDelta * lonScale * mapAutoZoomPaddingFactor)
        )
    }

    // Fallback: uniform padding
    return MKCoordinateSpan(
        latitudeDelta: min(MapGeometryUtils.maxSafeLatitudeDelta, rawLatDelta * mapSelectionPaddingFactor),
        longitudeDelta: min(MapGeometryUtils.maxSafeLongitudeDelta, rawLonDelta * mapSelectionPaddingFactor)
    )
}

extension Date {
    func startOfDay() -> Date {
        return Calendar.current.startOfDay(for: self)
    }
}

struct GpxOrganizePromptView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.duoDismiss) private var duoDismiss
    @State private var rememberChoice = false
    
    let fileCount: Int
    let onOrganize: (Bool) -> Void
    let onDismiss: (Bool) -> Void

    private func dismissView() {
        if let duoDismiss {
            duoDismiss()
        } else {
            dismiss()
        }
    }
    
    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "folder.badge.gearshape")
                .font(.system(size: 40))
                .foregroundColor(.blue)
            
            Text("Organize GPX Files")
                .font(.headline)
            
            Text("\(fileCount) GPX file\(fileCount == 1 ? "" : "s") found in the main folder. Would you like to organize them into year folders?")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
            
            Toggle("Remember my choice", isOn: $rememberChoice)
                .padding(.horizontal, 30)
            
            HStack(spacing: 16) {
                Button("Not Now") {
                    onDismiss(rememberChoice)
                    dismissView()
                }
                .buttonStyle(.bordered)
                
                Button("Organize") {
                    onOrganize(rememberChoice)
                    dismissView()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding()
    }
}

#Preview {
    ContentView()
        .environmentObject(LocationManager())
}

struct ErrorBannerModifier: ViewModifier {
    @Binding var isPresented: Bool
    let message: String
    @State private var autoDismissTask: Task<Void, Never>?
    
    func body(content: Content) -> some View {
        ZStack(alignment: .top) {
            content
            
            if isPresented {
                VStack(spacing: 8) {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.yellow)
                        Text("Action Failed")
                            .font(.headline)
                            .foregroundColor(.white)
                        Spacer()
                        Button(action: {
                            autoDismissTask?.cancel()
                            withAnimation {
                                isPresented = false
                            }
                        }) {
                            Image(systemName: "xmark")
                                .foregroundColor(.white)
                                .padding(4)
                        }
                    }
                    
                    Text(message)
                        .font(.subheadline)
                        .foregroundColor(.white)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    
                    Button(action: openLogsFolder) {
                        Text("Open Logs Folder")
                            .font(.caption.bold())
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.2))
                            .cornerRadius(6)
                            .foregroundColor(.white)
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding()
                .background(Color.red.opacity(0.9))
                .cornerRadius(12)
                .shadow(radius: 5)
                .padding(.horizontal)
                .padding(.top, 50)
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(100)
                .onAppear {
                    scheduleAutoDismiss()
                }
                .onChange(of: message) { _, _ in
                    scheduleAutoDismiss()
                }
                .onDisappear {
                    autoDismissTask?.cancel()
                }
            }
        }
    }

    private func scheduleAutoDismiss() {
        autoDismissTask?.cancel()
        autoDismissTask = Task {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation {
                    isPresented = false
                }
            }
        }
    }
    
    private func openLogsFolder() {
        let logsDirectory = FileManagerUtil.shared.getAppLogsDirectory()
        FileManagerUtil.shared.openFolderInFilesApp(logsDirectory)
    }
}

extension View {
    func errorBanner(isPresented: Binding<Bool>, message: String) -> some View {
        self.modifier(ErrorBannerModifier(isPresented: isPresented, message: message))
    }
}
