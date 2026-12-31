import SwiftUI
import CoreLocation
import CoreGPX
import CoreMotion
import UserNotifications
import WidgetKit

class LocationManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    private var locationManager = CLLocationManager()
    @Published var currentFilteredLocation: CLLocation?
    @Published var currentRawLocation: CLLocation?
    @Published var dataHasBeenUpdated: Bool = false
    @Published var heading: Double = 0.0
    @Published var authorizationStatus: CLAuthorizationStatus = .notDetermined
    @Published var accuracyAuthorization: CLAccuracyAuthorization = .fullAccuracy
    private var lastRawHeading: Double?

    var hasBasicLocationPermission: Bool {
        authorizationStatus == .authorizedWhenInUse || authorizationStatus == .authorizedAlways
    }

    private enum BootstrapState {
        case loading
        case ready
    }

    private var previousSavedLocation: CLLocation?
    private var previousSavedLocationTimestamp: Date?
    private var currentStationaryPlaceId: String?
    private var currentTrackingMode: LocationUpdateType = .stationary
    private var bootstrapState: BootstrapState = .loading
    private var bootstrapGeneration: UInt64 = 0
    private var anchorMutationGeneration: UInt64 = 0
    private var pendingBootstrapLocation: CLLocation?
    private var locationUpdateTimer: Timer?
    private var customDistanceFilter: CLLocationDistance = 60
    private var currentDate: Date?
    private var minimumUpdateInterval: TimeInterval { TimeInterval(SettingsManager.shared.minimumUpdateInterval) }
    private let persistedTrackingAnchorKey = "lastSavedTrackingAnchor"
    
    // Constants for timers and thresholds
    private let movingDistanceFilterConstant: CLLocationDistance = 20
    private let stationaryDistanceFilterConstant: CLLocationDistance = 60
    private let midnightUpdateGracePeriod: TimeInterval = 10
    private let deadMansSwitchTriggerTime: TimeInterval = 300
    private let notificationResetTimerInterval: TimeInterval = 180
    private let locationUpdateDebounceInterval: TimeInterval = 1.0
    private let locationHistoryMaxSize = 20
    private let filteredPositionQueueMaxSize = 10
    private let gpxAppendDebounceInterval: TimeInterval = 1.0
    private var lastUpdateTimestamp: Date?
    private let motionActivityManager = CMMotionActivityManager()
    private let motionManager = CMMotionManager()
    private var latestActivity: CMMotionActivity?
    private let pedometer = CMPedometer()
    private var lastPedometerCheckDate: Date?
    private let lastPedometerCheckDateKey = "lastPedometerCheckDate"
    private var isUpdatingStationarySteps = false
    private var midnightTimer: Timer?
    private var lastMidnightUpdateDate: Date?
    private var isMidnightUpdateInProgress: Bool = false
    private var stationaryStepsUpdateTimer: Timer?
    private let userDefaults = UserDefaults(suiteName: "group.DeltaCygniLabs.Life2Gpx")
    private var lastAppendCall: Date?
    private var notificationResetTimer: Timer?
    private var lastBackgroundTaskCheck: Date = Date.distantPast
    private var locationManagerCallCount = 0
    private var lastLocationManagerCallTimestamp: Date?
    private var locationHistory: [(location: CLLocation, receivedAt: Date)] = []
    private let locationHistoryLock = NSLock()
    private var filteredByPositionQueue: [CLLocation] = []
    private var lastSkippedLocation: CLLocation?
    private var lastWorkoutCheckTime: Date = Date.distantPast
    private let movingWorkoutCheckInterval: TimeInterval = 60.0
    private let notificationQueue = DispatchQueue(label: "com.DeltaCygniLabs.Life2Gpx.LocationManager.notifications", qos: .utility)


    override init() {
        super.init()
        LogManager.shared.logData(context: "LocationManagerInit", content: "Initializing LocationManager.", verbosity: 3)
        locationManager.delegate = self
        authorizationStatus = locationManager.authorizationStatus
        accuracyAuthorization = locationManager.accuracyAuthorization

        let shouldRequestNotificationAuth = SettingsManager.shared.hasCompletedOnboarding
        notificationQueue.async {
            let center = UNUserNotificationCenter.current()
            center.removeDeliveredNotifications(withIdentifiers: ["DeadMansSwitch"])
            if shouldRequestNotificationAuth {
                center.requestAuthorization(options: [.alert, .sound]) { granted, error in
                    if let error = error {
                        print("Notification permission request error: \(error)")
                    }
                }
            }
        }
        
        if let savedTimestamp = UserDefaults.standard.object(forKey: "lastUpdateTimestamp") as? Date {
             lastUpdateTimestamp = savedTimestamp
        }
        if let savedMidnightDate = UserDefaults.standard.object(forKey: "lastMidnightUpdateDate") as? Date {
             lastMidnightUpdateDate = savedMidnightDate
        }

        // Pre-configure initial tracking mode from persisted state before starting CoreLocation
        // so stationary restarts do not spike accuracy to .best or tighten the filter to 20m.
        let persistedAnchor = loadPersistedTrackingAnchor()
        let persistedRawType = UserDefaults.standard.string(forKey: "lastUpdateType") ?? ""
        let initialMode = persistedAnchor?.type ?? LocationUpdateType(rawValue: persistedRawType) ?? .stationary
        currentTrackingMode = initialMode
        customDistanceFilter = (initialMode == .moving) ? movingDistanceFilterConstant : stationaryDistanceFilterConstant
        
        if !SettingsManager.shared.disableTracking {
            setupLocationManager()
            if SettingsManager.shared.hasCompletedOnboarding || CMMotionActivityManager.authorizationStatus() == .authorized {
                setupMotionActivityManager()
            }
            scheduleMidnightUpdate()
            scheduleDeadMansSwitchNotification()
            startNotificationResetTimer()
            if SettingsManager.shared.hasCompletedOnboarding {
                WorkoutManager.shared.checkActiveOrRecentWorkouts()
            }
        }
        
        setupPedometer()
        bootstrapTrackingStateFromGPX()
        currentDate = Date()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleTimeZoneDidChange),
            name: .NSSystemTimeZoneDidChange,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func handleTimeZoneDidChange() {
        guard !SettingsManager.shared.disableTracking else { return }
        LogManager.shared.logData(context: "LocationManager", content: "System timezone changed to \(TimeZone.autoupdatingCurrent.identifier); rescheduling midnight update timer.", verbosity: 3)
        DispatchQueue.main.async {
            self.scheduleMidnightUpdate()
        }
    }

    private func persistLastPedometerCheckDate(_ date: Date) {
        self.lastPedometerCheckDate = date
        UserDefaults.standard.set(date, forKey: lastPedometerCheckDateKey)
    }

    private func updateSharedTrackingState(timestamp: Date, type: LocationUpdateType) {
        UserDefaults.standard.set(timestamp, forKey: "lastUpdateTimestamp")
        UserDefaults.standard.set(type.rawValue, forKey: "lastUpdateType")
        if let appGroupDefaults = self.userDefaults {
            appGroupDefaults.set(timestamp, forKey: "lastUpdateTimestamp")
            appGroupDefaults.set(type.rawValue, forKey: "lastUpdateType")
        }
        WidgetSnapshotManager.shared.updateLiveStatus(timestamp: timestamp, type: type)
    }

    private func persistTrackingAnchor(_ anchor: PersistedTrackingAnchor) {
        if let data = try? JSONEncoder().encode(anchor) {
            UserDefaults.standard.set(data, forKey: persistedTrackingAnchorKey)
        }
    }

    private func loadPersistedTrackingAnchor() -> PersistedTrackingAnchor? {
        guard let data = UserDefaults.standard.data(forKey: persistedTrackingAnchorKey) else {
            return nil
        }
        return try? JSONDecoder().decode(PersistedTrackingAnchor.self, from: data)
    }

    private func desiredAccuracy(for mode: LocationUpdateType) -> CLLocationAccuracy {
        switch mode {
        case .moving:
            return SettingsManager.shared.movingLocationAccuracyLevel.clLocationAccuracy
        case .stationary:
            return SettingsManager.shared.stationaryLocationAccuracyLevel.clLocationAccuracy
        }
    }

    /// Loads today's GPX file off the main thread and rehydrates tracking state before evaluating
    /// live location updates, eliminating the startup race that previously wrote "No PreviousLocation" tracks.
    private func bootstrapTrackingStateFromGPX() {
        bootstrapGeneration &+= 1
        let generation = bootstrapGeneration
        bootstrapState = .loading

        let persistedAnchor = loadPersistedTrackingAnchor()
        let persistedRawType = UserDefaults.standard.string(forKey: "lastUpdateType") ?? ""
        let persistedUpdateType = LocationUpdateType(rawValue: persistedRawType)

        GPXManager.shared.loadFile(forDate: Date()) { [weak self] loadedGpxWaypoints, loadedGpxTracks in
            guard let self = self, self.bootstrapGeneration == generation else { return }

            let latestGPXAnchor = TrackingStartupPolicy.latestAnchor(
                waypoints: loadedGpxWaypoints,
                tracks: loadedGpxTracks,
                placeIdLookup: { coordinate in
                    PlaceManager.shared.findPlaceAtCoordinates(for: coordinate)?.placeId
                }
            )

            let resolution = TrackingStartupPolicy.resolveBootstrapState(
                latestGPXAnchor: latestGPXAnchor,
                persistedAnchor: persistedAnchor,
                persistedLastUpdateType: persistedUpdateType
            )

            self.anchorMutationGeneration &+= 1
            self.previousSavedLocation = resolution.anchor?.location
            self.previousSavedLocationTimestamp = resolution.anchor?.timestamp
            self.currentStationaryPlaceId = resolution.anchor?.placeId
            self.currentTrackingMode = resolution.mode
            self.customDistanceFilter = (resolution.mode == .moving)
                ? self.movingDistanceFilterConstant
                : self.stationaryDistanceFilterConstant

            if self.lastUpdateTimestamp == nil, let anchorTimestamp = resolution.anchor?.timestamp {
                self.lastUpdateTimestamp = anchorTimestamp
            }
            if let anchor = resolution.anchor {
                self.persistTrackingAnchor(anchor)
            }

            self.bootstrapState = .ready

            LogManager.shared.logData(
                context: "LocationManager",
                content: "GPX bootstrap ready: mode=\(resolution.mode.rawValue), hasAnchor=\(resolution.anchor != nil), placeId=\(resolution.anchor?.placeId ?? "nil"), filter=\(self.customDistanceFilter)m.",
                verbosity: 3
            )

            guard !SettingsManager.shared.disableTracking else {
                self.pendingBootstrapLocation = nil
                return
            }

            let targetAccuracy = self.desiredAccuracy(for: resolution.mode)
            if self.locationManager.desiredAccuracy != targetAccuracy {
                self.locationManager.desiredAccuracy = targetAccuracy
            }

            if resolution.shouldStartStationaryStepsTimer {
                self.startStationaryStepsUpdateTimer()
            } else {
                self.stopStationaryStepsUpdateTimer()
            }

            if resolution.shouldArmStationaryTimer {
                self.resetLocationUpdateTimer()
            } else {
                self.locationUpdateTimer?.invalidate()
                self.locationUpdateTimer = nil
            }

            if let deferredLocation = self.pendingBootstrapLocation {
                self.pendingBootstrapLocation = nil
                LogManager.shared.logData(
                    context: "LocationManager",
                    content: "Replaying deferred bootstrap location after GPX rehydration.",
                    verbosity: 4
                )
                self.handleValidatedLocation(deferredLocation, functionStartTime: Date(), locationsCount: 1)
            }
        }
    }

    func stopAllTracking() {
        bootstrapGeneration &+= 1
        pendingBootstrapLocation = nil
        locationManager.stopUpdatingLocation()
        locationManager.stopUpdatingHeading()
        motionActivityManager.stopActivityUpdates()
        midnightTimer?.invalidate()
        midnightTimer = nil
        locationUpdateTimer?.invalidate()
        locationUpdateTimer = nil
        stopStationaryStepsUpdateTimer()
        stopNotificationResetTimer()
        
        notificationQueue.async {
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: ["DeadMansSwitch", "UnknownPlaceCheckIn"])
        }
        
        LogManager.shared.logData(context: "LocationManager", content: "All tracking stopped.", verbosity: 2)
    }

    func startAllTracking() {
        setupLocationManager()
        setupMotionActivityManager()
        scheduleMidnightUpdate()
        scheduleDeadMansSwitchNotification()
        startNotificationResetTimer()
        bootstrapTrackingStateFromGPX()
        LogManager.shared.logData(context: "LocationManager", content: "All tracking started.", verbosity: 2)
    }
    private func scheduleMidnightUpdate() {
        midnightTimer?.invalidate()
        midnightTimer = nil
        
        let calendar = Calendar.autoupdatingCurrent
        let now = Date()
        
        guard let triggerDate = MidnightRolloverPolicy.nextMidnightTriggerDate(
            after: now,
            gracePeriod: midnightUpdateGracePeriod,
            calendar: calendar
        ) else { return }
        let adjustedInterval = max(1.0, triggerDate.timeIntervalSince(now))
        
        LogManager.shared.logData(context: "LocationManager", content: "Scheduling midnight update in \(adjustedInterval) seconds (at \(triggerDate)).", verbosity: 4)
        midnightTimer = Timer.scheduledTimer(withTimeInterval: adjustedInterval, repeats: false) { [weak self] _ in
            self?.forceMidnightUpdate()
        }
    }
        
    private func forceMidnightUpdate() {
        let calendar = Calendar.autoupdatingCurrent
        let now = Date()
        
        if let lastMidnight = lastMidnightUpdateDate, calendar.isDate(lastMidnight, inSameDayAs: now) {
            LogManager.shared.logData(context: "LocationManager", content: "ForceMidnightUpdate: Midnight update already performed today (\(lastMidnight)). Skipping duplicate.", verbosity: 3)
            scheduleMidnightUpdate()
            return
        }
        
        if isMidnightUpdateInProgress {
            LogManager.shared.logData(context: "LocationManager", content: "ForceMidnightUpdate: Midnight update already in progress. Skipping duplicate.", verbosity: 3)
            return
        }
        
        if currentFilteredLocation == nil {
            if let lastQueued = filteredByPositionQueue.last {
                currentFilteredLocation = lastQueued
                LogManager.shared.logData(context: "LocationManager", content: "ForceMidnightUpdate: Using last location from filteredByPositionQueue.", verbosity: 4)
            } else if let location = locationManager.location {
                currentFilteredLocation = location
                LogManager.shared.logData(context: "LocationManager", content: "ForceMidnightUpdate: Using last known locationmanager location.", verbosity: 4)
            } else {
                LogManager.shared.logData(context: "LocationManager", content: "ForceMidnightUpdate: No current location available to force update.", verbosity: 2)
                scheduleMidnightUpdate() // Reschedule if we couldn't update
                return
            }
        }
        
        isMidnightUpdateInProgress = true
        currentDate = now
        
        let rawType = UserDefaults.standard.string(forKey: "lastUpdateType") ?? ""
        let updateType = (bootstrapState == .ready)
            ? currentTrackingMode
            : (LocationUpdateType(rawValue: rawType) ?? .stationary)
        LogManager.shared.logData(context: "LocationManager", content: "ForceMidnightUpdate: Forcing update with type: \(updateType.rawValue).", verbosity: 3)
        // Note: lastMidnightUpdateDate is persisted only after appendLocationToFile commits successfully.
        appendLocationToFile(type: updateType, debug: "Midnight Update")
        scheduleMidnightUpdate()
    }
    
    private func scheduleDeadMansSwitchNotification() {
        let isEnabled = SettingsManager.shared.enableDeadMansSwitch
        let triggerTime = deadMansSwitchTriggerTime

        notificationQueue.async {
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: ["DeadMansSwitch"])

            guard isEnabled else {
                return
            }

            let content = UNMutableNotificationContent()
            content.title = "Recording Stopped"
            content.body = "Life2Gpx probably crashed and stopped recording. Tap here to restart it. Sorry!"
            content.sound = .default
            content.interruptionLevel = .timeSensitive

            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: triggerTime, repeats: false) // configured switch time

            let request = UNNotificationRequest(identifier: "DeadMansSwitch", content: content, trigger: trigger)

            center.add(request) { error in
                if let error = error {
                    print("Error scheduling notification: \(error)")
                }
            }
        }
    }

    private func startNotificationResetTimer() {
        notificationResetTimer?.invalidate() // Invalidate any existing timer
        notificationResetTimer = Timer.scheduledTimer(withTimeInterval: notificationResetTimerInterval, repeats: true) { [weak self] _ in
            self?.scheduleDeadMansSwitchNotification()
        }
    }

    private func stopNotificationResetTimer() {
        notificationResetTimer?.invalidate()
        notificationResetTimer = nil
    }

    private func cancelUnknownPlaceCheckInNotification() {
        notificationQueue.async {
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: ["UnknownPlaceCheckIn"])
        }
        LogManager.shared.logData(context: "LocationManager", content: "Cancelled pending UnknownPlaceCheckIn notification.", verbosity: 4)
    }

    private func scheduleUnknownPlaceCheckInNotification(for waypoint: GPXWaypoint) {
        guard SettingsManager.shared.sendNotificationOnUnknownPlace else {
            LogManager.shared.logData(context: "LocationManager", content: "Skip scheduling UnknownPlaceCheckIn: setting is disabled.", verbosity: 4)
            return
        }

        let waypointTime = waypoint.time ?? Date()
        let userInfo: [AnyHashable: Any] = [
            "waypointTimestamp": waypointTime.timeIntervalSince1970,
            "latitude": waypoint.latitude ?? 0.0,
            "longitude": waypoint.longitude ?? 0.0
        ]
        let triggerSeconds = SettingsManager.shared.unknownPlaceNotificationSeconds
        let notificationValue = SettingsManager.shared.unknownPlaceNotificationValue
        let notificationUnit = SettingsManager.shared.unknownPlaceNotificationUnit

        notificationQueue.async {
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: ["UnknownPlaceCheckIn"])

            let content = UNMutableNotificationContent()
            content.title = "Unknown Place Detected"
            content.body = "Tap here to add a name to this unknown place"
            content.sound = .default
            content.interruptionLevel = .timeSensitive
            content.userInfo = userInfo

            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: triggerSeconds, repeats: false)
            let request = UNNotificationRequest(identifier: "UnknownPlaceCheckIn", content: content, trigger: trigger)

            center.add(request) { error in
                if let error = error {
                    LogManager.shared.logData(context: "LocationManager", content: "Error scheduling UnknownPlaceCheckIn: \(error.localizedDescription)", verbosity: 2)
                } else {
                    LogManager.shared.logData(context: "LocationManager", content: "Scheduled UnknownPlaceCheckIn in \(notificationValue) \(notificationUnit) (\(triggerSeconds)s) for waypoint at \(waypointTime).", verbosity: 3)
                }
            }
        }
    }

    private func setupMotionActivityManager() {
        if CMMotionActivityManager.isActivityAvailable() {
            motionActivityManager.startActivityUpdates(to: .main) { [weak self] activity in
                if let activity = activity {
                    LogManager.shared.logMotionData(message: "Real-time update: \(activity.startDate), w:\(activity.walking) r:\(activity.running) c:\(activity.cycling) a:\(activity.automotive) s:\(activity.stationary) u:\(activity.unknown) conf:\(activity.confidence.rawValue)")
                }
                self?.processActivity(activity)
            }
        }
    }
    
    private func setupPedometer() {
        if CMPedometer.isStepCountingAvailable() {
            let now = Date()
            if let savedCheckDate = UserDefaults.standard.object(forKey: lastPedometerCheckDateKey) as? Date {
                // CMPedometer retains up to 7 days of historical step data; clamp to avoid invalid future/stale dates
                let sevenDaysAgo = now.addingTimeInterval(-7 * 86400)
                let clamped = min(max(savedCheckDate, sevenDaysAgo), now)
                lastPedometerCheckDate = clamped
            } else {
                persistLastPedometerCheckDate(now)
            }
        } else {
            print("Step counting not available")
            lastPedometerCheckDate = nil
        }
    }
    private func processActivity(_ activity: CMMotionActivity?) {
        if let activity = activity {
            latestActivity = activity
        }
    }
    
    private func setupLocationManager() {
        LogManager.shared.logData(context: "LocationManager", content: "Setting up location manager.", verbosity: 5)
        locationManager.delegate = self
        let status = locationManager.authorizationStatus
        DispatchQueue.main.async {
            self.authorizationStatus = status
            self.accuracyAuthorization = self.locationManager.accuracyAuthorization
        }

        if status == .notDetermined {
            if SettingsManager.shared.hasCompletedOnboarding {
                locationManager.requestAlwaysAuthorization()
            }
        } else if status == .authorizedWhenInUse || status == .authorizedAlways {
            locationManager.allowsBackgroundLocationUpdates = true
            locationManager.pausesLocationUpdatesAutomatically = false
            locationManager.desiredAccuracy = desiredAccuracy(for: currentTrackingMode)
            //if the filter is set, the background location updates will be absolutely unreliable.
            //https://developer.apple.com/forums/thread/776698?answerId=829420022#829420022
            //maybe it could be set to other values when the app is in the foreground.
            locationManager.distanceFilter = kCLDistanceFilterNone
            locationManager.startUpdatingLocation()
        }

        if let location = locationManager.location {
            CoordinateConverter.updateDeviceLocation(location.coordinate)
        } else {
            CoordinateConverter.restoreLastKnownDeviceLocation(from: nil)
        }
    }

    func refreshAuthorizationStatus() {
        let status = locationManager.authorizationStatus
        let accuracy = locationManager.accuracyAuthorization
        DispatchQueue.main.async {
            self.authorizationStatus = status
            self.accuracyAuthorization = accuracy
        }
    }

    func requestWhenInUseAuthorization() {
        locationManager.delegate = self
        locationManager.requestWhenInUseAuthorization()
    }

    func requestAlwaysAuthorization() {
        locationManager.delegate = self
        locationManager.requestAlwaysAuthorization()
    }

    func requestMotionPermission(completion: @escaping (CMAuthorizationStatus) -> Void) {
        if CMMotionActivityManager.isActivityAvailable() {
            let now = Date()
            motionActivityManager.queryActivityStarting(from: now.addingTimeInterval(-60), to: now, to: .main) { [weak self] _, _ in
                let status = CMMotionActivityManager.authorizationStatus()
                if status == .authorized && !SettingsManager.shared.disableTracking {
                    self?.setupMotionActivityManager()
                }
                completion(status)
            }
        } else {
            DispatchQueue.main.async {
                completion(CMMotionActivityManager.authorizationStatus())
            }
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        let accuracy = manager.accuracyAuthorization
        DispatchQueue.main.async {
            self.authorizationStatus = status
            self.accuracyAuthorization = accuracy
        }
        LogManager.shared.logData(
            context: "LocationManager",
            content: "Location authorization changed: status=\(status.rawValue), fullAccuracy=\(accuracy == .fullAccuracy)",
            verbosity: 3
        )
        if (status == .authorizedWhenInUse || status == .authorizedAlways) && !SettingsManager.shared.disableTracking {
            manager.allowsBackgroundLocationUpdates = true
            manager.pausesLocationUpdatesAutomatically = false
            manager.desiredAccuracy = desiredAccuracy(for: currentTrackingMode)
            manager.distanceFilter = kCLDistanceFilterNone
            manager.startUpdatingLocation()
        }
    }
    
    func startHeadingUpdates() {
        locationManager.startUpdatingHeading()
        LogManager.shared.logData(context: "LocationManager", content: "Started updating heading.", verbosity: 4)
    }

    func stopHeadingUpdates() {
        locationManager.stopUpdatingHeading()
        LogManager.shared.logData(context: "LocationManager", content: "Stopped updating heading.", verbosity: 4)
    }
    
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let functionStartTime = Date()

        for location in locations {
            LogManager.shared.logLocation(location)
        }

        locationManagerCallCount += 1
        LogManager.shared.logData(context: "LocationManager", content: "Function called. Call count: \(locationManagerCallCount).", verbosity: 5)

        guard let newLocation = locations.last else { return }
        guard newLocation.horizontalAccuracy >= 0 else {
            LogManager.shared.logData(context: "LocationManager", content: "Ignoring invalid CLLocation with negative horizontalAccuracy (\(newLocation.horizontalAccuracy)).", verbosity: 4)
            return
        }
        DispatchQueue.main.async {
            self.currentRawLocation = newLocation
        }
        CoordinateConverter.updateDeviceLocation(newLocation.coordinate)
        checkBackgroundTasks()

        if bootstrapState == .loading {
            pendingBootstrapLocation = newLocation
            LogManager.shared.logData(context: "LocationManager", content: "Deferring location update until GPX bootstrap completes.", verbosity: 4)
            return
        }

        handleValidatedLocation(newLocation, functionStartTime: functionStartTime, locationsCount: locations.count)
    }

    private func triggerPeriodicStationaryStepsIfDue() {
        let intervalMinutes = SettingsManager.shared.stationaryStepsUpdateInterval
        if intervalMinutes > 0, let lastCheck = self.lastPedometerCheckDate, Date().timeIntervalSince(lastCheck) >= Double(intervalMinutes * 60) {
            LogManager.shared.logData(context: "LocationManager", content: "Triggering steps update from background location update since we are skipping points.", verbosity: 4)
            self.updateStationarySteps()
        }
    }

    private func handleValidatedLocation(_ newLocation: CLLocation, functionStartTime: Date, locationsCount: Int) {
        let currentTime = Date()

        var shouldProcessThisLocation: Bool
        locationHistoryLock.lock()
        if let lastEntryInHistory = locationHistory.last {
            if currentTime.timeIntervalSince(lastEntryInHistory.receivedAt) > locationUpdateDebounceInterval {
                shouldProcessThisLocation = true
                LogManager.shared.logData(context: "LocationManager", content: "Proceeding: currentTime \(currentTime) > \(locationUpdateDebounceInterval)s after last history item receivedAt \(lastEntryInHistory.receivedAt). Interval: \(String(format: "%.3f", currentTime.timeIntervalSince(lastEntryInHistory.receivedAt)))s.", verbosity: 5)
            } else {
                shouldProcessThisLocation = false
                LogManager.shared.logData(context: "LocationManager", content: "Debouncing: currentTime \(currentTime) NOT > \(locationUpdateDebounceInterval)s after last history item receivedAt \(lastEntryInHistory.receivedAt). Interval: \(String(format: "%.3f", currentTime.timeIntervalSince(lastEntryInHistory.receivedAt)))s.", verbosity: 5)
            }
        } else {
            shouldProcessThisLocation = true
            LogManager.shared.logData(context: "LocationManager", content: "Proceeding: History empty, allowing first entry at \(currentTime).", verbosity: 5)
        }
           
        if shouldProcessThisLocation {
            locationHistory.append((location: newLocation, receivedAt: currentTime))
            if locationHistory.count > locationHistoryMaxSize {
                locationHistory.removeFirst()
            }
            locationHistoryLock.unlock()
            LogManager.shared.logData(context: "LocationManager", content: "Location added to history. LocTS: \(newLocation.timestamp), RecTS: \(currentTime). History size: \(locationHistory.count).", verbosity: 5)
        } else {
            LogManager.shared.logData(context: "LocationManager", content: "Debouncing location update.", verbosity: 5)
            locationHistoryLock.unlock()
            return
        }

           
        let newUpdateDate = Date()
        LogManager.shared.logData(context: "LocationManager", content: "Received location: (\(newLocation.coordinate.latitude), \(newLocation.coordinate.longitude)), HAcc: \(newLocation.horizontalAccuracy), VAcc: \(newLocation.verticalAccuracy), Alt: \(newLocation.altitude), Speed: \(newLocation.speed), Time: \(newLocation.timestamp)", verbosity: 5)

        // Check midnight rollover state using autoupdating calendar so timezone shifts are respected.
        let calendar = Calendar.autoupdatingCurrent
        let midnightDecision = MidnightRolloverPolicy.evaluateLocationArrival(
            now: newUpdateDate,
            lastMidnightUpdateDate: lastMidnightUpdateDate,
            isInProgress: isMidnightUpdateInProgress,
            gracePeriod: midnightUpdateGracePeriod,
            calendar: calendar
        )

        switch midnightDecision {
        case .shouldForce:
            if currentFilteredLocation == nil {
                currentFilteredLocation = newLocation
            }
            LogManager.shared.logData(context: "LocationManager", content: "New day detected without midnight update (after grace period), forcing midnight update.", verbosity: 2)
            forceMidnightUpdate()
            // Wait for midnight anchor to write before appending regular points for the new day.
            return
        case .withinGracePeriod:
            if currentFilteredLocation == nil {
                currentFilteredLocation = newLocation
            }
            LogManager.shared.logData(context: "LocationManager", content: "New day detected within midnight grace period; deferring regular location write until midnight update completes.", verbosity: 4)
            return
        case .inProgress:
            LogManager.shared.logData(context: "LocationManager", content: "Midnight update in progress; deferring regular location write to avoid duplicates.", verbosity: 4)
            return
        case .alreadyDoneToday:
            break
        }

        // Drop stale cached fixes older than the last already-committed GPX element (common right after startUpdatingLocation()).
        if TrackingStartupPolicy.isStaleCachedFix(
            locationTimestamp: newLocation.timestamp,
            lastSavedTimestamp: previousSavedLocationTimestamp,
            now: newUpdateDate
        ) {
            LogManager.shared.logData(
                context: "LocationManager",
                content: "Decision: Skipping stale cached location (locTS: \(newLocation.timestamp) <= lastSavedTS: \(String(describing: previousSavedLocationTimestamp))).",
                verbosity: 4
            )
            triggerPeriodicStationaryStepsIfDue()
            return
        }

        // Default to allow update if no previous timestamp; abs to prevent manual change of dates to distant future completely screwing up the eval.
        let timeSinceLastUpdate = abs(lastUpdateTimestamp.map { newUpdateDate.timeIntervalSince($0) } ?? minimumUpdateInterval + 1)
        LogManager.shared.logData(context: "LocationManager", content: "Time since last update: \(timeSinceLastUpdate) seconds.", verbosity: 5)
        LogManager.shared.logData(context: "LocationManager", content: "Using lastUpdateTimestamp: \(String(describing: lastUpdateTimestamp)) for calculation.", verbosity: 5)

        if let previousSavedLocation = previousSavedLocation
        {
            let distanceFromPrevious = previousSavedLocation.distance(from: newLocation) - max(0, newLocation.horizontalAccuracy)
            LogManager.shared.logData(context: "LocationManager", content: "Distance from previous saved location (adjusted): \(distanceFromPrevious) meters.", verbosity: 5)

            if distanceFromPrevious >= customDistanceFilter && timeSinceLastUpdate >= minimumUpdateInterval
            {
                let suppressedByStationaryPlace: Bool
                if currentTrackingMode == .stationary, let stationaryPlaceId = currentStationaryPlaceId {
                    let matchingIds = Set(PlaceManager.shared.findPlacesAtCoordinates(for: newLocation.coordinate).map(\.placeId))
                    suppressedByStationaryPlace = TrackingStartupPolicy.shouldSuppressMovementInsideStationaryPlace(
                        isStationaryMode: true,
                        stationaryPlaceId: stationaryPlaceId,
                        matchingPlaceIdsAtNewLocation: matchingIds,
                        locationSpeed: newLocation.speed,
                        speedAccuracy: newLocation.speedAccuracy,
                        motion: latestActivity.map(MotionActivitySnapshot.init)
                    )
                } else {
                    suppressedByStationaryPlace = false
                }

                if suppressedByStationaryPlace {
                    self.lastSkippedLocation = newLocation
                    LogManager.shared.logData(
                        context: "LocationManager",
                        content: "Decision: Skipping point (still inside stationary place \(currentStationaryPlaceId ?? "") despite adjusted distance \(String(format: "%.1f", distanceFromPrevious))m).",
                        verbosity: 4
                    )
                    triggerPeriodicStationaryStepsIfDue()
                } else {
                    LogManager.shared.logData(context: "LocationManager", content: "Decision: Adding Moving point. Reason: Distance (\(String(format: "%.1f",distanceFromPrevious))m >= \(customDistanceFilter)m) and Time (\(String(format: "%.1f",timeSinceLastUpdate))s >= \(minimumUpdateInterval)s) thresholds met.", verbosity: 4)
                    self.anchorMutationGeneration &+= 1
                    self.currentStationaryPlaceId = nil
                    adjustSettingsForMovement()
                    currentFilteredLocation = newLocation
                    self.previousSavedLocation = newLocation
                    self.previousSavedLocationTimestamp = newLocation.timestamp
                    appendLocationToFile(type: .moving)
                    lastUpdateTimestamp = newUpdateDate
                    updateSharedTrackingState(timestamp: newUpdateDate, type: .moving)

                    if !self.filteredByPositionQueue.isEmpty {
                        self.filteredByPositionQueue.removeAll()
                        LogManager.shared.logData(context: "LocationManager", content: "Resetting filteredByPositionQueue because a new moving point was added.", verbosity: 4)
                    }
                }
            } else {
                if distanceFromPrevious < customDistanceFilter {
                    self.filteredByPositionQueue.append(newLocation)
                    if self.filteredByPositionQueue.count > filteredPositionQueueMaxSize {
                        self.filteredByPositionQueue.removeFirst()
                    }
                    LogManager.shared.logData(context: "LocationManager", content: "Added location to filteredByPositionQueue. Queue size: \(self.filteredByPositionQueue.count).", verbosity: 4)
                }
                
                self.lastSkippedLocation = newLocation
                
                LogManager.shared.logData(context: "LocationManager", content: "Decision: Skipping point. Reason: Distance (\(String(format: "%.1f",distanceFromPrevious))m < \(customDistanceFilter)m) or Time (\(String(format: "%.1f",timeSinceLastUpdate))s < \(minimumUpdateInterval)s) threshold not met.", verbosity: 5)
                 
                triggerPeriodicStationaryStepsIfDue()
            }
        }
        else
        {
            // Bootstrap finished with no saved anchor in today's GPX (genuinely empty day).
            if timeSinceLastUpdate >= minimumUpdateInterval
            {
                let matchingPlaces = PlaceManager.shared.findPlacesAtCoordinates(for: newLocation.coordinate)
                let persistedRawType = UserDefaults.standard.string(forKey: "lastUpdateType") ?? ""
                let initialType = TrackingStartupPolicy.initialUpdateTypeForEmptyDay(
                    isInsideKnownPlace: !matchingPlaces.isEmpty,
                    persistedLastUpdateType: LocationUpdateType(rawValue: persistedRawType),
                    locationSpeed: newLocation.speed,
                    horizontalAccuracy: newLocation.horizontalAccuracy,
                    motion: latestActivity.map(MotionActivitySnapshot.init)
                )

                self.anchorMutationGeneration &+= 1
                currentFilteredLocation = newLocation
                self.previousSavedLocation = newLocation
                self.previousSavedLocationTimestamp = newLocation.timestamp
                lastUpdateTimestamp = newUpdateDate

                if initialType == .moving {
                    LogManager.shared.logData(context: "LocationManager", content: "Decision: Adding initial Moving point on empty day (movement evidence detected). Time (\(String(format: "%.1f",timeSinceLastUpdate))s >= \(minimumUpdateInterval)s).", verbosity: 4)
                    self.currentStationaryPlaceId = nil
                    adjustSettingsForMovement()
                    appendLocationToFile(type: .moving, debug: "No PreviousLocation")
                    updateSharedTrackingState(timestamp: newUpdateDate, type: .moving)
                } else {
                    LogManager.shared.logData(context: "LocationManager", content: "Decision: Adding initial Stationary waypoint on empty day. Time (\(String(format: "%.1f",timeSinceLastUpdate))s >= \(minimumUpdateInterval)s).", verbosity: 4)
                    self.currentStationaryPlaceId = matchingPlaces.first?.placeId
                    self.currentTrackingMode = .stationary
                    self.customDistanceFilter = stationaryDistanceFilterConstant
                    startStationaryStepsUpdateTimer()
                    let targetAccuracy = desiredAccuracy(for: .stationary)
                    if locationManager.desiredAccuracy != targetAccuracy {
                        locationManager.desiredAccuracy = targetAccuracy
                    }
                    appendLocationToFile(type: .stationary, debug: "Initial Stationary")
                    updateSharedTrackingState(timestamp: newUpdateDate, type: .stationary)
                }

                if !self.filteredByPositionQueue.isEmpty {
                    self.filteredByPositionQueue.removeAll()
                    LogManager.shared.logData(context: "LocationManager", content: "Resetting filteredByPositionQueue after initial empty-day point.", verbosity: 4)
                }
            } else {
                self.lastSkippedLocation = newLocation
                LogManager.shared.logData(context: "LocationManager", content: "Decision: Skipping point. Reason: No previous location saved and Time (\(String(format: "%.1f",timeSinceLastUpdate))s < \(minimumUpdateInterval)s) threshold not met.", verbosity: 5)
            }
        }
        currentDate = newUpdateDate

        let endTime = Date()
        let executionTime = endTime.timeIntervalSince(functionStartTime)
        let executionTimeString = String(format: "%.10f", executionTime)
        let logContent = "Execution time: \(executionTimeString) seconds - Call count: \(locationManagerCallCount)"
        LogManager.shared.logData(context: "LocationUpdate", content: logContent, verbosity: 5)
        
        ResourceTracker.shared.logResourceEvent(
            context: "LocationUpdate", 
            executionTime: executionTime, 
            extraInfo: ["Locations Received": String(locationsCount)]
        )
    }
    private func adjustSettingsForMovement() {
        currentTrackingMode = .moving
        stopStationaryStepsUpdateTimer()
        self.cancelUnknownPlaceCheckInNotification()
        locationManager.stopUpdatingLocation()
        LogManager.shared.logData(context: "LocationManager", content: "Adjusting settings for movement. DistanceFilter: 20m.", verbosity: 4)
        locationManager.desiredAccuracy = SettingsManager.shared.movingLocationAccuracyLevel.clLocationAccuracy
        locationManager.startUpdatingLocation()
        customDistanceFilter = movingDistanceFilterConstant
        resetLocationUpdateTimer()
    }
    
    private func resetLocationUpdateTimer() {
        locationUpdateTimer?.invalidate()
        locationUpdateTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(SettingsManager.shared.stationaryDetectionTimer), repeats: false) { [weak self] _ in
            self?.adjustSettingsForStationary()
        }
    }
    
    private func startStationaryStepsUpdateTimer() {
        stopStationaryStepsUpdateTimer()
        let intervalMinutes = SettingsManager.shared.stationaryStepsUpdateInterval
        if intervalMinutes > 0 {
            stationaryStepsUpdateTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(intervalMinutes * 60), repeats: true) { [weak self] _ in
                self?.updateStationarySteps()
            }
        }
    }

    private func stopStationaryStepsUpdateTimer() {
        stationaryStepsUpdateTimer?.invalidate()
        stationaryStepsUpdateTimer = nil
    }

    private func updateStationarySteps() {
        guard !isUpdatingStationarySteps, let startDate = self.lastPedometerCheckDate else { return }
        let queryEnd = Date()
        guard queryEnd > startDate else { return }
        isUpdatingStationarySteps = true
        
        self.pedometer.queryPedometerData(from: startDate, to: queryEnd) { [weak self] data, error in
            guard let self = self else { return }
            
            if let pedometerData = data, error == nil {
                let steps = pedometerData.numberOfSteps.intValue
                DispatchQueue.main.async {
                    if steps > 0 {
                        LogManager.shared.logData(context: "LocationManager", content: "Stationary steps update: fetched \(steps) steps from \(startDate) to \(queryEnd).", verbosity: 4)
                        var didAttachSteps = false
                        GPXManager.shared.performTransaction(forDate: queryEnd, createBackup: false, mutate: { loadedGpxWaypoints, loadedGpxTracks in
                            if let lastElement = self.getMostRecentGPXElement(waypoints: loadedGpxWaypoints, tracks: loadedGpxTracks) {
                                let existingSteps = Int(lastElement.extensions?["Steps"].text ?? "0") ?? 0
                                let combinedSteps = existingSteps + steps
                                GPXUtils.updateExtension(for: lastElement, with: ["Steps": String(combinedSteps)])
                                didAttachSteps = true
                                return true
                            }
                            return false
                        }, completion: { success in
                            if didAttachSteps && success {
                                self.persistLastPedometerCheckDate(queryEnd)
                            }
                            self.isUpdatingStationarySteps = false
                        })
                    } else {
                        self.persistLastPedometerCheckDate(queryEnd)
                        self.isUpdatingStationarySteps = false
                    }
                }
            } else {
                DispatchQueue.main.async {
                    self.isUpdatingStationarySteps = false
                }
                LogManager.shared.logData(context: "LocationManager", content: "Stationary steps update error: \(error?.localizedDescription ?? "unknown error")", verbosity: 2)
            }
        }
    }
    
    private func adjustSettingsForStationary() {
        anchorMutationGeneration &+= 1
        currentTrackingMode = .stationary
        startStationaryStepsUpdateTimer()
        customDistanceFilter = stationaryDistanceFilterConstant // Reset custom distance filter for stationary
        LogManager.shared.logData(context: "LocationManager", content: "Decision: Adding Stationary point. Reason: Timer expired. Adjusting distance filter to \(customDistanceFilter)m.", verbosity: 4)
        appendLocationToFile(type: .stationary)
        UserDefaults.standard.set(LocationUpdateType.stationary.rawValue, forKey: "lastUpdateType")
        locationManager.stopUpdatingLocation()
        locationManager.desiredAccuracy = SettingsManager.shared.stationaryLocationAccuracyLevel.clLocationAccuracy
        locationManager.startUpdatingLocation()

    }
    
    static func averageLocation(from locations: [CLLocation], timestamp: Date) -> CLLocation? {
        guard !locations.isEmpty else { return nil }
        let count = Double(locations.count)
        let avgLatitude = locations.reduce(0.0) { $0 + $1.coordinate.latitude } / count
        let avgLongitude = locations.reduce(0.0) { $0 + $1.coordinate.longitude } / count
        let avgAltitude = locations.reduce(0.0) { $0 + $1.altitude } / count
        let avgHorizontalAccuracy = locations.reduce(0.0) { $0 + $1.horizontalAccuracy } / count
        let avgVerticalAccuracy = locations.reduce(0.0) { $0 + $1.verticalAccuracy } / count

        let avgCoordinate = CLLocationCoordinate2D(latitude: avgLatitude, longitude: avgLongitude)
        return CLLocation(
            coordinate: avgCoordinate,
            altitude: avgAltitude,
            horizontalAccuracy: avgHorizontalAccuracy,
            verticalAccuracy: avgVerticalAccuracy,
            timestamp: timestamp
        )
    }

    private func appendLocationToFile(type: LocationUpdateType, debug: String = "") {
        let appendGeneration = anchorMutationGeneration
        let isMidnightUpdate = (debug == "Midnight Update")
        guard var location = currentFilteredLocation else {
            print("No location to save")
            LogManager.shared.logData(context: "GPXAppend", content: "Attempting to append point failed: currentFilteredLocation is nil. Type: \(type.rawValue), Debug: '\(debug)'.", verbosity: 2)
            if isMidnightUpdate {
                self.isMidnightUpdateInProgress = false
            }
            return
        }

        if type == .stationary, !filteredByPositionQueue.isEmpty {
            let queueSize = filteredByPositionQueue.count
            LogManager.shared.logData(context: "GPXAppend", content: "Averaging location for stationary point from a queue of \(queueSize) points.", verbosity: 4)
            let timestamp = isMidnightUpdate ? Date() : (filteredByPositionQueue.first?.timestamp ?? Date())
            if let avgLocation = LocationManager.averageLocation(from: filteredByPositionQueue, timestamp: timestamp) {
                location = avgLocation
            }
            if isMidnightUpdate {
                filteredByPositionQueue.removeAll()
                LogManager.shared.logData(context: "GPXAppend", content: "Cleared filteredByPositionQueue after midnight stationary averaging.", verbosity: 4)
            }
        }
        
        let appendAttemptTime = Date()
        let appendId = UUID().uuidString.prefix(8)
        LogManager.shared.logData(context: "GPXAppend", content: "[\(appendId)] Attempting to append point at \(appendAttemptTime). Type: \(type.rawValue), Location: (\(location.coordinate.latitude), \(location.coordinate.longitude)), Debug: '\(debug)'.", verbosity: 3)

        if !isMidnightUpdate, let lastAppend = lastAppendCall {
            let timeSinceLastAppend = appendAttemptTime.timeIntervalSince(lastAppend)
            LogManager.shared.logData(context: "GPXAppend", content: "[\(appendId)] Debounce check: Current time \(appendAttemptTime), lastAppendCall \(String(describing: lastAppendCall)), difference: \(timeSinceLastAppend) seconds.", verbosity: 5)
            if timeSinceLastAppend < gpxAppendDebounceInterval {
                print ("Cowardly refusing to double append – debouncing.")
                LogManager.shared.logData(context: "GPXAppend", content: "[\(appendId)] Debounced append call. Type: \(type.rawValue).", verbosity: 4)
                return
            }
        }
        lastAppendCall = appendAttemptTime

        if type == .stationary {
            self.currentFilteredLocation = location
        }
        
        let dispatchGroup = DispatchGroup()
        var fetchedSteps: Int = 0
        var pedometerErrored: Bool = false
        var pedometerQueryEnd: Date? = nil

        if let startDate = self.lastPedometerCheckDate {
            let queryEnd = Date()
            if queryEnd > startDate {
                pedometerQueryEnd = queryEnd
                dispatchGroup.enter()
                
                self.pedometer.queryPedometerData(from: startDate, to: queryEnd) { data, error in
                    defer {
                        dispatchGroup.leave()
                    }
                    
                    LogManager.shared.logData(context: "GPXAppend", content: "[\(appendId)] Querying pedometer data from \(startDate) to \(queryEnd).", verbosity: 4)
                    if let pedometerData = data, error == nil {
                        fetchedSteps = pedometerData.numberOfSteps.intValue
                    } else {
                        print("Pedometer data error: \(error?.localizedDescription ?? "unknown error")")
                        pedometerErrored = true
                        LogManager.shared.logData(context: "GPXAppend", content: "[\(appendId)] Pedometer data error: \(error?.localizedDescription ?? "unknown error")", verbosity: 2)
                    }
                }
            }
        } else {
            LogManager.shared.logData(context: "GPXAppend", content: "[\(appendId)] No start date for pedometer query.", verbosity: 3)
        }
        
        var windowActivities: [CMMotionActivity] = []
        var departureWindowActivities: [CMMotionActivity] = []
        if CMMotionActivityManager.isActivityAvailable() {
            dispatchGroup.enter()
            let activityQueryTime = location.timestamp
            // We query from 60 seconds prior up to the location timestamp to catch the most recent activity in that window.
            let activityQueryStart = activityQueryTime.addingTimeInterval(-60)
            self.motionActivityManager.queryActivityStarting(from: activityQueryStart, to: activityQueryTime, to: .main) { activities, error in
                defer { dispatchGroup.leave() }
                if let activities = activities, !activities.isEmpty {
                    windowActivities = activities
                    for (index, activity) in activities.enumerated() {
                        let isUsed = (index == activities.count - 1)
                        let reason = isUsed ? "Used because it's the last (most recent) in the window." : "Skipped because a more recent one exists in the window."
                        LogManager.shared.logMotionData(message: "Historical query [loc_ts: \(activityQueryTime)]: act_start: \(activity.startDate), w:\(activity.walking) r:\(activity.running) c:\(activity.cycling) a:\(activity.automotive) s:\(activity.stationary) u:\(activity.unknown) conf:\(activity.confidence.rawValue) -> \(reason)")
                    }
                    self.latestActivity = activities.last
                    LogManager.shared.logData(context: "GPXAppend", content: "[\(appendId)] Fetched historical activity ending at \(activityQueryTime).", verbosity: 4)
                } else if let error = error {
                    LogManager.shared.logMotionData(message: "Historical query [loc_ts: \(activityQueryTime)] error: \(error.localizedDescription)")
                    LogManager.shared.logData(context: "GPXAppend", content: "[\(appendId)] CMMotionActivityManager query error: \(error.localizedDescription)", verbosity: 3)
                } else {
                    LogManager.shared.logMotionData(message: "Historical query [loc_ts: \(activityQueryTime)] returned empty.")
                }
            }

            // When starting movement from stationary, fetch the wider CoreMotion history back to lastSkippedLocation
            // so "Added from stationary" can estimate when movement actually began.
            let settings = SettingsManager.shared
            if type == .moving,
               settings.useLastStationaryAsFirstTrackPoint,
               settings.useActivityToEstimateStationaryStart,
               let lastSkipped = self.lastSkippedLocation {
                let startOfLocDay = Calendar.autoupdatingCurrent.startOfDay(for: activityQueryTime)
                let minLookback = activityQueryTime.addingTimeInterval(-86_400)
                let departureQueryStart = max(lastSkipped.timestamp, max(startOfLocDay, minLookback))
                if departureQueryStart < activityQueryStart {
                    dispatchGroup.enter()
                    self.motionActivityManager.queryActivityStarting(from: departureQueryStart, to: activityQueryTime, to: .main) { activities, error in
                        defer { dispatchGroup.leave() }
                        if let activities = activities, !activities.isEmpty {
                            departureWindowActivities = activities
                            LogManager.shared.logData(context: "GPXAppend", content: "[\(appendId)] Fetched \(activities.count) CoreMotion events for stationary departure estimation (\(departureQueryStart) -> \(activityQueryTime)).", verbosity: 4)
                        } else if let error = error {
                            LogManager.shared.logData(context: "GPXAppend", content: "[\(appendId)] Departure CoreMotion query error: \(error.localizedDescription)", verbosity: 3)
                        }
                    }
                }
            }
        }

        dispatchGroup.notify(queue: .main)
        {
            LogManager.shared.logData(context: "GPXAppend", content: "[\(appendId)] Pedometer query finished. Proceeding with GPX file operations.", verbosity: 4)
            let saveDate = Date()
            let calendar = Calendar.autoupdatingCurrent
            let startOfSaveDay = calendar.startOfDay(for: saveDate)
            var didConsumeSteps = false
            var shouldCancelUnknownPlaceNotification = false
            var waypointForUnknownNotification: GPXWaypoint? = nil
            var reverseGeocodeTarget: (time: Date?, coord: CLLocationCoordinate2D)? = nil
            var shouldRefreshUnknownTrackNotificationAfterAutoMerge = false
            var pendingRuleEvaluation: (track: GPXTrack, prevWp: GPXWaypoint?, nextWp: GPXWaypoint)? = nil
            var shouldNotifyUnknownTracksDirectly = false
            var committedAnchor: PersistedTrackingAnchor? = nil
            var didStartNewTrack = false
            var didSaveStationaryWaypoint = false

            if type == .moving,
               SettingsManager.shared.hasCompletedOnboarding,
               WorkoutManager.shared.isProtectedDataAvailable,
               saveDate.timeIntervalSince(self.lastWorkoutCheckTime) >= self.movingWorkoutCheckInterval {
                self.lastWorkoutCheckTime = saveDate
                WorkoutManager.shared.checkActiveOrRecentWorkouts()
            }

            GPXManager.shared.performTransaction(forDate: saveDate, createBackup: false, mutate: { gpxWaypoints, gpxTracks in
                var unattachedStepsToCarryToNewElement = 0
                if fetchedSteps > 0 {
                    if let lastElement = self.getMostRecentGPXElement(waypoints: gpxWaypoints, tracks: gpxTracks) {
                        let existingSteps = Int(lastElement.extensions?["Steps"].text ?? "0") ?? 0
                        let combinedSteps = existingSteps + fetchedSteps
                        GPXUtils.updateExtension(for: lastElement, with: ["Steps": String(combinedSteps)])
                        didConsumeSteps = true
                        LogManager.shared.logData(context: "GPXAppend", content: "[\(appendId)] Accumulated 'Steps' (\(existingSteps) + \(fetchedSteps) = \(combinedSteps)) on last element: \(String(describing: lastElement.time)).", verbosity: 4)
                    } else {
                        unattachedStepsToCarryToNewElement = fetchedSteps
                    }
                } else if pedometerErrored {
                    if let lastElement = self.getMostRecentGPXElement(waypoints: gpxWaypoints, tracks: gpxTracks) {
                        GPXUtils.updateExtension(for: lastElement, with: ["Debug": "Steps error"])
                        LogManager.shared.logData(context: "GPXAppend", content: "[\(appendId)] Added 'Steps error' debug extension to last element: \(String(describing: lastElement.time)).", verbosity: 3)
                    } else {
                        LogManager.shared.logData(context: "GPXAppend", content: "[\(appendId)] Could not add 'Steps error' debug extension: No last element found.", verbosity: 2)
                    }
                } else if pedometerQueryEnd != nil {
                    // 0 steps in queried interval; safe to advance check date
                    didConsumeSteps = true
                }

                if type == .moving
                {
                    shouldCancelUnknownPlaceNotification = true
                    let newTrackPoint = GPXTrackPoint(
                        latitude: location.coordinate.latitude.roundedTo5DecimalPlaces(),
                        longitude: location.coordinate.longitude.roundedTo5DecimalPlaces()
                    )
                    newTrackPoint.time = saveDate
                    newTrackPoint.elevation = location.altitude.roundedTo5DecimalPlaces()
                    committedAnchor = PersistedTrackingAnchor(
                        latitude: newTrackPoint.latitude ?? location.coordinate.latitude,
                        longitude: newTrackPoint.longitude ?? location.coordinate.longitude,
                        timestamp: saveDate,
                        type: .moving,
                        placeId: nil
                    )
                    
                    var customExtensionData: [String: String] = [
                        GPXExtensionKey.horizontalPrecision.rawValue: String(location.horizontalAccuracy.roundedTo5DecimalPlaces()),
                        GPXExtensionKey.verticalPrecision.rawValue: String(location.verticalAccuracy.roundedTo5DecimalPlaces()),
                        GPXExtensionKey.course.rawValue: String(location.course.roundedTo5DecimalPlaces()),
                        GPXExtensionKey.courseAccuracy.rawValue: String(location.courseAccuracy.roundedTo5DecimalPlaces()),
                        GPXExtensionKey.timezoneOffset.rawValue: String(TimeZone.current.secondsFromGMT())
                    ]
                    if unattachedStepsToCarryToNewElement > 0 {
                        customExtensionData[GPXExtensionKey.steps.rawValue] = String(unattachedStepsToCarryToNewElement)
                        didConsumeSteps = true
                    }
                    
                    if location.speedAccuracy != -1 {
                        customExtensionData[GPXExtensionKey.speed.rawValue] = String(location.speed.roundedTo5DecimalPlaces())
                        customExtensionData[GPXExtensionKey.speedAccuracy.rawValue] = String(location.speedAccuracy.roundedTo5DecimalPlaces())
                    }
                    
                    if debug != "" {
                        customExtensionData[GPXExtensionKey.debug.rawValue] = debug
                    }
                    
                    var synthesizedConfidence: ActivityConfidenceValue = .unknown
                    var isCycling = false
                    var isRunning = false
                    var isWalking = false
                    var isAutomotive = false
                    var isStationary = false

                    if !windowActivities.isEmpty {
                        let validEvents = windowActivities.filter { $0.confidence != .low }
                        let eventsToUse = validEvents.isEmpty ? windowActivities : validEvents
                        
                        let totalEvents = Double(eventsToUse.count)
                        
                        let cyclingCount = eventsToUse.filter { $0.cycling }.count
                        let runningCount = eventsToUse.filter { $0.running }.count
                        
                        if cyclingCount > 0 && totalEvents > 0 && (Double(cyclingCount) / totalEvents) >= 0.3 {
                            isCycling = true
                        }
                        if runningCount > 0 && totalEvents > 0 && (Double(runningCount) / totalEvents) >= 0.3 {
                            isRunning = true
                        }
                        
                        let walkingCount = eventsToUse.filter { $0.walking }.count
                        let automotiveCount = eventsToUse.filter { $0.automotive }.count
                        
                        if walkingCount > 0 && totalEvents > 0 && (Double(walkingCount) / totalEvents) >= 0.4 {
                            isWalking = true
                        }
                        if automotiveCount > 0 && totalEvents > 0 && (Double(automotiveCount) / totalEvents) >= 0.4 {
                            isAutomotive = true
                        }
                        
                        isStationary = eventsToUse.last?.stationary ?? false
                        
                        let maxConfInt = eventsToUse.map { $0.confidence.rawValue }.max() ?? 0
                        switch maxConfInt {
                        case 2: synthesizedConfidence = .high
                        case 1: synthesizedConfidence = .medium
                        case 0: synthesizedConfidence = .low
                        default: synthesizedConfidence = .unknown
                        }
                    } else if let activity = self.latestActivity {
                        isCycling = activity.cycling
                        isRunning = activity.running
                        isWalking = activity.walking
                        isAutomotive = activity.automotive
                        isStationary = activity.stationary
                        switch activity.confidence {
                        case .high: synthesizedConfidence = .high
                        case .medium: synthesizedConfidence = .medium
                        case .low: synthesizedConfidence = .low
                        @unknown default: synthesizedConfidence = .unknown
                        }
                    }

                    if synthesizedConfidence != .unknown {
                        customExtensionData[GPXExtensionKey.activityConfidence.rawValue] = synthesizedConfidence.rawValue
                        if isWalking { customExtensionData[GPXExtensionKey.walking.rawValue] = "True" }
                        if isRunning { customExtensionData[GPXExtensionKey.running.rawValue] = "True" }
                        if isCycling { customExtensionData[GPXExtensionKey.cycling.rawValue] = "True" }
                        if isAutomotive { customExtensionData[GPXExtensionKey.automotive.rawValue] = "True" }
                        if isStationary { customExtensionData[GPXExtensionKey.stationary.rawValue] = "True" }
                    }
                    
                    if let activeWorkout = WorkoutManager.shared.activeWorkoutType {
                        customExtensionData[GPXExtensionKey.workoutType.rawValue] = activeWorkout
                        LogManager.shared.logFitnessData(message: "Attached active workout '\(activeWorkout)' to new trackpoint at \(location.coordinate.latitude), \(location.coordinate.longitude)")
                    }
                    
                    let extensions = GPXExtensions()
                    extensions.append(at: nil, contents: customExtensionData)
                    newTrackPoint.extensions = extensions
                    
                    var lastMajorActivityType = ""
                    if let activity = self.latestActivity {
                        if activity.automotive {
                            lastMajorActivityType = "automotive"
                        }
                        else if activity.running{
                            lastMajorActivityType = "running"
                        }
                        else if activity.walking{
                            lastMajorActivityType = "walking"
                        }
                        else if activity.cycling{
                            lastMajorActivityType = "cycling"
                        }
                    }
                    
                    let latestWaypointTime = gpxWaypoints.compactMap(\.time).max() ?? Date.distantPast
                    if let lastTrackIndex = gpxTracks.lastIndex(where: { !GPXUtils.isZeroPointTrack($0) }),
                       let lastSegment = gpxTracks[lastTrackIndex].segments.last(where: { !$0.points.isEmpty }),
                       let lastTrackEnd = GPXUtils.trackTimeRange(gpxTracks[lastTrackIndex])?.end,
                       lastTrackEnd > latestWaypointTime
                    {
                        let modifiedLastTrack = gpxTracks[lastTrackIndex]
                        let modifiedLastSegment = lastSegment
                        modifiedLastSegment.add(trackpoint: newTrackPoint)
                        
                        let pointsToCheck = Array(modifiedLastSegment.points.suffix(4))
                        
                        var predominantActivity = "unknown"
                        let rules = ActivityRulesManager.shared.splitRules.filter { $0.isActive }
                        
                        for targetConfidence in ["High", "Medium", "Low", "Unknown"] {
                            var counts: [String: Int] = [:]
                            for point in pointsToCheck {
                                let confidence = point.extensions?["ActivityConfidence"].text ?? "Unknown"
                                if confidence == targetConfidence || targetConfidence == "Unknown" {
                                    var pointActivity = "unknown"
                                    for rule in rules {
                                        if rule.activityType == "unknown" {
                                            pointActivity = "unknown"
                                            break
                                        } else if point.extensions?[rule.activityType.capitalized].text?.lowercased() == "true" {
                                            pointActivity = rule.activityType
                                            break
                                        }
                                    }
                                    counts[pointActivity, default: 0] += 1
                                }
                            }
                            
                            if let max = counts.max(by: { $0.value < $1.value }), max.value > 0 {
                                predominantActivity = max.key
                                break
                            }
                        }
                        
                        let settings = SettingsManager.shared
                        let isUserConfirmedLocked = settings.ignoreActivityEngineForUserConfirmedTracks && GPXUtils.isUserConfirmedTrack(modifiedLastTrack)
                        let isCurrentTrackTypeLocked = settings.preventActivityEngineChangingCurrentTrack && !NotificationManager.isUnknownTrack(modifiedLastTrack)
                        if !isUserConfirmedLocked && !isCurrentTrackTypeLocked {
                            if let workoutType = WorkoutManager.shared.activeWorkoutType ?? newTrackPoint.extensions?[GPXExtensionKey.workoutType.rawValue].text {
                                modifiedLastTrack.type = workoutType
                            } else {
                                modifiedLastTrack.type = predominantActivity
                            }
                        }
                        modifiedLastSegment.points[modifiedLastSegment.points.count - 1] = newTrackPoint
                        gpxTracks[lastTrackIndex] = modifiedLastTrack
                        
                    } else {
                        didStartNewTrack = true
                        let newSegment = GPXTrackSegment()
                        
                        let settings = SettingsManager.shared
                        if settings.useLastStationaryAsFirstTrackPoint,
                           let lastSkipped = self.lastSkippedLocation {
                            
                            let wpLat = lastSkipped.coordinate.latitude
                            let wpLon = lastSkipped.coordinate.longitude
                            var baseWpTime = lastSkipped.timestamp
                            
                            if let lastVisitTime = gpxWaypoints.compactMap(\.time).max(), lastVisitTime > baseWpTime {
                                baseWpTime = lastVisitTime
                            }
                            baseWpTime = max(baseWpTime, startOfSaveDay)
                            
                            if let newLat = newTrackPoint.latitude,
                               let newLon = newTrackPoint.longitude,
                               let newTime = newTrackPoint.time {
                                
                                let lastWpLocation = CLLocation(latitude: wpLat, longitude: wpLon)
                                let newLocation = CLLocation(latitude: newLat, longitude: newLon)
                                
                                let distance = newLocation.distance(from: lastWpLocation)
                                let timeDiff = newTime.timeIntervalSince(baseWpTime)
                                
                                let distanceThreshold = Double(settings.lastStationaryDistanceThreshold)
                                let timeThreshold = Double(settings.lastStationaryTimeThreshold * 60)
                                
                                if distance >= distanceThreshold && timeDiff >= timeThreshold {
                                    var wpTime = baseWpTime
                                    if settings.useActivityToEstimateStationaryStart {
                                        let rawActivities = departureWindowActivities.isEmpty ? windowActivities : departureWindowActivities
                                        let entries = rawActivities.map(MotionHistoryEntry.init(activity:))
                                        if let estimatedStart = StationaryDepartureEstimator.estimateMovementStart(
                                            activities: entries,
                                            windowStart: baseWpTime,
                                            windowEnd: newTime
                                        ) {
                                            LogManager.shared.logData(
                                                context: "GPXAppend",
                                                content: "[\(appendId)] Refined 'Added from stationary' start time using CoreMotion: \(baseWpTime) -> \(estimatedStart).",
                                                verbosity: 3
                                            )
                                            wpTime = estimatedStart
                                        }
                                    }

                                    let firstPoint = GPXTrackPoint(latitude: wpLat, longitude: wpLon)
                                    firstPoint.time = wpTime
                                    firstPoint.elevation = lastSkipped.altitude
                                    
                                    var customExtensionData: [String: String] = [
                                        GPXExtensionKey.horizontalPrecision.rawValue: String(lastSkipped.horizontalAccuracy.roundedTo5DecimalPlaces()),
                                        GPXExtensionKey.verticalPrecision.rawValue: String(lastSkipped.verticalAccuracy.roundedTo5DecimalPlaces()),
                                        GPXExtensionKey.course.rawValue: String(lastSkipped.course.roundedTo5DecimalPlaces()),
                                        GPXExtensionKey.courseAccuracy.rawValue: String(lastSkipped.courseAccuracy.roundedTo5DecimalPlaces()),
                                        GPXExtensionKey.timezoneOffset.rawValue: String(TimeZone.current.secondsFromGMT()),
                                        GPXExtensionKey.debug.rawValue: "Added from stationary"
                                    ]
                                    
                                    if lastSkipped.speedAccuracy != -1 {
                                        customExtensionData[GPXExtensionKey.speed.rawValue] = String(lastSkipped.speed.roundedTo5DecimalPlaces())
                                        customExtensionData[GPXExtensionKey.speedAccuracy.rawValue] = String(lastSkipped.speedAccuracy.roundedTo5DecimalPlaces())
                                    }
                                    
                                    if let activeWorkout = WorkoutManager.shared.activeWorkoutType {
                                        customExtensionData[GPXExtensionKey.workoutType.rawValue] = activeWorkout
                                    }
                                    
                                    let extensions = GPXExtensions()
                                    extensions.append(at: nil, contents: customExtensionData)
                                    firstPoint.extensions = extensions
                                    
                                    newSegment.add(trackpoint: firstPoint)
                                }
                            }
                        }

                        newSegment.add(trackpoint: newTrackPoint)
                        let newTrack = GPXTrack()
                        newTrack.add(trackSegment: newSegment)
                        if let workoutType = WorkoutManager.shared.activeWorkoutType ?? newTrackPoint.extensions?[GPXExtensionKey.workoutType.rawValue].text {
                            newTrack.type = workoutType
                        } else if (lastMajorActivityType != "" )
                        {
                            newTrack.type = lastMajorActivityType
                        }
                        gpxTracks.append(newTrack)
                    }

                    let settings = SettingsManager.shared
                    if settings.automaticallyMergeUnknownToKnownTypeTracks,
                       let mergeResult = AutomaticTrackMerger.mergePreviousUnknownTrackIfEligible(
                            tracks: &gpxTracks,
                            waypoints: gpxWaypoints,
                            maximumUnknownPoints: settings.automaticMergeUnknownTrackMaxPoints,
                            minimumKnownPoints: settings.automaticMergeKnownTrackMinimumPoints
                       ) {
                        shouldRefreshUnknownTrackNotificationAfterAutoMerge = true
                        LogManager.shared.logData(
                            context: "AutomaticTrackMerge",
                            content: "[\(appendId)] Merged \(mergeResult.unknownPointCount)-point unknown track into \(mergeResult.knownType) track after it reached \(mergeResult.knownPointCount) known points.",
                            verbosity: 3
                        )
                    }
                }
                else if type == .stationary {
                    let filterResult: RoundTripFilterResult
                    if isMidnightUpdate {
                        filterResult = .notFiltered
                    } else {
                        filterResult = self.shouldFilterAsRoundTrip(
                            newLocation: location,
                            gpxWaypoints: &gpxWaypoints,
                            gpxTracks: &gpxTracks,
                            appendId: String(appendId)
                        )
                    }
                    
                    switch filterResult {
                    case .roundTripFiltered(let revertedAnchor):
                        committedAnchor = revertedAnchor
                        return true
                    case .notFiltered, .filteredBeforeFirstWaypoint(_):
                        break
                    }

                    let newWaypoint = GPXWaypoint(
                        latitude: location.coordinate.latitude.roundedTo5DecimalPlaces(),
                        longitude: location.coordinate.longitude.roundedTo5DecimalPlaces()
                    )
                    if case .filteredBeforeFirstWaypoint(let trackStartTime) = filterResult {
                        newWaypoint.time = max(trackStartTime, startOfSaveDay)
                    } else {
                        newWaypoint.time = MidnightRolloverPolicy.clampedWaypointTime(
                            rawTimestamp: location.timestamp,
                            saveDate: saveDate,
                            isMidnightUpdate: isMidnightUpdate,
                            calendar: calendar
                        )
                    }
                    newWaypoint.elevation = location.altitude.roundedTo5DecimalPlaces()

                    var baseExtensionData: [String: String] = [
                        GPXExtensionKey.horizontalPrecision.rawValue: String(location.horizontalAccuracy.roundedTo5DecimalPlaces()),
                        GPXExtensionKey.verticalPrecision.rawValue: String(location.verticalAccuracy.roundedTo5DecimalPlaces()),
                        GPXExtensionKey.timezoneOffset.rawValue: String(TimeZone.current.secondsFromGMT())
                    ]
                    if unattachedStepsToCarryToNewElement > 0 {
                        baseExtensionData[GPXExtensionKey.steps.rawValue] = String(unattachedStepsToCarryToNewElement)
                        didConsumeSteps = true
                    }
                    if debug != "" {
                        baseExtensionData[GPXExtensionKey.debug.rawValue] = debug
                    }
                    let baseExtensions = GPXExtensions()
                    baseExtensions.append(at: nil, contents: baseExtensionData)
                    newWaypoint.extensions = baseExtensions
                    
                    if let matchingPlace = PlaceManager.shared.findPlaceAtCoordinates(for: location.coordinate) {
                        shouldCancelUnknownPlaceNotification = true
                        _ = GPXUtils.updateWaypointMetadataFromPlace(updatedWaypoint: newWaypoint, place: matchingPlace)
                    } else {
                        waypointForUnknownNotification = GPXUtils.deepCopyAsWaypoint(newWaypoint)
                        if SettingsManager.shared.autoReverseLookupUnknownVisits {
                            reverseGeocodeTarget = (newWaypoint.time, location.coordinate)
                        }
                    }
                    
                    gpxWaypoints.append(newWaypoint)
                    didSaveStationaryWaypoint = true
                    let settings = SettingsManager.shared
                    var finalAnchorLat = newWaypoint.latitude ?? location.coordinate.latitude
                    var finalAnchorLon = newWaypoint.longitude ?? location.coordinate.longitude
                    var finalAnchorPlaceId = PersistedTrackingAnchor.normalizedPlaceId(newWaypoint.extensions?[GPXExtensionKey.placeId.rawValue].text)

                    if settings.autoMergeConsecutiveSamePlaceVisits {
                        let visitMergeResult = AutomaticVisitMerger.mergeConsecutiveSamePlaceVisits(
                            waypoints: &gpxWaypoints,
                            tracks: gpxTracks,
                            positionMode: settings.autoMergeVisitPositionMode,
                            addSteps: settings.mergeVisitAddSteps,
                            places: PlaceManager.shared.getAllPlaces()
                        )
                        if visitMergeResult.didMerge, let lastWp = gpxWaypoints.last {
                            finalAnchorLat = lastWp.latitude ?? finalAnchorLat
                            finalAnchorLon = lastWp.longitude ?? finalAnchorLon
                            finalAnchorPlaceId = PersistedTrackingAnchor.normalizedPlaceId(lastWp.extensions?[GPXExtensionKey.placeId.rawValue].text) ?? finalAnchorPlaceId
                            LogManager.shared.logData(
                                context: "AutomaticVisitMerge",
                                content: "[\(appendId)] Auto-merged \(visitMergeResult.mergedPairsCount) consecutive same-place visit(s) using '\(settings.autoMergeVisitPositionMode.rawValue)' position.",
                                verbosity: 3
                            )
                        }
                    }

                    committedAnchor = PersistedTrackingAnchor(
                        latitude: finalAnchorLat,
                        longitude: finalAnchorLon,
                        timestamp: newWaypoint.time ?? saveDate,
                        type: .stationary,
                        placeId: finalAnchorPlaceId
                    )
                    
                    if let lastTrack = gpxTracks.last(where: { !GPXUtils.isZeroPointTrack($0) }) {
                        let isUserConfirmedLocked = SettingsManager.shared.ignoreActivityEngineForUserConfirmedTracks && GPXUtils.isUserConfirmedTrack(lastTrack)
                        let hasWorkoutType = lastTrack.segments.flatMap({ $0.points }).contains(where: { $0.extensions?[GPXExtensionKey.workoutType.rawValue].text != nil })
                        if isUserConfirmedLocked {
                            if NotificationManager.isUnknownTrack(lastTrack) {
                                shouldNotifyUnknownTracksDirectly = true
                            }
                        } else if !hasWorkoutType {
                            let prevWp = gpxWaypoints.count > 1 ? GPXUtils.deepCopyAsWaypoint(gpxWaypoints[gpxWaypoints.count - 2]) : nil
                            pendingRuleEvaluation = (
                                track: GPXUtils.deepCopyTrack(lastTrack),
                                prevWp: prevWp,
                                nextWp: GPXUtils.deepCopyAsWaypoint(newWaypoint)
                            )
                        } else if NotificationManager.isUnknownTrack(lastTrack) {
                            shouldNotifyUnknownTracksDirectly = true
                        }
                    }
                }
                return true
            }, completion: { success in
                if didConsumeSteps && success, let queryEnd = pedometerQueryEnd {
                    self.persistLastPedometerCheckDate(queryEnd)
                }

                if shouldCancelUnknownPlaceNotification {
                    self.cancelUnknownPlaceCheckInNotification()
                }
                if let unknownWp = waypointForUnknownNotification {
                    self.scheduleUnknownPlaceCheckInNotification(for: unknownWp)
                }
                if let target = reverseGeocodeTarget {
                    let waypointTime = target.time
                    let coord = target.coord
                    Task {
                        if let address = await AddressLookupService.reverseGeocode(coordinate: coord) {
                            LogManager.shared.logData(context: "LocationManager", content: "Auto reverse lookup address for unknown visit: \(address)", verbosity: 3)
                            GPXManager.shared.performTransaction(forDate: saveDate, createBackup: false, mutate: { todayWaypoints, _ in
                                if let idx = todayWaypoints.firstIndex(where: { wp in
                                    if let t1 = wp.time, let t2 = waypointTime {
                                        return abs(t1.timeIntervalSince(t2)) < 2.0
                                    }
                                    return abs((wp.latitude ?? 0) - coord.latitude) < 0.0001 && abs((wp.longitude ?? 0) - coord.longitude) < 0.0001
                                }) {
                                    GPXUtils.updateExtension(for: todayWaypoints[idx], with: [GPXExtensionKey.address.rawValue: address])
                                    return true
                                }
                                return false
                            })
                        }
                    }
                }

                if shouldRefreshUnknownTrackNotificationAfterAutoMerge {
                    NotificationManager.shared.updateOrCancelUnknownTrackNotification(forDate: saveDate)
                }

                // Evaluate activity rules AFTER the GPX file has been saved to disk so there is zero save-vs-evaluate race!
                if let eval = pendingRuleEvaluation {
                    ActivityRulesManager.shared.evaluateAndUpdate(
                        track: eval.track,
                        previousWaypoint: eval.prevWp,
                        nextWaypoint: eval.nextWp,
                        date: saveDate,
                        createBackup: false
                    )
                } else if shouldNotifyUnknownTracksDirectly {
                    NotificationManager.shared.checkAndNotifyUnknownTracks(forDate: saveDate)
                }

                if didStartNewTrack,
                   SettingsManager.shared.hasCompletedOnboarding,
                   WorkoutManager.shared.isProtectedDataAvailable {
                    self.lastWorkoutCheckTime = Date()
                    WorkoutManager.shared.checkActiveOrRecentWorkouts()
                }
                if didSaveStationaryWaypoint && success && SettingsManager.shared.hasCompletedOnboarding {
                    WorkoutManager.shared.syncWorkoutsToGPX(for: saveDate)
                }

                if isMidnightUpdate {
                    self.isMidnightUpdateInProgress = false
                    if success {
                        self.lastMidnightUpdateDate = saveDate
                        UserDefaults.standard.set(saveDate, forKey: "lastMidnightUpdateDate")
                    }
                }
                if success, let anchor = committedAnchor {
                    self.persistTrackingAnchor(anchor)
                    if self.anchorMutationGeneration == appendGeneration || (isMidnightUpdate && anchor.timestamp >= (self.previousSavedLocationTimestamp ?? .distantPast)) {
                        self.previousSavedLocation = anchor.location
                        self.previousSavedLocationTimestamp = anchor.timestamp
                        self.currentStationaryPlaceId = anchor.placeId
                        self.currentTrackingMode = anchor.type
                    }
                }
                let now = Date.now
                self.updateSharedTrackingState(timestamp: now, type: type)
                self.dataHasBeenUpdated = true
                self.lastUpdateTimestamp = now
                LogManager.shared.logData(context: "GPXAppend", content: "[\(appendId)] Successfully appended point. Type: \(type.rawValue). Updated self.lastUpdateTimestamp to \(String(describing: self.lastUpdateTimestamp)).", verbosity: 3)
            })
        }
    }

    private func checkBackgroundTasks() {
        let now = Date()
        if now.timeIntervalSince(lastBackgroundTaskCheck) > 60 {
            lastBackgroundTaskCheck = now
            DispatchQueue.main.async {
                iCloudBackupManager.shared.checkAndRunBackupIfNeeded()
                NotificationManager.shared.refreshDailyRecapNotifications()
            }
        }
    }

    enum RoundTripFilterResult {
        case roundTripFiltered(revertedAnchor: PersistedTrackingAnchor?)
        case notFiltered
        case filteredBeforeFirstWaypoint(Date)
    }

    private func shouldFilterAsRoundTrip(
        newLocation: CLLocation,
        gpxWaypoints: inout [GPXWaypoint],
        gpxTracks: inout [GPXTrack],
        appendId: String
    ) -> RoundTripFilterResult {
        let settings = SettingsManager.shared
        guard settings.filterSmallRoundTrips else { return .notFiltered }

        guard let lastTrack = gpxTracks.last(where: { !GPXUtils.isZeroPointTrack($0) }),
              let trackRange = GPXUtils.trackTimeRange(lastTrack),
              trackRange.end > gpxWaypoints.last?.time ?? Date.distantPast
        else {
            return .notFiltered
        }
        let firstPointTime = trackRange.start

        let totalTrackPoints = lastTrack.segments.reduce(0) { $0 + $1.points.count }
        guard totalTrackPoints <= settings.roundTripMaxPoints else {
            LogManager.shared.logData(context: "RoundTripFilter", content: "[\(appendId)] Track has \(totalTrackPoints) points, exceeds max \(settings.roundTripMaxPoints). Not filtering.", verbosity: 4)
            return .notFiltered
        }

        guard let previousWaypoint = gpxWaypoints.last,
              let previousWaypointTime = previousWaypoint.time,
              previousWaypointTime < firstPointTime
        else {
            if settings.filterBeforeFirstWaypoint {
                gpxTracks.removeLast()
                LogManager.shared.logData(context: "RoundTripFilter", content: "[\(appendId)] No preceding waypoint found before the track, but filterBeforeFirstWaypoint is on. Filtered track with \(totalTrackPoints) points.", verbosity: 3)
                return .filteredBeforeFirstWaypoint(firstPointTime)
            }
            LogManager.shared.logData(context: "RoundTripFilter", content: "[\(appendId)] No preceding waypoint found before the track. Not filtering.", verbosity: 4)
            return .notFiltered
        }

        let previousPlaceId = PersistedTrackingAnchor.normalizedPlaceId(previousWaypoint.extensions?["PlaceId"].text)
        let previousPlace: Place?
        if let placeId = previousPlaceId {
            previousPlace = PlaceManager.shared.getAllPlaces().first(where: { $0.placeId == placeId })
        } else {
            previousPlace = nil
        }

        guard let prevLat = previousWaypoint.latitude, let prevLon = previousWaypoint.longitude else {
            return .notFiltered
        }
        let previousCoordinate = CLLocationCoordinate2D(latitude: prevLat, longitude: prevLon)
        let unknownRadius = Double(settings.roundTripUnknownRadius)

        guard TrackingStartupPolicy.isWithinSameStationaryArea(
            newCoordinate: newLocation.coordinate,
            previousWaypointCoordinate: previousCoordinate,
            previousPlace: previousPlace,
            unknownRadius: unknownRadius
        ) else {
            let previousLocation = CLLocation(latitude: prevLat, longitude: prevLon)
            let distance = newLocation.distance(from: previousLocation)
            let effectiveRadius = previousPlace?.radius ?? unknownRadius
            LogManager.shared.logData(context: "RoundTripFilter", content: "[\(appendId)] New point is \(String(format: "%.1f", distance))m from previous waypoint and outside place perimeter (radius: \(String(format: "%.1f", effectiveRadius))m). Not filtering.", verbosity: 4)
            return .notFiltered
        }

        var trackSteps = 0
        for segment in lastTrack.segments {
            for point in segment.points {
                trackSteps += Int(point.extensions?["Steps"].text ?? "0") ?? 0
            }
        }

        let existingSteps = Int(previousWaypoint.extensions?["Steps"].text ?? "0") ?? 0
        let combinedSteps = existingSteps + trackSteps
        if combinedSteps > 0 {
            GPXUtils.updateExtension(for: previousWaypoint, with: ["Steps": String(combinedSteps)])
        }

        gpxTracks.removeLast()

        let revertedAnchor = PersistedTrackingAnchor(
            latitude: prevLat,
            longitude: prevLon,
            timestamp: previousWaypointTime,
            type: .stationary,
            placeId: previousPlaceId
        )

        let previousLocation = CLLocation(latitude: prevLat, longitude: prevLon)
        let distance = newLocation.distance(from: previousLocation)
        let effectiveRadius = previousPlace?.radius ?? unknownRadius
        LogManager.shared.logData(context: "RoundTripFilter", content: "[\(appendId)] Round trip track filtered: \(totalTrackPoints) points, \(String(format: "%.1f", distance))m from previous waypoint (radius: \(String(format: "%.1f", effectiveRadius))m). Transferred \(trackSteps) steps to previous waypoint (total: \(combinedSteps)). Track removed, new point not saved.", verbosity: 3)

        return .roundTripFiltered(revertedAnchor: revertedAnchor)
    }

    func getMostRecentGPXElement(waypoints: [GPXWaypoint], tracks: [GPXTrack]) -> (GPXWaypoint?) {
        var mostRecentElement: GPXWaypoint? = nil
        var mostRecentTime: Date? = nil
        var elementType: String = "None"

        for wp in waypoints {
            if let time = wp.time, mostRecentTime == nil || time > mostRecentTime! {
                mostRecentElement = wp
                mostRecentTime = time
                elementType = "Waypoint"
            }
        }

        for track in tracks {
            for segment in track.segments {
                for point in segment.points {
                    if let time = point.time, mostRecentTime == nil || time >= mostRecentTime! {
                        mostRecentElement = point
                        mostRecentTime = time
                        elementType = "TrackPoint"
                    }
                }
            }
        }

        LogManager.shared.logData(context: "GPXUtil", content: "getMostRecentGPXElement found: Type: \(elementType), Time: \(String(describing: mostRecentTime)).", verbosity: 5)
        return mostRecentElement
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        let functionStartTime = Date()
        
        DispatchQueue.main.async {
            let rawHeading = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
            if let lastRaw = self.lastRawHeading {
                var diff = rawHeading - lastRaw
                if diff > 180 {
                    diff -= 360
                } else if diff < -180 {
                    diff += 360
                }
                self.heading += diff
            } else {
                self.heading = rawHeading
            }
            self.lastRawHeading = rawHeading
        }
        
        let endTime = Date()
        let executionTime = endTime.timeIntervalSince(functionStartTime)
        let executionTimeString = String(format: "%.10f", executionTime)
        let logContent = "Execution time: \(executionTimeString) seconds"
        LogManager.shared.logData(context: "HeadingUpdate", content: logContent, verbosity: 5)
        
        ResourceTracker.shared.logResourceEvent(
            context: "HeadingUpdate", 
            executionTime: executionTime, 
            extraInfo: ["TrueHeading": String(newHeading.trueHeading), "MagneticHeading": String(newHeading.magneticHeading)]
        )
    }
}

