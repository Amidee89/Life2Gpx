import SwiftUI
import CoreLocation
import UniformTypeIdentifiers

private let importBatchSize = 50

struct ImportFileError: Identifiable, Sendable {
    let id = UUID()
    let filename: String
    let error: String
}

final class ImportCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.withLock { cancelled = true }
    }

    var isCancelled: Bool {
        lock.withLock { cancelled }
    }
}

/// O(1) lookup index for duplicate detection during bulk place imports.
struct ImportPlaceIndex {
    private var byId: [String: Place] = [:]
    private var byPreviousId: [String: String] = [:] // previousId -> canonical placeId
    private var byNormalizedName: [String: [String]] = [:] // normalizedName -> [canonical placeId]

    init(places: [Place]) {
        for place in places {
            insert(place)
        }
    }

    mutating func insert(_ place: Place) {
        byId[place.placeId] = place
        for prev in place.previousIds ?? [] {
            if let prev, !prev.isEmpty {
                byPreviousId[prev] = place.placeId
            }
        }
        let normName = place.name.trim().lowercased()
        if !normName.isEmpty {
            var ids = byNormalizedName[normName] ?? []
            if !ids.contains(place.placeId) {
                ids.append(place.placeId)
                byNormalizedName[normName] = ids
            }
        }
    }

    mutating func update(original: Place, edited: Place) {
        if original.placeId != edited.placeId {
            byId.removeValue(forKey: original.placeId)
        }
        insert(edited)
    }

    enum DuplicateMatch {
        case byId(Place)
        case byNameAndLocation(Place)
        case sameNameDifferentLocation
        case none
    }

    func findDuplicate(for place: Place, distanceThreshold: Double) -> DuplicateMatch {
        if !place.placeId.isEmpty {
            if let exact = byId[place.placeId] {
                return .byId(exact)
            }
            if let canonicalId = byPreviousId[place.placeId], let existing = byId[canonicalId] {
                return .byId(existing)
            }
        }

        let normName = place.name.trim().lowercased()
        guard !normName.isEmpty, let candidateIds = byNormalizedName[normName], !candidateIds.isEmpty else {
            return .none
        }

        var sawSameNameFarther = false
        for candidateId in candidateIds {
            guard let existingPlace = byId[candidateId] else { continue }
            let distance = place.centerCoordinate.distance(to: existingPlace.centerCoordinate)
            if distance <= distanceThreshold {
                return .byNameAndLocation(existingPlace)
            } else {
                sawSameNameFarther = true
            }
        }

        return sawSameNameFarther ? .sameNameDifferentLocation : .none
    }
}

struct ImportPlacesView: View {
    @State private var arcBackupCount: Int = 0
    @State private var life2GpxFileCount: (files: Int, places: Int) = (0, 0)
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var ignoreDuplicates = false
    @State private var addIdToExisting = true
    @State private var radiusHandling = RadiusHandlingOption.smaller
    @State private var overwriteExistingMetadata = false
    @State private var duplicateDistanceThreshold: Double = 20
    @State private var mergeMetadata = true
    @State private var showingFileImporter = false
    @State private var importedFileBanner: String?
    
    enum RadiusHandlingOption: String, CaseIterable, Sendable {
        case smaller = "Keep Smaller"
        case bigger = "Keep Bigger"
        case original = "Keep Original"
        case imported = "Keep Imported"
    }
    
    var body: some View {
        List {
            if isLoading {
                Section {
                    HStack {
                        Spacer()
                        ProgressView("Scanning for import files...")
                        Spacer()
                    }
                }
            } else {
                if let error = errorMessage {
                    Section {
                        Text(error)
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    Button(action: {
                        showingFileImporter = true
                    }) {
                        Label("Select Places JSON from Files…", systemImage: "doc.badge.plus")
                    }
                    if let importedFileBanner {
                        Text(importedFileBanner)
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                } footer: {
                    Text("Import places JSON files shared from Life2Gpx directly from Files, AirDrop, or Downloads.")
                }
                
                if arcBackupCount == 0 && life2GpxFileCount.files == 0 {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("No import files found")
                                .foregroundStyle(.secondary)
                            Text("To start importing places, place Life2Gpx places.json files in the Import folder or the Place folder of an Arc backup in Import/Arc")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .listRowBackground(Color.clear)
                    }
                }

                if arcBackupCount > 0 {
                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(arcBackupCount) place files found")
                                .foregroundStyle(.secondary)
                        }
                        
                        NavigationLink {
                            ImportProgressView(importType: .arcBackup,
                                               importOptions: createImportOptions())
                        } label: {
                            Text("Import Arc Backups")
                        }
                    } header: {
                        Text("Arc Backups")
                    }
                }
                
                if life2GpxFileCount.files > 0 {
                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(life2GpxFileCount.files) files found")
                                .foregroundStyle(.secondary)
                            Text("\(life2GpxFileCount.places) places total")
                                .foregroundStyle(.secondary)
                        }
                        
                        NavigationLink {
                            ImportProgressView(importType: .life2Gpx,
                                               importOptions: createImportOptions())
                        } label: {
                            Text("Import Life2Gpx Files")
                        }
                    } header: {
                        Text("Life2Gpx Files")
                    }
                }
                
