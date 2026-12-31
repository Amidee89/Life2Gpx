import Foundation
import Combine
import UserNotifications
import CoreGPX

class NotificationManager: ObservableObject {
    static let shared = NotificationManager()
    
    @Published var pendingUnknownPlaceUserInfo: [AnyHashable: Any]? = nil
    @Published var pendingUnknownTrackUserInfo: [AnyHashable: Any]? = nil
    @Published var pendingDailyRecapDate: Date? = nil
    private var lastNotificationNavigationDate: Date? = nil
    private let notificationQueue = DispatchQueue(label: "com.DeltaCygniLabs.Life2Gpx.NotificationManager.queue", qos: .utility)

    var hasRecentOrPendingNotificationNavigation: Bool {
        if pendingUnknownPlaceUserInfo != nil || pendingUnknownTrackUserInfo != nil || pendingDailyRecapDate != nil {
            return true
        }
        if let lastNav = lastNotificationNavigationDate, Date().timeIntervalSince(lastNav) < 5.0 {
            return true
        }
        return false
    }
    
    private init() {}
    
    func handleNotificationTap(userInfo: [AnyHashable: Any]) {
        DispatchQueue.main.async {
            self.lastNotificationNavigationDate = Date()
            self.pendingUnknownPlaceUserInfo = userInfo
            NotificationCenter.default.post(name: .openEditVisitForUnknownPlace, object: nil, userInfo: userInfo)
        }
    }

    func handleUnknownTrackNotificationTap(userInfo: [AnyHashable: Any]) {
        DispatchQueue.main.async {
            self.lastNotificationNavigationDate = Date()
            self.pendingUnknownTrackUserInfo = userInfo
            NotificationCenter.default.post(name: .openEditTrackForUnknownTrack, object: nil, userInfo: userInfo)
        }
    }

    func handleDailyRecapNotificationTap(date: Date) {
        DispatchQueue.main.async {
            self.lastNotificationNavigationDate = Date()
            self.pendingDailyRecapDate = date
            NotificationCenter.default.post(
                name: .openDayFromNotification,
                object: nil,
                userInfo: ["fileDateTimestamp": date.timeIntervalSince1970]
            )
        }
    }

    func cancelUnknownPlaceNotification(forWaypointTime waypointTime: Date?) {
        guard let wpTime = waypointTime?.timeIntervalSince1970 else { return }
        
        let center = UNUserNotificationCenter.current()
        
        center.getPendingNotificationRequests { requests in
            if let request = requests.first(where: { $0.identifier == "UnknownPlaceCheckIn" }),
               let timestamp = request.content.userInfo["waypointTimestamp"] as? TimeInterval,
               abs(timestamp - wpTime) < 1.0 {
                center.removePendingNotificationRequests(withIdentifiers: ["UnknownPlaceCheckIn"])
            }
        }
        
        center.getDeliveredNotifications { notifications in
            if let notification = notifications.first(where: { $0.request.identifier == "UnknownPlaceCheckIn" }),
               let timestamp = notification.request.content.userInfo["waypointTimestamp"] as? TimeInterval,
               abs(timestamp - wpTime) < 1.0 {
                center.removeDeliveredNotifications(withIdentifiers: ["UnknownPlaceCheckIn"])
            }
        }
    }

    static func isUnknownTrack(_ track: GPXTrack) -> Bool {
        guard !GPXUtils.isZeroPointTrack(track) else {
            return false
        }
        guard let type = track.type?.trimmingCharacters(in: .whitespacesAndNewlines), !type.isEmpty else {
            return true
        }
        return type.caseInsensitiveCompare("unknown") == .orderedSame
    }

    static func isUnknownPlace(_ waypoint: GPXWaypoint) -> Bool {
        guard let placeId = waypoint.extensions?["PlaceId"].text?.trimmingCharacters(in: .whitespacesAndNewlines), !placeId.isEmpty else {
            return true
        }
        if placeId == "-1" {
            let name = waypoint.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return name.isEmpty
        }
        return false
    }

    struct DailyRecapData {
        let placesCount: Int
        let unknownPlacesCount: Int
        let unknownTracksCount: Int
        let activities: [(type: String, meters: Double)]
        let totalSteps: Int
    }

