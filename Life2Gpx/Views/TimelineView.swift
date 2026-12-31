//
//  TimelineView.swift
//  Life2Gpx
//
//  Created by Marco Carandente on 25.4.2024.
//

import SwiftUI
import MapKit
import CoreGPX
import Foundation
import Photos
import UIKit
import os
import AVFoundation

extension PHAuthorizationStatus {
    var timelineLogDescription: String {
        switch self {
        case .notDetermined:
            return "notDetermined"
        case .restricted:
            return "restricted"
        case .denied:
            return "denied"
        case .authorized:
            return "authorized"
        case .limited:
            return "limited"
        @unknown default:
            return "unknown(\(rawValue))"
        }
    }
}

private func timelinePhotoKitInfoSummary(_ info: [AnyHashable: Any]?) -> String {
    guard let info else { return "info=nil" }

    let cancelled = info[PHImageCancelledKey] as? Bool ?? false
    let degraded = info[PHImageResultIsDegradedKey] as? Bool ?? false
    let inCloud = info[PHImageResultIsInCloudKey] as? Bool ?? false
    let errorDescription = (info[PHImageErrorKey] as? Error)?.localizedDescription ?? "nil"
    return "cancelled=\(cancelled) degraded=\(degraded) inCloud=\(inCloud) error=\(errorDescription)"
}

private actor PhotoFetchActor {
    static let shared = PhotoFetchActor()

    func fetchPhotoRecords(from startDate: Date, to endDate: Date) -> [TimelinePhoto] {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        options.predicate = NSPredicate(
            format: "(mediaType == %d OR mediaType == %d) AND creationDate >= %@ AND creationDate < %@",
            PHAssetMediaType.image.rawValue,
            PHAssetMediaType.video.rawValue,
            startDate as NSDate,
            endDate as NSDate
        )

        let result = PHAsset.fetchAssets(with: options)
        var photos: [TimelinePhoto] = []
        photos.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, stop in
            if Task.isCancelled {
                stop.pointee = true
                return
            }
            photos.append(
                TimelinePhoto(
                    id: asset.localIdentifier,
                    pixelWidth: asset.pixelWidth,
                    pixelHeight: asset.pixelHeight,
                    isVideo: asset.mediaType == .video,
                    duration: asset.duration,
                    creationDate: asset.creationDate ?? Date()
                )
            )
        }
        return photos
    }
}

