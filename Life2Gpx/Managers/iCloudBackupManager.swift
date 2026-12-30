import Foundation
import UIKit

final class iCloudBackupManager: ObservableObject, @unchecked Sendable {
    static let shared = iCloudBackupManager()
    
    @Published var isBackupRunning: Bool = false
    @Published var backupStatusMessage: String = ""
    
    private let fileManager = FileManager.default
    private let containerIdentifier: String? = "iCloud.com.DeltaCygniLabs.Life2Gpx" // Uses specific container
    private let runStateLock = NSLock()
    private var isBackupInProgress = false
    
    private var currentTotalFiles: Int = 0
    private var currentProcessedFiles: Int = 0
    private var currentFolderName: String = ""
    private var totalSyncedFiles: Int = 0
    private var totalSkippedFiles: Int = 0
    private var totalFailedFiles: Int = 0
    
    private init() {}
    
    private func tryBeginBackup() -> Bool {
        runStateLock.withLock {
            if isBackupInProgress {
                return false
            }
            isBackupInProgress = true
            return true
        }
    }

    private func endBackup() {
        runStateLock.withLock {
            isBackupInProgress = false
        }
    }

    private func isCurrentlyRunning() -> Bool {
        runStateLock.withLock { isBackupInProgress }
    }

    func checkAndRunBackupIfNeeded() {
        guard isBackupDue(), !isCurrentlyRunning() else { return }
        
        Task.detached(priority: .utility) {
            _ = await self.runBackup()
        }
    }
    
    /// The local documents directory.
    private var localDocumentsURL: URL? {
        fileManager.urls(for: .documentDirectory, in: .userDomainMask).first
    }
    
    /// The root iCloud Documents directory for the app.
    private var iCloudDocumentsURL: URL? {
        guard let containerURL = fileManager.url(forUbiquityContainerIdentifier: containerIdentifier) else {
            LogManager.shared.logData(context: "iCloudBackup", content: "Failed to get iCloud container URL. Ensure iCloud Documents capability is enabled and signed in.", verbosity: 1)
            return nil
        }
        return containerURL.appendingPathComponent("Documents")
    }
    
    /// The specific iCloud backup folder for this device.
    private func iCloudBackupFolderURL(deviceID: String) -> URL? {
        guard let iCloudDocs = iCloudDocumentsURL else { return nil }
        return iCloudDocs.appendingPathComponent(deviceID)
    }
    
    /// Checks if a backup is due based on user settings.
    func isBackupDue() -> Bool {
        guard SettingsManager.shared.iCloudBackupEnabled else { return false }
        
        let lastBackupDate = SettingsManager.shared.lastICloudBackupDate ?? Date.distantPast
        let now = Date()
        
        if SettingsManager.shared.iCloudBackupMode == "daily" {
            let calendar = Calendar.autoupdatingCurrent
            let targetTime = SettingsManager.shared.iCloudBackupDailyTime
            
            var targetComponents = calendar.dateComponents([.year, .month, .day], from: now)
            let timeComponents = calendar.dateComponents([.hour, .minute], from: targetTime)
            targetComponents.hour = timeComponents.hour
            targetComponents.minute = timeComponents.minute
            
            guard let todaysTarget = calendar.date(from: targetComponents) else { return false }
            
            if now >= todaysTarget && lastBackupDate < todaysTarget {
                return true
            }
            
            if now < todaysTarget {
                guard let yesterdaysTarget = calendar.date(byAdding: .day, value: -1, to: todaysTarget) else { return false }
                if lastBackupDate < yesterdaysTarget {
                    return true
                }
            }
            
            return false
        } else {
            let intervalValue = SettingsManager.shared.iCloudBackupIntervalValue
            let intervalUnit = SettingsManager.shared.iCloudBackupIntervalUnit
            
            var seconds: TimeInterval = 0
            switch intervalUnit {
            case "seconds": seconds = TimeInterval(intervalValue)
            case "minutes": seconds = TimeInterval(intervalValue * 60)
            case "hours": seconds = TimeInterval(intervalValue * 3600)
            case "days": seconds = TimeInterval(intervalValue * 86400)
            default: seconds = TimeInterval(intervalValue * 86400)
            }
            
            return now.timeIntervalSince(lastBackupDate) >= seconds
        }
    }
    