    static func extractDailyRecapData(waypoints: [GPXWaypoint], tracks: [GPXTrack]) -> DailyRecapData {
        let placesCount = waypoints.count
        let unknownPlacesCount = waypoints.filter { isUnknownPlace($0) }.count

        var totalSteps = 0
        for wp in waypoints {
            totalSteps += Int(wp.extensions?["Steps"].text ?? "0") ?? 0
        }

        var unknownTracksCount = 0
        var activityMap: [String: Double] = [:]

        for track in tracks {
            guard !GPXUtils.isZeroPointTrack(track) else { continue }
            if isUnknownTrack(track) {
                unknownTracksCount += 1
            }

            var trackDistance: Double = 0
            for segment in track.segments {
                for i in 0..<segment.points.count {
                    if i < segment.points.count - 1 {
                        trackDistance += calculateDistance(from: segment.points[i], to: segment.points[i + 1])
                    }
                    totalSteps += Int(segment.points[i].extensions?["Steps"].text ?? "0") ?? 0
                }
            }

            let rawType = track.type?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !isUnknownTrack(track) && !rawType.isEmpty {
                let key = rawType.lowercased()
                activityMap[key, default: 0] += trackDistance
            }
        }

        let activities = activityMap.map { (type: $0.key, meters: $0.value) }

        return DailyRecapData(
            placesCount: placesCount,
            unknownPlacesCount: unknownPlacesCount,
            unknownTracksCount: unknownTracksCount,
            activities: activities,
            totalSteps: totalSteps
        )
    }

    static func formatActivityRecapMessage(placesCount: Int, activities: [(type: String, meters: Double)], totalSteps: Int) -> String {
        let placesText: String
        if placesCount == 1 {
            placesText = "You visited 1 place"
        } else {
            placesText = "You visited \(placesCount) places"
        }

        let stepsText: String
        if totalSteps == 1 {
            stepsText = "1 step"
        } else {
            stepsText = "\(totalSteps) steps"
        }

        let sortedActivities = activities
            .filter { $0.meters >= 100 }
            .sorted { $0.meters > $1.meters }

        let topActivities = Array(sortedActivities.prefix(3))

        if topActivities.isEmpty {
            return "\(placesText), and walked \(stepsText)."
        }

        let formattedActivities = topActivities.map { item -> String in
            let typeName = PreferencesManager.shared.trackType(for: item.type)?.name.lowercased() ?? item.type.lowercased()
            let km = item.meters / 1000.0
            let rounded = (km * 10).rounded() / 10
            let kmText: String
            if rounded.truncatingRemainder(dividingBy: 1) == 0 {
                kmText = "\(Int(rounded)) km"
            } else {
                kmText = String(format: "%.1f km", locale: Locale(identifier: "en_US_POSIX"), rounded)
            }
            return "\(typeName) \(kmText)"
        }

        let activitiesText = formattedActivities.joined(separator: ", ")
        return "\(placesText), \(activitiesText), and walked \(stepsText)."
    }

    static func formatUnknownItemsRecapMessage(unknownPlacesCount: Int, unknownTracksCount: Int) -> String? {
        guard unknownPlacesCount > 0 || unknownTracksCount > 0 else {
            return nil
        }

        if unknownPlacesCount > 0 && unknownTracksCount == 0 {
            if unknownPlacesCount == 1 {
                return "You've been to 1 unknown place today."
            } else {
                return "You've been to \(unknownPlacesCount) unknown places today."
            }
        }

        if unknownPlacesCount == 0 && unknownTracksCount > 0 {
            if unknownTracksCount == 1 {
                return "There is 1 unknown type track today."
            } else {
                return "There are \(unknownTracksCount) unknown type tracks today."
            }
        }

        let placesText: String
        if unknownPlacesCount == 1 {
            placesText = "You've been to 1 unknown place"
        } else {
            placesText = "You've been to \(unknownPlacesCount) unknown places"
        }

        let tracksText: String
        if unknownTracksCount == 1 {
            tracksText = "there is 1 unknown type track today."
        } else {
            tracksText = "there are \(unknownTracksCount) unknown type tracks today."
        }

        return "\(placesText) and \(tracksText)"
    }

    /// Single-pass daily recap refresh: evaluates overdue recaps and schedules upcoming ones without cancelling freshly queued immediate notifications or parsing GPX twice.
    func refreshDailyRecapNotifications() {
        let settings = SettingsManager.shared
        guard settings.dailyActivityRecapEnabled || settings.dailyUnknownItemsRecapEnabled else {
            cancelDailyActivityRecapNotification()
            cancelDailyUnknownItemsRecapNotification()
            return
        }

        let today = Date()
        GPXManager.shared.loadFile(forDate: today) { [weak self] waypoints, tracks in
            guard let self = self else { return }
            let recapData = Self.extractDailyRecapData(waypoints: waypoints, tracks: tracks)
            self.evaluateAndScheduleRecapNotifications(with: recapData, now: today)
        }
    }

    func scheduleOrUpdateDailyRecapNotifications() {
        refreshDailyRecapNotifications()
    }

    func checkDailyRecapNotifications() {
        refreshDailyRecapNotifications()
    }