@MainActor
final class TimelinePhotoStore: ObservableObject {
    @Published private var photosByKey: [String: [TimelinePhoto]] = [:]
    @Published private(set) var authorizationStatus: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)

    private var loadingKeys: Set<String> = []
    private var loadingImageKeys: Set<String> = []
    private var loadingFullImageIDs: Set<String> = []
    private var dayPhotos: [Date: [TimelinePhoto]] = [:]
    private var loadingDayTasks: [Date: Task<[TimelinePhoto], Never>] = [:]
    private var imageRequestStartedAt: [String: Date] = [:]
    private var inFlightRequestIDs: [String: PHImageRequestID] = [:]
    private var authorizationRequestTask: Task<PHAuthorizationStatus, Never>?
    private var isSceneSuspended = false
    private let imageManager = PHCachingImageManager()
    private let thumbnailCache = NSCache<NSString, UIImage>()
    private let previewCache = NSCache<NSString, UIImage>()
    private let fullImageCache = NSCache<NSString, UIImage>()

    private static let requestTimeoutSeconds: UInt64 = 10
    private let maxInFlightPhotoRequests = 8

    var canReadPhotos: Bool {
        authorizationStatus == .authorized || authorizationStatus == .limited
    }

    init() {
        thumbnailCache.countLimit = 220
        thumbnailCache.totalCostLimit = 64 * 1024 * 1024
        previewCache.countLimit = 80
        previewCache.totalCostLimit = SettingsManager.shared.photoCacheMemoryMB * 1024 * 1024
        fullImageCache.countLimit = SettingsManager.shared.photoCacheCountLimit
        fullImageCache.totalCostLimit = 160 * 1024 * 1024
        isSceneSuspended = UIApplication.shared.applicationState != .active

        LogManager.shared.logData(
            context: TimelinePhotoLog.context,
            content: "Photo store initialized. Initial authorization status: \(authorizationStatus.timelineLogDescription)",
            verbosity: 4
        )
        recordDiagnostics(reason: "Photo store initialized")
    }

    func photos(for key: String) -> [TimelinePhoto] {
        photosByKey[key] ?? []
    }

    func hasLoadedPhotos(for key: String) -> Bool {
        photosByKey[key] != nil
    }

    func thumbnail(for photo: TimelinePhoto, displaySize: CGSize, contentMode: PHImageContentMode) -> UIImage? {
        thumbnailCache.object(forKey: imageCacheKey(for: photo, displaySize: displaySize, contentMode: contentMode) as NSString)
    }

    func previewImage(for photo: TimelinePhoto) -> UIImage? {
        previewCache.object(forKey: photo.id as NSString)
    }

    func fullImage(for photo: TimelinePhoto) -> UIImage? {
        fullImageCache.object(forKey: photo.id as NSString)
    }

    func setSceneSuspended(_ suspended: Bool, reason: String) {
        let inFlightCount = inFlightRequestIDs.count
        let stateChanged = isSceneSuspended != suspended
        isSceneSuspended = suspended

        if suspended, inFlightCount > 0 {
            for (_, requestID) in inFlightRequestIDs {
                imageManager.cancelImageRequest(requestID)
            }
            LogManager.shared.logData(
                context: TimelinePhotoLog.context,
                content: "Cancelling \(inFlightCount) in-flight PhotoKit image request(s) because scene photo loading suspended. reason=\(reason)",
                verbosity: 2
            )
            ResourceDiagnostics.logMemory(
                context: TimelinePhotoLog.context,
                detail: "Scene suspended PhotoKit work — cancelled \(inFlightCount) in-flight image request(s)."
            )
        }

        if suspended {
            for task in loadingDayTasks.values {
                task.cancel()
            }
            loadingDayTasks.removeAll()
            loadingKeys.removeAll()
        }

        if stateChanged || suspended {
            LogManager.shared.logData(
                context: TimelinePhotoLog.context,
                content: "Photo scene suspension changed. suspended=\(suspended), reason=\(reason), appState=\(UIApplication.shared.applicationState.rawValue)",
                verbosity: 4
            )
            recordDiagnostics(reason: "Photo scene suspension changed: \(reason)")
        }
    }

    func clear() {
        let inFlightThumbnails = loadingImageKeys.count
        let inFlightFullImages = loadingFullImageIDs.count
        let inFlightRequests = inFlightRequestIDs.count

        if inFlightRequests > 0 {
            LogManager.shared.logData(
                context: TimelinePhotoLog.context,
                content: "Cancelling \(inFlightRequests) in-flight PhotoKit requests (\(inFlightThumbnails) thumbnails, \(inFlightFullImages) full images) during cache clear.",
                verbosity: 2
            )
            ResourceDiagnostics.logMemory(
                context: TimelinePhotoLog.context,
                detail: "Photo cache clear — cancelling \(inFlightRequests) in-flight PhotoKit requests."
            )
            for (_, requestID) in inFlightRequestIDs {
                imageManager.cancelImageRequest(requestID)
            }
        }

        LogManager.shared.logData(
            context: TimelinePhotoLog.context,
            content: "Clearing photo cache. Cached intervals: \(photosByKey.count), loading intervals: \(loadingKeys.count), loading images: \(loadingImageKeys.count), loading full images: \(loadingFullImageIDs.count)",
            verbosity: 4
        )
        photosByKey.removeAll()
        loadingKeys.removeAll()
        for task in loadingDayTasks.values {
            task.cancel()
        }
        loadingDayTasks.removeAll()
        dayPhotos.removeAll()
        loadingImageKeys.removeAll()
        loadingFullImageIDs.removeAll()
        imageRequestStartedAt.removeAll()
        inFlightRequestIDs.removeAll()
        thumbnailCache.removeAllObjects()
        previewCache.removeAllObjects()
        fullImageCache.removeAllObjects()
        recordDiagnostics(reason: "Photo cache cleared")
    }

    @discardableResult
    func loadThumbnail(for photo: TimelinePhoto, displaySize: CGSize, contentMode: PHImageContentMode, allowsNetworkAccess: Bool = true) async -> UIImage? {
        guard canStartPhotoWork("thumbnail \(photo.id.prefix(12))") else {
            return nil
        }

        let cacheKey = imageCacheKey(for: photo, displaySize: displaySize, contentMode: contentMode)
        if let cachedImage = thumbnailCache.object(forKey: cacheKey as NSString) {
            return cachedImage
        }
        guard !loadingImageKeys.contains(cacheKey) else {
            LogManager.shared.logData(
                context: TimelinePhotoLog.context,
                content: "Thumbnail load blocked for asset \(photo.id.prefix(12)): already in flight (\(loadingImageKeys.count) total). Repeated blocks suggest a hung PhotoKit callback.",
                verbosity: 2
            )
            return nil
        }

        loadingImageKeys.insert(cacheKey)
        imageRequestStartedAt[cacheKey] = Date()
        recordDiagnostics(reason: "Thumbnail started \(photo.id.prefix(12))")
        logInFlightImagePressureIfNeeded(trigger: "thumbnail started \(photo.id.prefix(12))")
        defer {
            loadingImageKeys.remove(cacheKey)
            imageRequestStartedAt.removeValue(forKey: cacheKey)
            inFlightRequestIDs.removeValue(forKey: cacheKey)
            recordDiagnostics(reason: "Thumbnail finished \(photo.id.prefix(12))")
            logInFlightImagePressureIfNeeded(trigger: "thumbnail finished \(photo.id.prefix(12))")
        }

        let authorizationStatus = await requestAuthorizationIfNeeded()
        guard authorizationStatus == .authorized || authorizationStatus == .limited else {
            LogManager.shared.logData(
                context: TimelinePhotoLog.context,
                content: "Cannot load thumbnail for asset \(photo.id.prefix(12)): authorization status is \(authorizationStatus.timelineLogDescription)",
                verbosity: 4
            )
            return nil
        }

        guard let asset = fetchAsset(localIdentifier: photo.id) else {
            LogManager.shared.logData(
                context: TimelinePhotoLog.context,
                content: "Cannot load thumbnail for asset \(photo.id.prefix(12)): PHAsset not found.",
                verbosity: 4
            )
            return nil
        }

        let targetSize = pixelTargetSize(for: displaySize)
        LogManager.shared.logData(
            context: TimelinePhotoLog.context,
            content: "Requesting visible thumbnail for asset \(photo.id.prefix(12)). Display: \(Int(displaySize.width))x\(Int(displaySize.height)), target: \(Int(targetSize.width))x\(Int(targetSize.height))",
            verbosity: 5
        )

        let signpostID = diagnosticsSignposter.makeSignpostID()
        let signpostState = diagnosticsSignposter.beginInterval("PhotoKit thumbnail", id: signpostID, "\(photo.id.prefix(12))")
        let image = await requestImage(for: asset, targetSize: targetSize, contentMode: contentMode, allowsNetworkAccess: allowsNetworkAccess, cacheKey: cacheKey)
        diagnosticsSignposter.endInterval("PhotoKit thumbnail", signpostState)

        guard let image else {
            LogManager.shared.logData(
                context: TimelinePhotoLog.context,
                content: "Visible thumbnail request returned nil for asset \(photo.id.prefix(12))",
                verbosity: 4
            )
            return nil
        }

        thumbnailCache.setObject(image, forKey: cacheKey as NSString, cost: image.memoryCost)
        previewCache.setObject(image, forKey: photo.id as NSString, cost: image.memoryCost)
        return image
    }

    @discardableResult
    func loadFullImage(for photo: TimelinePhoto) async -> UIImage? {
        guard canStartPhotoWork("full image \(photo.id.prefix(12))") else {
            return nil
        }

        if let cachedImage = fullImageCache.object(forKey: photo.id as NSString) {
            LogManager.shared.logData(
                context: TimelinePhotoLog.context,
                content: "Skipping full image load for asset \(photo.id.prefix(12)): cache hit.",
                verbosity: 5
            )
            return cachedImage
        }
        guard !loadingFullImageIDs.contains(photo.id) else {
            LogManager.shared.logData(
                context: TimelinePhotoLog.context,
                content: "Full image load blocked for asset \(photo.id.prefix(12)): already in flight (\(loadingFullImageIDs.count) total). Repeated blocks suggest a hung PhotoKit callback.",
                verbosity: 2
            )
            return nil
        }

        loadingFullImageIDs.insert(photo.id)
        imageRequestStartedAt["full:\(photo.id)"] = Date()
        recordDiagnostics(reason: "Full image started \(photo.id.prefix(12))")
        defer {
            loadingFullImageIDs.remove(photo.id)
            imageRequestStartedAt.removeValue(forKey: "full:\(photo.id)")
            inFlightRequestIDs.removeValue(forKey: "full:\(photo.id)")
            recordDiagnostics(reason: "Full image finished \(photo.id.prefix(12))")
            logInFlightImagePressureIfNeeded(trigger: "full image finished \(photo.id.prefix(12))")
        }

        let authorizationStatus = await requestAuthorizationIfNeeded()
        guard authorizationStatus == .authorized || authorizationStatus == .limited else {
            LogManager.shared.logData(
                context: TimelinePhotoLog.context,
                content: "Cannot load full image for asset \(photo.id.prefix(12)): authorization status is \(authorizationStatus.timelineLogDescription)",
                verbosity: 4
            )
            return nil
        }

        guard let asset = fetchAsset(localIdentifier: photo.id) else {
            LogManager.shared.logData(
                context: TimelinePhotoLog.context,
                content: "Cannot load full image for asset \(photo.id.prefix(12)): PHAsset not found.",
                verbosity: 4
            )
            return nil
        }

        LogManager.shared.logData(
            context: TimelinePhotoLog.context,
            content: "Requesting full image for asset \(photo.id.prefix(12)), size \(asset.pixelWidth)x\(asset.pixelHeight)",
            verbosity: 4
        )

        let signpostID = diagnosticsSignposter.makeSignpostID()
        let signpostState = diagnosticsSignposter.beginInterval("PhotoKit fullImage", id: signpostID, "\(photo.id.prefix(12))")
        let image = await requestFullImage(for: asset)
        diagnosticsSignposter.endInterval("PhotoKit fullImage", signpostState)

        if let image {
            fullImageCache.setObject(image, forKey: photo.id as NSString, cost: image.memoryCost)
            previewCache.setObject(image, forKey: photo.id as NSString, cost: image.memoryCost)
            LogManager.shared.logData(
                context: TimelinePhotoLog.context,
                content: "Loaded full image for asset \(photo.id.prefix(12)). Returned size: \(Int(image.size.width))x\(Int(image.size.height))",
                verbosity: 4
            )
            return image
        } else {
            LogManager.shared.logData(
                context: TimelinePhotoLog.context,
                content: "Full image request returned nil for asset \(photo.id.prefix(12))",
                verbosity: 4
            )
            return nil
        }
    }

    func loadVideoAsset(for photo: TimelinePhoto) async -> AVPlayerItem? {
        guard canStartPhotoWork("video \(photo.id.prefix(12))") else {
            return nil
        }

        guard let asset = fetchAsset(localIdentifier: photo.id) else {
            LogManager.shared.logData(
                context: TimelinePhotoLog.context,
                content: "Cannot load video for asset \(photo.id.prefix(12)): PHAsset not found.",
                verbosity: 4
            )
            return nil
        }
        
        LogManager.shared.logData(
            context: TimelinePhotoLog.context,
            content: "Requesting AVPlayerItem for asset \(photo.id.prefix(12)), network={\(NetworkDiagnostics.shared.snapshot())}",
            verbosity: 4
        )
        
        return await withCheckedContinuation { continuation in
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            options.progressHandler = { progress, error, _, info in
                let errorDescription = error?.localizedDescription ?? "nil"
                LogManager.shared.logData(
                    context: TimelinePhotoLog.context,
                    content: "PhotoKit video network progress for asset \(photo.id.prefix(12)): \(Int(progress * 100))%, error=\(errorDescription), \(timelinePhotoKitInfoSummary(info)), network={\(NetworkDiagnostics.shared.snapshot())}",
                    verbosity: error == nil ? 5 : 4
                )
            }
            
            nonisolated(unsafe) var didResume = false
            
            imageManager.requestPlayerItem(forVideo: asset, options: options) { playerItem, info in
                guard !didResume else { return }
                didResume = true
                if let error = info?[PHImageErrorKey] as? Error {
                    LogManager.shared.logData(
                        context: TimelinePhotoLog.context,
                        content: "Video request failed for asset \(photo.id.prefix(12)): \(error.localizedDescription), \(timelinePhotoKitInfoSummary(info)), network={\(NetworkDiagnostics.shared.snapshot())}",
                        verbosity: 4
                    )
                }
                LogManager.shared.logData(
                    context: TimelinePhotoLog.context,
                    content: "Video request completed for asset \(photo.id.prefix(12)). playerItem=\(playerItem != nil), \(timelinePhotoKitInfoSummary(info))",
                    verbosity: 5
                )
                continuation.resume(returning: playerItem)
            }
        }
    }

    @discardableResult
    func requestAuthorizationIfNeeded() async -> PHAuthorizationStatus {
        let currentStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        authorizationStatus = currentStatus
        LogManager.shared.logData(
            context: TimelinePhotoLog.context,
            content: "Authorization check. Current status: \(currentStatus.timelineLogDescription)",
            verbosity: 5
        )

        guard currentStatus == .notDetermined else {
            return currentStatus
        }

        if let authorizationRequestTask {
            LogManager.shared.logData(
                context: TimelinePhotoLog.context,
                content: "Authorization request already in progress. Awaiting existing request.",
                verbosity: 5
            )
            let status = await authorizationRequestTask.value
            authorizationStatus = status
            LogManager.shared.logData(
                context: TimelinePhotoLog.context,
                content: "Existing authorization request completed with status: \(status.timelineLogDescription)",
                verbosity: 4
            )
            return status
        }

        LogManager.shared.logData(
            context: TimelinePhotoLog.context,
            content: "Requesting photo library authorization.",
            verbosity: 4
        )
        let requestTask = Task<PHAuthorizationStatus, Never> {
            await withCheckedContinuation { continuation in
                PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
                    continuation.resume(returning: status)
                }
            }
        }
        authorizationRequestTask = requestTask

        let status = await requestTask.value
        authorizationRequestTask = nil
        authorizationStatus = status
        LogManager.shared.logData(
            context: TimelinePhotoLog.context,
            content: "Photo library authorization response: \(status.timelineLogDescription)",
            verbosity: 4
        )
        return status
    }

    func loadPhotos(for key: String, interval: DateInterval) async {
        guard canStartPhotoWork("photo metadata \(TimelinePhotoLog.shortKey(key))") else {
            return
        }

        let shortKey = TimelinePhotoLog.shortKey(key)
        if photosByKey[key] != nil {
            return
        }

        guard !loadingKeys.contains(key) else {
            return
        }

        loadingKeys.insert(key)
        recordDiagnostics(reason: "Photo metadata load started \(shortKey)")
        defer {
            loadingKeys.remove(key)
            recordDiagnostics(reason: "Photo metadata load finished \(shortKey)")
        }

        let authorizationStatus = await requestAuthorizationIfNeeded()
        guard authorizationStatus == .authorized || authorizationStatus == .limited else {
            photosByKey[key] = []
            return
        }

        let dayStart = Calendar.current.startOfDay(for: interval.start)
        let allDayPhotos: [TimelinePhoto]

        if let cachedDay = dayPhotos[dayStart] {
            allDayPhotos = cachedDay
        } else if let existingTask = loadingDayTasks[dayStart] {
            allDayPhotos = await existingTask.value
        } else {
            let nextDay = Calendar.current.date(byAdding: .day, value: 1, to: dayStart) ?? interval.end
            let task = Task<[TimelinePhoto], Never>(priority: .utility) {
                await fetchPhotoRecords(from: dayStart, to: nextDay)
            }
            loadingDayTasks[dayStart] = task
            allDayPhotos = await task.value
            
            if !Task.isCancelled {
                dayPhotos[dayStart] = allDayPhotos
            }
            loadingDayTasks[dayStart] = nil
        }

        guard !Task.isCancelled else {
            return
        }

        let filteredPhotos = allDayPhotos.filter { photo in
            photo.creationDate >= interval.start && photo.creationDate < interval.end
        }

        photosByKey[key] = filteredPhotos
        LogManager.shared.logData(
            context: TimelinePhotoLog.context,
            content: "Finished loading photo metadata for \(shortKey). Records: \(filteredPhotos.count)",
            verbosity: 4
        )
    }

    private func canStartPhotoWork(_ operation: String) -> Bool {
        let appState = UIApplication.shared.applicationState
        guard !isSceneSuspended, appState == .active else {
            LogManager.shared.logData(
                context: TimelinePhotoLog.context,
                content: "Skipping PhotoKit \(operation): scene photo loading is suspended=\(isSceneSuspended), appState=\(appState.rawValue).",
                verbosity: 4
            )
            recordDiagnostics(reason: "Skipped PhotoKit \(operation)")
            return false
        }

        return true
    }

    private func recordDiagnostics(reason: String) {
        DiagnosticsStateStore.shared.update(
            section: "TimelinePhotoStore",
            detail: "\(reason). \(diagnosticSnapshot)"
        )
    }

    private var diagnosticSnapshot: String {
        let loadedRecords = photosByKey.values.reduce(0) { $0 + $1.count }
        let oldestAge = imageRequestStartedAt.values
            .map { Date().timeIntervalSince($0) }
            .max()
        let oldestAgeDescription = oldestAge.map { "\(Int($0))s" } ?? "none"

        return [
            "auth=\(authorizationStatus.timelineLogDescription)",
            "canRead=\(canReadPhotos)",
            "sceneSuspended=\(isSceneSuspended)",
            "appState=\(UIApplication.shared.applicationState.rawValue)",
            "cachedIntervals=\(photosByKey.count)",
            "loadedRecords=\(loadedRecords)",
            "loadingIntervals=\(loadingKeys.count)",
            "loadingThumbnails=\(loadingImageKeys.count)",
            "loadingFullImages=\(loadingFullImageIDs.count)",
            "inFlightRequests=\(inFlightRequestIDs.count)",
            "oldestInFlight=\(oldestAgeDescription)",
            ResourceDiagnostics.memorySnapshot(),
            "network={\(NetworkDiagnostics.shared.snapshot())}"
        ].joined(separator: " ")
    }

    private func fetchPhotoRecords(from startDate: Date, to endDate: Date) async -> [TimelinePhoto] {
        await PhotoFetchActor.shared.fetchPhotoRecords(from: startDate, to: endDate)
    }

    private func fetchAsset(localIdentifier: String) -> PHAsset? {
        PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject
    }

    private func imageCacheKey(for photo: TimelinePhoto, displaySize: CGSize, contentMode: PHImageContentMode) -> String {
        let scale = ActiveDisplayMetrics.screenScale
        let widthBucket = Int(ceil(max(displaySize.width * scale, 1) / 32) * 32)
        let heightBucket = Int(ceil(max(displaySize.height * scale, 1) / 32) * 32)
        return "\(photo.id)-\(widthBucket)x\(heightBucket)-\(contentMode.rawValue)"
    }

    private func pixelTargetSize(for displaySize: CGSize) -> CGSize {
        let scale = ActiveDisplayMetrics.screenScale
        return CGSize(
            width: max(1, displaySize.width * scale),
            height: max(1, displaySize.height * scale)
        )
    }

    private func logInFlightImagePressureIfNeeded(trigger: String) {
        let inFlightCount = loadingImageKeys.count + loadingFullImageIDs.count
        guard inFlightCount >= maxInFlightPhotoRequests else { return }

        let oldestAge = imageRequestStartedAt.values
            .map { Date().timeIntervalSince($0) }
            .max() ?? 0

        ResourceDiagnostics.logMemory(
            context: TimelinePhotoLog.context,
            detail: "High PhotoKit concurrency (\(inFlightCount) in flight, oldest ~\(Int(oldestAge))s) after \(trigger). Competing with MapKit for memory and I/O."
        )
    }


    private final class ContinuationResumeGate: @unchecked Sendable {
        private let lock = NSLock()
        private var resumed = false
        private var timeoutTask: Task<Void, Never>?

        func tryClaim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !resumed else { return false }
            resumed = true
            let task = timeoutTask
            timeoutTask = nil
            task?.cancel()
            return true
        }

        func setTimeoutTask(_ task: Task<Void, Never>) {
            lock.lock()
            defer { lock.unlock() }
            if resumed {
                task.cancel()
            } else {
                timeoutTask = task
            }
        }
    }

    private func requestImage(for asset: PHAsset, targetSize: CGSize, contentMode: PHImageContentMode, allowsNetworkAccess: Bool, cacheKey: String) async -> UIImage? {
        LogManager.shared.logData(
            context: TimelinePhotoLog.context,
            content: "Request image target for asset \(asset.localIdentifier.prefix(12)): \(Int(targetSize.width))x\(Int(targetSize.height)), contentMode: \(contentMode.rawValue), allowsNetworkAccess=\(allowsNetworkAccess), network={\(NetworkDiagnostics.shared.snapshot())}",
            verbosity: 5
        )

        let assetLabel = String(asset.localIdentifier.prefix(12))

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let options = PHImageRequestOptions()
                options.deliveryMode = .highQualityFormat
                options.resizeMode = .fast
                options.isNetworkAccessAllowed = allowsNetworkAccess
                options.progressHandler = { progress, error, _, info in
                    let errorDescription = error?.localizedDescription ?? "nil"
                    LogManager.shared.logData(
                        context: TimelinePhotoLog.context,
                        content: "PhotoKit thumbnail network progress for asset \(assetLabel): \(Int(progress * 100))%, error=\(errorDescription), \(timelinePhotoKitInfoSummary(info)), network={\(NetworkDiagnostics.shared.snapshot())}",
                        verbosity: error == nil ? 5 : 4
                    )
                }

                let gate = ContinuationResumeGate()
                let startedAt = Date()

                let requestID = imageManager.requestImage(
                    for: asset,
                    targetSize: targetSize,
                    contentMode: contentMode,
                    options: options
                ) { image, info in
                    let cancelled = info?[PHImageCancelledKey] as? Bool ?? false
                    let hasError = info?[PHImageErrorKey] != nil
                    let isDegraded = info?[PHImageResultIsDegradedKey] as? Bool ?? false
                    let isInCloud = info?[PHImageResultIsInCloudKey] as? Bool ?? false
                    if isInCloud {
                        LogManager.shared.logData(
                            context: TimelinePhotoLog.context,
                            content: "PhotoKit thumbnail callback indicates asset \(assetLabel) is iCloud-backed. \(timelinePhotoKitInfoSummary(info)), network={\(NetworkDiagnostics.shared.snapshot())}",
                            verbosity: 5
                        )
                    }
                    if cancelled || hasError {
                        guard gate.tryClaim() else { return }
                        LogManager.shared.logData(
                            context: TimelinePhotoLog.context,
                            content: "Image request failed for asset \(assetLabel). \(timelinePhotoKitInfoSummary(info)), network={\(NetworkDiagnostics.shared.snapshot())}",
                            verbosity: 4
                        )
                        continuation.resume(returning: nil)
                        return
                    }

                    if isDegraded {
                        return
                    }

                    guard gate.tryClaim() else { return }
                    if let image {
                        let elapsed = Int(Date().timeIntervalSince(startedAt))
                        LogManager.shared.logData(
                            context: TimelinePhotoLog.context,
                            content: "Image request succeeded for asset \(assetLabel). Returned size: \(Int(image.size.width))x\(Int(image.size.height)), degraded: \(isDegraded), elapsed: \(elapsed)s, \(timelinePhotoKitInfoSummary(info))",
                            verbosity: 5
                        )
                        continuation.resume(returning: image)
                    } else {
                        continuation.resume(returning: nil)
                    }
                }

                self.inFlightRequestIDs[cacheKey] = requestID

                let timeoutTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: Self.requestTimeoutSeconds * 1_000_000_000)
                    guard !Task.isCancelled, gate.tryClaim() else { return }
                    self?.imageManager.cancelImageRequest(requestID)
                    self?.inFlightRequestIDs.removeValue(forKey: cacheKey)
                    LogManager.shared.logData(
                        context: TimelinePhotoLog.context,
                        content: "⚠️ PhotoKit thumbnail request TIMED OUT after \(Self.requestTimeoutSeconds)s for asset \(assetLabel). Request cancelled to unblock further loads.",
                        verbosity: 2
                    )
                    ResourceDiagnostics.logMemory(
                        context: TimelinePhotoLog.context,
                        detail: "PhotoKit thumbnail timeout for \(assetLabel) after \(Self.requestTimeoutSeconds)s."
                    )
                    continuation.resume(returning: nil)
                }
                gate.setTimeoutTask(timeoutTask)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                if let requestID = self?.inFlightRequestIDs.removeValue(forKey: cacheKey) {
                    self?.imageManager.cancelImageRequest(requestID)
                }
            }
        }
    }

    private func requestFullImage(for asset: PHAsset) async -> UIImage? {
        let assetLabel = String(asset.localIdentifier.prefix(12))
        let fullCacheKey = "full:\(asset.localIdentifier)"

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let options = PHImageRequestOptions()
                options.deliveryMode = .highQualityFormat
                options.resizeMode = .none
                options.isNetworkAccessAllowed = true
                options.progressHandler = { progress, error, _, info in
                    let errorDescription = error?.localizedDescription ?? "nil"
                    LogManager.shared.logData(
                        context: TimelinePhotoLog.context,
                        content: "PhotoKit full-image network progress for asset \(assetLabel): \(Int(progress * 100))%, error=\(errorDescription), \(timelinePhotoKitInfoSummary(info)), network={\(NetworkDiagnostics.shared.snapshot())}",
                        verbosity: error == nil ? 5 : 4
                    )
                }

                let gate = ContinuationResumeGate()
                let startedAt = Date()

                let requestID = imageManager.requestImage(
                    for: asset,
                    targetSize: PHImageManagerMaximumSize,
                    contentMode: .aspectFit,
                    options: options
                ) { image, info in
                    let cancelled = info?[PHImageCancelledKey] as? Bool ?? false
                    let hasError = info?[PHImageErrorKey] != nil
                    let isDegraded = info?[PHImageResultIsDegradedKey] as? Bool ?? false
                    let isInCloud = info?[PHImageResultIsInCloudKey] as? Bool ?? false

                    if isInCloud {
                        LogManager.shared.logData(
                            context: TimelinePhotoLog.context,
                            content: "PhotoKit full-image callback indicates asset \(assetLabel) is iCloud-backed. \(timelinePhotoKitInfoSummary(info)), network={\(NetworkDiagnostics.shared.snapshot())}",
                            verbosity: 5
                        )
                    }

                    if cancelled || hasError {
                        guard gate.tryClaim() else { return }
                        LogManager.shared.logData(
                            context: TimelinePhotoLog.context,
                            content: "Full image request failed for asset \(assetLabel). \(timelinePhotoKitInfoSummary(info)), network={\(NetworkDiagnostics.shared.snapshot())}",
                            verbosity: 4
                        )
                        continuation.resume(returning: nil)
                        return
                    }

                    if isDegraded {
                        LogManager.shared.logData(
                            context: TimelinePhotoLog.context,
                            content: "PhotoKit returned degraded full-image preview for asset \(assetLabel) (hasImage=\(image != nil)) - waiting for high-quality callback; timeout after \(Self.requestTimeoutSeconds)s. \(timelinePhotoKitInfoSummary(info))",
                            verbosity: 2
                        )
                        return
                    }

                    guard gate.tryClaim() else { return }
                    if let image {
                        let elapsed = Int(Date().timeIntervalSince(startedAt))
                        LogManager.shared.logData(
                            context: TimelinePhotoLog.context,
                            content: "Full image loaded for asset \(assetLabel), elapsed: \(elapsed)s, \(timelinePhotoKitInfoSummary(info))",
                            verbosity: 4
                        )
                        continuation.resume(returning: image)
                    } else {
                        continuation.resume(returning: nil)
                    }
                }

                self.inFlightRequestIDs[fullCacheKey] = requestID

                let timeoutTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: Self.requestTimeoutSeconds * 1_000_000_000)
                    guard !Task.isCancelled, gate.tryClaim() else { return }
                    self?.imageManager.cancelImageRequest(requestID)
                    self?.inFlightRequestIDs.removeValue(forKey: fullCacheKey)
                    LogManager.shared.logData(
                        context: TimelinePhotoLog.context,
                        content: "⚠️ PhotoKit full-image request TIMED OUT after \(Self.requestTimeoutSeconds)s for asset \(assetLabel). Request cancelled to unblock further loads.",
                        verbosity: 2
                    )
                    ResourceDiagnostics.logMemory(
                        context: TimelinePhotoLog.context,
                        detail: "PhotoKit full-image timeout for \(assetLabel) after \(Self.requestTimeoutSeconds)s."
                    )
                    continuation.resume(returning: nil)
                }
                gate.setTimeoutTask(timeoutTask)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                if let requestID = self?.inFlightRequestIDs.removeValue(forKey: fullCacheKey) {
                    self?.imageManager.cancelImageRequest(requestID)
                }
            }
        }
    }
}

