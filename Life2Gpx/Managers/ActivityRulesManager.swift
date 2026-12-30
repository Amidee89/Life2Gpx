import Foundation
import SwiftUI
import CoreGPX
import CoreLocation

class ActivityRulesManager: ObservableObject {
    static let shared = ActivityRulesManager()
    
    @Published var rules: [ActivityRule] {
        didSet { saveRules() }
    }
    
    @Published var splitRules: [SplitRule] {
        didSet { saveSplitRules() }
    }
    
    @Published var workoutSplitRule: SplitRule {
        didSet { saveWorkoutSplitRule() }
    }
    
    private let rulesURL: URL
    private let splitRulesURL: URL
    private let workoutSplitRuleURL: URL
    
    private init() {
        let fileManager = FileManager.default
        let documentsUrl = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let preferencesDir = documentsUrl.appendingPathComponent("Preferences")
        self.rulesURL = preferencesDir.appendingPathComponent("activityrules.json")
        self.splitRulesURL = preferencesDir.appendingPathComponent("splitrules.json")
        self.workoutSplitRuleURL = preferencesDir.appendingPathComponent("workoutsplitrule.json")
        
        self.rules = []
        self.splitRules = []
        self.workoutSplitRule = SplitRule(activityType: "workout", minimumPoints: 3, minimumConfidence: "Low", isActive: true)
        
        // Ensure directory exists
        if !fileManager.fileExists(atPath: preferencesDir.path) {
            do {
                try fileManager.createDirectory(at: preferencesDir, withIntermediateDirectories: true, attributes: nil)
            } catch {
                print("Error creating preferences directory: \(error)")
            }
        }
        
        loadRules()
        loadSplitRules()
        loadWorkoutSplitRule()
    }
    
    private func defaultWorkoutSplitRule() -> SplitRule {
        SplitRule(activityType: "workout", minimumPoints: 3, minimumConfidence: "Low", isActive: true)
    }

    private func loadWorkoutSplitRule() {
        if let data = try? Data(contentsOf: workoutSplitRuleURL),
           let decoded = try? JSONDecoder().decode(SplitRule.self, from: data) {
            self.workoutSplitRule = decoded
        } else {
            self.workoutSplitRule = defaultWorkoutSplitRule()
            saveWorkoutSplitRule()
        }
    }
    