                Section {
                    Toggle("Ignore Duplicates", isOn: $ignoreDuplicates)
                    
                    if !ignoreDuplicates {
                        Toggle("Add ID to Existing Places", isOn: $addIdToExisting)
                        
                        Picker("Radius Handling", selection: $radiusHandling) {
                            ForEach(RadiusHandlingOption.allCases, id: \.self) { option in
                                Text(option.rawValue).tag(option)
                            }
                        }
                        
                        Toggle("Overwrite Existing Metadata", isOn: $overwriteExistingMetadata)
                        
                        if !overwriteExistingMetadata {
                            Toggle("Merge Metadata", isOn: $mergeMetadata)
                                .help("Keep metadata that a duplicate has that the other has not")
                        }
                        
                        HStack {
                            Text("Duplicate Distance")
                            Spacer()
                            TextField("meters", value: $duplicateDistanceThreshold, format: .number)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .frame(width: 60)
                            Text("meters")
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Import Options")
                } footer: {
                    Text(importOptionsFooter)
                }
            }
        }
        .navigationTitle("Import Places")
        .onAppear {
            Task {
                await scanForImportFiles()
            }
        }
        .fileImporter(
            isPresented: $showingFileImporter,
            allowedContentTypes: [.json],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                stagePickedPlaceFiles(urls)
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
    }

    private func stagePickedPlaceFiles(_ urls: [URL]) {
        let fileManager = FileManager.default
        let docs = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let importFolder = docs.appendingPathComponent("Import", isDirectory: true)
        try? fileManager.createDirectory(at: importFolder, withIntermediateDirectories: true)

        var stagedFiles = 0
        var stagedPlaces = 0
        var firstError: String?

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase

        for url in urls {
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
            }

            do {
                let data = try Data(contentsOf: url)
                let decodedPlaces: [Place]
                if let array = try? decoder.decode([Place].self, from: data) {
                    decodedPlaces = array
                } else if let single = try? decoder.decode(Place.self, from: data) {
                    decodedPlaces = [single]
                } else {
                    throw NSError(
                        domain: "ImportPlacesView",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "\"\(url.lastPathComponent)\" is not a valid Life2Gpx Places JSON file."]
                    )
                }

                let normalizedData = try DataAnonymizer.encodePlacesJSON(decodedPlaces)
                var destURL = importFolder.appendingPathComponent(url.lastPathComponent)
                if fileManager.fileExists(atPath: destURL.path) {
                    let base = destURL.deletingPathExtension().lastPathComponent
                    destURL = importFolder.appendingPathComponent("\(base)-\(Int(Date().timeIntervalSince1970)).json")
                }
                try normalizedData.write(to: destURL, options: .atomic)
                stagedFiles += 1
                stagedPlaces += decodedPlaces.count
            } catch {
                if firstError == nil { firstError = error.localizedDescription }
            }
        }

        if stagedFiles > 0 {
            errorMessage = nil
            importedFileBanner = "Added \(stagedFiles) file\(stagedFiles == 1 ? "" : "s") (\(stagedPlaces) place\(stagedPlaces == 1 ? "" : "s")) to Import. Tap \"Import Life2Gpx Files\" below to import."
            Task {
                await scanForImportFiles()
            }
        } else if let firstError {
            errorMessage = firstError
        }
    }
    
    private var clampedDistanceThreshold: Double {
        max(0, duplicateDistanceThreshold)
    }

    private var importOptionsFooter: String {
        var text = "Duplicates are places that either have the same ID or the same name within \(Int(clampedDistanceThreshold)) meters"
        text += "\n\nMerge metadata will keep metadata that a duplicate has that the other has not"
        return text
    }
    
    private func scanForImportFiles() async {
        isLoading = true
        errorMessage = nil
        do {
            #if DEBUG
            if ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" {
                arcBackupCount = 3
                life2GpxFileCount = (files: 2, places: 156)
                isLoading = false
                return
            }
            #endif
            
            let (arcCount, l2gCounts) = try await Task.detached(priority: .userInitiated) {
                let arc = try Self.checkForArcPlaceBackups()
                let l2g = try Self.checkForLife2GpxJson()
                return (arc, l2g)
            }.value
            
            arcBackupCount = arcCount
            life2GpxFileCount = l2gCounts
            isLoading = false
        } catch {
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }
    
    nonisolated private static func resolveArcPlaceFolder() -> URL? {
        let fileManager = FileManager.default
        let documentsUrl = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let candidates = [
            documentsUrl.appendingPathComponent("Import/Arc/Place"),
            documentsUrl.appendingPathComponent("Import/Arc/Backups/Place")
        ]
        for url in candidates {
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                return url
            }
        }
        return nil
    }

    nonisolated private static func checkForArcPlaceBackups() throws -> Int {
        let fileManager = FileManager.default
        guard let arcFolderUrl = resolveArcPlaceFolder() else {
            return 0
        }
        
        let enumerator = fileManager.enumerator(at: arcFolderUrl,
                                                includingPropertiesForKeys: [.isRegularFileKey],
                                                options: [.skipsHiddenFiles])
        
        var count = 0
        while let fileURL = enumerator?.nextObject() as? URL {
            let fileAttributes = try fileURL.resourceValues(forKeys: [.isRegularFileKey])
            if fileAttributes.isRegularFile == true && fileURL.pathExtension.lowercased() == "json" {
                count += 1
            }
        }
        
        return count
    }
    
    nonisolated private static func checkForLife2GpxJson() throws -> (files: Int, places: Int) {
        let fileManager = FileManager.default
        let documentsUrl = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let importFolderUrl = documentsUrl.appendingPathComponent("Import")
        
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: importFolderUrl.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return (0, 0)
        }
        
        let fileUrls = try fileManager.contentsOfDirectory(at: importFolderUrl,
                                                           includingPropertiesForKeys: nil,
                                                           options: [.skipsHiddenFiles])
        
        let jsonFiles = fileUrls.filter { $0.pathExtension.lowercased() == "json" }
        var validPlaceFileCount = 0
        var totalPlaces = 0
        
        for fileUrl in jsonFiles {
            if let data = try? Data(contentsOf: fileUrl) {
                let decoder = JSONDecoder()
                decoder.keyDecodingStrategy = .convertFromSnakeCase
                if let places = try? decoder.decode([Place].self, from: data) {
                    validPlaceFileCount += 1
                    totalPlaces += places.count
                }
            }
        }
        
        return (validPlaceFileCount, totalPlaces)
    }
    
    private func createImportOptions() -> ImportOptions {
        ImportOptions(
            ignoreDuplicates: ignoreDuplicates,
            addIdToExisting: addIdToExisting,
            radiusHandling: radiusHandling,
            overwriteExistingMetadata: overwriteExistingMetadata,
            mergeMetadata: mergeMetadata,
            duplicateDistanceThreshold: clampedDistanceThreshold
        )
    }
}