private extension UIImage {
    var memoryCost: Int {
        let pixelWidth = Int(size.width * scale)
        let pixelHeight = Int(size.height * scale)
        return max(1, pixelWidth * pixelHeight * 4)
    }
}

struct TimelineView: View {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var dataStore = TimelineDataStore.shared
    @StateObject private var photoStore = TimelinePhotoStore()

    @Binding var timelineObjects: [TimelineObject]
    @Binding var selectedTimelineObjectID: UUID?
    @Binding var scrollPositions: [String: String]
    var minDate: Date = Date()
    var maxDate: Date = Date()
    var groupingMinutes: Double
    var onRefresh: () -> Void
    var onSelectItem: (TimelineObject) -> Void
    var onSelectGroup: (([TimelineObject]) -> Void)?
    @Binding var selectedDate: Date
    var onEditVisit: ((TimelineObject, Place?, Bool) -> Void)?
    var onRecenter: () -> Void
    var isEditMode: Bool = false
    @Binding var selectedEditItems: Set<UUID>
    var highlightedObjectID: UUID? = nil

    @State private var expandedGroupKeys: Set<String> = []
    @State private var photoSheet: TimelinePhotoSheet?
    @State private var editingTimelineObject: TimelineObject?
    @State private var showingEditSheet = false
    @State private var midnightEditContext: MidnightEditContext?

