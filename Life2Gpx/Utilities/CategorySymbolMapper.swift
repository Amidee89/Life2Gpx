import Foundation
import UIKit

struct CategoryMapping: Codable, Identifiable {
    let id: String
    var sfSymbol: String
    var emoji: String
    var label: String
    var foursquare: [String]
    var google: [String]
    var yelp: [String]
    var mapbox: [String]
    var here: [String]
    var osm: [String]
    var gaode: [String]
    var apple: [String]

    var displayIcon: String {
        if UIImage(systemName: sfSymbol) != nil {
            return sfSymbol
        }
        return emoji
    }

    var isSFSymbolValid: Bool {
        UIImage(systemName: sfSymbol) != nil
    }
}

struct CategoryIconOverride: Codable, Equatable {
    var sfSymbol: String
    var emoji: String
}

class CategorySymbolMapper: ObservableObject {
    static let shared = CategorySymbolMapper()

    @Published var mappings: [CategoryMapping] = []

    private let indexLock = NSLock()
    private var defaultMappingsById: [String: CategoryIconOverride] = [:]
    private var userOverrides: [String: CategoryIconOverride] = [:]

    private var foursquareIndex: [String: Int] = [:]
    private var googleIndex: [String: Int] = [:]
    private var yelpIndex: [String: Int] = [:]
    private var mapboxIndex: [String: Int] = [:]
    private var hereIndex: [String: Int] = [:]
    private var osmIndex: [String: Int] = [:]
    private var gaodeIndex: [String: Int] = [:]
    private var appleIndex: [String: Int] = [:]

    private var foursquareHexToNumeric: [String: String] = [:]

    private init() {
        loadFoursquareHexMapping()
        loadMappings()
        buildIndexes()
    }

    // MARK: - File Paths