enum AutomaticTrackMerger {
    struct MergeResult {
        let unknownPointCount: Int
        let knownPointCount: Int
        let knownType: String
    }

    struct PostEditMergeResult: Equatable {
        let sameTypeTracksMerged: Int
        let unknownTracksAbsorbed: Int
        let resultingTrackIndex: Int

        var didMerge: Bool {
            sameTypeTracksMerged > 0 || unknownTracksAbsorbed > 0
        }
    }

    static func mergePreviousUnknownTrackIfEligible(
        tracks: inout [GPXTrack],
        waypoints: [GPXWaypoint],
        maximumUnknownPoints: Int,
        minimumKnownPoints: Int
    ) -> MergeResult? {
        let nonEmptyIndices = tracks.indices.filter { !GPXUtils.isZeroPointTrack(tracks[$0]) }
        guard nonEmptyIndices.count >= 2 else { return nil }

        let knownTrackIndex = nonEmptyIndices[nonEmptyIndices.count - 1]
        let unknownTrackIndex = nonEmptyIndices[nonEmptyIndices.count - 2]
        let knownTrack = tracks[knownTrackIndex]
        let unknownTrack = tracks[unknownTrackIndex]

        guard let knownType = normalizedKnownType(knownTrack.type),
              isUnknownType(unknownTrack.type),
              !GPXUtils.isUserConfirmedTrack(unknownTrack)
        else {
            return nil
        }

        let knownPointCount = pointCount(in: knownTrack)
        let unknownPointCount = pointCount(in: unknownTrack)
        guard knownPointCount >= minimumKnownPoints,
              unknownPointCount > 0,
              unknownPointCount <= maximumUnknownPoints,
              let unknownRange = GPXUtils.trackTimeRange(unknownTrack),
              let knownRange = GPXUtils.trackTimeRange(knownTrack),
              unknownRange.end <= knownRange.start
        else {
            return nil
        }

        if hasInterveningWaypoint(between: unknownTrack, and: knownTrack, waypoints: waypoints) {
            return nil
        }

        mergePoints(from: unknownTrack, into: knownTrack)
        tracks.remove(at: unknownTrackIndex)

        return MergeResult(
            unknownPointCount: unknownPointCount,
            knownPointCount: knownPointCount,
            knownType: knownType
        )
    }