#Preview("Empty") {
    NavigationStack {
        ImportPlacesView()
    }
}

#Preview("With Files") {
    NavigationStack {
        ImportPlacesView(arcBackupCount: 3,
                         life2GpxFileCount: (files: 2, places: 15),
                         isLoading: false)
    }
}

#Preview("Loading") {
    NavigationStack {
        ImportPlacesView(arcBackupCount: 0,
                         life2GpxFileCount: (0, 0),
                         isLoading: true)
    }
}

#Preview("Error") {
    NavigationStack {
        ImportPlacesView(arcBackupCount: 0,
                         life2GpxFileCount: (0, 0),
                         isLoading: false,
                         errorMessage: "Failed to scan import directory")
    }
}

extension ImportPlacesView {
    init(arcBackupCount: Int = 0,
         life2GpxFileCount: (files: Int, places: Int) = (0, 0),
         isLoading: Bool = true,
         errorMessage: String? = nil) {
        _arcBackupCount = State(initialValue: arcBackupCount)
        _life2GpxFileCount = State(initialValue: life2GpxFileCount)
        _isLoading = State(initialValue: isLoading)
        _errorMessage = State(initialValue: errorMessage)
    }
}

enum ImportType: Sendable {
    case arcBackup
    case life2Gpx
}

struct ImportOptions: Sendable {
    let ignoreDuplicates: Bool
    let addIdToExisting: Bool
    let radiusHandling: ImportPlacesView.RadiusHandlingOption
    let overwriteExistingMetadata: Bool
    let mergeMetadata: Bool
    let duplicateDistanceThreshold: Double
}

