import Foundation
import UIKit

class FileManagerUtil {
    static let shared = FileManagerUtil()
    
    private init() {
        setupFolderStructure()
    }
    
    private func setupFolderStructure() {
        let fileManager = FileManager.default
        let documentsUrl = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        
        let folders = [
            "Gpx",
            "Import",
            "Import/Arc",
            "Import/Done",
            "Places",
            "Preferences",
            "Backups",
            "Backups/Gpx",
            "Backups/Places",
            "Logs/App",
            "Logs/Dumps",
            "Logs/Resources",
            "Logs/Location",
            "Logs/Motion",
            "Logs/Fitness"
        ]
        
        for folder in folders {
            let folderUrl = documentsUrl.appendingPathComponent(folder)
            if !fileManager.fileExists(atPath: folderUrl.path) {
                do {
                    try fileManager.createDirectory(at: folderUrl, 
                                                  withIntermediateDirectories: true)
                    LogManager.shared.logData(context: "Setup", content: "Created directory: \(folder)", verbosity: 4)
                } catch {
                    LogManager.shared.logData(context: "Setup", content: "Error creating directory \(folder): \(error)", verbosity: 1)
                }
            }
        }
        migrateLegacyUppercaseGpxBackupFolder(in: documentsUrl, fileManager: fileManager)
    }

    private func migrateLegacyUppercaseGpxBackupFolder(in documentsUrl: URL, fileManager: FileManager) {
        let legacyUrl = documentsUrl.appendingPathComponent("Backups/GPX")
        let canonicalUrl = documentsUrl.appendingPathComponent("Backups/Gpx")
        guard fileManager.fileExists(atPath: legacyUrl.path),
              let legacyAttrs = try? fileManager.attributesOfItem(atPath: legacyUrl.path),
              let canonicalAttrs = try? fileManager.attributesOfItem(atPath: canonicalUrl.path),
              (legacyAttrs[.systemFileNumber] as? NSNumber) != (canonicalAttrs[.systemFileNumber] as? NSNumber) else {
            return
        }
        if let children = try? fileManager.contentsOfDirectory(at: legacyUrl, includingPropertiesForKeys: nil) {
            for child in children {
                let target = canonicalUrl.appendingPathComponent(child.lastPathComponent)
                if !fileManager.fileExists(atPath: target.path) {
                    try? fileManager.moveItem(at: child, to: target)
                }
            }
            if (try? fileManager.contentsOfDirectory(at: legacyUrl, includingPropertiesForKeys: nil))?.isEmpty == true {
                try? fileManager.removeItem(at: legacyUrl)
            }
        }
    }
    
    func moveFileToImportDone(_ fileUrl: URL, sessionTimestamp: String) throws {
        let fileManager = FileManager.default
        let documentsUrl = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let doneFolder = documentsUrl.appendingPathComponent("Import/Done/\(sessionTimestamp)")
        
        let components = fileUrl.pathComponents
        if let importIndex = components.firstIndex(of: "Import") {
            if let arcIndex = components.firstIndex(of: "Arc"), arcIndex > importIndex {
                let subPath = components[(arcIndex + 1)...].joined(separator: "/")
                let destinationUrl = doneFolder.appendingPathComponent(subPath)
                try fileManager.createDirectory(at: destinationUrl.deletingLastPathComponent(),
                                             withIntermediateDirectories: true)
                
                if fileManager.fileExists(atPath: destinationUrl.path) {
                    LogManager.shared.logData(context: "MoveFile", content: "Removing existing file at destination: \(destinationUrl.path)", verbosity: 4)
                    try fileManager.removeItem(at: destinationUrl)
                }
                
                try fileManager.moveItem(at: fileUrl, to: destinationUrl)
                LogManager.shared.logData(context: "MoveFile", content: "Moved \(fileUrl.lastPathComponent) to \(destinationUrl.path)", verbosity: 3)
            } else {
                let filename = fileUrl.lastPathComponent
                let destinationUrl = doneFolder.appendingPathComponent(filename)

                try fileManager.createDirectory(at: doneFolder,
                                             withIntermediateDirectories: true)
                
                if fileManager.fileExists(atPath: destinationUrl.path) {
                    LogManager.shared.logData(context: "MoveFile", content: "Removing existing file at destination: \(destinationUrl.path)", verbosity: 4)
                    try fileManager.removeItem(at: destinationUrl)
                }
                
                try fileManager.moveItem(at: fileUrl, to: destinationUrl)
                LogManager.shared.logData(context: "MoveFile", content: "Moved \(fileUrl.lastPathComponent) to \(destinationUrl.path)", verbosity: 3)
            }
        } else {
            LogManager.shared.logData(context: "MoveFile", content: "Could not find 'Import' in path: \(fileUrl.path)", verbosity: 1)
            throw NSError(domain: "FileManagerError", code: 1,
                         userInfo: [NSLocalizedDescriptionKey: "Could not find 'Import' in path"])
        }
    }