    /// Merges all points from `source` into `target` as a single chronologically sorted `<trkseg>`
    /// (matching `MergeItemsView` and `ActivityRulesManager` so distance, EditTrackView polylines,
    /// and live tracking all treat the merged track as one continuous path without losing points).
    static func mergePoints(from source: GPXTrack, into target: GPXTrack) {
        var combinedPoints: [GPXTrackPoint] = []
        for seg in target.segments {
            combinedPoints.append(contentsOf: seg.points)
        }
        for seg in source.segments {
            combinedPoints.append(contentsOf: seg.points)
        }
        combinedPoints.sort { ($0.time ?? Date.distantPast) < ($1.time ?? Date.distantPast) }

        let mergedSegment = GPXTrackSegment()
        for pt in combinedPoints {
            mergedSegment.add(trackpoint: pt)
        }
        target.segments = combinedPoints.isEmpty ? [] : [mergedSegment]

        if GPXUtils.isUserConfirmedTrack(source) {
            GPXUtils.setUserConfirmed(true, for: target)
        }
    }

    /// Merges contiguous tracks immediately before/after `index` after a user edits a track's type.
    /// - `mergeSameKnownType`: merges immediately contiguous previous/next tracks with the exact same known type.
    /// - `absorbAdjacentSmallUnknowns`: absorbs immediately contiguous small unknown tracks (<= `maximumUnknownPoints`)
    ///   when the target track has at least `minimumKnownPoints` points.
    /// Never merges across an intervening waypoint and never absorbs user-confirmed unknown tracks.
    static func mergeContiguousTracksAround(
        index: Int,
        tracks: inout [GPXTrack],
        waypoints: [GPXWaypoint],
        mergeSameKnownType: Bool,
        absorbAdjacentSmallUnknowns: Bool,
        maximumUnknownPoints: Int,
        minimumKnownPoints: Int
    ) -> PostEditMergeResult {
        guard tracks.indices.contains(index),
              mergeSameKnownType || absorbAdjacentSmallUnknowns else {
            return PostEditMergeResult(sameTypeTracksMerged: 0, unknownTracksAbsorbed: 0, resultingTrackIndex: index)
        }

        var currentIndex = index
        guard let targetType = normalizedKnownType(tracks[currentIndex].type),
              !GPXUtils.isZeroPointTrack(tracks[currentIndex]) else {
            return PostEditMergeResult(sameTypeTracksMerged: 0, unknownTracksAbsorbed: 0, resultingTrackIndex: currentIndex)
        }

        var sameTypeMerged = 0
        var unknownsAbsorbed = 0
        var changed = true

        while changed {
            changed = false
            let currentTrack = tracks[currentIndex]

            // 1. Check previous contiguous non-empty track
            if let prevIndex = (0..<currentIndex).reversed().first(where: { !GPXUtils.isZeroPointTrack(tracks[$0]) }) {
                let prevTrack = tracks[prevIndex]
                if !hasInterveningWaypoint(between: prevTrack, and: currentTrack, waypoints: waypoints) {
                    let prevType = normalizedKnownType(prevTrack.type)
                    let prevPoints = pointCount(in: prevTrack)
                    let curPoints = pointCount(in: currentTrack)

                    let shouldMergeSameType = mergeSameKnownType && prevType == targetType
                    let shouldAbsorbUnknown = absorbAdjacentSmallUnknowns
                        && prevType == nil
                        && !GPXUtils.isUserConfirmedTrack(prevTrack)
                        && prevPoints > 0
                        && prevPoints <= maximumUnknownPoints
                        && curPoints >= minimumKnownPoints

                    if shouldMergeSameType || shouldAbsorbUnknown {
                        mergePoints(from: prevTrack, into: currentTrack)
                        tracks.remove(at: prevIndex)
                        currentIndex -= 1
                        if shouldMergeSameType { sameTypeMerged += 1 } else { unknownsAbsorbed += 1 }
                        changed = true
                        continue
                    }
                }
            }

            // 2. Check next contiguous non-empty track
            if let nextIndex = ((currentIndex + 1)..<tracks.count).first(where: { !GPXUtils.isZeroPointTrack(tracks[$0]) }) {
                let nextTrack = tracks[nextIndex]
                if !hasInterveningWaypoint(between: currentTrack, and: nextTrack, waypoints: waypoints) {
                    let nextType = normalizedKnownType(nextTrack.type)
                    let nextPoints = pointCount(in: nextTrack)
                    let curPoints = pointCount(in: currentTrack)

                    let shouldMergeSameType = mergeSameKnownType && nextType == targetType
                    let shouldAbsorbUnknown = absorbAdjacentSmallUnknowns
                        && nextType == nil
                        && !GPXUtils.isUserConfirmedTrack(nextTrack)
                        && nextPoints > 0
                        && nextPoints <= maximumUnknownPoints
                        && curPoints >= minimumKnownPoints

                    if shouldMergeSameType || shouldAbsorbUnknown {
                        mergePoints(from: nextTrack, into: currentTrack)
                        tracks.remove(at: nextIndex)
                        if shouldMergeSameType { sameTypeMerged += 1 } else { unknownsAbsorbed += 1 }
                        changed = true
                        continue
                    }
                }
            }
        }

        return PostEditMergeResult(
            sameTypeTracksMerged: sameTypeMerged,
            unknownTracksAbsorbed: unknownsAbsorbed,
            resultingTrackIndex: currentIndex
        )
    }