struct ImportProgressView: View {
    let importType: ImportType
    let importOptions: ImportOptions
    @State private var progress: String = "Starting import..."
    @State private var progressValue: Double = 0.0
    @State private var duplicateCount: Int = 0
    @State private var addedCount: Int = 0
    @State private var sameNameDifferentLocationCount: Int = 0
    @State private var mergedCount: Int = 0
    @State private var isComplete: Bool = false
    @State private var wasCanceled: Bool = false
    @State private var fatalErrorMessage: String?
    @Environment(\.dismiss) private var dismiss
    @State private var duplicateIdCount: Int = 0
    @State private var duplicateNameLocationCount: Int = 0
    @State private var cancelFlag = ImportCancelFlag()
    @State private var importErrors: [ImportFileError] = []
    @State private var timingReport: [TimerEntry] = []
    @State private var importStartTime: Date?
    @State private var importEndTime: Date?
    
    var body: some View {
        List {
            if !isComplete {
                Section {
                    Text(progress)
                        .animation(.default, value: progress)
                    if duplicateCount > 0 {
                        Text("Found \(duplicateCount) duplicates")
                            .foregroundStyle(.secondary)
                    }
                    ProgressView(value: progressValue)
                        .progressViewStyle(.linear)
                        .padding(.vertical, 8)
                        .animation(.default, value: progressValue)
                    
                    Button("Cancel", role: .destructive) {
                        cancelFlag.cancel()
                        progress = "Canceling..."
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 8)
                }
            } else {
                Section {
                    if let fatalErrorMessage {
                        Text("Import Failed")
                            .font(.headline)
                            .foregroundStyle(.red)
                        Text(fatalErrorMessage)
                            .font(.subheadline)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                    } else {
                        Text(wasCanceled ? "Import Canceled" : "Import Complete")
                            .font(.headline)
                    }
                    
                    let thresholdMeters = Int(importOptions.duplicateDistanceThreshold)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Places added: \(addedCount)")
                        if mergedCount > 0 {
                            Text("Places updated/merged: \(mergedCount)")
                        }
                        
                        if duplicateCount > 0 {
                            Text(importOptions.ignoreDuplicates ? "Duplicates skipped: \(duplicateCount)" : "Duplicates managed: \(duplicateCount)")
                            Group {
                                Text("• Same ID: \(duplicateIdCount)")
                                Text("• Same name within \(thresholdMeters)m: \(duplicateNameLocationCount)")
                            }
                            .padding(.leading)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        }
                        
                        if sameNameDifferentLocationCount > 0 {
                            Text("Same name, different location (>\(thresholdMeters)m): \(sameNameDifferentLocationCount)")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                    
                    Button("Done") {
                        dismiss()
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 8)
                }
            }
            
            if !importErrors.isEmpty {
                Section("Import Errors (\(importErrors.count))") {
                    ForEach(importErrors) { error in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(error.filename)
                                .font(.system(.body, design: .monospaced))
                                .textSelection(.enabled)
                            Text(error.error)
                                .foregroundStyle(.red)
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            
            if !timingReport.isEmpty {
                TimingReportView(timingReport: timingReport, startTime: importStartTime, endTime: importEndTime)
            }
        }
        .navigationTitle("Importing Places")
        .interactiveDismissDisabled()
        .navigationBarBackButtonHidden(!isComplete)
        .task {
            await runImport()
        }
    }

    private struct ImportCounters: Sendable {
        var added = 0
        var duplicates = 0
        var duplicateIds = 0
        var duplicateNameLoc = 0
        var sameNameDiffLoc = 0
        var merged = 0
        var hasPendingBatchChanges = false
    }

    private func runImport() async {
        let start = Date()
        importStartTime = start
        let timer = PerformanceTimer()
        let options = importOptions
        let type = importType
        let flag = cancelFlag

        let publishProgress: @Sendable (String, Double, ImportCounters) -> Void = { status, value, counters in
            Task { @MainActor in
                self.progress = status
                self.progressValue = value
                self.addedCount = counters.added
                self.duplicateCount = counters.duplicates
                self.duplicateIdCount = counters.duplicateIds
                self.duplicateNameLocationCount = counters.duplicateNameLoc
                self.sameNameDifferentLocationCount = counters.sameNameDiffLoc
                self.mergedCount = counters.merged
            }
        }

        let appendError: @Sendable (String, String) -> Void = { filename, message in
            Task { @MainActor in
                self.importErrors.append(ImportFileError(filename: filename, error: message))
            }
        }

        let result: Result<(ImportCounters, Bool), Error> = await Task.detached(priority: .userInitiated) {
            do {
                if flag.isCancelled {
                    return .success((ImportCounters(), true))
                }

                var counters = ImportCounters()
                publishProgress("Loading places...", 0.05, counters)
                PlaceManager.shared.reloadPlaces()
                var placeIndex = ImportPlaceIndex(places: PlaceManager.shared.getAllPlaces())

                let backupStart = Date()
                let fileManager = FileManager.default
                let documentsUrl = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
                let placesUrl = documentsUrl.appendingPathComponent("Places/places.json")

                if fileManager.fileExists(atPath: placesUrl.path) {
                    publishProgress("Creating backup...", 0.1, counters)
                    LocalBackupManager.shared.backupFileBeforeEdit(
                        originalFileURL: placesUrl,
                        date: Date(),
                        backupType: "Places"
                    )
                }
                timer.addTime("Backup", Date().timeIntervalSince(backupStart))

                let dateFormatter = DateFormatter()
                dateFormatter.locale = Locale(identifier: "en_US_POSIX")
                dateFormatter.dateFormat = "yy-MM-dd_HH-mm-ss"
                let timestamp = dateFormatter.string(from: Date())

                let filesToMove: [URL]
                switch type {
                case .arcBackup:
                    filesToMove = try Self.importArcPlaces(
                        options: options,
                        placeIndex: &placeIndex,
                        counters: &counters,
                        cancelFlag: flag,
                        timer: timer,
                        onProgress: publishProgress,
                        onError: appendError
                    )
                case .life2Gpx:
                    filesToMove = try Self.importLife2GpxPlaces(
                        options: options,
                        placeIndex: &placeIndex,
                        counters: &counters,
                        cancelFlag: flag,
                        timer: timer,
                        onProgress: publishProgress,
                        onError: appendError
                    )
                }

                // Always finalize pending batch edits/additions BEFORE moving files to Import/Done
                // (even when canceled midway, so already-processed files are safely saved).
                if counters.hasPendingBatchChanges {
                    publishProgress("Saving places...", 0.92, counters)
                    let startFinalize = Date()
                    try PlaceManager.shared.finalizeBatchOperations()
                    timer.addTime("Finalize Batch", Date().timeIntervalSince(startFinalize))
                    counters.hasPendingBatchChanges = false
                }

                // Only move files whose places have been durably committed to places.json.
                if !filesToMove.isEmpty {
                    publishProgress("Moving imported files...", 0.96, counters)
                    let startMove = Date()
                    for fileUrl in filesToMove {
                        do {
                            try FileManagerUtil.shared.moveFileToImportDone(fileUrl, sessionTimestamp: timestamp)
                        } catch {
                            appendError(fileUrl.lastPathComponent, "Imported, but failed to move file: \(error.localizedDescription)")
                        }
                    }
                    timer.addTime("Move Files", Date().timeIntervalSince(startMove))
                }

                if type == .arcBackup && !flag.isCancelled {
                    let cleanupStart = Date()
                    publishProgress("Cleaning up...", 0.98, counters)
                    try? FileManagerUtil.shared.cleanupEmptyFolders(in: "Import/Arc/Place")
                    timer.addTime("Cleanup", Date().timeIntervalSince(cleanupStart))
                }

                return .success((counters, flag.isCancelled))
            } catch {
                // Best-effort flush if partial batch work happened before the fatal error.
                try? PlaceManager.shared.finalizeBatchOperations()
                return .failure(error)
            }
        }.value

        switch result {
        case .success(let (counters, canceled)):
            addedCount = counters.added
            duplicateCount = counters.duplicates
            duplicateIdCount = counters.duplicateIds
            duplicateNameLocationCount = counters.duplicateNameLoc
            sameNameDifferentLocationCount = counters.sameNameDiffLoc
            mergedCount = counters.merged
            wasCanceled = canceled
            progress = canceled
                ? "Import canceled (\(counters.added) added)"
                : "Completed: Imported \(counters.added) places, found \(counters.duplicates) duplicates"
            progressValue = 1.0
            timingReport = timer.entries
            importEndTime = Date()
            isComplete = true
            if counters.added > 0 || counters.merged > 0 {
                NotificationCenter.default.post(name: .gpxDataDidChange, object: nil)
            }

        case .failure(let error):
            fatalErrorMessage = error.localizedDescription
            progress = "Import failed: \(error.localizedDescription)"
            timingReport = timer.entries
            importEndTime = Date()
            isComplete = true
        }
    }

    /// Merges an imported duplicate into an existing place while preserving the existing primary `placeId`,
    /// `perimeterPolygonPoints`, `isActive`, and all provider IDs / category IDs.
    nonisolated static func mergedPlace(
        existing duplicate: Place,
        imported place: Place,
        options: ImportOptions
    ) -> (place: Place, changed: Bool) {
        var editable = Place.EditableCopy(from: duplicate)
        var needsUpdate = false

        // Keep existing primary placeId intact; record imported placeId in previousIds so GPX lookups find both.
        if options.addIdToExisting,
           !place.placeId.isEmpty,
           duplicate.placeId != place.placeId {
            let existingPrev = Set((editable.previousIds ?? []).compactMap { $0 })
            if !existingPrev.contains(place.placeId) {
                var prev = editable.previousIds ?? []
                prev.append(place.placeId)
                editable.previousIds = prev
                needsUpdate = true
            }
        }

        let existingValid = duplicate.radius.isFinite && duplicate.radius > 0
        let importedValid = place.radius.isFinite && place.radius > 0
        let newRadius: Double
        switch options.radiusHandling {
        case .smaller:
            if existingValid && importedValid {
                newRadius = min(place.radius, duplicate.radius)
            } else if existingValid {
                newRadius = duplicate.radius
            } else if importedValid {
                newRadius = place.radius
            } else {
                newRadius = 50.0
            }
        case .bigger:
            if existingValid && importedValid {
                newRadius = max(place.radius, duplicate.radius)
            } else if existingValid {
                newRadius = duplicate.radius
            } else if importedValid {
                newRadius = place.radius
            } else {
                newRadius = 50.0
            }
        case .imported:
            newRadius = importedValid ? place.radius : (existingValid ? duplicate.radius : 50.0)
        case .original:
            newRadius = existingValid ? duplicate.radius : (importedValid ? place.radius : 50.0)
        }

        if newRadius != editable.radius {
            editable.radius = newRadius
            editable.lastSaved = nil
            needsUpdate = true
        }

        if options.overwriteExistingMetadata {
            editable.streetAddress = place.streetAddress
            editable.secondsFromGMT = place.secondsFromGMT
            editable.facebookPlaceId = place.facebookPlaceId
            editable.mapboxPlaceId = place.mapboxPlaceId
            editable.mapboxCategoryId = place.mapboxCategoryId
            editable.foursquareVenueId = place.foursquareVenueId
            editable.foursquareCategoryId = place.foursquareCategoryId
            editable.googlePlacesId = place.googlePlacesId
            editable.googlePlacesCategoryId = place.googlePlacesCategoryId
            editable.yelpId = place.yelpId
            editable.yelpCategoryId = place.yelpCategoryId
            editable.applePlaceId = place.applePlaceId
            editable.appleCategoryId = place.appleCategoryId
            editable.osmNodeId = place.osmNodeId
            editable.osmCategoryId = place.osmCategoryId
            editable.herePlaceId = place.herePlaceId
            editable.hereCategoryId = place.hereCategoryId
            editable.gaodePlaceId = place.gaodePlaceId
            editable.gaodeCategoryId = place.gaodeCategoryId
            editable.lastVisited = place.lastVisited
            editable.isFavorite = place.isFavorite
            editable.customIcon = place.customIcon
            editable.elevation = place.elevation
            if let importedPolygon = place.perimeterPolygonPoints, !importedPolygon.isEmpty {
                editable.perimeterPolygonPoints = importedPolygon
            }
            if let importedActive = place.isActive {
                editable.isActive = importedActive
            }
            needsUpdate = true
        } else if options.mergeMetadata {
            func fill<T: Equatable>(_ current: inout T?, with incoming: T?) {
                if current == nil, let incoming {
                    current = incoming
                    needsUpdate = true
                }
            }
            fill(&editable.streetAddress, with: place.streetAddress)
            fill(&editable.secondsFromGMT, with: place.secondsFromGMT)
            fill(&editable.facebookPlaceId, with: place.facebookPlaceId)
            fill(&editable.mapboxPlaceId, with: place.mapboxPlaceId)
            fill(&editable.mapboxCategoryId, with: place.mapboxCategoryId)
            fill(&editable.foursquareVenueId, with: place.foursquareVenueId)
            fill(&editable.foursquareCategoryId, with: place.foursquareCategoryId)
            fill(&editable.googlePlacesId, with: place.googlePlacesId)
            fill(&editable.googlePlacesCategoryId, with: place.googlePlacesCategoryId)
            fill(&editable.yelpId, with: place.yelpId)
            fill(&editable.yelpCategoryId, with: place.yelpCategoryId)
            fill(&editable.applePlaceId, with: place.applePlaceId)
            fill(&editable.appleCategoryId, with: place.appleCategoryId)
            fill(&editable.osmNodeId, with: place.osmNodeId)
            fill(&editable.osmCategoryId, with: place.osmCategoryId)
            fill(&editable.herePlaceId, with: place.herePlaceId)
            fill(&editable.hereCategoryId, with: place.hereCategoryId)
            fill(&editable.gaodePlaceId, with: place.gaodePlaceId)
            fill(&editable.gaodeCategoryId, with: place.gaodeCategoryId)
            fill(&editable.lastVisited, with: place.lastVisited)
            fill(&editable.isFavorite, with: place.isFavorite)
            fill(&editable.customIcon, with: place.customIcon)
            fill(&editable.elevation, with: place.elevation)
            if (editable.perimeterPolygonPoints?.isEmpty ?? true),
               let incomingPoly = place.perimeterPolygonPoints, !incomingPoly.isEmpty {
                editable.perimeterPolygonPoints = incomingPoly
                needsUpdate = true
            }
        }

        return (editable.toPlace(), needsUpdate)
    }

    nonisolated private static func processPlaces(
        _ places: [Place],
        options: ImportOptions,
        placeIndex: inout ImportPlaceIndex,
        counters: inout ImportCounters,
        timer: PerformanceTimer
    ) throws {
        for place in places {
            let startProcessPlace = Date()
            let startCheck = Date()
            let match = placeIndex.findDuplicate(for: place, distanceThreshold: options.duplicateDistanceThreshold)
            timer.addTime("Check Duplicates", Date().timeIntervalSince(startCheck), parent: "Process Place")

            var duplicate: Place?
            switch match {
            case .byId(let existing):
                counters.duplicateIds += 1
                duplicate = existing
            case .byNameAndLocation(let existing):
                counters.duplicateNameLoc += 1
                duplicate = existing
            case .sameNameDifferentLocation:
                counters.sameNameDiffLoc += 1
                duplicate = nil
            case .none:
                duplicate = nil
            }

            if let duplicate {
                counters.duplicates += 1
                if !options.ignoreDuplicates {
                    let startHandle = Date()
                    let (updated, changed) = mergedPlace(existing: duplicate, imported: place, options: options)
                    if changed {
                        try PlaceManager.shared.editPlace(original: duplicate, edited: updated, batch: true)
                        placeIndex.update(original: duplicate, edited: updated)
                        counters.merged += 1
                        counters.hasPendingBatchChanges = true
                    }
                    timer.addTime("Handle Duplicate", Date().timeIntervalSince(startHandle), parent: "Process Place")
                }
            } else {
                let startAdd = Date()
                try PlaceManager.shared.addPlace(place, batch: true)
                placeIndex.insert(place)
                counters.added += 1
                counters.hasPendingBatchChanges = true
                timer.addTime("Add New Place", Date().timeIntervalSince(startAdd), parent: "Process Place")
            }

            timer.addTime("Process Place", Date().timeIntervalSince(startProcessPlace), parent: "Process File")
        }
    }

    nonisolated private static func importArcPlaces(
        options: ImportOptions,
        placeIndex: inout ImportPlaceIndex,
        counters: inout ImportCounters,
        cancelFlag: ImportCancelFlag,
        timer: PerformanceTimer,
        onProgress: @Sendable (String, Double, ImportCounters) -> Void,
        onError: @Sendable (String, String) -> Void
    ) throws -> [URL] {
        let startImport = Date()
        timer.addTime("Main Processing", 0)

        let startCountFiles = Date()
        let fileManager = FileManager.default
        let documentsUrl = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let candidateFolders = [
            documentsUrl.appendingPathComponent("Import/Arc/Place"),
            documentsUrl.appendingPathComponent("Import/Arc/Backups/Place")
        ]
        guard let arcFolderUrl = candidateFolders.first(where: {
            var isDir: ObjCBool = false
            return fileManager.fileExists(atPath: $0.path, isDirectory: &isDir) && isDir.boolValue
        }),
        let enumerator = fileManager.enumerator(
            at: arcFolderUrl,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw NSError(domain: "ImportError", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Could not access Arc Place folder"])
        }

        var jsonFiles: [URL] = []
        while let fileUrl = enumerator.nextObject() as? URL {
            if fileUrl.pathExtension.lowercased() == "json" {
                jsonFiles.append(fileUrl)
            }
        }
        let totalFiles = jsonFiles.count
        timer.addTime("Count Files", Date().timeIntervalSince(startCountFiles))

        var committedFiles: [URL] = []
        var processedFiles = 0

        for fileUrl in jsonFiles {
            if cancelFlag.isCancelled { break }
            processedFiles += 1

            if processedFiles == 1 || processedFiles % importBatchSize == 0 || processedFiles == totalFiles {
                let ratio = totalFiles > 0 ? Double(processedFiles) / Double(totalFiles) : 1.0
                onProgress("Processing file \(processedFiles) of \(totalFiles)", 0.1 + ratio * 0.8, counters)
            }

            do {
                let startFileProcess = Date()
                let startRead = Date()
                let data = try Data(contentsOf: fileUrl)
                timer.addTime("Read File", Date().timeIntervalSince(startRead), parent: "Process File")

                let startParse = Date()
                guard let jsonObject = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw NSError(domain: "ImportError", code: 3,
                                  userInfo: [NSLocalizedDescriptionKey: "Expected a JSON object in Arc place file"])
                }

                var placeDict: [String: Any] = [:]
                placeDict["placeId"] = jsonObject["placeId"] as? String ?? fileUrl.deletingPathExtension().lastPathComponent
                placeDict["name"] = jsonObject["name"] as? String

                if let center = jsonObject["center"] as? [String: Any] {
                    placeDict["center"] = center
                }

                if let radius = jsonObject["radius"] as? [String: Any],
                   let mean = radius["mean"] as? Double {
                    placeDict["radius"] = (mean.isFinite && mean > 0) ? mean : 50.0
                } else {
                    placeDict["radius"] = 50.0
                }

                if let elevationValue = jsonObject["elevation"] as? Double {
                    placeDict["elevation"] = elevationValue
                } else if let elevationString = jsonObject["elevation"] as? String,
                          let elevationDouble = Double(elevationString) {
                    placeDict["elevation"] = elevationDouble
                }

                for field in ["streetAddress", "secondsFromGMT", "lastSaved",
                              "facebookPlaceId", "mapboxPlaceId",
                              "foursquareVenueId", "foursquareCategoryId"] {
                    if let value = jsonObject[field] {
                        placeDict[field] = value
                    }
                }
                if let googleId = jsonObject["googlePlaceId"] as? String, !googleId.isEmpty {
                    placeDict["googlePlacesId"] = googleId
                }
                if let googleCat = jsonObject["googlePrimaryType"] as? String, !googleCat.isEmpty {
                    placeDict["googlePlacesCategoryId"] = googleCat
                }
                if let mapboxCat = jsonObject["mapboxCategory"] as? String, !mapboxCat.isEmpty {
                    placeDict["mapboxCategoryId"] = mapboxCat
                }

                let cleanedData = try JSONSerialization.data(withJSONObject: [placeDict])
                let decoder = JSONDecoder()
                decoder.keyDecodingStrategy = .convertFromSnakeCase
                let places = try decoder.decode([Place].self, from: cleanedData)
                timer.addTime("Parse JSON", Date().timeIntervalSince(startParse), parent: "Process File")

                try processPlaces(places, options: options, placeIndex: &placeIndex, counters: &counters, timer: timer)
                committedFiles.append(fileUrl)
                timer.addTime("Process File", Date().timeIntervalSince(startFileProcess), parent: "Main Processing")
            } catch {
                onError(fileUrl.lastPathComponent, error.localizedDescription)
                continue
            }
        }

        timer.addTime("Main Processing", Date().timeIntervalSince(startImport))
        return committedFiles
    }

    nonisolated private static func importLife2GpxPlaces(
        options: ImportOptions,
        placeIndex: inout ImportPlaceIndex,
        counters: inout ImportCounters,
        cancelFlag: ImportCancelFlag,
        timer: PerformanceTimer,
        onProgress: @Sendable (String, Double, ImportCounters) -> Void,
        onError: @Sendable (String, String) -> Void
    ) throws -> [URL] {
        let startImport = Date()
        timer.addTime("Main Processing", 0)

        let startCountFiles = Date()
        let fileManager = FileManager.default
        let documentsUrl = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let importFolderUrl = documentsUrl.appendingPathComponent("Import")

        let fileUrls = try fileManager.contentsOfDirectory(
            at: importFolderUrl,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        let jsonFiles = fileUrls.filter { $0.pathExtension.lowercased() == "json" }
        let totalFiles = jsonFiles.count
        timer.addTime("Count Files", Date().timeIntervalSince(startCountFiles))

        var committedFiles: [URL] = []
        var processedFiles = 0

        for fileUrl in jsonFiles {
            if cancelFlag.isCancelled { break }
            processedFiles += 1

            let ratio = totalFiles > 0 ? Double(processedFiles) / Double(totalFiles) : 1.0
            onProgress("Processing file \(processedFiles) of \(totalFiles)", 0.1 + ratio * 0.8, counters)

            do {
                let startFileProcess = Date()
                let startRead = Date()
                let data = try Data(contentsOf: fileUrl)
                timer.addTime("Read File", Date().timeIntervalSince(startRead), parent: "Process File")

                let startParse = Date()
                let decoder = JSONDecoder()
                decoder.keyDecodingStrategy = .convertFromSnakeCase
                let places = try decoder.decode([Place].self, from: data)
                timer.addTime("Parse JSON", Date().timeIntervalSince(startParse), parent: "Process File")

                try processPlaces(places, options: options, placeIndex: &placeIndex, counters: &counters, timer: timer)
                committedFiles.append(fileUrl)
                timer.addTime("Process File", Date().timeIntervalSince(startFileProcess), parent: "Main Processing")
            } catch {
                onError(fileUrl.lastPathComponent, error.localizedDescription)
                continue
            }
        }

        timer.addTime("Main Processing", Date().timeIntervalSince(startImport))
        return committedFiles
    }
}