    /// Moves an entire directory from `Import/Arc/...` to `Import/Done/<sessionTimestamp>/...` in O(1) via APFS rename.
    func moveDirectoryToImportDone(_ dirUrl: URL, sessionTimestamp: String) throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: dirUrl.path) else { return }

        let documentsUrl = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let doneFolder = documentsUrl.appendingPathComponent("Import/Done/\(sessionTimestamp)")

        let components = dirUrl.pathComponents
        guard let importIndex = components.firstIndex(of: "Import") else {
            LogManager.shared.logData(context: "MoveFile", content: "Could not find 'Import' in directory path: \(dirUrl.path)", verbosity: 1)
            throw NSError(domain: "FileManagerError", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Could not find 'Import' in path"])
        }

        let destinationUrl: URL
        if let arcIndex = components.firstIndex(of: "Arc"), arcIndex > importIndex, arcIndex + 1 < components.count {
            let subPath = components[(arcIndex + 1)...].joined(separator: "/")
            destinationUrl = doneFolder.appendingPathComponent(subPath)
        } else {
            destinationUrl = doneFolder.appendingPathComponent(dirUrl.lastPathComponent)
        }

        try fileManager.createDirectory(at: destinationUrl.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fileManager.fileExists(atPath: destinationUrl.path) {
            try fileManager.removeItem(at: destinationUrl)
        }
        try fileManager.moveItem(at: dirUrl, to: destinationUrl)
        LogManager.shared.logData(context: "MoveFile", content: "Moved directory \(dirUrl.lastPathComponent) to \(destinationUrl.path)", verbosity: 3)
    }

    func cleanupEmptyFolders(in baseFolder: String) throws {
        let fileManager = FileManager.default
        let documentsUrl = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let baseFolderUrl = documentsUrl.appendingPathComponent(baseFolder)
        
        LogManager.shared.logData(context: "Cleanup", content: "Starting cleanup of: \(baseFolderUrl.path)", verbosity: 4)
        
        func removeEmptySubfolders(at url: URL) throws -> Bool {
            LogManager.shared.logData(context: "Cleanup", content: "Checking folder: \(url.lastPathComponent)", verbosity: 5)
            let rawContents = try fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
            let nonDSStoreHidden = rawContents.filter { $0.lastPathComponent.hasPrefix(".") && $0.lastPathComponent != ".DS_Store" }
            let contents = rawContents.filter { !$0.lastPathComponent.hasPrefix(".") }
            
            LogManager.shared.logData(context: "Cleanup", content: "Contents of \(url.lastPathComponent): \(contents.map { $0.lastPathComponent })", verbosity: 5)
            
            var isEmpty = nonDSStoreHidden.isEmpty
            
            for contentUrl in contents {
                var isDirectory: ObjCBool = false
                fileManager.fileExists(atPath: contentUrl.path, isDirectory: &isDirectory)
                
                if isDirectory.boolValue {
                    LogManager.shared.logData(context: "Cleanup", content: "Processing subfolder: \(contentUrl.lastPathComponent)", verbosity: 5)
                    if try removeEmptySubfolders(at: contentUrl) {
                        LogManager.shared.logData(context: "Cleanup", content: "Removing empty folder: \(contentUrl.lastPathComponent)", verbosity: 4)
                        try fileManager.removeItem(at: contentUrl)
                    } else {
                        LogManager.shared.logData(context: "Cleanup", content: "Folder not empty: \(contentUrl.lastPathComponent)", verbosity: 5)
                        isEmpty = false
                    }
                } else {
                    LogManager.shared.logData(context: "Cleanup", content: "Found file: \(contentUrl.lastPathComponent)", verbosity: 5)
                    isEmpty = false
                }
            }
            
            // Remove .DS_Store file if present
            let dsStoreUrl = url.appendingPathComponent(".DS_Store")
            if fileManager.fileExists(atPath: dsStoreUrl.path) {
                LogManager.shared.logData(context: "Cleanup", content: "Removing .DS_Store from \(url.lastPathComponent)", verbosity: 4)
                try fileManager.removeItem(at: dsStoreUrl)
            }
            
            LogManager.shared.logData(context: "Cleanup", content: "Folder \(url.lastPathComponent) is \(isEmpty ? "empty" : "not empty")", verbosity: 5)
            return isEmpty
        }
        
        if try removeEmptySubfolders(at: baseFolderUrl) {
            LogManager.shared.logData(context: "Cleanup", content: "Removing base folder: \(baseFolderUrl.lastPathComponent)", verbosity: 4)
            try fileManager.removeItem(at: baseFolderUrl)
        } else {
            LogManager.shared.logData(context: "Cleanup", content: "Base folder not empty: \(baseFolderUrl.lastPathComponent)", verbosity: 5)
        }
    }

    func getAppLogsDirectory() -> URL {
        let fileManager = FileManager.default
        let documentDirectory = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let logsDirectory = documentDirectory.appendingPathComponent("Logs/App")
        if !fileManager.fileExists(atPath: logsDirectory.path) {
            do {
                try fileManager.createDirectory(at: logsDirectory, withIntermediateDirectories: true, attributes: nil)
            } catch {
                print("Failed to create Logs/App directory: \(error)")
            }
        }
        return logsDirectory
    }

    func getLocationLogsDirectory() -> URL {
        let fileManager = FileManager.default
        let documentDirectory = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let logsDirectory = documentDirectory.appendingPathComponent("Logs/Location")
        if !fileManager.fileExists(atPath: logsDirectory.path) {
            do {
                try fileManager.createDirectory(at: logsDirectory, withIntermediateDirectories: true, attributes: nil)
            } catch {
                print("Failed to create Logs/Location directory: \(error)")
            }
        }
        return logsDirectory
    }
    
    func getMotionLogsDirectory() -> URL {
        let fileManager = FileManager.default
        let documentDirectory = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let logsDirectory = documentDirectory.appendingPathComponent("Logs/Motion")
        if !fileManager.fileExists(atPath: logsDirectory.path) {
            do {
                try fileManager.createDirectory(at: logsDirectory, withIntermediateDirectories: true, attributes: nil)
            } catch {
                print("Failed to create Logs/Motion directory: \(error)")
            }
        }
        return logsDirectory
    }

    func getFitnessLogsDirectory() -> URL {
        let fileManager = FileManager.default
        let documentDirectory = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let logsDirectory = documentDirectory.appendingPathComponent("Logs/Fitness")
        if !fileManager.fileExists(atPath: logsDirectory.path) {
            do {
                try fileManager.createDirectory(at: logsDirectory, withIntermediateDirectories: true, attributes: nil)
            } catch {
                print("Failed to create Logs/Fitness directory: \(error)")
            }
        }
        return logsDirectory
    }

    func getResourcesLogsDirectory() -> URL {
        let fileManager = FileManager.default
        let documentDirectory = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let logsDirectory = documentDirectory.appendingPathComponent("Logs/Resources")
        if !fileManager.fileExists(atPath: logsDirectory.path) {
            do {
                try fileManager.createDirectory(at: logsDirectory, withIntermediateDirectories: true, attributes: nil)
            } catch {
                print("Failed to create Logs/Resources directory: \(error)")
            }
        }
        return logsDirectory
    }

    func getDumpsLogsDirectory() -> URL {
        let fileManager = FileManager.default
        let documentDirectory = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let logsDirectory = documentDirectory.appendingPathComponent("Logs/Dumps")
        if !fileManager.fileExists(atPath: logsDirectory.path) {
            do {
                try fileManager.createDirectory(at: logsDirectory, withIntermediateDirectories: true, attributes: nil)
            } catch {
                print("Failed to create Logs/Dumps directory: \(error)")
            }
        }
        return logsDirectory
    }

    func openFolderInFilesApp(_ folderUrl: URL) {
        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: folderUrl.path) {
            try? fileManager.createDirectory(at: folderUrl, withIntermediateDirectories: true)
        }
        
        let openAction = {
            var components = URLComponents()
            components.scheme = "shareddocuments"
            components.path = folderUrl.path
            if let sharedDocsUrl = components.url, UIApplication.shared.canOpenURL(sharedDocsUrl) {
                UIApplication.shared.open(sharedDocsUrl)
            } else {
                guard let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
                      let window = windowScene.windows.first(where: { $0.isKeyWindow }) ?? windowScene.windows.first,
                      let rootViewController = window.rootViewController else { return }
                
                var presenter = rootViewController
                while let presented = presenter.presentedViewController {
                    presenter = presented
                }
                
                let controller = UIActivityViewController(activityItems: [folderUrl], applicationActivities: nil)
                controller.popoverPresentationController?.sourceView = window
                controller.popoverPresentationController?.sourceRect = CGRect(x: window.bounds.width / 2, y: window.bounds.height / 2, width: 0, height: 0)
                controller.popoverPresentationController?.permittedArrowDirections = []
                
                presenter.present(controller, animated: true)
            }
        }
        if Thread.isMainThread {
            openAction()
        } else {
            DispatchQueue.main.async(execute: openAction)
        }
    }

    /// Returns GPX files found directly in the Documents root (not in Gpx/ subfolders).
    /// Includes both normal ".gpx" files and duplicate variants like ".gpx 2" created by Files app.
    func gpxFilesInRoot() -> [URL] {
        let fileManager = FileManager.default
        let documentsUrl = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        
        guard let contents = try? fileManager.contentsOfDirectory(
            at: documentsUrl,
            includingPropertiesForKeys: nil,
            options: .skipsHiddenFiles
        ) else { return [] }
        
        return contents.filter { url in
            let name = url.lastPathComponent.lowercased()
            return name.hasSuffix(".gpx") || name.range(of: #"\.gpx \d+$"#, options: .regularExpression) != nil
        }
    }
    
    enum ConflictResolution: Hashable {
        case overwrite
        case keepExisting   // incoming file goes to Duplicates
        case replaceExisting // existing file goes to Duplicates, incoming takes its place
    }
    
    /// Moves a file into the Duplicates folder without overwriting anything already there.
    /// Appends " 2", " 3", etc. if the name already exists in Duplicates.
    private func moveToDuplicates(_ fileUrl: URL) throws {
        let fileManager = FileManager.default
        let documentsUrl = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let duplicatesFolder = documentsUrl.appendingPathComponent("Gpx/Duplicates")
        
        if !fileManager.fileExists(atPath: duplicatesFolder.path) {
            try fileManager.createDirectory(at: duplicatesFolder, withIntermediateDirectories: true)
        }
        
        let originalName = fileUrl.lastPathComponent
        var destination = duplicatesFolder.appendingPathComponent(originalName)
        
        if fileManager.fileExists(atPath: destination.path) {
            let nameWithoutExt = fileUrl.deletingPathExtension().lastPathComponent
            let ext = fileUrl.pathExtension
            var counter = 2
            repeat {
                let numberedName = ext.isEmpty ? "\(nameWithoutExt) \(counter)" : "\(nameWithoutExt) \(counter).\(ext)"
                destination = duplicatesFolder.appendingPathComponent(numberedName)
                counter += 1
            } while fileManager.fileExists(atPath: destination.path)
        }
        
        try fileManager.moveItem(at: fileUrl, to: destination)
        LogManager.shared.logData(context: "OrganizeGPX", content: "Moved \(originalName) to Duplicates as \(destination.lastPathComponent)", verbosity: 3)
    }
    
    /// Moves GPX files from the Documents root into Gpx/year/ subfolders based on filename date.
    /// Files with duplicate suffixes (e.g. "2024-05-27.gpx 2") are moved to Gpx/Duplicates/.
    func organizeGpxFiles(conflictResolution: ConflictResolution = .keepExisting) -> (moved: Int, duplicates: Int, failed: Int) {
        let fileManager = FileManager.default
        let documentsUrl = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let gpxBaseUrl = documentsUrl.appendingPathComponent("Gpx")
        let rootFiles = gpxFilesInRoot()
        
        var moved = 0
        var duplicates = 0
        var failed = 0
        
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.dateFormat = "yyyy-MM-dd"
        
        // Matches both "yyyy-MM-dd.gpx 2" and "yyyy-MM-dd 2.gpx" duplicate naming
        let duplicateSuffixPattern = try! NSRegularExpression(pattern: #"(\.gpx \d+$| \d+\.gpx$)"#, options: .caseInsensitive)
        
        for fileUrl in rootFiles {
            let fileName = fileUrl.lastPathComponent
            let fileNameRange = NSRange(fileName.startIndex..., in: fileName)
            let isDuplicate = duplicateSuffixPattern.firstMatch(in: fileName, range: fileNameRange) != nil
            
            if isDuplicate {
                do {
                    try moveToDuplicates(fileUrl)
                    duplicates += 1
                } catch {
                    failed += 1
                    LogManager.shared.logData(context: "OrganizeGPX", content: "Failed to move duplicate \(fileUrl.lastPathComponent): \(error.localizedDescription)", verbosity: 1)
                }
            } else {
                let baseName = fileUrl.deletingPathExtension().lastPathComponent
                if let date = dateFormatter.date(from: baseName) {
                    let calendar = Calendar.current
                    let year = String(calendar.component(.year, from: date))
                    let yearFolder = gpxBaseUrl.appendingPathComponent(year)
                    
                    do {
                        if !fileManager.fileExists(atPath: yearFolder.path) {
                            try fileManager.createDirectory(at: yearFolder, withIntermediateDirectories: true)
                        }
                        let destination = yearFolder.appendingPathComponent(fileUrl.lastPathComponent)
                        
                        if fileManager.fileExists(atPath: destination.path) {
                            switch conflictResolution {
                            case .overwrite:
                                _ = try fileManager.replaceItemAt(destination, withItemAt: fileUrl)
                            case .keepExisting:
                                try moveToDuplicates(fileUrl)
                                duplicates += 1
                                continue
                            case .replaceExisting:
                                try moveToDuplicates(destination)
                                duplicates += 1
                                try fileManager.moveItem(at: fileUrl, to: destination)
                            }
                        } else {
                            try fileManager.moveItem(at: fileUrl, to: destination)
                        }
                        moved += 1
                        LogManager.shared.logData(context: "OrganizeGPX", content: "Moved \(fileUrl.lastPathComponent) to Gpx/\(year)/", verbosity: 3)
                    } catch {
                        failed += 1
                        LogManager.shared.logData(context: "OrganizeGPX", content: "Failed to move \(fileUrl.lastPathComponent): \(error.localizedDescription)", verbosity: 1)
                    }
                } else {
                    failed += 1
                    LogManager.shared.logData(context: "OrganizeGPX", content: "Could not parse date from filename: \(baseName)", verbosity: 2)
                }
            }
        }
        
        LogManager.shared.logData(context: "OrganizeGPX", content: "Organization complete. Moved: \(moved), Duplicates: \(duplicates), Failed: \(failed)", verbosity: 2)
        return (moved, duplicates, failed)
    }
    
} 