    /// Merges newly-adjacent tracks across one or more deleted time ranges (e.g., after deleting an
    /// intervening visit or spurious track), without touching unrelated tracks elsewhere in the day.
    @discardableResult
    static func mergeContiguousTracksAcrossDeletedRanges(
        tracks: inout [GPXTrack],
        waypoints: [GPXWaypoint],
        deletedRanges: [(start: Date, end: Date)],
        mergeSameKnownType: Bool,
        absorbAdjacentSmallUnknowns: Bool,
        maximumUnknownPoints: Int,
        minimumKnownPoints: Int
    ) -> PostEditMergeResult {
        guard !deletedRanges.isEmpty,
              tracks.count >= 2,
              mergeSameKnownType || absorbAdjacentSmallUnknowns else {
            return PostEditMergeResult(sameTypeTracksMerged: 0, unknownTracksAbsorbed: 0, resultingTrackIndex: 0)
        }

        // Real GPX files can contain unsorted <trk> entries; sort chronologically before checking adjacency.
        tracks.sort {
            (GPXUtils.trackTimeRange($0)?.start ?? Date.distantPast)
                < (GPXUtils.trackTimeRange($1)?.start ?? Date.distantPast)
        }

        func touchesDeletedRange(earlier: GPXTrack, later: GPXTrack) -> Bool {
            guard let eRange = GPXUtils.trackTimeRange(earlier),
                  let lRange = GPXUtils.trackTimeRange(later) else {
                return false
            }
            return deletedRanges.contains { del in
                del.end >= eRange.start && del.start <= lRange.end
            }
        }

        var sameTypeMerged = 0
        var unknownsAbsorbed = 0
        var idx = 0

        while idx + 1 < tracks.count {
            let currentTrack = tracks[idx]
            let nextTrack = tracks[idx + 1]
            guard !GPXUtils.isZeroPointTrack(currentTrack),
                  !GPXUtils.isZeroPointTrack(nextTrack),
                  touchesDeletedRange(earlier: currentTrack, later: nextTrack),
                  !hasInterveningWaypoint(between: currentTrack, and: nextTrack, waypoints: waypoints) else {
                idx += 1
                continue
            }

            let curType = normalizedKnownType(currentTrack.type)
            let nextType = normalizedKnownType(nextTrack.type)
            let curPts = pointCount(in: currentTrack)
            let nextPts = pointCount(in: nextTrack)

            let shouldMergeSameType = mergeSameKnownType && curType != nil && curType == nextType
            let shouldAbsorbNextUnknown = absorbAdjacentSmallUnknowns
                && curType != nil && nextType == nil
                && !GPXUtils.isUserConfirmedTrack(nextTrack)
                && nextPts > 0 && nextPts <= maximumUnknownPoints
                && curPts >= minimumKnownPoints
            let shouldAbsorbPrevUnknown = absorbAdjacentSmallUnknowns
                && curType == nil && nextType != nil
                && !GPXUtils.isUserConfirmedTrack(currentTrack)
                && curPts > 0 && curPts <= maximumUnknownPoints
                && nextPts >= minimumKnownPoints

            if shouldMergeSameType || shouldAbsorbNextUnknown {
                mergePoints(from: nextTrack, into: currentTrack)
                tracks.remove(at: idx + 1)
                if shouldMergeSameType { sameTypeMerged += 1 } else { unknownsAbsorbed += 1 }
            } else if shouldAbsorbPrevUnknown {
                mergePoints(from: currentTrack, into: nextTrack)
                tracks.remove(at: idx)
                unknownsAbsorbed += 1
                // Re-check previous track against the newly enlarged track at `idx`.
                if idx > 0 { idx -= 1 }
            } else {
                idx += 1
            }
        }

        return PostEditMergeResult(
            sameTypeTracksMerged: sameTypeMerged,
            unknownTracksAbsorbed: unknownsAbsorbed,
            resultingTrackIndex: max(0, min(idx, tracks.count - 1))
        )
    }