    private func saveWorkoutSplitRule() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        if let data = try? encoder.encode(workoutSplitRule) {
            do {
                try data.write(to: workoutSplitRuleURL, options: .atomic)
                SettingsBackupManager.shared.scheduleAutoBackupIfNeeded()
            } catch {
                print("Failed to save workoutsplitrule: \(error)")
            }
        }
    }
    
    private func defaultRules() -> [ActivityRule] {
        let walkingRule = ActivityRule(
            name: "Walking",
            resultingActivityType: "walking",
            conditions: [
                RuleCondition(logicalOperator: .and, conditionType: .iosActivityType, value1: "walking", value2: "50"),
                RuleCondition(logicalOperator: .and, conditionType: .speed, comparisonOperator: .lessThan, value1: "10")
            ]
        )
        
        let runningFromWalkingRule = ActivityRule(
            name: "Running from Walking",
            resultingActivityType: "running",
            conditions: [
                RuleCondition(logicalOperator: .and, conditionType: .iosActivityType, value1: "walking", value2: "50"),
                RuleCondition(logicalOperator: .and, conditionType: .speed, comparisonOperator: .between, value1: "10", value2: "25")
            ]
        )
        
        let runningRule = ActivityRule(
            name: "Running",
            resultingActivityType: "running",
            conditions: [
                RuleCondition(logicalOperator: .and, conditionType: .iosActivityType, value1: "running", value2: "50"),
                RuleCondition(logicalOperator: .and, conditionType: .speed, comparisonOperator: .lessThan, value1: "30")
            ]
        )

        let cyclingRule = ActivityRule(
            name: "Cycling",
            resultingActivityType: "cycling",
            conditions: [
                RuleCondition(logicalOperator: .and, conditionType: .iosActivityType, value1: "cycling", value2: "50"),
                RuleCondition(logicalOperator: .and, conditionType: .speed, comparisonOperator: .lessThan, value1: "80")
            ]
        )
        
        let trainRule = ActivityRule(
            name: "Train",
            resultingActivityType: "train",
            conditions: [
                RuleCondition(logicalOperator: .and, conditionType: .iosActivityType, value1: "automotive", value2: "50"),
                RuleCondition(logicalOperator: .and, conditionType: .speed, comparisonOperator: .between, value1: "150", value2: "500")
            ]
        )
        
        let planeRule = ActivityRule(
            name: "Plane",
            resultingActivityType: "plane",
            conditions: [
                RuleCondition(logicalOperator: .and, conditionType: .totalDistance, comparisonOperator: .moreThan, value1: "200000"),
                RuleCondition(logicalOperator: .and, conditionType: .speed, comparisonOperator: .moreThan, value1: "550")
            ]
        )

        let automotiveRule = ActivityRule(
            name: "Automotive",
            resultingActivityType: "automotive",
            conditions: [
                RuleCondition(logicalOperator: .and, conditionType: .iosActivityType, value1: "automotive", value2: "50"),
                RuleCondition(logicalOperator: .and, conditionType: .speed, comparisonOperator: .lessThan, value1: "150")
            ]
        )
        
        let boatRule = ActivityRule(
            name: "Boat",
            resultingActivityType: "boat",
            conditions: [
                RuleCondition(logicalOperator: .and, conditionType: .pointsCount, comparisonOperator: .moreThan, value1: "50"),
                RuleCondition(logicalOperator: .and, conditionType: .overWaterPercent, comparisonOperator: .moreThan, value1: "99"),
                RuleCondition(logicalOperator: .and, conditionType: .speed, comparisonOperator: .lessThan, value1: "80")
            ]
        )
        
        return [walkingRule, runningFromWalkingRule, runningRule, cyclingRule, automotiveRule, trainRule, planeRule, boatRule]
    }
    
    private func loadRules() {
        if let data = try? Data(contentsOf: rulesURL) {
            let decoder = JSONDecoder()
            if let decoded = try? decoder.decode([ActivityRule].self, from: data) {
                self.rules = decoded
                return
            }
        }
        self.rules = defaultRules()
        saveRules()
    }
    
    private func saveRules() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        if let data = try? encoder.encode(rules) {
            do {
                try data.write(to: rulesURL, options: .atomic)
                SettingsBackupManager.shared.scheduleAutoBackupIfNeeded()
            } catch {
                print("Failed to save activityrules: \(error)")
            }
        }
    }
    
    private func defaultSplitRules() -> [SplitRule] {
        return [
            SplitRule(activityType: "automotive", minimumPoints: 5, minimumPointsToStop: 2, minimumConfidence: "High"),
            SplitRule(activityType: "cycling", minimumPoints: 2, minimumPointsToStop: 8, minimumConfidence: "High"),
            SplitRule(activityType: "running", minimumPoints: 2, minimumPointsToStop: 4, minimumConfidence: "High"),
            SplitRule(activityType: "walking", minimumPoints: 5, minimumPointsToStop: 2, minimumConfidence: "High"),
            SplitRule(activityType: "unknown", minimumPoints: 5, minimumPointsToStop: 0, minimumConfidence: "High")
        ]
    }
    
    private func loadSplitRules() {
        if let data = try? Data(contentsOf: splitRulesURL) {
            let decoder = JSONDecoder()
            if let decoded = try? decoder.decode([SplitRule].self, from: data) {
                self.splitRules = decoded
                return
            }
        }
        self.splitRules = defaultSplitRules()
        saveSplitRules()
    }
    
    private func saveSplitRules() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        if let data = try? encoder.encode(splitRules) {
            do {
                try data.write(to: splitRulesURL, options: .atomic)
                SettingsBackupManager.shared.scheduleAutoBackupIfNeeded()
            } catch {
                print("Failed to save splitrules: \(error)")
            }
        }
    }

    /// Resets categorization rules back to factory defaults.
    func resetRulesToDefaults() {
        self.rules = defaultRules()
    }

    /// Resets motion split rules and the built-in workout split rule back to factory defaults.
    func resetSplitRulesToDefaults() {
        self.workoutSplitRule = defaultWorkoutSplitRule()
        self.splitRules = defaultSplitRules()
    }
    
    private enum EvaluationOutcome {
        case matched(String?)
        case noMatch
    }

    private func normalizedTrackType(_ type: String?) -> String? {
        guard let trimmed = type?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.caseInsensitiveCompare("unknown") != .orderedSame else {
            return nil
        }
        return trimmed
    }

    func evaluate(
        track: GPXTrack,
        previousWaypoint: GPXWaypoint?,
        nextWaypoint: GPXWaypoint?,
        allowNetworkLookups: Bool = true
    ) async -> String? {
        switch await evaluateOutcome(
            track: track,
            previousWaypoint: previousWaypoint,
            nextWaypoint: nextWaypoint,
            allowNetworkLookups: allowNetworkLookups
        ) {
        case .matched(let type):
            return type
        case .noMatch:
            return nil
        }
    }

    /// Evaluates split rules + offline categorization rules in memory (skipping network-bound conditions like overWaterPercent),
    /// returning the resulting split/categorized/merged tracks without modifying files or notifications.
    func classifyOffline(
        track: GPXTrack,
        previousWaypoint: GPXWaypoint?,
        nextWaypoint: GPXWaypoint?
    ) async -> [GPXTrack] {
        guard !GPXUtils.isZeroPointTrack(track) else { return [] }
        let workingTrack = GPXUtils.deepCopyTrack(track)
        let splitTracks = split(track: workingTrack).filter { !GPXUtils.isZeroPointTrack($0) }
        guard !splitTracks.isEmpty else { return [] }
        var categorizedTracks: [GPXTrack] = []

        for splitTrack in splitTracks {
            let isWorkoutTrack = isConfirmedWorkoutTrack(splitTrack)
            if !isWorkoutTrack {
                if case .matched(let newType) = await evaluateOutcome(
                    track: splitTrack,
                    previousWaypoint: previousWaypoint,
                    nextWaypoint: nextWaypoint,
                    allowNetworkLookups: false
                ) {
                    splitTrack.type = newType
                }
            } else if normalizedTrackType(splitTrack.type) == nil {
                let workoutType = splitTrack.segments
                    .flatMap { $0.points }
                    .compactMap { $0.extensions?[GPXExtensionKey.workoutType.rawValue].text }
                    .first
                splitTrack.type = workoutType
            }
            categorizedTracks.append(splitTrack)
        }

        var mergedTracks: [GPXTrack] = []
        for categorizedTrack in categorizedTracks {
            if let lastTrack = mergedTracks.last,
               normalizedTrackType(lastTrack.type) == normalizedTrackType(categorizedTrack.type) {
                let targetSegment = lastTrack.segments.last ?? {
                    let newSegment = GPXTrackSegment()
                    lastTrack.add(trackSegment: newSegment)
                    return newSegment
                }()
                for segment in categorizedTrack.segments {
                    for point in segment.points {
                        targetSegment.add(trackpoint: point)
                    }
                }
            } else {
                mergedTracks.append(categorizedTrack)
            }
        }
        return mergedTracks
    }

    private func evaluateOutcome(
        track: GPXTrack,
        previousWaypoint: GPXWaypoint?,
        nextWaypoint: GPXWaypoint?,
        allowNetworkLookups: Bool = true
    ) async -> EvaluationOutcome {
        let activeRules = self.rules.filter { $0.isActive }
        
        for rule in activeRules {
            if await evaluateRule(
                rule,
                track: track,
                previousWaypoint: previousWaypoint,
                nextWaypoint: nextWaypoint,
                allowNetworkLookups: allowNetworkLookups
            ) {
                let type = rule.resultingActivityType
                return .matched(type.caseInsensitiveCompare("unknown") == .orderedSame ? nil : type)
            }
        }
        
        return .noMatch
    }
    
    func evaluateAndUpdate(
        track: GPXTrack,
        previousWaypoint: GPXWaypoint?,
        nextWaypoint: GPXWaypoint?,
        date: Date,
        createBackup: Bool = false,
        completion: (() -> Void)? = nil
    ) {
        Task {
            await evaluateAndUpdateAsync(
                track: track,
                previousWaypoint: previousWaypoint,
                nextWaypoint: nextWaypoint,
                date: date,
                createBackup: createBackup
            )
            completion?()
        }
    }

    func evaluateAndUpdateAsync(
        track: GPXTrack,
        previousWaypoint: GPXWaypoint?,
        nextWaypoint: GPXWaypoint?,
        date: Date,
        createBackup: Bool = false
    ) async {
        // Never process or notify on empty 0-point tracks.
        guard !GPXUtils.isZeroPointTrack(track) else { return }

        // Respect user-confirmed tracks when protection is enabled.
        if SettingsManager.shared.ignoreActivityEngineForUserConfirmedTracks && GPXUtils.isUserConfirmedTrack(track) {
            LogManager.shared.logData(context: "ActivityRulesManager", content: "Skipping rule evaluation for user-confirmed track (\(track.type ?? "unknown")).", verbosity: 3)
            if NotificationManager.isUnknownTrack(track) {
                NotificationManager.shared.checkAndNotifyUnknownTracks(forDate: date)
            } else {
                NotificationManager.shared.updateOrCancelUnknownTrackNotification(forDate: date)
            }
            return
        }

        // Snapshot original track to avoid in-place mutation breaking GPXManager matching or equality checks
        let originalTrackSnapshot = GPXUtils.deepCopyTrack(track)
        let originalNormalizedType = normalizedTrackType(originalTrackSnapshot.type)
        let workingTrack = GPXUtils.deepCopyTrack(track)

        let splitTracks = split(track: workingTrack).filter { !GPXUtils.isZeroPointTrack($0) }
        guard !splitTracks.isEmpty else { return }
        var categorizedTracks: [GPXTrack] = []
        
        for splitTrack in splitTracks {
            let isWorkoutTrack = isConfirmedWorkoutTrack(splitTrack)
            
            if !isWorkoutTrack {
                if case .matched(let newType) = await evaluateOutcome(track: splitTrack, previousWaypoint: previousWaypoint, nextWaypoint: nextWaypoint) {
                    splitTrack.type = newType
                }
            } else if normalizedTrackType(splitTrack.type) == nil {
                let workoutType = splitTrack.segments.flatMap({ $0.points }).compactMap({ $0.extensions?[GPXExtensionKey.workoutType.rawValue].text }).first
                splitTrack.type = workoutType
            }
            categorizedTracks.append(splitTrack)
        }
        
        var mergedTracks: [GPXTrack] = []
        for categorizedTrack in categorizedTracks {
            if let lastTrack = mergedTracks.last,
               normalizedTrackType(lastTrack.type) == normalizedTrackType(categorizedTrack.type) {
                let targetSegment = lastTrack.segments.last ?? {
                    let newSegment = GPXTrackSegment()
                    lastTrack.add(trackSegment: newSegment)
                    return newSegment
                }()
                
                for segment in categorizedTrack.segments {
                    for point in segment.points {
                        targetSegment.add(trackpoint: point)
                    }
                }
            } else {
                mergedTracks.append(categorizedTrack)
            }
        }

        let hasAnyUnknownInResult = mergedTracks.contains { NotificationManager.isUnknownTrack($0) }
        let unchanged = mergedTracks.count == 1 && originalNormalizedType == normalizedTrackType(mergedTracks[0].type)
        
        if unchanged {
            if hasAnyUnknownInResult {
                NotificationManager.shared.checkAndNotifyUnknownTracks(forDate: date)
            } else {
                NotificationManager.shared.updateOrCancelUnknownTrackNotification(forDate: date)
            }
            return
        }
        
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            GPXManager.shared.replaceItemWithMultiple(
                deleteWaypoints: [],
                deleteTracks: [originalTrackSnapshot],
                addWaypoints: [],
                addTracks: mergedTracks,
                forDate: date,
                createBackup: createBackup,
                skipIfTargetTrackProtected: true
            ) { success in
                if success {
                    if hasAnyUnknownInResult {
                        NotificationManager.shared.checkAndNotifyUnknownTracks(forDate: date)
                    } else {
                        NotificationManager.shared.updateOrCancelUnknownTrackNotification(forDate: date)
                    }
                }
                continuation.resume()
            }
        }
    }
    
    private func isConfirmedWorkoutTrack(_ track: GPXTrack) -> Bool {
        guard workoutSplitRule.isActive else { return false }
        let points = track.segments.flatMap { $0.points }
        guard !points.isEmpty else { return false }
        let workoutValues = points.map { $0.extensions?[GPXExtensionKey.workoutType.rawValue].text }
        let nonNilValues = workoutValues.compactMap { $0 }.filter { !$0.isEmpty }
        guard !nonNilValues.isEmpty else { return false }
        let minPoints = max(workoutSplitRule.minimumPoints, 1)
        if nonNilValues.count >= minPoints {
            return true
        }
        // Preserve very short pure-workout tracks where every point shares the same workout type.
        return nonNilValues.count == points.count && Set(nonNilValues).count == 1
    }

    func split(track: GPXTrack) -> [GPXTrack] {
        let allPoints = track.segments.flatMap { $0.points }
        guard !allPoints.isEmpty else {
            return []
        }
        
        if workoutSplitRule.isActive {
            let workoutSubtracks = splitByWorkout(points: allPoints)
            if !workoutSubtracks.isEmpty {
                var finalTracks: [GPXTrack] = []
                for subtrack in workoutSubtracks {
                    if subtrack.type != nil {
                        finalTracks.append(subtrack)
                    } else {
                        finalTracks.append(contentsOf: splitByMotionRules(track: subtrack))
                    }
                }
                return finalTracks
            }
        }
        
        return splitByMotionRules(track: track)
    }

    private func splitByWorkout(points: [GPXTrackPoint]) -> [GPXTrack] {
        let minWorkoutPoints = max(workoutSplitRule.minimumPoints, 1)
        var resultingTracks: [GPXTrack] = []
        var currentTrackPoints: [GPXTrackPoint] = []
        var currentWorkoutType: String? = nil
        var pendingType: String? = nil
        var matchCount = 0
        
        for point in points {
            let rawWorkoutType = point.extensions?[GPXExtensionKey.workoutType.rawValue].text
            let pointWorkoutType = (rawWorkoutType?.isEmpty == false) ? rawWorkoutType : nil
            
            if pointWorkoutType == pendingType {
                matchCount += 1
            } else {
                pendingType = pointWorkoutType
                matchCount = 1
            }
            
            if matchCount >= minWorkoutPoints && pendingType != currentWorkoutType {
                let splitIndex = currentTrackPoints.count + 1 - matchCount
                if splitIndex > 0 {
                    let previousPoints = Array(currentTrackPoints[0..<splitIndex])
                    if !previousPoints.isEmpty {
                        let newTrack = GPXTrack()
                        let newSegment = GPXTrackSegment()
                        previousPoints.forEach { newSegment.add(trackpoint: $0) }
                        newTrack.add(trackSegment: newSegment)
                        newTrack.type = currentWorkoutType
                        resultingTracks.append(newTrack)
                    }
                    currentTrackPoints = Array(currentTrackPoints[splitIndex...])
                }
                currentWorkoutType = pendingType
            }
            
            currentTrackPoints.append(point)
        }
        
        if !currentTrackPoints.isEmpty {
            let newTrack = GPXTrack()
            let newSegment = GPXTrackSegment()
            currentTrackPoints.forEach { newSegment.add(trackpoint: $0) }
            newTrack.add(trackSegment: newSegment)
            if let currentWorkoutType {
                newTrack.type = currentWorkoutType
            } else {
                // Only fall back when the entire short track consists exclusively of one workout type,
                // avoiding stray single workout points contaminating a long non-workout track.
                let workoutTypes = currentTrackPoints.map { point -> String? in
                    let raw = point.extensions?[GPXExtensionKey.workoutType.rawValue].text
                    return (raw?.isEmpty == false) ? raw : nil
                }
                if let firstType = workoutTypes.first ?? nil,
                   workoutTypes.allSatisfy({ $0 == firstType }) {
                    newTrack.type = firstType
                } else {
                    newTrack.type = nil
                }
            }
            resultingTracks.append(newTrack)
        }
        
        return resultingTracks
    }

    private func splitByMotionRules(track: GPXTrack) -> [GPXTrack] {
        let allPoints = track.segments.flatMap { $0.points }
        guard !allPoints.isEmpty else {
            return []
        }
        let activeSplitRules = splitRules.filter { $0.isActive }
        
        guard !activeSplitRules.isEmpty else { return [track] }
        
        var resultingTracks: [GPXTrack] = []
        var currentTrackPoints: [GPXTrackPoint] = []
        var currentRule: SplitRule? = nil
        
        var matchingRule: SplitRule? = nil
        var matchingCount = 0
        
        for point in allPoints {
            var pointMatchedRule: SplitRule? = nil
            for rule in activeSplitRules {
                let activityConfidence = point.extensions?["ActivityConfidence"].text ?? "Unknown"
                let confidenceLevel: Int
                switch activityConfidence {
                case "High": confidenceLevel = 3
                case "Medium": confidenceLevel = 2
                case "Low": confidenceLevel = 1
                default: confidenceLevel = 0
                }
                
                let ruleConfidenceLevel: Int
                switch rule.minimumConfidence {
                case "High": ruleConfidenceLevel = 3
                case "Medium": ruleConfidenceLevel = 2
                case "Low": ruleConfidenceLevel = 1
                default: ruleConfidenceLevel = 0
                }
                
                let hasActivity = (point.extensions?[rule.activityType.capitalized].text?.lowercased() == "true")
                
                var matches = false
                if rule.activityType == "unknown" {
                    matches = true
                } else {
                    matches = hasActivity && (confidenceLevel >= ruleConfidenceLevel)
                }
                
                if matches {
                    pointMatchedRule = rule
                    break
                }
            }
            
            currentTrackPoints.append(point)
            
            if let matched = pointMatchedRule {
                if matched == matchingRule {
                    matchingCount += 1
                } else {
                    matchingRule = matched
                    matchingCount = 1
                }
                
                let minToStart = max(matched.minimumPoints, 1)
                let requiredPoints: Int
                if let activeRule = currentRule {
                    requiredPoints = max(minToStart, max(activeRule.minimumPointsToStop, 0))
                } else {
                    requiredPoints = minToStart
                }
                
                if matchingCount >= requiredPoints && currentRule != matched {
                    if currentRule == nil {
                        currentRule = matched
                    } else {
                        let splitIndex = currentTrackPoints.count - matchingCount
                        if splitIndex > 0 {
                            let previousPoints = Array(currentTrackPoints[0..<splitIndex])
                            
                            if !previousPoints.isEmpty {
                                let newTrack = GPXTrack()
                                let newSegment = GPXTrackSegment()
                                previousPoints.forEach { newSegment.add(trackpoint: $0) }
                                newTrack.add(trackSegment: newSegment)
                                if let type = currentRule?.activityType {
                                    newTrack.type = type == "unknown" ? nil : type
                                } else {
                                    newTrack.type = track.type == "unknown" ? nil : track.type
                                }
                                resultingTracks.append(newTrack)
                            }
                            
                            currentTrackPoints = Array(currentTrackPoints[splitIndex...])
                        }
                        
                        currentRule = matched
                    }
                }
            } else {
                matchingRule = nil
                matchingCount = 0
            }
        }
        
        if !currentTrackPoints.isEmpty {
            let newTrack = GPXTrack()
            let newSegment = GPXTrackSegment()
            currentTrackPoints.forEach { newSegment.add(trackpoint: $0) }
            newTrack.add(trackSegment: newSegment)
            if let type = currentRule?.activityType {
                newTrack.type = type == "unknown" ? nil : type
            } else {
                newTrack.type = track.type == "unknown" ? nil : track.type
            }
            resultingTracks.append(newTrack)
        }
        
        return resultingTracks
    }
    
    private func evaluateRule(
        _ rule: ActivityRule,
        track: GPXTrack,
        previousWaypoint: GPXWaypoint?,
        nextWaypoint: GPXWaypoint?,
        allowNetworkLookups: Bool = true
    ) async -> Bool {
        guard !rule.conditions.isEmpty else { return false }
        
        var currentResult = false
        
        for (index, condition) in rule.conditions.enumerated() {
            let conditionResult = await evaluateCondition(
                condition,
                track: track,
                previousWaypoint: previousWaypoint,
                nextWaypoint: nextWaypoint,
                allowNetworkLookups: allowNetworkLookups
            )
            
            if index == 0 {
                currentResult = conditionResult
            } else {
                if condition.logicalOperator == .and {
                    currentResult = currentResult && conditionResult
                } else if condition.logicalOperator == .or {
                    currentResult = currentResult || conditionResult
                }
            }
        }
        
        return currentResult
    }
    
    private func evaluateCondition(
        _ condition: RuleCondition,
        track: GPXTrack,
        previousWaypoint: GPXWaypoint?,
        nextWaypoint: GPXWaypoint?,
        allowNetworkLookups: Bool = true
    ) async -> Bool {
        let allPoints = track.segments.flatMap { $0.points }
        guard !allPoints.isEmpty else { return false }
        
        switch condition.conditionType {
        case .startingPlace:
            let placeId = previousWaypoint?.extensions?["PlaceId"].text
            return placeId == condition.value1
            
        case .endingPlace:
            let placeId = nextWaypoint?.extensions?["PlaceId"].text
            return placeId == condition.value1
            
        case .speed:
            let speed = calculateSpeed(track: track, type: condition.speedCalculationType ?? .average)
            return compare(value: speed, condition: condition)
            
        case .pointsCount:
            return compare(value: Double(allPoints.count), condition: condition)
            
        case .elevation:
            let ele = calculateElevation(points: allPoints, type: condition.speedCalculationType ?? .average)
            return compare(value: ele, condition: condition)
            
        case .overWaterPercent:
            guard allowNetworkLookups else { return false }
            let waterPercent = await calculateOverWaterPercent(points: allPoints)
            return compare(value: waterPercent, condition: condition)
            
        case .iosActivityType:
            let targetType = condition.value1.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let requiredPercent = (condition.value2 ?? "0").parsedDecimalDouble() ?? 0
            
            var matchingPoints = 0
            for point in allPoints {
                if let ext = point.extensions,
                   let matchingChild = ext.children.first(where: { $0.name.caseInsensitiveCompare(targetType) == .orderedSame }),
                   let isType = matchingChild.text,
                   isType.lowercased() == "true" {
                    matchingPoints += 1
                }
            }
            let percent = (Double(matchingPoints) / Double(allPoints.count)) * 100.0
            return percent >= requiredPercent
            
        case .totalDistance:
            let distance = calculateTotalDistance(track: track)
            return compare(value: distance, condition: condition)
            
        case .totalSteps:
            let steps = calculateTotalSteps(track: track)
            return compare(value: Double(steps), condition: condition)
            
        case .totalElevation:
            let elevation = calculateTotalElevation(track: track)
            return compare(value: elevation, condition: condition)
            
        case .distanceFromPlace:
            // condition.value1: Place ID
            // condition.value2: Percentage X
            // condition.comparisonOperator: Operator applied to Distance
            // condition.value3: Distance Y1
            // condition.value4: Distance Y2 (if between)
            let requiredPercent = (condition.value2 ?? "0").parsedDecimalDouble() ?? 0
            let actualPercent = await calculatePercentPointsNearPlace(points: allPoints, condition: condition)
            return actualPercent >= requiredPercent
        }
    }
    
    private func compare(value: Double, condition: RuleCondition) -> Bool {
        let target1 = condition.value1.parsedDecimalDouble() ?? 0
        switch condition.comparisonOperator {
        case .lessThan:
            return value < target1
        case .moreThan:
            return value > target1
        case .between:
            let target2 = (condition.value2 ?? "0").parsedDecimalDouble() ?? 0
            return value >= target1 && value <= target2
        case .none:
            return false
        }
    }
    
    private func calculatePercentPointsNearPlace(points: [GPXTrackPoint], condition: RuleCondition) async -> Double {
        let placeId = condition.value1
        guard let place = PlaceManager.shared.getAllPlaces().first(where: { $0.placeId == placeId }) else { return 0 }
        let placeLocation = CLLocation(latitude: place.coordinate.latitude, longitude: place.coordinate.longitude)
        
        let targetDistance1 = (condition.value3 ?? "0").parsedDecimalDouble() ?? 0
        let targetDistance2 = (condition.value4 ?? "0").parsedDecimalDouble() ?? 0
        
        var matchingPoints = 0
        for point in points {
            if let lat = point.latitude, let lon = point.longitude {
                let loc = CLLocation(latitude: lat, longitude: lon)
                let distance = loc.distance(from: placeLocation)
                
                var matches = false
                switch condition.comparisonOperator {
                case .lessThan:
                    matches = distance < targetDistance1
                case .moreThan:
                    matches = distance > targetDistance1
                case .between:
                    matches = distance >= targetDistance1 && distance <= targetDistance2
                case .none:
                    matches = false
                }
                
                if matches {
                    matchingPoints += 1
                }
            }
        }
        
        guard points.count > 0 else { return 0 }
        return (Double(matchingPoints) / Double(points.count)) * 100.0
    }
    
    private func calculateSpeed(track: GPXTrack, type: SpeedCalculationType) -> Double {
        var speeds: [Double] = []
        for segment in track.segments {
            for point in segment.points {
                if let ext = point.extensions, let speedStr = ext["Speed"].text, let speed = Double(speedStr) {
                    // Assuming speed is in m/s, convert to km/h
                    speeds.append(speed * 3.6)
                }
            }
        }
        
        if speeds.isEmpty {
            // Segment-aware fallback: compute distance & duration within each <trkseg> without counting inter-segment gaps
            let distance = calculateTotalDistance(track: track)
            var activeDuration: TimeInterval = 0
            for segment in track.segments {
                let times = segment.points.compactMap(\.time)
                if let segStart = times.min(), let segEnd = times.max(), segEnd > segStart {
                    activeDuration += segEnd.timeIntervalSince(segStart)
                }
            }
            if activeDuration <= 0 {
                let allPoints = track.segments.flatMap { $0.points }
                guard allPoints.count > 1,
                      let startTime = allPoints.first?.time,
                      let endTime = allPoints.last?.time else { return 0 }
                activeDuration = endTime.timeIntervalSince(startTime)
            }
            guard activeDuration > 0 else { return 0 }
            return (distance / activeDuration) * 3.6 // km/h
        }
        
        if type == .average {
            let sum = speeds.reduce(0, +)
            return sum / Double(speeds.count)
        } else {
            let sorted = speeds.sorted()
            if sorted.count % 2 == 0 {
                return (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2.0
            } else {
                return sorted[sorted.count / 2]
            }
        }
    }
    
    private func calculateTotalDistance(track: GPXTrack) -> Double {
        track.segments.reduce(0.0) { $0 + calculateTotalDistance(points: $1.points) }
    }

    private func calculateTotalElevation(track: GPXTrack) -> Double {
        track.segments.reduce(0.0) { $0 + calculateTotalElevation(points: $1.points) }
    }

    private func calculateTotalDistance(points: [GPXTrackPoint]) -> Double {
        guard points.count > 1 else { return 0 }
        var distance: Double = 0
        for i in 1..<points.count {
            let p1 = points[i-1]
            let p2 = points[i]
            if let lat1 = p1.latitude, let lon1 = p1.longitude,
               let lat2 = p2.latitude, let lon2 = p2.longitude {
                let loc1 = CLLocation(latitude: lat1, longitude: lon1)
                let loc2 = CLLocation(latitude: lat2, longitude: lon2)
                distance += loc2.distance(from: loc1)
            }
        }
        return distance
    }
    
    private func calculateElevation(points: [GPXTrackPoint], type: SpeedCalculationType) -> Double {
        let validElevations = points.compactMap { $0.elevation }
        guard !validElevations.isEmpty else { return 0 }
        
        if type == .average {
            let sum = validElevations.reduce(0, +)
            return sum / Double(validElevations.count)
        } else {
            let sorted = validElevations.sorted()
            if sorted.count % 2 == 0 {
                return (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2.0
            } else {
                return sorted[sorted.count / 2]
            }
        }
    }
    
    private func calculateTotalSteps(track: GPXTrack) -> Int {
        var steps = 0
        for segment in track.segments {
            for point in segment.points {
                if let ext = point.extensions, let stepStr = ext["Steps"].text, let stepVal = Int(stepStr) {
                    steps += stepVal
                }
            }
        }
        return steps
    }
    
    private func calculateTotalElevation(points: [GPXTrackPoint]) -> Double {
        guard points.count > 1 else { return 0 }
        var gain: Double = 0
        var currentEle = points[0].elevation
        
        for i in 1..<points.count {
            if let ele = points[i].elevation, let cur = currentEle {
                if ele > cur {
                    gain += (ele - cur)
                }
                currentEle = ele
            } else if let ele = points[i].elevation {
                currentEle = ele
            }
        }
        return gain
    }
    
    private func calculateOverWaterPercent(points: [GPXTrackPoint]) async -> Double {
        let maxSamples = 10
        guard points.count > 0 else { return 0 }
        
        var sampleIndices: [Int] = []
        if points.count <= maxSamples {
            sampleIndices = Array(0..<points.count)
        } else {
            // evenly spaced indices
            let step = Double(points.count - 1) / Double(maxSamples - 1)
            for i in 0..<maxSamples {
                sampleIndices.append(Int(round(Double(i) * step)))
            }
        }
        
        var waterCount = 0
        var evaluatedCount = 0
        let localGeocoder = CLGeocoder()
        
        for index in sampleIndices {
            let point = points[index]
            guard let lat = point.latitude, let lon = point.longitude else { continue }
            let location = CLLocation(latitude: lat, longitude: lon)
            
            do {
                let placemarks = try await localGeocoder.reverseGeocodeLocation(location)
                if let placemark = placemarks.first {
                    if placemark.ocean != nil || placemark.inlandWater != nil {
                        waterCount += 1
                    }
                }
                evaluatedCount += 1
            } catch {
                if let clErr = error as? CLError, clErr.code == .network {
                    // Do not count failed network/rate-limited lookups as land
                }
            }
        }
        
        guard evaluatedCount > 0 else { return 0 }
        return (Double(waterCount) / Double(evaluatedCount)) * 100.0
    }
}
