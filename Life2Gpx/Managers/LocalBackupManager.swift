import Foundation

class LocalBackupManager {
    static let shared = LocalBackupManager()
    private let fileManager = FileManager.default
    private let backupQueue = DispatchQueue(label: "com.DeltaCygniLabs.Life2Gpx.localbackup", qos: .utility)

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HH-mm-ss-SSS"
        return formatter
    }()
    
    private init() {}

    private func dayString(for date: Date) -> String {
        let formatter = Self.dayFormatter
        formatter.timeZone = Calendar.autoupdatingCurrent.timeZone
        return formatter.string(from: date)
    }

    private func dateFromDayString(_ value: String) -> Date? {
        let formatter = Self.dayFormatter
        formatter.timeZone = Calendar.autoupdatingCurrent.timeZone
        return formatter.date(from: value)
    }

    private func timestampString(for date: Date) -> String {
        let formatter = Self.timestampFormatter
        formatter.timeZone = Calendar.autoupdatingCurrent.timeZone
        return formatter.string(from: date)
    }
    
    /// Call this before applying edits to a file (GPX or Places).
    /// Runs synchronously on the serial backup queue so the snapshot is guaranteed to be captured before the caller overwrites the original file.
    /// Pass `force: true` for pre-recovery safety snapshots so recovery is always reversible even if automatic edit backups are off.
    func backupFileBeforeEdit(originalFileURL: URL, date: Date, backupType: String = "Gpx", force: Bool = false) {
        backupQueue.sync {
            _backupFileBeforeEditSync(originalFileURL: originalFileURL, date: date, backupType: backupType, force: force)
        }
    }

    private func _backupFileBeforeEditSync(originalFileURL: URL, date: Date, backupType: String, force: Bool) {
        guard force || SettingsManager.shared.localBackupSaveCopyOnEdits else { return }
        guard fileManager.fileExists(atPath: originalFileURL.path) else { return }
        
        let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dateString = dayString(for: date)
        
        let backupsDir = documentsURL.appendingPathComponent("Backups/\(backupType)/\(dateString)")
        let fileExt = originalFileURL.pathExtension.lowercased()
        
        do {
            if !fileManager.fileExists(atPath: backupsDir.path) {
                try fileManager.createDirectory(at: backupsDir, withIntermediateDirectories: true)
            }
            
            // Check if this is the first backup for this date
            let allBackupsForDate = getBackups(in: backupsDir, fileExtension: fileExt)
            let isFirstBackup = allBackupsForDate.isEmpty
            
            let now = Date()
            let timeString = timestampString(for: now)
            
            var backupFileName = "\(dateString)-\(timeString).\(fileExt)"
            if isFirstBackup && SettingsManager.shared.localBackupAlwaysRetainOriginal {
                backupFileName = "\(dateString)-original.\(fileExt)"
            }
            
            var backupURL = backupsDir.appendingPathComponent(backupFileName)
            var collisionCounter = 1
            while fileManager.fileExists(atPath: backupURL.path) {
                backupFileName = "\(dateString)-\(timeString)-\(collisionCounter).\(fileExt)"
                backupURL = backupsDir.appendingPathComponent(backupFileName)
                collisionCounter += 1
            }
            
            try fileManager.copyItem(at: originalFileURL, to: backupURL)
            // Update creation/modification timestamps to now so backups of old GPX dates aren't immediately expired by retentionDays.
            try? fileManager.setAttributes([.creationDate: now, .modificationDate: now], ofItemAtPath: backupURL.path)
            LogManager.shared.logData(context: "LocalBackupManager", content: "Created backup at \(backupType)/\(dateString)/\(backupFileName)", verbosity: 3)
            
            _enforceRetentionPoliciesSync(forDate: date, backupType: backupType, fileExtension: fileExt)
            
        } catch {
            LogManager.shared.logData(context: "LocalBackupManager", content: "Failed to create backup: \(error)", verbosity: 1)
        }
    }
    
    /// Enforce retention policies for a specific date and type
    func enforceRetentionPolicies(forDate date: Date, backupType: String = "Gpx", fileExtension: String = "gpx") {
        backupQueue.sync {
            _enforceRetentionPoliciesSync(forDate: date, backupType: backupType, fileExtension: fileExtension)
        }
    }

    private func _enforceRetentionPoliciesSync(forDate date: Date, backupType: String, fileExtension: String) {
        let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dateString = dayString(for: date)
        let backupsDir = documentsURL.appendingPathComponent("Backups/\(backupType)/\(dateString)")
        
        let retentionDays = SettingsManager.shared.localBackupRetentionDays
        let retentionVersions = SettingsManager.shared.localBackupRetentionVersions
        
        if retentionDays == -1 && retentionVersions == -1 {
            return
        }
        
        var allBackups = getBackups(in: backupsDir, fileExtension: fileExtension)
        if allBackups.isEmpty { return }
        
        let originalFileName = "original.\(fileExtension)"
        let newOriginalFileName = "\(dateString)-original.\(fileExtension)"
        
        if SettingsManager.shared.localBackupAlwaysRetainOriginal {
            if let index = allBackups.firstIndex(where: { $0.lastPathComponent == originalFileName || $0.lastPathComponent == newOriginalFileName }) {
                allBackups.remove(at: index)
            }
        }
        
        // Sort oldest -> newest chronologically (treat -original as earliest so newer versions aren't pruned before it).
        allBackups.sort { lhs, rhs in
            let lhsIsOriginal = lhs.lastPathComponent == originalFileName || lhs.lastPathComponent == newOriginalFileName
            let rhsIsOriginal = rhs.lastPathComponent == originalFileName || rhs.lastPathComponent == newOriginalFileName
            if lhsIsOriginal != rhsIsOriginal {
                return lhsIsOriginal
            }
            let lhsDate = backupCreationDate(for: lhs)
            let rhsDate = backupCreationDate(for: rhs)
            if lhsDate != rhsDate {
                return lhsDate < rhsDate
            }
            return lhs.lastPathComponent < rhs.lastPathComponent
        }
        
        if retentionDays != -1 {
            let cutoffDate = Calendar.autoupdatingCurrent.date(byAdding: .day, value: -retentionDays, to: Date()) ?? Date()
            
            var filesToDelete: [URL] = []
            for file in allBackups {
                if backupCreationDate(for: file) < cutoffDate {
                    filesToDelete.append(file)
                }
            }
            
            for file in filesToDelete {
                allBackups.removeAll { $0 == file }
                deleteFile(at: file)
            }
        }
        
        if retentionVersions != -1 {
            if allBackups.count > retentionVersions {
                let numberToDelete = allBackups.count - retentionVersions
                let filesToDelete = allBackups.prefix(numberToDelete)
                
                for file in filesToDelete {
                    deleteFile(at: file)
                }
            }
        }
        
        // Clean up directory if empty
        let remainingBackups = getBackups(in: backupsDir, fileExtension: fileExtension)
        if remainingBackups.isEmpty {
            do {
                try fileManager.removeItem(at: backupsDir)
            } catch {
                LogManager.shared.logData(context: "LocalBackupManager", content: "Failed to delete empty backup directory: \(error)", verbosity: 1)
            }
        }
    }
    
    /// Enforces retention policies globally across all backups.
    /// Useful to run periodically, e.g. on launch or at midnight.
    func enforceAllRetentionPolicies() {
        backupQueue.async { [weak self] in
            guard let self = self else { return }
            self._enforceAllRetentionPoliciesSync(forType: "Gpx", fileExtension: "gpx")
            self._enforceAllRetentionPoliciesSync(forType: "Places", fileExtension: "json")
            self._enforceAllRetentionPoliciesSync(forType: "Settings", fileExtension: "json")
        }
    }
    
    private func _enforceAllRetentionPoliciesSync(forType backupType: String, fileExtension: String) {
        let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        let backupsDir = documentsURL.appendingPathComponent("Backups/\(backupType)")
        
        guard let dateFolders = try? fileManager.contentsOfDirectory(at: backupsDir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else {
            return
        }
        
        for dateFolder in dateFolders {
            var isDir: ObjCBool = false
            fileManager.fileExists(atPath: dateFolder.path, isDirectory: &isDir)
            guard isDir.boolValue else { continue }
            
            if let date = dateFromDayString(dateFolder.lastPathComponent) {
                _enforceRetentionPoliciesSync(forDate: date, backupType: backupType, fileExtension: fileExtension)
            }
        }
    }

    private func backupCreationDate(for url: URL) -> Date {
        if let attrs = try? fileManager.attributesOfItem(atPath: url.path) {
            if let modDate = attrs[.modificationDate] as? Date {
                return modDate
            }
            if let createDate = attrs[.creationDate] as? Date {
                return createDate
            }
        }
        return Date.distantPast
    }
    
    private func getBackups(in directory: URL, fileExtension: String) -> [URL] {
        guard let files = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey], options: .skipsHiddenFiles) else {
            return []
        }
        
        return files.filter { $0.pathExtension.lowercased() == fileExtension.lowercased() }
    }
    
    private func deleteFile(at url: URL) {
        do {
            try fileManager.removeItem(at: url)
            LogManager.shared.logData(context: "LocalBackupManager", content: "Deleted backup file due to retention policy: \(url.lastPathComponent)", verbosity: 4)
        } catch {
            LogManager.shared.logData(context: "LocalBackupManager", content: "Failed to delete old backup file: \(error)", verbosity: 1)
        }
    }
}