    private func countFiles(at url: URL) -> Int {
        var count = 0
        if let enumerator = fileManager.enumerator(at: url, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
            for case let fileURL as URL in enumerator {
                var isDir: ObjCBool = false
                if fileManager.fileExists(atPath: fileURL.path, isDirectory: &isDir), !isDir.boolValue {
                    count += 1
                }
            }
        }
        return count
    }
    
    /// Runs the backup process. Returns true if the backup completed without errors or cancellation.
    @discardableResult
    func runBackup() async -> Bool {
        guard tryBeginBackup() else {
            LogManager.shared.logData(context: "iCloudBackup", content: "Backup already in progress; skipping duplicate invocation.", verbosity: 3)
            return false
        }

        defer {
            endBackup()
        }

        await MainActor.run {
            self.isBackupRunning = true
            self.backupStatusMessage = "Starting iCloud backup..."
        }
        
        LogManager.shared.logData(context: "iCloudBackup", content: "Starting iCloud backup...", verbosity: 3)
        
        guard let localDocs = localDocumentsURL else {
            LogManager.shared.logData(context: "iCloudBackup", content: "Could not find local documents directory.", verbosity: 1)
            await MainActor.run {
                self.backupStatusMessage = "Failed: Could not find local directory."
                self.isBackupRunning = false
            }
            return false
        }

        let deviceID = await MainActor.run {
            UIDevice.current.identifierForVendor?.uuidString ?? "UnknownDevice"
        }
        
        guard let iCloudBackupFolder = iCloudBackupFolderURL(deviceID: deviceID) else {
            LogManager.shared.logData(context: "iCloudBackup", content: "Could not find iCloud backup directory. Is iCloud configured?", verbosity: 1)
            await MainActor.run {
                self.backupStatusMessage = "Failed: iCloud not configured."
                self.isBackupRunning = false
            }
            return false
        }
        
        do {
            try fileManager.createDirectory(at: iCloudBackupFolder, withIntermediateDirectories: true, attributes: nil)
        } catch {
            LogManager.shared.logData(context: "iCloudBackup", content: "Failed to create iCloud backup directory: \(error)", verbosity: 1)
            await MainActor.run {
                self.backupStatusMessage = "Failed: \(error.localizedDescription)"
                self.isBackupRunning = false
            }
            return false
        }
        
        SettingsBackupManager.shared.syncSettingsSnapshotNow()

        let foldersToSync = ["Gpx", "Preferences", "Places", "Backups"]
        self.totalSyncedFiles = 0
        self.totalSkippedFiles = 0
        self.totalFailedFiles = 0
        
        for folderName in foldersToSync {
            if Task.isCancelled {
                break
            }
            let localFolder = localDocs.appendingPathComponent(folderName)
            let remoteFolder = iCloudBackupFolder.appendingPathComponent(folderName)
            
            if fileManager.fileExists(atPath: localFolder.path) {
                self.currentFolderName = folderName
                self.currentTotalFiles = countFiles(at: localFolder)
                self.currentProcessedFiles = 0
                let total = self.currentTotalFiles
                
                await MainActor.run {
                    self.backupStatusMessage = "Syncing \(folderName) (0/\(total))..."
                }
                
                do {
                    try await syncFolder(localURL: localFolder, remoteURL: remoteFolder)
                } catch is CancellationError {
                    LogManager.shared.logData(context: "iCloudBackup", content: "Backup cancelled while syncing \(folderName).", verbosity: 2)
                    break
                } catch {
                    self.totalFailedFiles += 1
                    LogManager.shared.logData(context: "iCloudBackup", content: "Failed to sync folder \(folderName): \(error)", verbosity: 1)
                }
            } else {
                LogManager.shared.logData(context: "iCloudBackup", content: "Local folder \(folderName) does not exist, skipping.", verbosity: 4)
            }
        }

        let cancelled = Task.isCancelled
        let synced = self.totalSyncedFiles
        let skipped = self.totalSkippedFiles
        let failed = self.totalFailedFiles
        let succeeded = !cancelled && failed == 0
        
        LogManager.shared.logData(
            context: "iCloudBackup",
            content: "iCloud backup \(cancelled ? "cancelled" : "finished"). \(synced) updated, \(skipped) unchanged, \(failed) failed.",
            verbosity: 3
        )
        
        await MainActor.run {
            if cancelled {
                self.backupStatusMessage = "Cancelled: \(synced) updated, \(failed) failed."
            } else {
                self.backupStatusMessage = "Finished: \(synced) updated, \(skipped) unchanged, \(failed) failed."
            }
            self.isBackupRunning = false
            if succeeded {
                SettingsManager.shared.lastICloudBackupDate = Date()
            }
        }
        return succeeded
    }
    