    private var userOverridesURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Places/category-icons.json")
    }

    // MARK: - Loading

    private func loadFoursquareHexMapping() {
        guard let url = Bundle.main.url(forResource: "foursquare-personalization-apis-movement-sdk-categories", withExtension: "csv"),
              let content = try? String(contentsOf: url, encoding: .utf8) else { return }

        guard let numericUrl = Bundle.main.url(forResource: "foursquare-places-and-apiv3-categories", withExtension: "csv"),
              let numericContent = try? String(contentsOf: numericUrl, encoding: .utf8) else { return }

        var labelToNumericId: [String: String] = [:]
        for line in numericContent.components(separatedBy: .newlines).dropFirst() {
            let cols = parseCSVLine(line)
            guard cols.count >= 2 else { continue }
            let numericId = cols[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let label = cols[1].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !numericId.isEmpty, !label.isEmpty else { continue }
            labelToNumericId[label] = numericId
        }

        for line in content.components(separatedBy: .newlines).dropFirst() {
            let cols = parseCSVLine(line)
            guard cols.count >= 3 else { continue }
            let hexId = cols[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let label = cols[2].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !hexId.isEmpty, !label.isEmpty else { continue }
            if let numericId = labelToNumericId[label] {
                foursquareHexToNumeric[hexId] = numericId
            }
        }
    }

    private func loadBundleMappings() -> [CategoryMapping] {
        guard let url = Bundle.main.url(forResource: "symbol-map", withExtension: "json"),
              let data = try? Data(contentsOf: url) else {
            print("[CategorySymbolMapper] symbol-map.json not found in bundle")
            return []
        }

        do {
            return try JSONDecoder().decode([CategoryMapping].self, from: data)
        } catch {
            print("[CategorySymbolMapper] Failed to decode symbol-map.json: \(error)")
            return []
        }
    }

    /// Merges lightweight user icon overrides on top of bundled defaults so app updates to provider
    /// category IDs are always picked up while preserving user icon customizations.
    static func mergeOverrides(
        _ overrides: [String: CategoryIconOverride],
        onto defaults: [CategoryMapping]
    ) -> [CategoryMapping] {
        defaults.map { mapping in
            guard let override = overrides[mapping.id] else { return mapping }
            var updated = mapping
            updated.sfSymbol = override.sfSymbol
            updated.emoji = override.emoji
            return updated
        }
    }

    private func loadMappings() {
        let bundleMappings = loadBundleMappings()
        defaultMappingsById = Dictionary(
            uniqueKeysWithValues: bundleMappings.map {
                ($0.id, CategoryIconOverride(sfSymbol: $0.sfSymbol, emoji: $0.emoji))
            }
        )

        let (loadedOverrides, migratedFromLegacy) = loadUserOverrides(comparingAgainst: defaultMappingsById)
        userOverrides = loadedOverrides
        mappings = Self.mergeOverrides(userOverrides, onto: bundleMappings)
        print("[CategorySymbolMapper] Loaded \(mappings.count) mappings with \(userOverrides.count) user overrides")

        if migratedFromLegacy {
            saveUserOverrides()
        }
    }

    private func loadUserOverrides(
        comparingAgainst defaults: [String: CategoryIconOverride]
    ) -> ([String: CategoryIconOverride], Bool) {
        guard FileManager.default.fileExists(atPath: userOverridesURL.path),
              let data = try? Data(contentsOf: userOverridesURL) else {
            return ([:], false)
        }

        // Preferred compact diff format: [categoryId: { sfSymbol, emoji }]
        if let diff = try? JSONDecoder().decode([String: CategoryIconOverride].self, from: data) {
            return (diff, false)
        }

        // Legacy full-array format: extract only user icon diffs so bundle category IDs stay fresh.
        if let legacyMappings = try? JSONDecoder().decode([CategoryMapping].self, from: data) {
            var diff: [String: CategoryIconOverride] = [:]
            for item in legacyMappings {
                let candidate = CategoryIconOverride(sfSymbol: item.sfSymbol, emoji: item.emoji)
                if let def = defaults[item.id], def != candidate {
                    diff[item.id] = candidate
                }
            }
            return (diff, true)
        }

        return ([:], false)
    }

    // MARK: - Saving

    func saveUserOverrides() {
        let dirURL = userOverridesURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        if userOverrides.isEmpty {
            try? FileManager.default.removeItem(at: userOverridesURL)
            SettingsBackupManager.shared.scheduleAutoBackupIfNeeded()
            return
        }

        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(userOverrides)
            try data.write(to: userOverridesURL, options: .atomic)
            SettingsBackupManager.shared.scheduleAutoBackupIfNeeded()
            print("[CategorySymbolMapper] Saved \(userOverrides.count) user icon overrides to \(userOverridesURL.path)")
        } catch {
            print("[CategorySymbolMapper] Failed to save overrides: \(error)")
        }
    }

    func exportUserOverrides() -> [String: CategoryIconOverride] {
        return userOverrides
    }

    func applyUserOverrides(_ overrides: [String: CategoryIconOverride]) {
        var sanitized: [String: CategoryIconOverride] = [:]
        for (id, override) in overrides {
            if let def = defaultMappingsById[id], def != override {
                sanitized[id] = override
            } else if defaultMappingsById[id] == nil {
                sanitized[id] = override
            }
        }
        userOverrides = sanitized
        let bundleMappings = loadBundleMappings()
        mappings = Self.mergeOverrides(userOverrides, onto: bundleMappings)
        buildIndexes()
        saveUserOverrides()
    }

    func resetToDefaults() {
        try? FileManager.default.removeItem(at: userOverridesURL)
        userOverrides = [:]
        let bundleMappings = loadBundleMappings()
        defaultMappingsById = Dictionary(
            uniqueKeysWithValues: bundleMappings.map {
                ($0.id, CategoryIconOverride(sfSymbol: $0.sfSymbol, emoji: $0.emoji))
            }
        )
        mappings = bundleMappings
        buildIndexes()
        SettingsBackupManager.shared.scheduleAutoBackupIfNeeded()
    }

    func updateMapping(id: String, sfSymbol: String? = nil, emoji: String? = nil) {
        guard let idx = mappings.firstIndex(where: { $0.id == id }) else { return }
        if let sf = sfSymbol {
            mappings[idx].sfSymbol = sf
        }
        if let em = emoji {
            mappings[idx].emoji = em
        }
        let updated = CategoryIconOverride(sfSymbol: mappings[idx].sfSymbol, emoji: mappings[idx].emoji)
        if defaultMappingsById[id] == updated {
            userOverrides.removeValue(forKey: id)
        } else {
            userOverrides[id] = updated
        }
        buildIndexes()
        saveUserOverrides()
    }

    // MARK: - Index Building

    private func buildIndexes() {
        indexLock.withLock {
            foursquareIndex = [:]
            googleIndex = [:]
            yelpIndex = [:]
            mapboxIndex = [:]
            hereIndex = [:]
            osmIndex = [:]
            gaodeIndex = [:]
            appleIndex = [:]

            for (idx, entry) in mappings.enumerated() {
                for id in entry.foursquare { foursquareIndex[id] = idx }
                for id in entry.google { googleIndex[id] = idx }
                for id in entry.yelp { yelpIndex[id] = idx }
                for id in entry.mapbox { mapboxIndex[id] = idx }
                for id in entry.here { hereIndex[id] = idx }
                for id in entry.osm { osmIndex[id] = idx }
                for id in entry.gaode { gaodeIndex[id] = idx }
                for id in entry.apple { appleIndex[id] = idx }
            }
        }
    }

    // MARK: - Resolution

    func resolveIcon(provider: PlaceProvider, categoryIds: [String]) -> String? {
        guard !categoryIds.isEmpty else { return nil }

        let (entry, _) = indexLock.withLock { () -> (CategoryMapping?, Bool) in
            let index: [String: Int]
            switch provider {
            case .foursquare: index = foursquareIndex
            case .google: index = googleIndex
            case .yelp: index = yelpIndex
            case .mapbox: index = mapboxIndex
            case .here: index = hereIndex
            case .openStreetMap: index = osmIndex
            case .gaode: index = gaodeIndex
            case .apple: index = appleIndex
            }

            let effectiveIds: [String]
            if provider == .foursquare {
                effectiveIds = categoryIds.flatMap { id -> [String] in
                    var ids = [id]
                    if let numericId = foursquareHexToNumeric[id] {
                        ids.append(numericId)
                    }
                    return ids
                }
            } else if provider == .apple {
                effectiveIds = categoryIds.flatMap { id -> [String] in
                    var ids = [id]
                    var cleaned = id
                    if cleaned.hasPrefix("MKPOICategory") {
                        cleaned = String(cleaned.dropFirst("MKPOICategory".count))
                    }
                    if let firstChar = cleaned.first {
                        let normalized = firstChar.lowercased() + cleaned.dropFirst()
                        if !ids.contains(normalized) {
                            ids.append(normalized)
                        }
                    }
                    return ids
                }
            } else {
                effectiveIds = categoryIds
            }

            for catId in effectiveIds {
                if let entryIdx = index[catId], entryIdx < mappings.count {
                    return (mappings[entryIdx], true)
                }
            }
            return (nil, false)
        }

        guard let entry else { return nil }
        if UIImage(systemName: entry.sfSymbol) != nil {
            return entry.sfSymbol
        }
        if !entry.emoji.isEmpty {
            return entry.emoji
        }
        return nil
    }


    // MARK: - CSV Parsing (for Foursquare hex mapping)

    private func parseCSVLine(_ line: String) -> [String] {
        var fields: [String] = []
        var current = ""
        var inQuotes = false

        for char in line {
            if char == "\"" {
                inQuotes.toggle()
            } else if char == "," && !inQuotes {
                fields.append(current)
                current = ""
            } else {
                current.append(char)
            }
        }
        fields.append(current)
        return fields
    }
}