    private struct MidnightEditContext: Identifiable {
        let id = UUID()
        let timelineObject: TimelineObject
        let fileDate: Date
    }

    private var normalizedSelectedDate: Date {
        Calendar.current.startOfDay(for: selectedDate)
    }

    var body: some View {
        TimelinePageView(
            selectedDate: $selectedDate,
            minDate: minDate,
            maxDate: maxDate,
            isEditMode: isEditMode
        ) { dayDate, isSelected in
            AnyView(
                TimelineDayView(
                    date: dayDate,
                    isSelectedDay: isSelected,
                    selectedTimelineObjectID: $selectedTimelineObjectID,
                    scrollPositions: $scrollPositions,
                    groupingMinutes: groupingMinutes,
                    isEditMode: isEditMode,
                    selectedEditItems: $selectedEditItems,
                    expandedGroupKeys: $expandedGroupKeys,
                    highlightedObjectID: highlightedObjectID,
                    photoStore: photoStore,
                    scenePhase: scenePhase,
                    onRefreshDay: {
                        dataStore.loadTimeline(for: dayDate, forceRefresh: true) { loaded in
                            if Calendar.current.isDate(dayDate, inSameDayAs: selectedDate) {
                                self.timelineObjects = loaded
                            }
                        }
                        onRefresh()
                    },
                    onSelectItem: { item in
                        selectedTimelineObjectID = item.id
                        onSelectItem(item)
                    },
                    onSelectGroup: { items in
                        onSelectGroup?(items)
                    },
                    onEditObject: { item in
                        editingTimelineObject = item
                        showingEditSheet = true
                    },
                    onOpenPhotoViewer: { photos, initialID in
                        photoSheet = TimelinePhotoSheet(photos: photos, initialPhotoID: initialID)
                    },
                    onEditVisit: onEditVisit,
                    onEditMidnightProposal: { proposal, targetDate in
                        midnightEditContext = MidnightEditContext(
                            timelineObject: proposal.draftTimelineObject,
                            fileDate: targetDate
                        )
                    }
                )
            )
        }
        .onAppear {
            let normalized = normalizedSelectedDate
            dataStore.maintainThreeDayBuffer(for: normalized, minDate: minDate, maxDate: maxDate)
            if let cached = dataStore.timeline(for: normalized) {
                self.timelineObjects = cached
            } else {
                dataStore.loadTimeline(for: normalized) { objects in
                    self.timelineObjects = objects
                }
            }
            photoStore.setSceneSuspended(scenePhase != .active, reason: "TimelineView appeared")
        }
        .onChange(of: selectedDate) { oldDate, newDate in
            let normalizedNew = Calendar.current.startOfDay(for: newDate)
            dataStore.maintainThreeDayBuffer(for: normalizedNew, minDate: minDate, maxDate: maxDate)
            if let cached = dataStore.timeline(for: normalizedNew) {
                self.timelineObjects = cached
            } else {
                dataStore.loadTimeline(for: normalizedNew) { objects in
                    self.timelineObjects = objects
                }
            }
        }
        .onChange(of: dataStore.updateSequence) { _, _ in
            let current = normalizedSelectedDate
            if let currentObjects = dataStore.timeline(for: current) {
                if currentObjects.count != timelineObjects.count || currentObjects.map(\.id) != timelineObjects.map(\.id) {
                    self.timelineObjects = currentObjects
                }
            }
        }
        .duoSheet(isPresented: $showingEditSheet, style: .fullDuoSplit) {
            if let timelineObject = editingTimelineObject {
                if timelineObject.type == .waypoint {
                    EditVisitView(
                        timelineObject: timelineObject,
                        fileDate: selectedDate,
                        onSave: { place, wasUnknown in
                            onEditVisit?(timelineObject, place, wasUnknown)
                        }
                    )
                } else {
                    let editDate = selectedDate
                    EditTrackView(
                        timelineObject: timelineObject,
                        fileDate: editDate,
                        onSaveChanges: {
                            dataStore.invalidate(for: editDate)
                            onRefresh()
                            NotificationManager.shared.updateOrCancelUnknownTrackNotification(forDate: editDate)
                        }
                    )
                }
            }
        }
        .duoSheet(item: $midnightEditContext, style: .fullDuoSplit, onDismiss: {
            midnightEditContext = nil
        }) { context in
            EditVisitView(
                timelineObject: context.timelineObject,
                fileDate: context.fileDate,
                navigationTitleText: "Add Midnight Visit",
                onSave: { _, _ in },
                customSaveAction: { newWaypoint, _, _ in
                    GPXManager.shared.addWaypoint(newWaypoint, forDate: context.fileDate) { _ in
                        dataStore.invalidate(for: context.fileDate)
                        onRefresh()
                    }
                }
            )
        }
        .fullScreenCover(item: $photoSheet) { sheet in
            TimelinePhotoViewer(
                photos: sheet.photos,
                initialPhotoID: sheet.initialPhotoID,
                photoStore: photoStore
            )
        }
        .onChange(of: showingEditSheet) { _, newValue in
            if !newValue {
                editingTimelineObject = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .loadTodayData)) { _ in
            showingEditSheet = false
            photoSheet = nil
        }
        .onChange(of: scenePhase) { oldPhase, newPhase in
            photoStore.setSceneSuspended(newPhase != .active, reason: "TimelineView scene phase changed")
        }
    }
}

// MARK: - TimelineDayView

struct TimelineDayView: View {
    let date: Date
    let isSelectedDay: Bool
    @ObservedObject private var dataStore = TimelineDataStore.shared

    private var timelineObjects: [TimelineObject] {
        dataStore.getTimeline(for: date)
    }

    private var isLoading: Bool {
        dataStore.isLoading(for: date) && !dataStore.isLoaded(for: date)
    }

    @Binding var selectedTimelineObjectID: UUID?
    @Binding var scrollPositions: [String: String]
    let groupingMinutes: Double
    let isEditMode: Bool
    @Binding var selectedEditItems: Set<UUID>
    @Binding var expandedGroupKeys: Set<String>
    var highlightedObjectID: UUID? = nil
    let photoStore: TimelinePhotoStore
    let scenePhase: ScenePhase
    let onRefreshDay: () -> Void
    let onSelectItem: (TimelineObject) -> Void
    let onSelectGroup: (([TimelineObject]) -> Void)?
    let onEditObject: (TimelineObject) -> Void
    let onOpenPhotoViewer: ([TimelinePhoto], String) -> Void
    let onEditVisit: ((TimelineObject, Place?, Bool) -> Void)?
    let onEditMidnightProposal: ((MidnightPlaceProposal, Date) -> Void)?

    @State private var activeScrollID: String? = nil
    @State private var scrolledDateKey: String? = nil
    @State private var pendingScrollTarget: String? = nil
    @State private var lastTappedEditItemID: String? = nil
    @State private var visibleIDs: Set<String> = []
    @State private var activeOverlapPopoverKey: String? = nil
    @State private var isSplittingOverlapTrack: Bool = false
    @State private var midnightProposal: MidnightPlaceProposal? = nil
    @State private var dismissedMidnightDays: Set<String> = []
    @State private var isAddingMidnightPlace: Bool = false

    @AppStorage("timelinePictureDisplayMode") private var timelinePictureDisplayModeRaw: String = SettingsManager.shared.timelinePictureDisplayMode.rawValue
    @AppStorage("activitySummaryVisibility") private var activitySummaryVisibilityRaw: String = SettingsManager.shared.activitySummaryVisibility.rawValue
    @AppStorage("activitySummaryDistanceThreshold") private var activitySummaryDistanceThreshold: Int = SettingsManager.shared.activitySummaryDistanceThreshold
    @AppStorage("timelineLocalTimeMode") private var timelineLocalTimeModeRaw: String = SettingsManager.shared.timelineLocalTimeMode.rawValue
    @AppStorage("updatePlaceInformationMode") private var updatePlaceInformationModeRaw: String = SettingsManager.shared.updatePlaceInformationMode.rawValue
    @AppStorage("matchUnknownPlacesMode") private var matchUnknownPlacesModeRaw: String = SettingsManager.shared.matchUnknownPlacesMode.rawValue
    @AppStorage("timelineShowNumberOfPoints") private var timelineShowNumberOfPoints: Bool = SettingsManager.shared.timelineShowNumberOfPoints
    @AppStorage("showTimelineOverlapWarnings") private var showTimelineOverlapWarnings: Bool = SettingsManager.shared.showTimelineOverlapWarnings
    @AppStorage("proposeAddMidnightPlace") private var proposeAddMidnightPlace: Bool = SettingsManager.shared.proposeAddMidnightPlace

    @State private var useOriginalTimeZoneForDay: Bool = false
    @State private var dayHasDifferentTimeZone: Bool = false
    @State private var dayCalculatedTimeZone: TimeZone? = nil
    @State private var rejectedPlaceIds: [String: Set<String>] = [:]

    private var timelineLocalTimeMode: TimelineLocalTimeMode {
        TimelineLocalTimeMode(rawValue: timelineLocalTimeModeRaw) ?? .always
    }

    private var updatePlaceInformationMode: UpdatePlaceInformationMode {
        UpdatePlaceInformationMode(rawValue: updatePlaceInformationModeRaw) ?? .always
    }

    private var matchUnknownPlacesMode: MatchUnknownPlacesMode {
        MatchUnknownPlacesMode(rawValue: matchUnknownPlacesModeRaw) ?? .ask
    }

    private var timelinePictureDisplayMode: TimelinePictureDisplayMode {
        TimelinePictureDisplayMode(rawValue: timelinePictureDisplayModeRaw) ?? .small
    }

    private var activitySummaryVisibility: ActivitySummaryVisibility {
        ActivitySummaryVisibility(rawValue: activitySummaryVisibilityRaw) ?? .onPullDown
    }

    private var dayKey: String {
        let components = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return "\(components.year ?? 0)-\(components.month ?? 0)-\(components.day ?? 0)"
    }

    private var displayTimeZone: TimeZone {
        if timelineLocalTimeMode == .never {
            return .current
        }
        let tz = dayCalculatedTimeZone ?? .current
        if timelineLocalTimeMode == .always {
            return tz
        }
        return useOriginalTimeZoneForDay ? tz : .current
    }

    private func displayTimeZone(for item: TimelineObject?) -> TimeZone {
        if timelineLocalTimeMode == .never {
            return .current
        }
        let itemTZ = item?.localTimeZone ?? dayCalculatedTimeZone ?? .current
        if timelineLocalTimeMode == .always {
            return itemTZ
        }
        return useOriginalTimeZoneForDay ? itemTZ : .current
    }