    static func hasInterveningWaypoint(
        between earlier: GPXTrack,
        and later: GPXTrack,
        waypoints: [GPXWaypoint]
    ) -> Bool {
        guard let earlierRange = GPXUtils.trackTimeRange(earlier),
              let laterRange = GPXUtils.trackTimeRange(later),
              earlierRange.start <= laterRange.start else {
            return true
        }
        return waypoints.contains { wp in
            guard let wpTime = wp.time else { return false }
            if wpTime > earlierRange.start && wpTime < laterRange.start {
                return true
            }
            return wpTime == laterRange.start && wpTime >= earlierRange.end && wpTime > earlierRange.start
        }
    }

    /// Returns true if `track` is today's latest open (currently recording) track with no subsequent closing waypoint.
    static func isTrackCurrentlyActive(
        _ track: GPXTrack,
        in tracks: [GPXTrack],
        waypoints: [GPXWaypoint],
        fileDate: Date,
        calendar: Calendar = .autoupdatingCurrent
    ) -> Bool {
        guard calendar.isDateInToday(fileDate),
              let lastNonEmptyTrack = tracks.last(where: { !GPXUtils.isZeroPointTrack($0) }),
              let lastTrackRange = GPXUtils.trackTimeRange(lastNonEmptyTrack) else {
            return false
        }
        let latestWaypointTime = waypoints.compactMap(\.time).max() ?? Date.distantPast
        guard lastTrackRange.end > latestWaypointTime else {
            return false
        }
        return (track === lastNonEmptyTrack) || GPXUtils.areTracksTheSame(track, lastNonEmptyTrack, confidenceLevel: 4)
    }