    private func evaluateAndScheduleRecapNotifications(with recapData: DailyRecapData, now: Date) {
        let settings = SettingsManager.shared
        let calendar = Calendar.autoupdatingCurrent
        let center = UNUserNotificationCenter.current()

        if settings.dailyActivityRecapEnabled {
            let alreadySentToday = settings.lastDailyActivityRecapDate != nil && calendar.isDate(settings.lastDailyActivityRecapDate!, inSameDayAs: now)
            let body = Self.formatActivityRecapMessage(
                placesCount: recapData.placesCount,
                activities: recapData.activities,
                totalSteps: recapData.totalSteps
            )
            if !alreadySentToday, let targetDate = Self.targetDateForToday(time: settings.dailyActivityRecapTime, now: now) {
                if now >= targetDate {
                    // Mark immediately on main thread before async center.add so concurrent refreshes won't duplicate or cancel it
                    SettingsManager.shared.lastDailyActivityRecapDate = now
                    sendImmediateRecapNotification(
                        identifier: "DailyActivityRecap",
                        title: "Daily Activity Recap",
                        body: body,
                        fileDate: now
                    )
                } else {
                    scheduleDailyNotification(
                        identifier: "DailyActivityRecap",
                        title: "Daily Activity Recap",
                        body: body,
                        time: settings.dailyActivityRecapTime,
                        now: now,
                        center: center
                    )
                }
            }
        } else {
            cancelDailyActivityRecapNotification()
        }

        if settings.dailyUnknownItemsRecapEnabled {
            let alreadySentToday = settings.lastDailyUnknownItemsRecapDate != nil && calendar.isDate(settings.lastDailyUnknownItemsRecapDate!, inSameDayAs: now)
            if !alreadySentToday, let targetDate = Self.targetDateForToday(time: settings.dailyUnknownItemsRecapTime, now: now) {
                if let body = Self.formatUnknownItemsRecapMessage(
                    unknownPlacesCount: recapData.unknownPlacesCount,
                    unknownTracksCount: recapData.unknownTracksCount
                ) {
                    if now >= targetDate {
                        SettingsManager.shared.lastDailyUnknownItemsRecapDate = now
                        sendImmediateRecapNotification(
                            identifier: "DailyUnknownItemsRecap",
                            title: "Daily Unknown Items Recap",
                            body: body,
                            fileDate: now
                        )
                    } else {
                        scheduleDailyNotification(
                            identifier: "DailyUnknownItemsRecap",
                            title: "Daily Unknown Items Recap",
                            body: body,
                            time: settings.dailyUnknownItemsRecapTime,
                            now: now,
                            center: center
                        )
                    }
                } else {
                    cancelDailyUnknownItemsRecapNotification()
                    if now >= targetDate {
                        SettingsManager.shared.lastDailyUnknownItemsRecapDate = now
                    }
                }
            }
        } else {
            cancelDailyUnknownItemsRecapNotification()
        }
    }

    private func scheduleDailyNotification(
        identifier: String,
        title: String,
        body: String,
        time: Date,
        now: Date,
        center: UNUserNotificationCenter
    ) {
        let calendar = Calendar.autoupdatingCurrent
        let timeComponents = calendar.dateComponents([.hour, .minute], from: time)
        var matchingComponents = calendar.dateComponents([.year, .month, .day], from: now)
        matchingComponents.hour = timeComponents.hour
        matchingComponents.minute = timeComponents.minute
        matchingComponents.second = 0

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.interruptionLevel = .active
        content.userInfo = ["fileDateTimestamp": calendar.startOfDay(for: now).timeIntervalSince1970]

        let trigger = UNCalendarNotificationTrigger(dateMatching: matchingComponents, repeats: false)
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)