    private var displayItems: [TimelineDisplayItem] {
        TimelineGroupBuilder.buildDisplayItems(
            from: timelineObjects,
            groupingMinutes: groupingMinutes,
            expandedGroupKeys: expandedGroupKeys
        )
    }

    struct ActivitySummary {
        let trackType: String?
        var meters: Int
        var steps: Int
    }

    private var activitySummaries: [ActivitySummary] {
        var summaryMap: [String: ActivitySummary] = [:]

        for item in timelineObjects {
            let key = item.trackType ?? "unknown"
            if item.type == .track && item.meters >= activitySummaryDistanceThreshold && key != "unknown" {
                if summaryMap[key] != nil {
                    summaryMap[key]!.meters += item.meters
                    summaryMap[key]!.steps += item.steps
                } else {
                    summaryMap[key] = ActivitySummary(trackType: key, meters: item.meters, steps: item.steps)
                }
            }
        }

        return summaryMap.values.sorted { ($0.trackType ?? "") < ($1.trackType ?? "") }
    }

    @ViewBuilder
    private var activitySummaryView: some View {
        let summaries = activitySummaries
        let totalSteps = timelineObjects.reduce(0) { $0 + $1.steps }

        if !summaries.isEmpty || totalSteps > 0 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if totalSteps > 0 {
                        HStack(spacing: 4) {
                            Image(systemName: "shoeprints.fill")
                            Text("\(totalSteps) steps")
                        }
                        .font(.caption.bold())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.orange.opacity(0.2))
                        .foregroundColor(.orange)
                        .cornerRadius(16)
                        .overlay(
                            RoundedRectangle(cornerRadius: 16)
                                .stroke(Color.orange, lineWidth: 1)
                        )
                    }