    private static func pointCount(in track: GPXTrack) -> Int {
        GPXUtils.trackPointCount(track)
    }

    static func normalizedKnownType(_ type: String?) -> String? {
        let normalized = type?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !normalized.isEmpty, normalized.caseInsensitiveCompare("unknown") != .orderedSame else {
            return nil
        }
        return normalized.lowercased()
    }

    static func isUnknownType(_ type: String?) -> Bool {
        normalizedKnownType(type) == nil
    }
}

/// Pure consecutive same-place visit merger: collapses adjacent waypoints that share the same known
/// Place ID (including `previousIds`) and lie within that Place's polygon or radius with no track between them.
enum AutomaticVisitMerger {
    struct MergeResult: Equatable {
        let mergedPairsCount: Int
        let resultingWaypointCount: Int

        var didMerge: Bool {
            mergedPairsCount > 0
        }
    }

    static func isCoordinate(_ coordinate: CLLocationCoordinate2D, inside place: Place) -> Bool {
        guard coordinate.latitude.isFinite, coordinate.longitude.isFinite else { return false }
        if let polygonPoints = place.perimeterPolygonPoints, polygonPoints.count >= 3 {
            let polygon = polygonPoints.map { ($0.latitude, $0.longitude) }
            return CoordinateConverter.pointInPolygon(lat: coordinate.latitude, lng: coordinate.longitude, polygon: polygon)
        }
        guard place.radius.isFinite, place.radius > 0 else { return false }
        return coordinate.distance(to: place.centerCoordinate) <= place.radius
    }

