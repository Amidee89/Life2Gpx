import Foundation
import CoreLocation

class LogManager {
    static let shared = LogManager()
    private let fileManager = FileManager.default
    private let queue = DispatchQueue(label: "com.life2gpx.logmanager", qos: .background)
    
    // Accessed strictly on `queue`
    private var writeCountsByPath: [String: Int] = [:]

    private let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private let locationTimestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS O"
        return f
    }()

    private let fileDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    
    private init() {
        queue.async {
            self.enforceRetentionPoliciesOnQueue()
        }
    }

    func logLocation(_ location: CLLocation) {
        guard SettingsManager.shared.logAllReceivedPositions else { return }
        let now = Date()
        
        var details = [String]()
        details.append(String(format: "<%+.6f,%+.6f>", location.coordinate.latitude, location.coordinate.longitude))
        details.append(String(format: "hAcc: %.2fm", location.horizontalAccuracy))
        details.append(String(format: "alt: %.2fm", location.altitude))
        details.append(String(format: "vAcc: %.2fm", location.verticalAccuracy))
        details.append(String(format: "spd: %.2f mps", location.speed))
        details.append(String(format: "spdAcc: %.2fm", location.speedAccuracy))
        details.append(String(format: "crs: %.2f°", location.course))
        
        if #available(iOS 13.4, *) {
            details.append(String(format: "crsAcc: %.2f°", location.courseAccuracy))
        }
        
        if let floor = location.floor {
            details.append("floor: \(floor.level)")
        }
        
        if #available(iOS 15.0, *) {
            details.append(String(format: "elAlt: %.2fm", location.ellipsoidalAltitude))
            if let src = location.sourceInformation {
                details.append("sim: \(src.isSimulatedBySoftware)")
                details.append("acc: \(src.isProducedByAccessory)")
            }
        }
        
        let detailsStr = details.joined(separator: ", ")
        let locTimestampDate = location.timestamp
        
        queue.async {
            let logTimestamp = self.timeFormatter.string(from: now)
            let locTimestamp = self.locationTimestampFormatter.string(from: locTimestampDate)
            let logMessage = "[\(logTimestamp)] \(detailsStr) @ \(locTimestamp)\n"
            let url = self.dailyLogURL(in: FileManagerUtil.shared.getLocationLogsDirectory(), date: now)
            self.appendLine(logMessage, to: url)
        }
    }

    func logMotionData(message: String) {
        guard SettingsManager.shared.logMotionData else { return }
        let now = Date()
        
        queue.async {
            let logTimestamp = self.timeFormatter.string(from: now)
            let logMessage = "[\(logTimestamp)] \(message)\n"
            let url = self.dailyLogURL(in: FileManagerUtil.shared.getMotionLogsDirectory(), date: now)
            self.appendLine(logMessage, to: url)
        }
    }

    func logFitnessData(message: String) {
        guard SettingsManager.shared.logFitnessData else { return }
        let now = Date()
        
        queue.async {
            let logTimestamp = self.timeFormatter.string(from: now)
            let logMessage = "[\(logTimestamp)] \(message)\n"
            let url = self.dailyLogURL(in: FileManagerUtil.shared.getFitnessLogsDirectory(), date: now)
            self.appendLine(logMessage, to: url)
        }
    }

    func logData(context: String, content: String, verbosity: Int) {
        guard SettingsManager.shared.debugLogVerbosity > 0, 
              verbosity <= SettingsManager.shared.debugLogVerbosity else {
            return
        }

        let now = Date()
        let sanitizedContent = content
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        
        queue.async {
            let timestamp = self.timeFormatter.string(from: now)
            let logMessage = "\(context) [V\(verbosity)] - \(timestamp) - \(sanitizedContent)\n"
            let url = self.dailyLogURL(in: FileManagerUtil.shared.getAppLogsDirectory(), date: now)
            self.appendLine(logMessage, to: url)
        }
    }

    private func dailyLogURL(in directory: URL, date: Date) -> URL {
        fileDateFormatter.timeZone = Calendar.autoupdatingCurrent.timeZone
        let fileName = fileDateFormatter.string(from: date) + ".log"
        return directory.appendingPathComponent(fileName)
    }

    private func appendLine(_ message: String, to logFileURL: URL) {
        guard let data = message.data(using: .utf8) else { return }

        do {
            if fileManager.fileExists(atPath: logFileURL.path) {
                let fileHandle = try FileHandle(forWritingTo: logFileURL)
                defer { try? fileHandle.close() }
                _ = try fileHandle.seekToEnd()
                try fileHandle.write(contentsOf: data)
            } else {
                try data.write(to: logFileURL, options: .atomic)
            }
        } catch {
            print("[V1] Failed to write to \(logFileURL.path): \(error)")
        }

        let path = logFileURL.path
        let count = (writeCountsByPath[path] ?? 0) + 1
        writeCountsByPath[path] = count
        if count % 50 == 0 {
            enforceSizeLimit(for: logFileURL)
        }
    }
    
    private func enforceSizeLimit(for fileURL: URL) {
        let limitMB = SettingsManager.shared.logSizeLimitMB
        guard limitMB > 0 else { return } // -1 = Infinite, <= 0 = disabled
        
        let maxBytes = UInt64(limitMB) * 1024 * 1024
        guard let attributes = try? fileManager.attributesOfItem(atPath: fileURL.path),
              let fileSize = attributes[.size] as? UInt64,
              fileSize > maxBytes else {
            return
        }
        
        // Discard oldest 20% by streaming in small chunks to a temporary file so peak RAM stays tiny.
        let targetBytes = UInt64(Double(maxBytes) * 0.8)
        let bytesToDrop = fileSize > targetBytes ? fileSize - targetBytes : 0
        guard bytesToDrop > 0 else { return }

        let tempURL = fileURL.deletingLastPathComponent()
            .appendingPathComponent(".\(fileURL.lastPathComponent).trim-\(UUID().uuidString)")
        defer { try? fileManager.removeItem(at: tempURL) }

        do {
            let reader = try FileHandle(forReadingFrom: fileURL)
            defer { try? reader.close() }
            try reader.seek(toOffset: bytesToDrop)

            fileManager.createFile(atPath: tempURL.path, contents: nil)
            let writer = try FileHandle(forWritingTo: tempURL)
            defer { try? writer.close() }

            let chunkSize = 64 * 1024
            var alignedToNewline = false

            while let chunk = try reader.read(upToCount: chunkSize), !chunk.isEmpty {
                if !alignedToNewline {
                    if let newlineIndex = chunk.firstIndex(of: UInt8(ascii: "\n")) {
                        let start = chunk.index(after: newlineIndex)
                        if start < chunk.endIndex {
                            try writer.write(contentsOf: chunk[start..<chunk.endIndex])
                        }
                        alignedToNewline = true
                    }
                    // If no newline found in this chunk yet, continue skipping until the next line boundary
                    // (unless we've already exceeded a single chunk without newlines, then keep remaining data).
                    else if chunk.count < chunkSize {
                        try writer.write(contentsOf: chunk)
                        alignedToNewline = true
                    }
                } else {
                    try writer.write(contentsOf: chunk)
                }
            }

            try writer.synchronize()
            try writer.close()
            try reader.close()

            _ = try fileManager.replaceItemAt(fileURL, withItemAt: tempURL)
        } catch {
            print("[V1] Failed to trim log file \(fileURL.path): \(error)")
        }
    }

    func enforceRetentionPolicies() {
        queue.async {
            self.enforceRetentionPoliciesOnQueue()
        }
    }

    private func enforceRetentionPoliciesOnQueue() {
        let retentionDays = SettingsManager.shared.logRetentionDays
        guard retentionDays > 0 else { return }
        
        let targets: [(directory: URL, extensions: Set<String>)] = [
            (FileManagerUtil.shared.getAppLogsDirectory(), ["log"]),
            (FileManagerUtil.shared.getLocationLogsDirectory(), ["log"]),
            (FileManagerUtil.shared.getMotionLogsDirectory(), ["log"]),
            (FileManagerUtil.shared.getFitnessLogsDirectory(), ["log"]),
            (FileManagerUtil.shared.getResourcesLogsDirectory(), ["jsonl"]),
            (FileManagerUtil.shared.getDumpsLogsDirectory(), ["txt"])
        ]
        
        let cutoffDate = Calendar.current.date(byAdding: .day, value: -retentionDays, to: Date()) ?? Date()
        
        for target in targets {
            guard let files = try? fileManager.contentsOfDirectory(
                at: target.directory,
                includingPropertiesForKeys: [.contentModificationDateKey, .creationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            
            for file in files where target.extensions.contains(file.pathExtension.lowercased()) {
                let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
                if let fileDate = values?.contentModificationDate ?? values?.creationDate, fileDate < cutoffDate {
                    try? fileManager.removeItem(at: file)
                }
            }
        }
    }
}