                    ForEach(summaries, id: \.trackType) { summary in
                        let typeName = PreferencesManager.shared.trackType(for: summary.trackType)?.name ?? "Unknown"
                        let color = PreferencesManager.shared.color(for: summary.trackType)
                        let icon = PreferencesManager.shared.icon(for: summary.trackType)
                        let km = Double(summary.meters) / 1000.0

                        HStack(spacing: 4) {
                            Image(systemName: icon)
                            Text(String(format: "%@: %.1f km", typeName, km))
                        }
                        .font(.caption.bold())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(color.opacity(0.2))
                        .foregroundColor(color)
                        .cornerRadius(16)
                        .overlay(
                            RoundedRectangle(cornerRadius: 16)
                                .stroke(color, lineWidth: 1)
                        )
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
            }
        }
    }

    private func updateActiveScrollID() {
        if let topVisibleItem = displayItems.first(where: { visibleIDs.contains($0.id) }) {
            let topId = topVisibleItem.id
            if activeScrollID != topId {
                LogManager.shared.logData(context: "TimelineScroll", content: "[updateActiveScrollID] Top visible item ID: \(topId) for day \(dayKey)", verbosity: 5)
                activeScrollID = topId
            }
        }
    }

    private func updateTimeZoneInfo() {
        if timelineLocalTimeMode == .never {
            dayHasDifferentTimeZone = false
            dayCalculatedTimeZone = nil
            return
        }

        let currentOffset = TimeZone.current.secondsFromGMT(for: date)
        var hasDifferentTZ = false
        var firstFoundTZ: TimeZone? = nil

        for obj in timelineObjects {
            if let tz = obj.localTimeZone {
                if firstFoundTZ == nil {
                    firstFoundTZ = tz
                }
                let newOffset = tz.secondsFromGMT(for: date)
                if currentOffset != newOffset {
                    hasDifferentTZ = true
                }
            }
        }

        dayHasDifferentTimeZone = hasDifferentTZ
        dayCalculatedTimeZone = firstFoundTZ

        if timelineLocalTimeMode == .always {
            useOriginalTimeZoneForDay = true
        }
    }

    private func applyScrollPositionForCurrentDay() {
        let key = dayKey

        if timelineObjects.isEmpty {
            activeScrollID = nil
            scrolledDateKey = key
            return
        }

        let targetId: String?
        if let savedId = scrollPositions[key], displayItems.contains(where: { $0.id == savedId }) {
            LogManager.shared.logData(context: "TimelineScroll", content: "[applyScrollPosition] Restoring saved scroll position: \(savedId) for day: \(key)", verbosity: 4)
            targetId = savedId
        } else if let firstId = displayItems.first?.id {
            targetId = firstId
            scrollPositions[key] = firstId
        } else {
            targetId = nil
        }

        scrolledDateKey = key

        if let targetId = targetId {
            pendingScrollTarget = targetId
        }
    }

    var body: some View {
        let photoIntervalsByObjectID = isSelectedDay && timelinePictureDisplayMode != .none ? makePhotoIntervalsByObjectID() : [:]
        let overlapsByItemID: [UUID: TimelineOverlapSummary] = showTimelineOverlapWarnings
            ? TimelineOverlapDetector.detectOverlaps(in: timelineObjects, timeZone: displayTimeZone)
            : [:]

        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                if timelineLocalTimeMode == .ask && dayHasDifferentTimeZone {
                    Toggle(isOn: $useOriginalTimeZoneForDay) {
                        Text("Show times in local time zone")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                    .background(Color(.systemBackground))
                }
                if activitySummaryVisibility == .always {
                    activitySummaryView
                        .background(Color(.systemBackground))
                }
                if isLoading && timelineObjects.isEmpty {
                    VStack(spacing: 12) {
                        Spacer()
                        ProgressView()
                        Text("Loading timeline...")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if timelineObjects.isEmpty {
                    VStack(spacing: 12) {
                        Spacer()
                        Image(systemName: "calendar.badge.clock")
                            .font(.system(size: 44))
                            .foregroundColor(.secondary.opacity(0.6))
                        Text("No activity recorded for this day")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        if activitySummaryVisibility == .onPullDown {
                            activitySummaryView
                                .listRowBackground(Color.clear)
                                .listRowInsets(EdgeInsets())
                                .listRowSeparator(.hidden)
                                .id("ActivitySummaryID")
                        }
                        if proposeAddMidnightPlace,
                           !isEditMode,
                           !dismissedMidnightDays.contains(dayKey),
                           let proposal = midnightProposal {
                            midnightProposalCard(for: proposal)
                                .listRowBackground(Color.clear)
                                .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                                .listRowSeparator(.hidden)
                        }
                        ForEach(displayItems) { displayItem in
                            rowView(
                                for: displayItem,
                                photoIntervals: photoIntervalsByObjectID,
                                overlapsByItemID: overlapsByItemID
                            )
                        }
                    }
                    .listStyle(PlainListStyle())
                }
            }
            .refreshable {
                onRefreshDay()
            }
            .onAppear {
                LogManager.shared.logData(context: "TimelineScroll", content: "[onAppear] TimelineDayView appeared for day \(dayKey)", verbosity: 4)
                if let highlightID = highlightedObjectID {
                    scrollToHighlightedItem(highlightID, with: proxy, animated: false)
                } else {
                    applyScrollPositionForCurrentDay()
                }
                updateTimeZoneInfo()
                evaluateMidnightProposal()
            }
            .onChange(of: isSelectedDay) { _, newSelected in
                if newSelected {
                    if let highlightID = highlightedObjectID {
                        scrollToHighlightedItem(highlightID, with: proxy, animated: false)
                    } else {
                        applyScrollPositionForCurrentDay()
                    }
                    updateTimeZoneInfo()
                    evaluateMidnightProposal()
                }
            }
            .onChange(of: timelineObjects.map { $0.id }) { oldIds, newIds in
                LogManager.shared.logData(context: "TimelineScroll", content: "[onChange timelineObjects] Day \(dayKey) count: \(oldIds.count) -> \(newIds.count)", verbosity: 4)
                if let highlightID = highlightedObjectID {
                    scrollToHighlightedItem(highlightID, with: proxy, animated: false)
                } else {
                    applyScrollPositionForCurrentDay()
                }
                updateTimeZoneInfo()
                evaluateMidnightProposal()
            }
            .onChange(of: highlightedObjectID) { _, newHighlightID in
                if let newHighlightID {
                    scrollToHighlightedItem(newHighlightID, with: proxy, animated: true)
                }
            }
            .onChange(of: proposeAddMidnightPlace) { _, _ in
                evaluateMidnightProposal()
            }
            .onChange(of: timelineLocalTimeModeRaw) { _, _ in
                updateTimeZoneInfo()
            }
            .onChange(of: activeScrollID) { oldId, newId in
                let key = dayKey
                guard scrolledDateKey == key else { return }

                if let newId = newId {
                    if displayItems.contains(where: { $0.id == newId }) {
                        scrollPositions[key] = newId
                    }
                }
            }
            .onChange(of: pendingScrollTarget) { _, targetId in
                if let targetId = targetId {
                    proxy.scrollTo(targetId, anchor: .top)
                    pendingScrollTarget = nil
                }
            }
            .onChange(of: lastTappedEditItemID) { _, targetId in
                if let targetId = targetId {
                    withAnimation {
                        proxy.scrollTo(targetId, anchor: .center)
                    }
                    lastTappedEditItemID = nil
                }
            }
            .onChange(of: selectedTimelineObjectID) { _, newId in
                guard isSelectedDay, let newId = newId else { return }
                if let displayItem = displayItems.first(where: { item in
                    switch item {
                    case .single(let obj):
                        return obj.id == newId
                    case .groupHeader(_, _, _, let items, _):
                        return items.contains(where: { $0.id == newId })
                    case .groupChild(let obj):
                        return obj.id == newId
                    }
                }) {
                    withAnimation {
                        proxy.scrollTo(displayItem.id, anchor: .center)
                    }
                }
            }
        }
        .task(id: isSelectedDay ? "\(timelinePictureDisplayModeRaw)-\(scenePhaseDescription(scenePhase))-\(dayKey)" : "") {
            if isSelectedDay, scenePhase == .active, timelinePictureDisplayMode != .none {
                await photoStore.requestAuthorizationIfNeeded()
            }
        }
    }

    // MARK: - Row View

    @ViewBuilder
    private func rowView(
        for displayItem: TimelineDisplayItem,
        photoIntervals: [UUID: DateInterval],
        overlapsByItemID: [UUID: TimelineOverlapSummary]
    ) -> some View {
        switch displayItem {
        case .single(let item):
            HStack(spacing: 0) {
                if isEditMode {
                    editModeSelectionCircle(for: item)
                }
                itemRow(
                    item: item,
                    showEdit: !isEditMode,
                    photoInterval: photoIntervals[item.id],
                    overlapSummary: overlapsByItemID[item.id]
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] }
            .onTapGesture {
                if isEditMode {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        toggleEditSelection(for: item)
                        if selectedEditItems.contains(item.id) {
                            lastTappedEditItemID = displayItem.id
                        }
                    }
                } else {
                    withAnimation { onSelectItem(item) }
                }
            }
            .listRowBackground(
                isEditMode
                    ? (selectedEditItems.contains(item.id) ? Color.blue.opacity(0.15) : Color.clear)
                    : (item.id == highlightedObjectID
                       ? Color.orange.opacity(0.28)
                       : (item.id == selectedTimelineObjectID || item.selected ? Color.blue.opacity(0.3) : Color.clear))
            )
            .id(displayItem.id)
            .onAppear {
                visibleIDs.insert(displayItem.id)
                updateActiveScrollID()
            }
            .onDisappear {
                visibleIDs.remove(displayItem.id)
                updateActiveScrollID()
            }

        case .groupHeader(let stableKey, _, let source, let items, let isExpanded):
            HStack(spacing: 0) {
                if isEditMode {
                    editModeGroupSelectionCircle(for: items)
                }
                groupHeaderRow(
                    groupKey: stableKey,
                    source: source,
                    items: items,
                    isExpanded: isExpanded,
                    overlapsByItemID: overlapsByItemID
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] }
            .onTapGesture {
                if isEditMode {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        let allSelected = items.allSatisfy { selectedEditItems.contains($0.id) }
                        for item in items {
                            if allSelected {
                                selectedEditItems.remove(item.id)
                            } else {
                                selectedEditItems.insert(item.id)
                            }
                        }
                        if !allSelected {
                            lastTappedEditItemID = displayItem.id
                        }
                    }
                } else {
                    withAnimation {
                        onSelectGroup?(items)
                    }
                }
            }
            .listRowBackground(
                isEditMode
                    ? (items.contains(where: { selectedEditItems.contains($0.id) }) ? Color.blue.opacity(0.15) : Color.clear)
                    : (!isExpanded && highlightedObjectID != nil && items.contains(where: { $0.id == highlightedObjectID })
                       ? Color.orange.opacity(0.28)
                       : (items.contains(where: { $0.selected }) ? Color.blue.opacity(0.3) : Color.clear))
            )
            .id(displayItem.id)
            .onAppear {
                visibleIDs.insert(displayItem.id)
                updateActiveScrollID()
            }
            .onDisappear {
                visibleIDs.remove(displayItem.id)
                updateActiveScrollID()
            }

        case .groupChild(let item):
            HStack(spacing: 0) {
                if isEditMode {
                    editModeSelectionCircle(for: item)
                }
                itemRow(
                    item: item,
                    showEdit: !isEditMode,
                    photoInterval: photoIntervals[item.id],
                    overlapSummary: overlapsByItemID[item.id]
                )
            }
            .padding(.leading, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] }
            .onTapGesture {
                if isEditMode {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        toggleEditSelection(for: item)
                        if selectedEditItems.contains(item.id) {
                            lastTappedEditItemID = displayItem.id
                        }
                    }
                } else {
                    withAnimation { onSelectItem(item) }
                }
            }
            .listRowBackground(
                isEditMode
                    ? (selectedEditItems.contains(item.id) ? Color.blue.opacity(0.15) : Color(.secondarySystemBackground))
                    : (item.id == highlightedObjectID
                       ? Color.orange.opacity(0.28)
                       : (item.id == selectedTimelineObjectID || item.selected ? Color.blue.opacity(0.3) : Color(.secondarySystemBackground)))
            )
            .id(displayItem.id)
            .onAppear {
                visibleIDs.insert(displayItem.id)
                updateActiveScrollID()
            }
            .onDisappear {
                visibleIDs.remove(displayItem.id)
                updateActiveScrollID()
            }
        }
    }

    // MARK: - Item Row

    @ViewBuilder
    private func itemRow(
        item: TimelineObject,
        showEdit: Bool,
        photoInterval: DateInterval?,
        overlapSummary: TimelineOverlapSummary?
    ) -> some View {
        let photoKey = photoInterval.map { photoCacheKey(for: item, interval: $0) }

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .trailing) {
                    if let startDate = item.startDate {
                        Text("\(formatDateToHoursMinutes(startDate, timeZone: displayTimeZone(for: item)))")
                            .bold()
                    }
                    Text(item.duration)
                }
                .frame(minWidth: 80, alignment: .trailing)

                HStack {
                    VStack(alignment: .center) {
                        if item.type == .waypoint {
                            PlaceIconView(icon: item.customIcon, fallbackColor: .gray)
                        } else {
                            PlaceIconView(icon: PreferencesManager.shared.icon(for: item.trackType), fallbackColor: PreferencesManager.shared.color(for: item.trackType))
                        }
                    }
                    .frame(width: 35, alignment: .center)
                }

                VStack(alignment: .leading) {
                    if item.type == .waypoint {
                        HStack(alignment: .center) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.name ?? "Unknown Place")
                                if item.isUnknownPlace, matchUnknownPlacesMode == .ask, let wp = item.points.first {
                                    let wpKey = wp.time?.description ?? ""
                                    let rejectedForWp = rejectedPlaceIds[wpKey] ?? []
                                    let allMatchingPlaces: [Place] = {
                                        if let lat = wp.latitude, let lon = wp.longitude {
                                            return PlaceManager.shared.findPlacesAtCoordinates(for: CLLocationCoordinate2D(latitude: lat, longitude: lon))
                                        }
                                        return []
                                    }()
                                    let remainingPlaces = allMatchingPlaces.filter { !rejectedForWp.contains($0.placeId) }

                                    if let matchingPlace = remainingPlaces.first {
                                        HStack(spacing: 8) {
                                            Button(action: {
                                                let updated = GPXUtils.updateWaypointMetadataFromPlace(updatedWaypoint: GPXUtils.deepCopyPoint(wp), place: matchingPlace)
                                                GPXManager.shared.updateWaypoint(originalWaypoint: wp, updatedWaypoint: updated, forDate: date)
                                                onRefreshDay()
                                            }) {
                                                HStack(spacing: 4) {
                                                    Image(systemName: "arrow.up.circle.fill")
                                                        .font(.caption)
                                                    Text(matchingPlace.name)
                                                        .font(.caption.bold())
                                                }
                                                .foregroundColor(.blue)
                                                .padding(.vertical, 3)
                                                .padding(.horizontal, 8)
                                                .background(Color.blue.opacity(0.12))
                                                .cornerRadius(8)
                                            }
                                            .buttonStyle(BorderlessButtonStyle())

                                            Button(action: {
                                                if remainingPlaces.count == 1 {
                                                    let updated = GPXUtils.deepCopyPoint(wp)
                                                    GPXUtils.updateExtension(for: updated, with: ["PlaceId": "-1"])
                                                    GPXManager.shared.updateWaypoint(originalWaypoint: wp, updatedWaypoint: updated, forDate: date)
                                                    onRefreshDay()
                                                } else {
                                                    rejectedPlaceIds[wpKey, default: []].insert(matchingPlace.placeId)
                                                }
                                            }) {
                                                Image(systemName: "xmark")
                                                    .font(.caption.bold())
                                                    .foregroundColor(.gray)
                                                    .padding(6)
                                                    .background(Color.gray.opacity(0.15))
                                                    .clipShape(Circle())
                                            }
                                            .buttonStyle(BorderlessButtonStyle())
                                        }
                                    }
                                }
                                Group {
                                    if item.meters > 0 || item.steps > 0 || item.averageSpeed > 0 {
                                        HStack {
                                            if item.meters > 0 {
                                                if item.meters < 1000 {
                                                    Text("\(item.meters) m").font(.footnote)
                                                } else {
                                                    Text("\(item.meters/1000) km").font(.footnote)
                                                }
                                            }
                                            if item.steps > 0 {
                                                Text("\(item.steps) steps").font(.footnote)
                                            }
                                            if item.averageSpeed > 0 {
                                                Text("\(String(format: "%.1f", item.averageSpeed)) km/h").font(.footnote)
                                            }
                                        }
                                    } else {
                                        Color.clear.frame(height: 0)
                                    }
                                }
                            }
                        }
                    } else {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(item.trackType?.capitalized ?? "Movement")
                                if item.meters > 0 || item.steps > 0 || item.averageSpeed > 0 {
                                    HStack {
                                        if item.meters > 0 {
                                            if item.meters < 1000 {
                                                Text("\(item.meters) m").font(.footnote)
                                            } else {
                                                Text("\(item.meters/1000) km").font(.footnote)
                                            }
                                        }
                                        if item.steps > 0 {
                                            Text("\(item.steps) steps").font(.footnote)
                                        }
                                        if item.averageSpeed > 0 {
                                            Text("\(String(format: "%.1f", item.averageSpeed)) km/h").font(.footnote)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if timelineShowNumberOfPoints {
                        if item.numberOfPoints == 1 {
                            Text("\(item.numberOfPoints) point").font(.footnote)
                        } else if item.numberOfPoints > 1 {
                            Text("\(item.numberOfPoints) points").font(.footnote)
                        }
                    }
                }

                Spacer()

                if let overlapSummary {
                    overlapWarningButton(
                        popoverKey: "item-\(item.id.uuidString)",
                        headline: overlapSummary.headline,
                        details: overlapSummary.details,
                        splitFixes: overlapSummary.splitTrackFixes
                    )
                }

                if isSelectedDay && timelinePictureDisplayMode == .small,
                   let photoInterval,
                   let photoKey {
                    TimelinePhotoAttachmentView(
                        photoStore: photoStore,
                        cacheKey: photoKey,
                        interval: photoInterval,
                        displayMode: .small,
                        onOpenPhoto: { photo in
                            onOpenPhotoViewer(photosForViewer(photo, cacheKey: photoKey), photo.id)
                        }
                    )
                }

                if showEdit {
                    if item.type == .waypoint, !item.isUnknownPlace, updatePlaceInformationMode == .ask, let wp = item.points.first, let matchingPlace = GPXUtils.getMatchingPlace(for: wp), GPXUtils.isWaypointPlaceInfoOutdated(wp, matchingPlace: matchingPlace) {
                        Button(action: {
                            let updated = GPXUtils.updateWaypointMetadataFromPlace(updatedWaypoint: GPXUtils.deepCopyPoint(wp), place: matchingPlace)
                            GPXManager.shared.updateWaypoint(originalWaypoint: wp, updatedWaypoint: updated, forDate: date)
                            onRefreshDay()
                        }) {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.title3)
                                .foregroundColor(.blue)
                        }
                        .buttonStyle(BorderlessButtonStyle())
                    }
                    editButton(for: item)
                }
            }

            if isSelectedDay && (timelinePictureDisplayMode == .medium || timelinePictureDisplayMode == .large),
               let photoInterval,
               let photoKey {
                TimelinePhotoAttachmentView(
                    photoStore: photoStore,
                    cacheKey: photoKey,
                    interval: photoInterval,
                    displayMode: timelinePictureDisplayMode,
                    onOpenPhoto: { photo in
                        onOpenPhotoViewer(photosForViewer(photo, cacheKey: photoKey), photo.id)
                    }
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .task(id: isSelectedDay ? photoTaskID(for: photoKey) : "") {
            if isSelectedDay,
               scenePhase == .active,
               let photoKey = photoKey,
               let photoInterval = photoInterval,
               timelinePictureDisplayMode != .none {
                await photoStore.loadPhotos(for: photoKey, interval: photoInterval)
            }
        }
    }

    @ViewBuilder
    private func editButton(for item: TimelineObject) -> some View {
        if item.type == .waypoint && (item.id == selectedTimelineObjectID || item.isUnknownPlace) {
            Button(action: {
                onSelectItem(item)
                onEditObject(item)
            }) {
                Image(systemName: "square.and.pencil")
                    .foregroundColor(item.id == selectedTimelineObjectID ? .black : .blue)
            }
            .buttonStyle(BorderlessButtonStyle())
            .contentShape(Rectangle())
        } else if item.type == .track && item.id == selectedTimelineObjectID {
            Button(action: {
                onEditObject(item)
            }) {
                Image(systemName: "square.and.pencil")
                    .foregroundColor(.black)
            }
            .buttonStyle(BorderlessButtonStyle())
            .contentShape(Rectangle())
        }
    }

    // MARK: - Group Header Row

    @ViewBuilder
    private func groupHeaderRow(
        groupKey: String,
        source: TimelineGroupSource,
        items: [TimelineObject],
        isExpanded: Bool,
        overlapsByItemID: [UUID: TimelineOverlapSummary]
    ) -> some View {
        let groupOverlapDetails: [TimelineOverlapDetail] = {
            var seen = Set<String>()
            var collected: [TimelineOverlapDetail] = []
            for child in items {
                if let summary = overlapsByItemID[child.id] {
                    for detail in summary.details where seen.insert(detail.id).inserted {
                        collected.append(detail)
                    }
                }
            }
            return collected
        }()
        let groupSplitFixes: [SplitTrackAtVisitsFix] = {
            var seen = Set<String>()
            var collected: [SplitTrackAtVisitsFix] = []
            for child in items {
                if let summary = overlapsByItemID[child.id] {
                    for fix in summary.splitTrackFixes where seen.insert(fix.id).inserted {
                        collected.append(fix)
                    }
                }
            }
            return collected.sorted { $0.trackStartTimestamp < $1.trackStartTimestamp }
        }()
        let totalMeters = items.reduce(0) { $0 + $1.meters }
        let totalSteps = items.reduce(0) { $0 + $1.steps }
        let titleText: String = {
            if case .saved(_, let name, _) = source, let name, !name.isEmpty {
                return name
            }
            return TimelineGroupBuilder.summaryDescription(for: items)
        }()
        let customGroupIcon: String? = {
            if case .saved(_, _, let icon) = source, let icon, !icon.isEmpty {
                return icon
            }
            return nil
        }()

        HStack {
            VStack(alignment: .trailing) {
                if let startDate = items.first?.startDate {
                    Text("\(formatDateToHoursMinutes(startDate, timeZone: displayTimeZone(for: items.first!)))")
                        .bold()
                }
                if let start = items.first?.startDate, let end = items.last?.endDate {
                    Text(calculateDuration(from: start, to: end))
                }
            }
            .frame(minWidth: 80, alignment: .trailing)

            HStack {
                if let customGroupIcon {
                    PlaceIconView(icon: customGroupIcon, fallbackColor: .indigo)
                } else {
                    Image(systemName: source.isSaved ? "rectangle.stack.fill" : "rectangle.stack")
                        .foregroundColor(source.isSaved ? .indigo : .secondary)
                }
            }
            .frame(width: 35, alignment: .center)

            VStack(alignment: .leading, spacing: 2) {
                Text(titleText)
                    .fontWeight(source.isSaved ? .semibold : .regular)

                if totalMeters > 0 || totalSteps > 0 {
                    HStack(spacing: 8) {
                        if totalMeters > 0 {
                            if totalMeters < 1000 {
                                Text("\(totalMeters) m").font(.footnote)
                            } else {
                                Text(String(format: "%.1f km", Double(totalMeters) / 1000.0)).font(.footnote)
                            }
                        }
                        if totalSteps > 0 {
                            Text("\(totalSteps) steps").font(.footnote)
                        }
                    }
                    .foregroundColor(.secondary)
                }

                Text("\(items.count) items")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }

            Spacer(minLength: 4)

            if !groupOverlapDetails.isEmpty && !isExpanded {
                overlapWarningButton(
                    popoverKey: "group-\(groupKey)",
                    headline: "Group Contains Overlapping Items",
                    details: groupOverlapDetails,
                    splitFixes: groupSplitFixes
                )
            }

            Button(action: {
                withAnimation {
                    if expandedGroupKeys.contains(groupKey) {
                        expandedGroupKeys.remove(groupKey)
                    } else {
                        expandedGroupKeys.insert(groupKey)
                    }
                }
            }) {
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .foregroundColor(.blue)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
            }
            .buttonStyle(BorderlessButtonStyle())
        }
    }

    // MARK: - Highlight Scroll Helper

    private func scrollToHighlightedItem(_ targetID: UUID, with proxy: ScrollViewProxy, animated: Bool) {
        // If target is inside a collapsed group, expand that group so the item itself is visible & centered.
        var expandedNow = false
        for item in displayItems {
            if case .groupHeader(let stableKey, _, _, let members, let isExpanded) = item,
               !isExpanded,
               members.contains(where: { $0.id == targetID }) {
                expandedGroupKeys.insert(stableKey)
                expandedNow = true
            }
        }

        func performScroll() {
            let currentDisplayItems = displayItems
            guard let matched = currentDisplayItems.first(where: { item in
                switch item {
                case .single(let obj):
                    return obj.id == targetID
                case .groupChild(let obj):
                    return obj.id == targetID
                case .groupHeader(_, _, _, let members, let isExpanded):
                    return !isExpanded && members.contains(where: { $0.id == targetID })
                }
            }) else { return }

            if animated {
                withAnimation(.easeInOut(duration: 0.25)) {
                    proxy.scrollTo(matched.id, anchor: .center)
                }
            } else {
                proxy.scrollTo(matched.id, anchor: .center)
            }
        }

        DispatchQueue.main.async {
            performScroll()
        }
        // Re-apply after initial sheet/List layout (or group expansion) settles so deep items always scroll into view.
        DispatchQueue.main.asyncAfter(deadline: .now() + (expandedNow ? 0.18 : 0.12)) {
            performScroll()
        }
    }

    // MARK: - Overlap Warning & Midnight Place Proposal Views

    private func overlapWarningButton(
        popoverKey: String,
        headline: String,
        details: [TimelineOverlapDetail],
        splitFixes: [SplitTrackAtVisitsFix]
    ) -> some View {
        let isPresented = Binding<Bool>(
            get: { activeOverlapPopoverKey == popoverKey },
            set: { newValue in
                if newValue {
                    activeOverlapPopoverKey = popoverKey
                } else if activeOverlapPopoverKey == popoverKey {
                    activeOverlapPopoverKey = nil
                }
            }
        )

        return Button(action: {
            activeOverlapPopoverKey = popoverKey
        }) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.title3)
                .foregroundColor(.red)
                .padding(.horizontal, 2)
                .contentShape(Rectangle())
        }
        .buttonStyle(BorderlessButtonStyle())
        .accessibilityLabel("Temporal overlap warning")
        .popover(isPresented: isPresented, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.red)
                    Text(headline)
                        .font(.headline)
                }

                Divider()

                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(details) { detail in
                            HStack(alignment: .top, spacing: 8) {
                                Text("•")
                                    .foregroundColor(.red)
                                    .bold()
                                Text(detail.reason)
                                    .font(.subheadline)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 6)
                            .padding(.horizontal, 10)
                            .background(Color(.secondarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .padding(.vertical, 2)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: details.count > 3 ? 250 : nil)

                if !splitFixes.isEmpty {
                    VStack(spacing: 8) {
                        ForEach(splitFixes) { fix in
                            Button(action: {
                                guard !isSplittingOverlapTrack else { return }
                                isSplittingOverlapTrack = true
                                let targetDate = date
                                Task {
                                    let ok = await DataCleanupService.shared.splitTrackAtVisits(
                                        trackStartTimestamp: fix.trackStartTimestamp,
                                        forDate: targetDate
                                    )
                                    await MainActor.run {
                                        isSplittingOverlapTrack = false
                                        activeOverlapPopoverKey = nil
                                        if ok {
                                            onRefreshDay()
                                            NotificationCenter.default.post(name: .gpxDataDidChange, object: nil)
                                        }
                                    }
                                }
                            }) {
                                HStack(spacing: 6) {
                                    if isSplittingOverlapTrack {
                                        ProgressView()
                                            .controlSize(.small)
                                            .tint(.white)
                                    } else {
                                        Image(systemName: "scissors")
                                    }
                                    Text("Split \(fix.trackLabel) at \(fix.visitCount) Visit\(fix.visitCount == 1 ? "" : "s")")
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.85)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .padding(.horizontal, 12)
                                .background(Color.accentColor)
                                .foregroundColor(.white)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                            .disabled(isSplittingOverlapTrack)
                        }
                    }
                }

                Text(splitFixes.isEmpty
                     ? "You can resolve overlaps by editing item timestamps, splitting, or merging items."
                     : "Splits the track cleanly at each visit without losing GPS points (a local backup is saved first).")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 20)
            .frame(minWidth: 280, idealWidth: 315, maxWidth: 330, alignment: .leading)
            .presentationCompactAdaptation(.popover)
        }
    }

    private func midnightProposalCard(for proposal: MidnightPlaceProposal) -> some View {
        let firstTimeText = formatDateToHoursMinutes(proposal.firstItemStartDate, timeZone: proposal.timeZone)

        return HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(Color.indigo.opacity(0.14))
                    .frame(width: 34, height: 34)
                if let icon = proposal.suggestedIcon, !icon.isEmpty {
                    PlaceIconView(icon: icon, fallbackColor: .indigo)
                } else {
                    Image(systemName: "moon.stars.fill")
                        .font(.subheadline)
                        .foregroundColor(.indigo)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("Missing midnight place")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.primary)

                if proposal.hasPreviousDayPlace {
                    let placeLabel = proposal.suggestedPlaceName ?? "previous day's last visit"
                    Text("Day starts at \(firstTimeText). Add \"\(placeLabel)\" at 00:00?")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Day starts at \(firstTimeText). Add a midnight visit at 00:00?")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 4)

            if proposal.hasPreviousDayPlace {
                Button(action: {
                    guard !isAddingMidnightPlace else { return }
                    isAddingMidnightPlace = true
                    GPXManager.shared.addWaypoint(proposal.suggestedWaypoint, forDate: date) { _ in
                        isAddingMidnightPlace = false
                        midnightProposal = nil
                        onRefreshDay()
                    }
                }) {
                    Text("Add")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.indigo)
                        .foregroundColor(.white)
                        .clipShape(Capsule())
                }
                .buttonStyle(BorderlessButtonStyle())
                .disabled(isAddingMidnightPlace)

                Button(action: {
                    onEditMidnightProposal?(proposal, date)
                }) {
                    Text("Edit")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(Color(.tertiarySystemFill))
                        .foregroundColor(.primary)
                        .clipShape(Capsule())
                }
                .buttonStyle(BorderlessButtonStyle())
            } else {
                Button(action: {
                    onEditMidnightProposal?(proposal, date)
                }) {
                    Text("Add…")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.indigo)
                        .foregroundColor(.white)
                        .clipShape(Capsule())
                }
                .buttonStyle(BorderlessButtonStyle())
            }

            Button(action: {
                withAnimation {
                    dismissedMidnightDays.insert(dayKey)
                    midnightProposal = nil
                }
            }) {
                Image(systemName: "xmark")
                    .font(.caption2.bold())
                    .foregroundColor(.secondary)
                    .padding(6)
                    .background(Color(.tertiarySystemFill))
                    .clipShape(Circle())
            }
            .buttonStyle(BorderlessButtonStyle())
            .accessibilityLabel("Dismiss midnight place proposal")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.indigo.opacity(0.08))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.indigo.opacity(0.2), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func evaluateMidnightProposal() {
        guard proposeAddMidnightPlace,
              isSelectedDay,
              !timelineObjects.isEmpty,
              !dismissedMidnightDays.contains(dayKey) else {
            midnightProposal = nil
            return
        }

        let currentObjects = timelineObjects
        let targetDate = date
        let targetKey = dayKey

        guard let prevDay = Calendar.autoupdatingCurrent.date(byAdding: .day, value: -1, to: targetDate) else {
            midnightProposal = MidnightPlaceProposalHelper.buildProposal(
                for: targetDate,
                timelineObjects: currentObjects,
                previousDayWaypoints: [],
                places: PlaceManager.shared.getAllPlaces()
            )
            return
        }

        GPXManager.shared.loadFileOffMain(forDate: prevDay) { prevWaypoints, _ in
            let proposal = MidnightPlaceProposalHelper.buildProposal(
                for: targetDate,
                timelineObjects: currentObjects,
                previousDayWaypoints: prevWaypoints,
                places: PlaceManager.shared.getAllPlaces()
            )
            DispatchQueue.main.async {
                guard self.dayKey == targetKey else { return }
                self.midnightProposal = proposal
            }
        }
    }

    // MARK: - Helpers

    private func makePhotoIntervalsByObjectID() -> [UUID: DateInterval] {
        let sortedObjects = timelineObjects.sorted {
            ($0.startDate ?? Date.distantPast) < ($1.startDate ?? Date.distantPast)
        }

        var intervalsByID: [UUID: DateInterval] = [:]
        intervalsByID.reserveCapacity(sortedObjects.count)

        for (index, item) in sortedObjects.enumerated() {
            guard let startDate = item.startDate else { continue }
            let nextStartDate = sortedObjects
                .dropFirst(index + 1)
                .compactMap(\.startDate)
                .first { $0 > startDate }
            let endDate = nextStartDate ?? item.endDate ?? endOfDay()
            guard endDate > startDate else { continue }

            intervalsByID[item.id] = DateInterval(start: startDate, end: endDate)
        }

        return intervalsByID
    }

    private func photoCacheKey(for item: TimelineObject, interval: DateInterval) -> String {
        let startTime = Int(interval.start.timeIntervalSince1970)
        let endTime = Int(interval.end.timeIntervalSince1970)
        return "\(item.id.uuidString)-\(startTime)-\(endTime)"
    }

    private func photosForViewer(_ selectedPhoto: TimelinePhoto, cacheKey: String) -> [TimelinePhoto] {
        let photos = photoStore.photos(for: cacheKey)
        return photos.isEmpty ? [selectedPhoto] : photos
    }

    private func photoTaskID(for photoKey: String?) -> String {
        "\(photoKey ?? "nil")-\(timelinePictureDisplayModeRaw)-\(scenePhaseDescription(scenePhase))"
    }

    private func scenePhaseDescription(_ phase: ScenePhase) -> String {
        switch phase {
        case .active:
            return "active"
        case .inactive:
            return "inactive"
        case .background:
            return "background"
        @unknown default:
            return "unknown"
        }
    }

    private func endOfDay() -> Date {
        var components = Calendar.current.dateComponents([.year, .month, .day], from: date)
        components.hour = 23
        components.minute = 59
        components.second = 59
        return Calendar.current.date(from: components) ?? date
    }

    // MARK: - Edit Mode Helpers

    @ViewBuilder
    private func editModeSelectionCircle(for item: TimelineObject) -> some View {
        let isSelected = selectedEditItems.contains(item.id)
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
            .font(.title3)
            .foregroundColor(isSelected ? .blue : .gray)
            .padding(.trailing, 8)
    }

    @ViewBuilder
    private func editModeGroupSelectionCircle(for items: [TimelineObject]) -> some View {
        let allSelected = items.allSatisfy { selectedEditItems.contains($0.id) }
        let someSelected = !allSelected && items.contains(where: { selectedEditItems.contains($0.id) })
        Image(systemName: allSelected ? "checkmark.circle.fill" : (someSelected ? "minus.circle.fill" : "circle"))
            .font(.title3)
            .foregroundColor(allSelected ? .blue : (someSelected ? .blue.opacity(0.5) : .gray))
            .padding(.trailing, 8)
    }

    private func toggleEditSelection(for item: TimelineObject) {
        if selectedEditItems.contains(item.id) {
            selectedEditItems.remove(item.id)
        } else {
            selectedEditItems.insert(item.id)
        }
    }
}