    static func hasInterveningTrack(
        between earlier: GPXWaypoint,
        and later: GPXWaypoint,
        tracks: [GPXTrack]
    ) -> Bool {
        guard let t1 = earlier.time, let t2 = later.time else { return true }
        let start = min(t1, t2)
        let end = max(t1, t2)
        for track in tracks {
            guard let range = GPXUtils.trackTimeRange(track) else { continue }
            if range.end > start && range.start < end {
                return true
            }
        }
        return false
    }

    /// Collapses runs of consecutive visits sharing the same canonical Place ID (where every visit in the run
    /// falls inside the Place's polygon or radius and has no intervening track) into a single visit per run.
    /// - `restrictToDeletedRanges`: when provided (e.g., after deleting a track or visit), only merges adjacent
    ///   visits that bracket at least one deleted time range so unrelated earlier manual splits stay intact.
    /// - `restrictToTargetWaypoint`: when provided (e.g., after editing a specific visit), only merges the run
    ///   containing that edited waypoint.
    @discardableResult
    static func mergeConsecutiveSamePlaceVisits(
        waypoints: inout [GPXWaypoint],
        tracks: [GPXTrack],
        positionMode: AutoMergeVisitPositionMode,
        addSteps: Bool,
        places: [Place],
        restrictToDeletedRanges: [(start: Date, end: Date)]? = nil,
        restrictToTargetWaypoint: GPXWaypoint? = nil
    ) -> MergeResult {
        guard waypoints.count >= 2 else {
            return MergeResult(mergedPairsCount: 0, resultingWaypointCount: waypoints.count)
        }

        // Build fast lookup for both primary placeId and previousIds
        var placeById: [String: Place] = [:]
        placeById.reserveCapacity(places.count)
        for place in places {
            placeById[place.placeId] = place
            if let prevIds = place.previousIds {
                for case let prevId? in prevIds where !prevId.isEmpty && placeById[prevId] == nil {
                    placeById[prevId] = place
                }
            }
        }

        func resolvedPlaceIfInside(_ wp: GPXWaypoint) -> Place? {
            guard let rawId = PersistedTrackingAnchor.normalizedPlaceId(wp.extensions?[GPXExtensionKey.placeId.rawValue].text),
                  let place = placeById[rawId],
                  let lat = wp.latitude,
                  let lon = wp.longitude else {
                return nil
            }
            let coord = CLLocationCoordinate2D(latitude: lat, longitude: lon)
            return isCoordinate(coord, inside: place) ? place : nil
        }

        func pairAllowedByDeletedRanges(_ earlier: GPXWaypoint, _ later: GPXWaypoint) -> Bool {
            guard let ranges = restrictToDeletedRanges else { return true }
            guard let t1 = earlier.time, let t2 = later.time else { return false }
            let start = min(t1, t2)
            let end = max(t1, t2)
            return ranges.contains { del in
                del.end >= start && del.start <= end
            }
        }

        // Preserve chronological order before grouping runs
        let sorted = waypoints.sorted { ($0.time ?? Date.distantPast) < ($1.time ?? Date.distantPast) }
        var result: [GPXWaypoint] = []
        result.reserveCapacity(sorted.count)

        var mergedCount = 0
        var i = 0
        while i < sorted.count {
            let firstWp = sorted[i]
            guard let runPlace = resolvedPlaceIfInside(firstWp) else {
                result.append(firstWp)
                i += 1
                continue
            }

            var run: [GPXWaypoint] = [firstWp]
            var j = i + 1
            while j < sorted.count {
                let candidate = sorted[j]
                guard let candidatePlace = resolvedPlaceIfInside(candidate),
                      candidatePlace.placeId == runPlace.placeId,
                      !hasInterveningTrack(between: run.last!, and: candidate, tracks: tracks),
                      pairAllowedByDeletedRanges(run.last!, candidate) else {
                    break
                }
                run.append(candidate)
                j += 1
            }

            let targetAllowed: Bool
            if let target = restrictToTargetWaypoint {
                targetAllowed = run.contains { $0 === target }
            } else {
                targetAllowed = true
            }

            if run.count == 1 || !targetAllowed {
                result.append(contentsOf: run)
            } else {
                let merged = buildMergedWaypoint(from: run, positionMode: positionMode, addSteps: addSteps)
                result.append(merged)
                mergedCount += (run.count - 1)
            }
            i = j
        }

        if mergedCount > 0 {
            waypoints = result
        }
        return MergeResult(mergedPairsCount: mergedCount, resultingWaypointCount: waypoints.count)
    }

    private static func buildMergedWaypoint(
        from run: [GPXWaypoint],
        positionMode: AutoMergeVisitPositionMode,
        addSteps: Bool
    ) -> GPXWaypoint {
        let first = run.first!
        let last = run.last!

        let baseSource: GPXWaypoint
        switch positionMode {
        case .earlier, .average:
            baseSource = first
        case .later:
            baseSource = last
        }

        let merged = GPXUtils.deepCopyAsWaypoint(baseSource)
        // Always keep the earliest arrival timestamp so full stay duration is preserved
        merged.time = first.time

        switch positionMode {
        case .earlier:
            merged.latitude = first.latitude
            merged.longitude = first.longitude
            merged.elevation = first.elevation
        case .later:
            merged.latitude = last.latitude
            merged.longitude = last.longitude
            merged.elevation = last.elevation
        case .average:
            let lats = run.compactMap(\.latitude)
            let lons = run.compactMap(\.longitude)
            if !lats.isEmpty && lats.count == lons.count {
                let avgLat = lats.reduce(0, +) / Double(lats.count)
                let avgLon = lons.reduce(0, +) / Double(lons.count)
                merged.latitude = avgLat.roundedTo5DecimalPlaces()
                merged.longitude = avgLon.roundedTo5DecimalPlaces()
            }
            let elevations = run.compactMap(\.elevation)
            if !elevations.isEmpty {
                let avgEle = elevations.reduce(0, +) / Double(elevations.count)
                merged.elevation = avgEle.roundedTo5DecimalPlaces()
            }
        }

        // Combine non-conflicting extensions from all visits in the run (base wins on conflicts)
        var combinedExt: [String: String] = [:]
        for wp in run {
            if let ext = wp.extensions {
                for child in ext.children {
                    if let text = child.text, !child.name.isEmpty, combinedExt[child.name] == nil {
                        combinedExt[child.name] = text
                    }
                }
            }
        }
        if let baseExt = baseSource.extensions {
            for child in baseExt.children {
                if let text = child.text, !child.name.isEmpty {
                    combinedExt[child.name] = text
                }
            }
        }

        if addSteps {
            let totalSteps = run.reduce(0) { sum, wp in
                sum + (Int(wp.extensions?[GPXExtensionKey.steps.rawValue].text ?? "0") ?? 0)
            }
            if totalSteps > 0 {
                combinedExt[GPXExtensionKey.steps.rawValue] = String(totalSteps)
            } else {
                combinedExt.removeValue(forKey: GPXExtensionKey.steps.rawValue)
            }
        }

        if !combinedExt.isEmpty {
            let newExt = GPXExtensions()
            newExt.append(at: nil, contents: combinedExt)
            merged.extensions = newExt
        } else {
            merged.extensions = nil
        }

        return merged
    }
}

