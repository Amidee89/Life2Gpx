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
    private var lastRawHeading: Double?

    private var previousSavedLocation: CLLocation?
    private var locationUpdateTimer: Timer?
    private var customDistanceFilter: CLLocationDistance = 20
    private var currentDate: Date?
    private var minimumUpdateInterval: TimeInterval { TimeInterval(SettingsManager.shared.minimumUpdateInterval) }
    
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
    private var isLoadingPreviousLocation = false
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


    override init() {
        super.init()
        LogManager.shared.logData(context: "LocationManagerInit", content: "Initializing LocationManager.", verbosity: 3)
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: ["DeadMansSwitch"])
        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            if let error = error {
                print("Notification permission request error: \(error)")
            }
        }
        
        if let savedTimestamp = UserDefaults.standard.object(forKey: "lastUpdateTimestamp") as? Date {
             lastUpdateTimestamp = savedTimestamp
        }
        if let savedMidnightDate = UserDefaults.standard.object(forKey: "lastMidnightUpdateDate") as? Date {
             lastMidnightUpdateDate = savedMidnightDate
        }
        
        if !SettingsManager.shared.disableTracking {
            setupLocationManager()
            setupMotionActivityManager()
            scheduleMidnightUpdate()
            scheduleDeadMansSwitchNotification()
            startNotificationResetTimer()
            WorkoutManager.shared.checkActiveOrRecentWorkouts()
        }
        
        setupPedometer()
        loadPreviousSavedLocationAsync()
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
            WidgetCenter.shared.reloadTimelines(ofKind: "Lockscreen_Widgets")
        }
    }

    private func loadPreviousSavedLocationAsync() {
        guard previousSavedLocation == nil, !isLoadingPreviousLocation else { return }
        isLoadingPreviousLocation = true
        GPXManager.shared.loadFile(forDate: Date()) { [weak self] loadedGpxWaypoints, loadedGpxTracks in
            guard let self = self else { return }
            self.isLoadingPreviousLocation = false
            guard self.previousSavedLocation == nil else { return }
            if let mostRecent = self.getMostRecentGPXElement(waypoints: loadedGpxWaypoints, tracks: loadedGpxTracks),
               let lat = mostRecent.latitude, let lon = mostRecent.longitude {
                self.previousSavedLocation = CLLocation(latitude: lat, longitude: lon)
            }
        }
    }

    func stopAllTracking() {
        locationManager.stopUpdatingLocation()
        locationManager.stopUpdatingHeading()
        motionActivityManager.stopActivityUpdates()
        midnightTimer?.invalidate()
        stopNotificationResetTimer()
        
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["DeadMansSwitch", "UnknownPlaceCheckIn"])
        
        LogManager.shared.logData(context: "LocationManager", content: "All tracking stopped.", verbosity: 2)
    }

    func startAllTracking() {
        setupLocationManager()
        setupMotionActivityManager()
        scheduleMidnightUpdate()
        scheduleDeadMansSwitchNotification()
        startNotificationResetTimer()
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
            if let location = locationManager.location {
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
        
        if !filteredByPositionQueue.isEmpty {
            filteredByPositionQueue.removeAll()
            LogManager.shared.logData(context: "LocationManager", content: "ForceMidnightUpdate: Cleared filteredByPositionQueue for the new day.", verbosity: 4)
        }
        
        let rawType = UserDefaults.standard.string(forKey: "lastUpdateType") ?? ""
        let updateType = LocationUpdateType(rawValue: rawType) ?? .stationary
        LogManager.shared.logData(context: "LocationManager", content: "ForceMidnightUpdate: Forcing update with type: \(updateType.rawValue).", verbosity: 3)
        // Note: lastMidnightUpdateDate is persisted only after appendLocationToFile commits successfully.
        appendLocationToFile(type: updateType, debug: "Midnight Update")
        scheduleMidnightUpdate()
    }
    
    private func scheduleDeadMansSwitchNotification() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["DeadMansSwitch"]) 
        
        guard SettingsManager.shared.enableDeadMansSwitch else {
            return
        }

        let content = UNMutableNotificationContent()
        content.title = "Recording Stopped"
        content.body = "Life2Gpx probably crashed and stopped recording. Tap here to restart it. Sorry!"
        content.sound = .default
        content.interruptionLevel = .timeSensitive

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: deadMansSwitchTriggerTime, repeats: false) // configured switch time

        let request = UNNotificationRequest(identifier: "DeadMansSwitch", content: content, trigger: trigger)

        center.add(request) { error in
            if let error = error {
                print("Error scheduling notification: \(error)")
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
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["UnknownPlaceCheckIn"])
        LogManager.shared.logData(context: "LocationManager", content: "Cancelled pending UnknownPlaceCheckIn notification.", verbosity: 4)
    }

    private func scheduleUnknownPlaceCheckInNotification(for waypoint: GPXWaypoint) {
        guard SettingsManager.shared.sendNotificationOnUnknownPlace else {
            LogManager.shared.logData(context: "LocationManager", content: "Skip scheduling UnknownPlaceCheckIn: setting is disabled.", verbosity: 4)
            return
        }
        
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["UnknownPlaceCheckIn"])
        
        let content = UNMutableNotificationContent()
        content.title = "Unknown Place Detected"
        content.body = "Tap here to add a name to this unknown place"
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        
        let waypointTime = waypoint.time ?? Date()
        let userInfo: [AnyHashable: Any] = [
            "waypointTimestamp": waypointTime.timeIntervalSince1970,
            "latitude": waypoint.latitude ?? 0.0,
            "longitude": waypoint.longitude ?? 0.0
        ]
        content.userInfo = userInfo
        
        let triggerSeconds = SettingsManager.shared.unknownPlaceNotificationSeconds
        
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: triggerSeconds, repeats: false)
        let request = UNNotificationRequest(identifier: "UnknownPlaceCheckIn", content: content, trigger: trigger)
        
        center.add(request) { error in
            if let error = error {
                LogManager.shared.logData(context: "LocationManager", content: "Error scheduling UnknownPlaceCheckIn: \(error.localizedDescription)", verbosity: 2)
            } else {
                LogManager.shared.logData(context: "LocationManager", content: "Scheduled UnknownPlaceCheckIn in \(SettingsManager.shared.unknownPlaceNotificationValue) \(SettingsManager.shared.unknownPlaceNotificationUnit) (\(triggerSeconds)s) for waypoint at \(waypointTime).", verbosity: 3)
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
        locationManager.requestAlwaysAuthorization()
        locationManager.allowsBackgroundLocationUpdates = true
        locationManager.pausesLocationUpdatesAutomatically = false
        locationManager.desiredAccuracy = SettingsManager.shared.movingLocationAccuracyLevel.clLocationAccuracy
        //if the filter is set, the background location updates will be absolutely unreliable. 
        //https://developer.apple.com/forums/thread/776698?answerId=829420022#829420022
        //maybe it could be set to other values when the app is in the foreground. 
        locationManager.distanceFilter = kCLDistanceFilterNone
        locationManager.startUpdatingLocation()
        if let location = locationManager.location {
            CoordinateConverter.updateDeviceLocation(location.coordinate)
        } else {
            CoordinateConverter.restoreLastKnownDeviceLocation(from: nil)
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
        let currentTime = Date()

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
        // Default to allow update if no previous timestamp; abs to prevent manual change of dates to distant future completely screwing up the eval.
        let timeSinceLastUpdate = abs(lastUpdateTimestamp.map { newUpdateDate.timeIntervalSince($0) } ?? minimumUpdateInterval + 1)
        LogManager.shared.logData(context: "LocationManager", content: "Time since last update: \(timeSinceLastUpdate) seconds.", verbosity: 5)
        LogManager.shared.logData(context: "LocationManager", content: "Using lastUpdateTimestamp: \(String(describing: lastUpdateTimestamp)) for calculation.", verbosity: 5)

        
        if previousSavedLocation == nil {
            LogManager.shared.logData(context: "LocationManager", content: "No previous location saved, triggering async load.", verbosity: 4)
            loadPreviousSavedLocationAsync()
        }
        if let previousSavedLocation = previousSavedLocation
        {
            let distanceFromPrevious = previousSavedLocation.distance(from: newLocation) - max(0, newLocation.horizontalAccuracy)
            LogManager.shared.logData(context: "LocationManager", content: "Distance from previous saved location (adjusted): \(distanceFromPrevious) meters.", verbosity: 5)

            if distanceFromPrevious >= customDistanceFilter && timeSinceLastUpdate >= minimumUpdateInterval
            {
                LogManager.shared.logData(context: "LocationManager", content: "Decision: Adding Moving point. Reason: Distance (\(String(format: "%.1f",distanceFromPrevious))m >= \(customDistanceFilter)m) and Time (\(String(format: "%.1f",timeSinceLastUpdate))s >= \(minimumUpdateInterval)s) thresholds met.", verbosity: 4)
                adjustSettingsForMovement()
                currentFilteredLocation = newLocation
                self.previousSavedLocation = newLocation
                appendLocationToFile(type: .moving)
                lastUpdateTimestamp = newUpdateDate
                updateSharedTrackingState(timestamp: newUpdateDate, type: .moving)

                if !self.filteredByPositionQueue.isEmpty {
                    self.filteredByPositionQueue.removeAll()
                    LogManager.shared.logData(context: "LocationManager", content: "Resetting filteredByPositionQueue because a new moving point was added.", verbosity: 4)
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
                 
                let intervalMinutes = SettingsManager.shared.stationaryStepsUpdateInterval
                if intervalMinutes > 0, let lastCheck = self.lastPedometerCheckDate, Date().timeIntervalSince(lastCheck) >= Double(intervalMinutes * 60) {
                    LogManager.shared.logData(context: "LocationManager", content: "Triggering steps update from background location update since we are skipping points.", verbosity: 4)
                    self.updateStationarySteps()
                }
            }
        }
        else
        {
            // No previous location means this is the first update ever
            if timeSinceLastUpdate >= minimumUpdateInterval
            {
                LogManager.shared.logData(context: "LocationManager", content: "Decision: Adding Moving point. Reason: No previous location saved and Time (\(String(format: "%.1f",timeSinceLastUpdate))s >= \(minimumUpdateInterval)s) threshold met.", verbosity: 4)
                adjustSettingsForMovement()
                currentFilteredLocation = newLocation
                appendLocationToFile(type: .moving, debug: "No PreviousLocation")
                lastUpdateTimestamp = newUpdateDate
                updateSharedTrackingState(timestamp: newUpdateDate, type: .moving)

                if !self.filteredByPositionQueue.isEmpty {
                    self.filteredByPositionQueue.removeAll()
                    LogManager.shared.logData(context: "LocationManager", content: "Resetting filteredByPositionQueue because a new moving point was added (no previous location).", verbosity: 4)
                }
            } else {
                self.lastSkippedLocation = newLocation
                LogManager.shared.logData(context: "LocationManager", content: "Decision: Skipping point. Reason: No previous location saved and Time (\(String(format: "%.1f",timeSinceLastUpdate))s < \(minimumUpdateInterval)s) threshold not met.", verbosity: 5)
            }
            self.previousSavedLocation = newLocation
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
            extraInfo: ["Locations Received": String(locations.count)]
        )
    }
    private func adjustSettingsForMovement() {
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
        startStationaryStepsUpdateTimer()
        customDistanceFilter = stationaryDistanceFilterConstant // Reset custom distance filter for stationary
        LogManager.shared.logData(context: "LocationManager", content: "Decision: Adding Stationary point. Reason: Timer expired. Adjusting distance filter to \(customDistanceFilter)m.", verbosity: 4)
        appendLocationToFile(type: .stationary)
        UserDefaults.standard.set(LocationUpdateType.stationary.rawValue, forKey: "lastUpdateType")
        locationManager.stopUpdatingLocation()
        locationManager.desiredAccuracy = SettingsManager.shared.stationaryLocationAccuracyLevel.clLocationAccuracy
        locationManager.startUpdatingLocation()

    }
    
    private func appendLocationToFile(type: LocationUpdateType, debug: String = "") {
        guard var location = currentFilteredLocation else {
            print("No location to save")
            LogManager.shared.logData(context: "GPXAppend", content: "Attempting to append point failed: currentFilteredLocation is nil. Type: \(type.rawValue), Debug: '\(debug)'.", verbosity: 2)
            if debug == "Midnight Update" {
                self.isMidnightUpdateInProgress = false
            }
            return
        }

        if type == .stationary, !filteredByPositionQueue.isEmpty {
            let queueSize = filteredByPositionQueue.count
            LogManager.shared.logData(context: "GPXAppend", content: "Averaging location for stationary point from a queue of \(queueSize) points.", verbosity: 4)
            let count = Double(queueSize)
            let avgLatitude = filteredByPositionQueue.reduce(0.0) { $0 + $1.coordinate.latitude } / count
            let avgLongitude = filteredByPositionQueue.reduce(0.0) { $0 + $1.coordinate.longitude } / count
            let avgAltitude = filteredByPositionQueue.reduce(0.0) { $0 + $1.altitude } / count
            let avgHorizontalAccuracy = filteredByPositionQueue.reduce(0.0) { $0 + $1.horizontalAccuracy } / count
            let avgVerticalAccuracy = filteredByPositionQueue.reduce(0.0) { $0 + $1.verticalAccuracy } / count

            let avgCoordinate = CLLocationCoordinate2D(latitude: avgLatitude, longitude: avgLongitude)
            let firstTimestamp = filteredByPositionQueue.first?.timestamp ?? Date()
            
            location = CLLocation(coordinate: avgCoordinate,
                                  altitude: avgAltitude,
                                  horizontalAccuracy: avgHorizontalAccuracy,
                                  verticalAccuracy: avgVerticalAccuracy,
                                  timestamp: firstTimestamp)
        }
        
        let appendAttemptTime = Date()
        let appendId = UUID().uuidString.prefix(8)
        LogManager.shared.logData(context: "GPXAppend", content: "[\(appendId)] Attempting to append point at \(appendAttemptTime). Type: \(type.rawValue), Location: (\(location.coordinate.latitude), \(location.coordinate.longitude)), Debug: '\(debug)'.", verbosity: 3)

        let isMidnightUpdate = (debug == "Midnight Update")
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
                    if let lastTrack = gpxTracks.last, 
                        let lastSegment = lastTrack.segments.last,
                        (lastSegment.points.last?.time ?? Date.distantFuture) > latestWaypointTime
                    {
                        let modifiedLastTrack = lastTrack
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
                        
                        if let workoutType = WorkoutManager.shared.activeWorkoutType ?? newTrackPoint.extensions?[GPXExtensionKey.workoutType.rawValue].text {
                            modifiedLastTrack.type = workoutType
                        } else {
                            modifiedLastTrack.type = predominantActivity
                        }
                        modifiedLastSegment.points[modifiedLastSegment.points.count - 1] = newTrackPoint
                        gpxTracks[gpxTracks.count - 1] = modifiedLastTrack
                        
                    } else {
                        let newSegment = GPXTrackSegment()
                        
                        let settings = SettingsManager.shared
                        if settings.useLastStationaryAsFirstTrackPoint,
                           let lastSkipped = self.lastSkippedLocation {
                            
                            let wpLat = lastSkipped.coordinate.latitude
                            let wpLon = lastSkipped.coordinate.longitude
                            var wpTime = lastSkipped.timestamp
                            
                            if let lastVisitTime = gpxWaypoints.compactMap(\.time).max(), lastVisitTime > wpTime {
                                wpTime = lastVisitTime
                            }
                            wpTime = max(wpTime, startOfSaveDay)
                            
                            if let newLat = newTrackPoint.latitude,
                               let newLon = newTrackPoint.longitude,
                               let newTime = newTrackPoint.time {
                                
                                let lastWpLocation = CLLocation(latitude: wpLat, longitude: wpLon)
                                let newLocation = CLLocation(latitude: newLat, longitude: newLon)
                                
                                let distance = newLocation.distance(from: lastWpLocation)
                                let timeDiff = newTime.timeIntervalSince(wpTime)
                                
                                let distanceThreshold = Double(settings.lastStationaryDistanceThreshold)
                                let timeThreshold = Double(settings.lastStationaryTimeThreshold * 60)
                                
                                if distance >= distanceThreshold && timeDiff >= timeThreshold {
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
                    case .roundTripFiltered:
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
                    
                    if let lastTrack = gpxTracks.last {
                        let hasWorkoutType = lastTrack.segments.flatMap({ $0.points }).contains(where: { $0.extensions?[GPXExtensionKey.workoutType.rawValue].text != nil })
                        if !hasWorkoutType {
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

                if isMidnightUpdate {
                    self.isMidnightUpdateInProgress = false
                    if success {
                        self.lastMidnightUpdateDate = saveDate
                        UserDefaults.standard.set(saveDate, forKey: "lastMidnightUpdateDate")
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
                WorkoutManager.shared.syncWorkoutsToGPX()
                NotificationManager.shared.refreshDailyRecapNotifications()
            }
        }
    }

    enum RoundTripFilterResult {
        case roundTripFiltered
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

        guard let lastTrack = gpxTracks.last,
              let firstSegment = lastTrack.segments.first,
              let firstPointTime = firstSegment.points.first?.time,
              lastTrack.segments.last?.points.last?.time ?? Date.distantPast > gpxWaypoints.last?.time ?? Date.distantPast
        else {
            return .notFiltered
        }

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

        let previousPlaceId = previousWaypoint.extensions?["PlaceId"].text
        let radius: Double
        if let placeId = previousPlaceId,
           let place = PlaceManager.shared.getAllPlaces().first(where: { $0.placeId == placeId }) {
            radius = place.radius
        } else {
            radius = Double(settings.roundTripUnknownRadius)
        }

        guard let prevLat = previousWaypoint.latitude, let prevLon = previousWaypoint.longitude else {
            return .notFiltered
        }
        let previousLocation = CLLocation(latitude: prevLat, longitude: prevLon)
        let distance = newLocation.distance(from: previousLocation)

        guard distance <= radius else {
            LogManager.shared.logData(context: "RoundTripFilter", content: "[\(appendId)] New point is \(String(format: "%.1f", distance))m from previous waypoint, exceeds radius \(String(format: "%.1f", radius))m. Not filtering.", verbosity: 4)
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

        LogManager.shared.logData(context: "RoundTripFilter", content: "[\(appendId)] Round trip track filtered: \(totalTrackPoints) points, \(String(format: "%.1f", distance))m from previous waypoint (radius: \(String(format: "%.1f", radius))m). Transferred \(trackSteps) steps to previous waypoint (total: \(combinedSteps)). Track removed, new point not saved.", verbosity: 3)

        return .roundTripFiltered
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

    static func mergePreviousUnknownTrackIfEligible(
        tracks: inout [GPXTrack],
        waypoints: [GPXWaypoint],
        maximumUnknownPoints: Int,
        minimumKnownPoints: Int
    ) -> MergeResult? {
        guard tracks.count >= 2 else { return nil }

        let knownTrackIndex = tracks.count - 1
        let unknownTrackIndex = knownTrackIndex - 1
        let knownTrack = tracks[knownTrackIndex]
        let unknownTrack = tracks[unknownTrackIndex]

        guard let knownType = normalizedKnownType(knownTrack.type),
              isUnknownType(unknownTrack.type)
        else {
            return nil
        }

        let knownPointCount = pointCount(in: knownTrack)
        let unknownPointCount = pointCount(in: unknownTrack)
        guard knownPointCount >= minimumKnownPoints,
              unknownPointCount > 0,
              unknownPointCount <= maximumUnknownPoints,
              let unknownEndTime = unknownTrack.segments.last?.points.last?.time,
              let knownStartTime = knownTrack.segments.first?.points.first?.time,
              unknownEndTime <= knownStartTime
        else {
            return nil
        }

        if let mostRecentWaypointTime = waypoints.compactMap(\.time).max(),
           mostRecentWaypointTime > unknownEndTime {
            return nil
        }

        knownTrack.segments.insert(contentsOf: unknownTrack.segments, at: 0)
        tracks.remove(at: unknownTrackIndex)

        return MergeResult(
            unknownPointCount: unknownPointCount,
            knownPointCount: knownPointCount,
            knownType: knownType
        )
    }

    private static func pointCount(in track: GPXTrack) -> Int {
        track.segments.reduce(0) { $0 + $1.points.count }
    }

    private static func normalizedKnownType(_ type: String?) -> String? {
        let normalized = type?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !normalized.isEmpty, normalized.caseInsensitiveCompare("unknown") != .orderedSame else {
            return nil
        }
        return normalized
    }

    private static func isUnknownType(_ type: String?) -> Bool {
        normalizedKnownType(type) == nil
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