#if DEBUG
#Preview {
    TimelineView(
        timelineObjects: .constant([TimelineObject.previewWaypoint, TimelineObject.previewTrack]),
        selectedTimelineObjectID: .constant(nil),
        scrollPositions: .constant([:]),
        minDate: Date(),
        maxDate: Date(),
        groupingMinutes: 5,
        onRefresh: {},
        onSelectItem: { _ in },
        onSelectGroup: { _ in },
        selectedDate: .constant(Date()),
        onEditVisit: { _, _, _ in },
        onRecenter: {},
        isEditMode: false,
        selectedEditItems: .constant([])
    )
}

extension TimelinePhotoStore {
    func setPreviewPhotos(_ photos: [TimelinePhoto], for key: String) {
        self.photosByKey[key] = photos
    }
    
    func setPreviewThumbnail(_ image: UIImage, for photo: TimelinePhoto, displaySize: CGSize, contentMode: PHImageContentMode) {
        let key = imageCacheKey(for: photo, displaySize: displaySize, contentMode: contentMode)
        thumbnailCache.setObject(image, forKey: key as NSString)
    }
    
    func setPreviewFullImage(_ image: UIImage, for photo: TimelinePhoto) {
        fullImageCache.setObject(image, forKey: photo.id as NSString)
        previewCache.setObject(image, forKey: photo.id as NSString)
    }