        notificationQueue.async {
            center.removePendingNotificationRequests(withIdentifiers: [identifier])
            center.add(request) { error in
                if let error = error {
                    LogManager.shared.logData(context: "NotificationManager", content: "Error scheduling \(identifier): \(error.localizedDescription)", verbosity: 2)
                } else {
                    LogManager.shared.logData(context: "NotificationManager", content: "Scheduled \(identifier) for today at \(timeComponents.hour ?? 0):\(timeComponents.minute ?? 0).", verbosity: 3)
                }
            }
        }
    }

    private func sendImmediateRecapNotification(identifier: String, title: String, body: String, fileDate: Date) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.interruptionLevel = .active
        content.userInfo = ["fileDateTimestamp": Calendar.autoupdatingCurrent.startOfDay(for: fileDate).timeIntervalSince1970]

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)

        notificationQueue.async {
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: [identifier])
            center.add(request) { error in
                if let error = error {
                    LogManager.shared.logData(context: "NotificationManager", content: "Error sending immediate \(identifier): \(error.localizedDescription)", verbosity: 2)
                } else {
                    LogManager.shared.logData(context: "NotificationManager", content: "Delivered immediate \(identifier).", verbosity: 3)
                }
            }
        }
    }

    private static func targetDateForToday(time: Date, now: Date = Date()) -> Date? {
        let calendar = Calendar.autoupdatingCurrent
        var targetComponents = calendar.dateComponents([.year, .month, .day], from: now)
        let timeComponents = calendar.dateComponents([.hour, .minute], from: time)
        targetComponents.hour = timeComponents.hour
        targetComponents.minute = timeComponents.minute
        targetComponents.second = 0
        return calendar.date(from: targetComponents)
    }

    func cancelDailyActivityRecapNotification() {
        notificationQueue.async {
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: ["DailyActivityRecap"])
            center.removeDeliveredNotifications(withIdentifiers: ["DailyActivityRecap"])
        }
        LogManager.shared.logData(context: "NotificationManager", content: "Cancelled DailyActivityRecap notification.", verbosity: 4)
    }

    func cancelDailyUnknownItemsRecapNotification() {
        notificationQueue.async {
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: ["DailyUnknownItemsRecap"])
            center.removeDeliveredNotifications(withIdentifiers: ["DailyUnknownItemsRecap"])
        }
        LogManager.shared.logData(context: "NotificationManager", content: "Cancelled DailyUnknownItemsRecap notification.", verbosity: 4)
    }

    func checkAndNotifyUnknownTracks(tracks: [GPXTrack], forDate date: Date) {
        guard SettingsManager.shared.notifyOfSavedUnknownTrackTypes else {
            cancelUnknownTrackNotification()
            return
        }

        let unknownTracks = tracks.filter { Self.isUnknownTrack($0) }
        let count = unknownTracks.count

        guard count > 0, let firstTrack = unknownTracks.first else {
            cancelUnknownTrackNotification()
            return
        }

        let content = UNMutableNotificationContent()
        content.title = count == 1 ? "Unknown Track Type Detected" : "Unknown Track Types Detected"
        content.body = count == 1
            ? "1 unknown track type has been saved. Tap to edit."
            : "\(count) unknown track types have been saved. Tap to edit."
        content.sound = .default
        content.interruptionLevel = .timeSensitive

        let firstTrackStartTime = GPXUtils.trackTimeRange(firstTrack)?.start ?? date
        let userInfo: [AnyHashable: Any] = [
            "notificationType": "unknownTrack",
            "trackTimestamp": firstTrackStartTime.timeIntervalSince1970,
            "fileDateTimestamp": date.timeIntervalSince1970,
            "unknownTrackCount": count
        ]
        content.userInfo = userInfo

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        let request = UNNotificationRequest(identifier: "UnknownTrackType", content: content, trigger: trigger)

        notificationQueue.async {
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: ["UnknownTrackType"])
            center.add(request) { error in
                if let error = error {
                    LogManager.shared.logData(context: "NotificationManager", content: "Error scheduling UnknownTrackType: \(error.localizedDescription)", verbosity: 2)
                } else {
                    LogManager.shared.logData(context: "NotificationManager", content: "Scheduled UnknownTrackType notification: \(count) unknown tracks for date \(date).", verbosity: 3)
                }
            }
        }
    }

    func checkAndNotifyUnknownTracks(forDate date: Date) {
        GPXManager.shared.loadFile(forDate: date) { [weak self] _, tracks in
            self?.checkAndNotifyUnknownTracks(tracks: tracks, forDate: date)
        }
    }

    /// Cancels any active UnknownTrackType notification if zero unknown tracks remain for the day, without re-notifying for older unresolved tracks.
    func updateOrCancelUnknownTrackNotification(forDate date: Date) {
        GPXManager.shared.loadFile(forDate: date) { [weak self] _, tracks in
            guard let self = self else { return }
            let remainingUnknownCount = tracks.filter { Self.isUnknownTrack($0) }.count
            if remainingUnknownCount == 0 {
                self.cancelUnknownTrackNotification()
            }
        }
    }

    func cancelUnknownTrackNotification() {
        notificationQueue.async {
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: ["UnknownTrackType"])
            center.removeDeliveredNotifications(withIdentifiers: ["UnknownTrackType"])
        }
        LogManager.shared.logData(context: "NotificationManager", content: "Cancelled pending and delivered UnknownTrackType notification.", verbosity: 4)
    }
}

extension Notification.Name {
    static let openEditVisitForUnknownPlace = Notification.Name("openEditVisitForUnknownPlace")
    static let openEditTrackForUnknownTrack = Notification.Name("openEditTrackForUnknownTrack")
    static let openDayFromNotification = Notification.Name("openDayFromNotification")
    static let gpxSaveFailed = Notification.Name("gpxSaveFailed")
}