/// Value-type representation of a CoreMotion activity history record for testable departure estimation.
struct MotionHistoryEntry: Equatable, Sendable {
    let startDate: Date
    let stationary: Bool
    let walking: Bool
    let running: Bool
    let cycling: Bool
    let automotive: Bool
    let confidence: CMMotionActivityConfidence

    var isActiveMotion: Bool {
        walking || running || cycling || automotive
    }

    var isPureStationary: Bool {
        stationary && !isActiveMotion
    }

    var isPureUnknown: Bool {
        !stationary && !isActiveMotion
    }

    init(
        startDate: Date,
        stationary: Bool = false,
        walking: Bool = false,
        running: Bool = false,
        cycling: Bool = false,
        automotive: Bool = false,
        confidence: CMMotionActivityConfidence = .medium
    ) {
        self.startDate = startDate
        self.stationary = stationary
        self.walking = walking
        self.running = running
        self.cycling = cycling
        self.automotive = automotive
        self.confidence = confidence
    }

    init(activity: CMMotionActivity) {
        self.startDate = activity.startDate
        self.stationary = activity.stationary
        self.walking = activity.walking
        self.running = activity.running
        self.cycling = activity.cycling
        self.automotive = activity.automotive
        self.confidence = activity.confidence
    }
}

/// Estimates when the user actually started moving between a stationary fix (`windowStart`)
/// and the first moving GPS fix (`windowEnd`) using CoreMotion history.
enum StationaryDepartureEstimator {
    /// Maximum trailing stationary duration (e.g. pausing briefly at a crosswalk/doorway right before
    /// GPS locks) that is skipped when scanning backward for the active departure run.
    static let maxTrailingStationaryTolerance: TimeInterval = 180

    static func estimateMovementStart(
        activities: [MotionHistoryEntry],
        windowStart: Date,
        windowEnd: Date
    ) -> Date? {
        guard windowEnd > windowStart, !activities.isEmpty else { return nil }

        // Keep chronological, non-unknown events up to windowEnd
        let meaningful = activities
            .filter { !$0.isPureUnknown && $0.startDate <= windowEnd }
            .sorted { $0.startDate < $1.startDate }
        guard !meaningful.isEmpty else { return nil }

        // Prefer medium/high confidence events when confident active motion exists in the window
        let confident = meaningful.filter { $0.confidence != .low }
        let hasConfidentActiveInWindow = confident.contains {
            $0.isActiveMotion && $0.startDate >= windowStart
        }
        let pool = hasConfidentActiveInWindow ? confident : meaningful

        var earliestActiveStart: Date? = nil
        var trailingStationaryStart: Date? = nil

        for event in pool.reversed() {
            if event.isActiveMotion {
                if earliestActiveStart == nil, let trailStart = trailingStationaryStart {
                    // Only bridge across a brief trailing stationary pause (e.g., waiting at a crosswalk),
                    // NOT a multi-hour stationary stay after an earlier brief walk around the house.
                    if windowEnd.timeIntervalSince(trailStart) > maxTrailingStationaryTolerance {
                        return nil
                    }
                }
                earliestActiveStart = event.startDate
            } else if event.isPureStationary {
                if earliestActiveStart != nil {
                    // Reached the stationary state right before the final departure run!
                    break
                } else {
                    trailingStationaryStart = event.startDate
                }
            }
        }

        guard let rawStart = earliestActiveStart else { return nil }
        let clamped = max(windowStart, rawStart)
        guard clamped < windowEnd else { return nil }
        return clamped
    }
}

enum MidnightRolloverDecision: Equatable {
    case alreadyDoneToday
    case inProgress
    case withinGracePeriod
    case shouldForce
}

/// Pure, calendar-aware scheduling & clamping logic for midnight GPX rollovers.
enum MidnightRolloverPolicy {
    static func nextMidnightTriggerDate(
        after now: Date,
        gracePeriod: TimeInterval,
        calendar: Calendar = .autoupdatingCurrent
    ) -> Date? {
        let startOfToday = calendar.startOfDay(for: now)
        guard let startOfTomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday) else {
            return nil
        }
        return startOfTomorrow.addingTimeInterval(gracePeriod)
    }

    static func evaluateLocationArrival(
        now: Date,
        lastMidnightUpdateDate: Date?,
        isInProgress: Bool,
        gracePeriod: TimeInterval,
        calendar: Calendar = .autoupdatingCurrent
    ) -> MidnightRolloverDecision {
        if let lastMidnight = lastMidnightUpdateDate, calendar.isDate(lastMidnight, inSameDayAs: now) {
            return .alreadyDoneToday
        }
        if isInProgress {
            return .inProgress
        }
        let startOfDay = calendar.startOfDay(for: now)
        if now.timeIntervalSince(startOfDay) < gracePeriod {
            return .withinGracePeriod
        }
        return .shouldForce
    }

    static func clampedWaypointTime(
        rawTimestamp: Date,
        saveDate: Date,
        isMidnightUpdate: Bool,
        calendar: Calendar = .autoupdatingCurrent
    ) -> Date {
        if isMidnightUpdate {
            return saveDate
        }
        let startOfSaveDay = calendar.startOfDay(for: saveDate)
        return max(rawTimestamp, startOfSaveDay)
    }
}

/// Persisted snapshot of the latest GPX-committed tracking anchor.
struct PersistedTrackingAnchor: Codable, Equatable, Sendable {
    let latitude: Double
    let longitude: Double
    let timestamp: Date
    let type: LocationUpdateType
    let placeId: String?

    var location: CLLocation {
        CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
            altitude: 0,
            horizontalAccuracy: 0,
            verticalAccuracy: -1,
            timestamp: timestamp
        )
    }

    static func normalizedPlaceId(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed != "-1" else {
            return nil
        }
        return trimmed
    }
}

/// Value-type snapshot of CoreMotion activity so tracking policies stay pure and unit-testable.
struct MotionActivitySnapshot: Equatable, Sendable {
    let stationary: Bool
    let walking: Bool
    let running: Bool
    let cycling: Bool
    let automotive: Bool
    let confidence: CMMotionActivityConfidence

    var hasConfidentActiveMotion: Bool {
        (walking || running || cycling || automotive) && confidence != .low
    }

    var hasConfidentFastMotion: Bool {
        (running || cycling || automotive) && confidence != .low
    }

    init(
        stationary: Bool = false,
        walking: Bool = false,
        running: Bool = false,
        cycling: Bool = false,
        automotive: Bool = false,
        confidence: CMMotionActivityConfidence = .low
    ) {
        self.stationary = stationary
        self.walking = walking
        self.running = running
        self.cycling = cycling
        self.automotive = automotive
        self.confidence = confidence
    }

    init(activity: CMMotionActivity) {
        self.stationary = activity.stationary
        self.walking = activity.walking
        self.running = activity.running
        self.cycling = activity.cycling
        self.automotive = activity.automotive
        self.confidence = activity.confidence
    }
}

struct TrackingBootstrapResolution: Equatable, Sendable {
    let anchor: PersistedTrackingAnchor?
    let mode: LocationUpdateType
    let shouldArmStationaryTimer: Bool
    let shouldStartStationaryStepsTimer: Bool
}

/// Pure startup rehydration, stale-fix filtering, sticky-place hysteresis, and cold-start policies.
enum TrackingStartupPolicy {
    static func latestAnchor(
        waypoints: [GPXWaypoint],
        tracks: [GPXTrack],
        placeIdLookup: ((CLLocationCoordinate2D) -> String?)? = nil
    ) -> PersistedTrackingAnchor? {
        var latestWaypoint: (waypoint: GPXWaypoint, time: Date)?
        for wp in waypoints {
            guard let time = wp.time, wp.latitude != nil, wp.longitude != nil else { continue }
            if latestWaypoint == nil || time > latestWaypoint!.time {
                latestWaypoint = (wp, time)
            }
        }

        var latestTrackPoint: (point: GPXTrackPoint, time: Date)?
        for track in tracks {
            for segment in track.segments {
                for point in segment.points {
                    guard let time = point.time, point.latitude != nil, point.longitude != nil else { continue }
                    if latestTrackPoint == nil || time >= latestTrackPoint!.time {
                        latestTrackPoint = (point, time)
                    }
                }
            }
        }

        if let tp = latestTrackPoint, latestWaypoint == nil || tp.time >= latestWaypoint!.time {
            guard let lat = tp.point.latitude, let lon = tp.point.longitude else { return nil }
            return PersistedTrackingAnchor(
                latitude: lat,
                longitude: lon,
                timestamp: tp.time,
                type: .moving,
                placeId: nil
            )
        }

        if let wp = latestWaypoint, let lat = wp.waypoint.latitude, let lon = wp.waypoint.longitude {
            let rawPlaceId = wp.waypoint.extensions?[GPXExtensionKey.placeId.rawValue].text
            let isOneTimeVisit = rawPlaceId?.trimmingCharacters(in: .whitespacesAndNewlines) == "-1"
            var resolvedPlaceId = PersistedTrackingAnchor.normalizedPlaceId(rawPlaceId)
            if resolvedPlaceId == nil, !isOneTimeVisit, let lookup = placeIdLookup {
                resolvedPlaceId = PersistedTrackingAnchor.normalizedPlaceId(
                    lookup(CLLocationCoordinate2D(latitude: lat, longitude: lon))
                )
            }
            return PersistedTrackingAnchor(
                latitude: lat,
                longitude: lon,
                timestamp: wp.time,
                type: .stationary,
                placeId: resolvedPlaceId
            )
        }

        return nil
    }

    static func resolveBootstrapState(
        latestGPXAnchor: PersistedTrackingAnchor?,
        persistedAnchor: PersistedTrackingAnchor?,
        persistedLastUpdateType: LocationUpdateType?
    ) -> TrackingBootstrapResolution {
        if let gpxAnchor = latestGPXAnchor {
            return TrackingBootstrapResolution(
                anchor: gpxAnchor,
                mode: gpxAnchor.type,
                shouldArmStationaryTimer: gpxAnchor.type == .moving,
                shouldStartStationaryStepsTimer: gpxAnchor.type == .stationary
            )
        }

        let fallbackMode = persistedAnchor?.type ?? persistedLastUpdateType ?? .stationary
        return TrackingBootstrapResolution(
            anchor: nil,
            mode: fallbackMode,
            shouldArmStationaryTimer: false,
            shouldStartStationaryStepsTimer: fallbackMode == .stationary
        )
    }

    static func isStaleCachedFix(
        locationTimestamp: Date,
        lastSavedTimestamp: Date?,
        now: Date
    ) -> Bool {
        guard let lastSaved = lastSavedTimestamp, lastSaved <= now else {
            return false
        }
        return locationTimestamp <= lastSaved
    }

    static func shouldSuppressMovementInsideStationaryPlace(
        isStationaryMode: Bool,
        stationaryPlaceId: String?,
        matchingPlaceIdsAtNewLocation: Set<String>,
        locationSpeed: CLLocationSpeed,
        speedAccuracy: CLLocationSpeedAccuracy,
        motion: MotionActivitySnapshot?
    ) -> Bool {
        guard isStationaryMode,
              let placeId = PersistedTrackingAnchor.normalizedPlaceId(stationaryPlaceId),
              matchingPlaceIdsAtNewLocation.contains(placeId) else {
            return false
        }

        // Allow genuine high-speed or vehicle/cycling/running departure inside very large places (e.g., airports/campuses).
        let hasFastReliableSpeed = locationSpeed >= 2.5 && (speedAccuracy < 0 || speedAccuracy <= 3.0)
        if hasFastReliableSpeed {
            return false
        }
        if let motion, motion.hasConfidentFastMotion && !motion.stationary {
            return false
        }
        return true
    }

    static func initialUpdateTypeForEmptyDay(
        isInsideKnownPlace: Bool,
        persistedLastUpdateType: LocationUpdateType?,
        locationSpeed: CLLocationSpeed,
        horizontalAccuracy: CLLocationAccuracy,
        motion: MotionActivitySnapshot?
    ) -> LocationUpdateType {
        let hasAccurateFix = horizontalAccuracy >= 0 && horizontalAccuracy <= 50

        if isInsideKnownPlace {
            if hasAccurateFix && locationSpeed >= 2.5 {
                return .moving
            }
            if let motion, motion.hasConfidentFastMotion && !motion.stationary {
                return .moving
            }
            return .stationary
        }

        if let motion {
            if motion.stationary && !motion.hasConfidentActiveMotion {
                return .stationary
            }
            if motion.hasConfidentActiveMotion && !motion.stationary {
                return .moving
            }
        }

        if hasAccurateFix && locationSpeed >= 1.5 {
            return .moving
        }

        if persistedLastUpdateType == .moving {
            return .moving
        }

        return .stationary
    }

    static func isWithinSameStationaryArea(
        newCoordinate: CLLocationCoordinate2D,
        previousWaypointCoordinate: CLLocationCoordinate2D,
        previousPlace: Place?,
        unknownRadius: Double
    ) -> Bool {
        if let place = previousPlace {
            if let polygon = place.perimeterPolygonPoints, polygon.count >= 3 {
                let polyTuples = polygon.map { ($0.latitude, $0.longitude) }
                if CoordinateConverter.pointInPolygon(lat: newCoordinate.latitude, lng: newCoordinate.longitude, polygon: polyTuples) {
                    return true
                }
            }
            if newCoordinate.distance(to: place.centerCoordinate) <= place.radius {
                return true
            }
        }

        let fallbackRadius = previousPlace?.radius ?? unknownRadius
        let distance = CLLocation(latitude: newCoordinate.latitude, longitude: newCoordinate.longitude)
            .distance(from: CLLocation(latitude: previousWaypointCoordinate.latitude, longitude: previousWaypointCoordinate.longitude))
        return distance <= fallbackRadius
    }
}