    static var preview: TimelinePhotoStore {
        let store = TimelinePhotoStore()
        let dummyPhoto = TimelinePhoto(id: "dummy", pixelWidth: 100, pixelHeight: 100)
        store.setPreviewPhotos([dummyPhoto], for: "dummy_key")
        
        let rect = CGRect(origin: .zero, size: CGSize(width: 200, height: 200))
        UIGraphicsBeginImageContext(rect.size)
        let context = UIGraphicsGetCurrentContext()
        context?.setFillColor(UIColor.systemTeal.cgColor)
        context?.fill(rect)
        let image = UIGraphicsGetImageFromCurrentImageContext()
        UIGraphicsEndImageContext()
        
        if let image {
            store.setPreviewThumbnail(image, for: dummyPhoto, displaySize: CGSize(width: 44, height: 44), contentMode: .aspectFill)
            store.setPreviewThumbnail(image, for: dummyPhoto, displaySize: CGSize(width: 56, height: 56), contentMode: .aspectFill)
            store.setPreviewThumbnail(image, for: dummyPhoto, displaySize: CGSize(width: 62, height: 62), contentMode: .aspectFill)
            store.setPreviewThumbnail(image, for: dummyPhoto, displaySize: CGSize(width: 150, height: 100), contentMode: .aspectFit)
            store.setPreviewFullImage(image, for: dummyPhoto)
        }
        return store
    }
}
#endif

// MARK: - TimelinePageView (Native UIPageViewController Paging)

struct TimelinePageView: UIViewControllerRepresentable {
    @Binding var selectedDate: Date
    let minDate: Date
    let maxDate: Date
    let isEditMode: Bool
    let dayViewBuilder: (Date, Bool) -> AnyView

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let pvc = UIPageViewController(
            transitionStyle: .scroll,
            navigationOrientation: .horizontal,
            options: [UIPageViewController.OptionsKey.interPageSpacing: 0]
        )
        pvc.dataSource = isEditMode ? nil : context.coordinator
        pvc.delegate = context.coordinator

        let initialDate = Calendar.current.startOfDay(for: selectedDate)
        let initialVC = context.coordinator.hostingController(for: initialDate, isSelected: true)
        pvc.setViewControllers([initialVC], direction: .forward, animated: false)
        context.coordinator.currentDate = initialDate
        context.coordinator.updateGestures(in: pvc, isEditMode: isEditMode)

        return pvc
    }

    func updateUIViewController(_ pvc: UIPageViewController, context: Context) {
        context.coordinator.parent = self
        context.coordinator.updateGestures(in: pvc, isEditMode: isEditMode)

        let normalizedNew = Calendar.current.startOfDay(for: selectedDate)
        if context.coordinator.currentDate != normalizedNew {
            let direction: UIPageViewController.NavigationDirection = normalizedNew > context.coordinator.currentDate ? .forward : .reverse
            context.coordinator.currentDate = normalizedNew
            let newVC = context.coordinator.hostingController(for: normalizedNew, isSelected: true)
            pvc.setViewControllers([newVC], direction: direction, animated: true)
        } else {
            if let currentVC = pvc.viewControllers?.first as? DayHostingController {
                currentVC.rootView = dayViewBuilder(normalizedNew, true)
            }
        }
    }

    class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
        var parent: TimelinePageView
        var currentDate: Date = Date()
        private var lastIsEditMode: Bool? = nil

        init(_ parent: TimelinePageView) {
            self.parent = parent
            self.currentDate = Calendar.current.startOfDay(for: parent.selectedDate)
        }

        func updateGestures(in pvc: UIPageViewController, isEditMode: Bool) {
            guard lastIsEditMode != isEditMode else { return }
            lastIsEditMode = isEditMode
            pvc.dataSource = isEditMode ? nil : self
            for recognizer in pvc.gestureRecognizers {
                recognizer.isEnabled = !isEditMode
            }
        }

        func hostingController(for date: Date, isSelected: Bool) -> DayHostingController {
            let normalized = Calendar.current.startOfDay(for: date)
            let view = parent.dayViewBuilder(normalized, isSelected)
            return DayHostingController(rootView: view, date: normalized)
        }

        func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController) -> UIViewController? {
            guard let dayVC = viewController as? DayHostingController else { return nil }
            let cal = Calendar.current
            guard let prevDate = cal.date(byAdding: .day, value: -1, to: dayVC.date) else { return nil }
            let normalizedPrev = cal.startOfDay(for: prevDate)
            let normalizedMin = cal.startOfDay(for: parent.minDate)
            guard normalizedPrev >= normalizedMin else { return nil }

            return hostingController(for: normalizedPrev, isSelected: false)
        }

        func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController) -> UIViewController? {
            guard let dayVC = viewController as? DayHostingController else { return nil }
            let cal = Calendar.current
            guard let nextDate = cal.date(byAdding: .day, value: 1, to: dayVC.date) else { return nil }
            let normalizedNext = cal.startOfDay(for: nextDate)
            let normalizedMax = cal.startOfDay(for: parent.maxDate)
            guard normalizedNext <= normalizedMax else { return nil }

            return hostingController(for: normalizedNext, isSelected: false)
        }

        func pageViewController(_ pageViewController: UIPageViewController, didFinishAnimating finished: Bool, previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
            if completed, let visibleVC = pageViewController.viewControllers?.first as? DayHostingController {
                let newDate = visibleVC.date
                currentDate = newDate
                if Calendar.current.startOfDay(for: parent.selectedDate) != newDate {
                    DispatchQueue.main.async {
                        self.parent.selectedDate = newDate
                    }
                }
            }
        }
    }
}

class DayHostingController: UIHostingController<AnyView> {
    var date: Date

    init(rootView: AnyView, date: Date) {
        self.date = date
        super.init(rootView: rootView)
        self.view.backgroundColor = .systemBackground
    }

    @MainActor required dynamic init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}