    /// Synchronizes a local folder to a remote iCloud folder (rsync style).
    private func syncFolder(localURL: URL, remoteURL: URL) async throws {
        try Task.checkCancellation()
        if !fileManager.fileExists(atPath: remoteURL.path) {
            try fileManager.createDirectory(at: remoteURL, withIntermediateDirectories: true, attributes: nil)
        }
        
        let localFiles = try fileManager.contentsOfDirectory(at: localURL, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey], options: .skipsHiddenFiles)
        
        for localFile in localFiles {
            try Task.checkCancellation()
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: localFile.path, isDirectory: &isDir) else { continue }
            
            let remoteFile = remoteURL.appendingPathComponent(localFile.lastPathComponent)
            
            if isDir.boolValue {
                try await syncFolder(localURL: localFile, remoteURL: remoteFile)
            } else {
                do {
                    let didUpload = try await syncFile(localURL: localFile, remoteURL: remoteFile)
                    if didUpload {
                        self.totalSyncedFiles += 1
                    } else {
                        self.totalSkippedFiles += 1
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    self.totalFailedFiles += 1
                    LogManager.shared.logData(context: "iCloudBackup", content: "Failed to sync file \(localFile.lastPathComponent): \(error)", verbosity: 1)
                }
            }
        }
    }
    
    /// Copies a single file if it's new or modified. Returns true if uploaded, false if unchanged.
    private func syncFile(localURL: URL, remoteURL: URL) async throws -> Bool {
        try Task.checkCancellation()
        defer {
            currentProcessedFiles += 1
            let fileName = localURL.lastPathComponent
            let folderName = self.currentFolderName
            let processed = self.currentProcessedFiles
            let total = self.currentTotalFiles
            
            DispatchQueue.main.async {
                self.backupStatusMessage = "Syncing \(folderName) (\(processed)/\(total))...\n\(fileName)"
            }
        }

        var shouldUpload = true
        if fileManager.fileExists(atPath: remoteURL.path) {
            let localAttrs = try fileManager.attributesOfItem(atPath: localURL.path)
            let remoteAttrs = try fileManager.attributesOfItem(atPath: remoteURL.path)
            
            let localModDate = localAttrs[.modificationDate] as? Date ?? Date.distantPast
            let remoteModDate = remoteAttrs[.modificationDate] as? Date ?? Date.distantPast
            
            let localSize = localAttrs[.size] as? NSNumber ?? NSNumber(value: 0)
            let remoteSize = remoteAttrs[.size] as? NSNumber ?? NSNumber(value: 0)
            
            shouldUpload = (localModDate > remoteModDate || localSize != remoteSize)
        }

        guard shouldUpload else { return false }

        // Stage a local temporary copy so replaceItemAt never deletes the remote file before a valid copy exists.
        let stagingURL = fileManager.temporaryDirectory.appendingPathComponent("life2gpx-icloud-\(UUID().uuidString)-\(localURL.lastPathComponent)")
        defer { try? fileManager.removeItem(at: stagingURL) }
        try fileManager.copyItem(at: localURL, to: stagingURL)

        var fileCoordinatorError: NSError?
        var innerError: Error?
        NSFileCoordinator().coordinate(writingItemAt: remoteURL, options: .forReplacing, error: &fileCoordinatorError) { newURL in
            do {
                if fileManager.fileExists(atPath: newURL.path) {
                    _ = try fileManager.replaceItemAt(newURL, withItemAt: stagingURL)
                } else {
                    try fileManager.copyItem(at: stagingURL, to: newURL)
                }
            } catch {
                innerError = error
                LogManager.shared.logData(context: "iCloudBackup", content: "Failed to write file to iCloud \(localURL.lastPathComponent): \(error.localizedDescription)", verbosity: 1)
            }
        }
        if let error = fileCoordinatorError ?? innerError {
            throw error
        }
        LogManager.shared.logData(context: "iCloudBackup", content: "Synced file: \(localURL.lastPathComponent)", verbosity: 5)
        return true
    }
}
