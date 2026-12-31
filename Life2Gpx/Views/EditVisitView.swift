import SwiftUI
import CoreLocation
import MapKit
import CoreGPX

struct EditVisitView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.duoLayoutMetrics) private var duoMetrics
    @Environment(\.duoDismiss) private var duoDismiss
    let timelineObject: TimelineObject
    var onSave: (Place?, Bool) -> Void
    var customSaveAction: ((_ updatedWaypoint: GPXWaypoint, _ place: Place?, _ wasUnknown: Bool) -> Void)? = nil
    var navigationTitleText: String = "Edit Visit"
    let fileDate: Date
    
    @State private var selectedPlace: Place?
    @State private var nearbyPlaces: [Place] = []
    @State private var searchText: String = ""
    @State private var showingNewPlaceSheet = false
    @State private var draftPlaceFromVisit: Place?
    @State private var showingEditPlaceSheet = false
    @State private var region: MKCoordinateRegion = MKCoordinateRegion()
    @State private var mapCameraPosition: MapCameraPosition = .automatic
    @State private var visitDate: Date
    @State private var latitudeString: String = ""
    @State private var longitudeString: String = ""
    @State private var elevationString: String = ""
    @State private var showingDeleteConfirmation = false
    @State private var workingWaypoint: GPXWaypoint?
    @State private var showingPlaceSearch = false
    @State private var showingNewPlaceFromSearch = false
    @State private var pendingSearchResult: PlaceSearchResult?
    @State private var wasOriginallyUnknown: Bool = false
    @State private var showingSecondsPicker = false
    @State private var editedExtensions: [String: String] = [:]
    @State private var showingAllExtensions = false
    @State private var isLookingUpAddress = false
    @State private var hasLoadedInitialPlace = false
    @State private var showLocalSaveError = false
    @State private var localSaveErrorMessage = ""
    @State private var isSaving = false
    @FocusState private var isInputActive: Bool
    @State private var selectedTab: EditVisitTab = .place
    
    enum EditVisitTab: String, CaseIterable {
        case place = "Place"
        case gpxInfo = "GPX Information"
    }
    
    @State private var showingRadiusIncreaseAlert = false
    @State private var requiredRadius: Double = 0.0
    @State private var radiusIncreaseWarning: String? = nil
    
    private var originalLatitude: Double?
    private var originalLongitude: Double?
    private var originalElevation: Double?
    private var originalTime: Date?
    private var originalWaypoint: GPXWaypoint?
    
    
    private var hasVisibleExtensions: Bool {
        if showingAllExtensions { return true }
        let settings = SettingsManager.shared.gpxExportSettings.waypoints
        for key in GPXExtensionKey.waypointCases {
            if settings.extensions[key.rawValue]?.visible == true {
                return true
            }
        }
        return false
    }
    
    init(timelineObject: TimelineObject, fileDate: Date, navigationTitleText: String = "Edit Visit", onSave: @escaping (Place?, Bool) -> Void, customSaveAction: ((_ updatedWaypoint: GPXWaypoint, _ place: Place?, _ wasUnknown: Bool) -> Void)? = nil) {
        self.timelineObject = timelineObject
        self.fileDate = fileDate
        self.navigationTitleText = navigationTitleText
        self.onSave = onSave
        self.customSaveAction = customSaveAction
        
        // Store the original waypoint and its values
        if let firstPoint = timelineObject.points.first {
            self.originalWaypoint = firstPoint
        }
        
        _wasOriginallyUnknown = State(initialValue: timelineObject.isUnknownPlace)
        
        _visitDate = State(initialValue: timelineObject.startDate ?? Date())
        _latitudeString = State(initialValue: String(format: "%.6f", self.originalWaypoint?.latitude ?? 0))
        _longitudeString = State(initialValue: String(format: "%.6f", self.originalWaypoint?.longitude ?? 0))
        if let ele = self.originalWaypoint?.elevation {
            _elevationString = State(initialValue: String(format: "%.1f", ele))
        } else {
            _elevationString = State(initialValue: "")
        }
        
        var extDict = [String: String]()
        if let extensions = self.originalWaypoint?.extensions {
            for child in extensions.children {
                if let text = child.text {
                    extDict[child.name] = text
                }
            }
        }
        if extDict[GPXExtensionKey.timezoneOffset.rawValue] == nil {
            extDict[GPXExtensionKey.timezoneOffset.rawValue] = String(TimeZone.current.secondsFromGMT())
        }
        _editedExtensions = State(initialValue: extDict)
        
        // Create a working copy of the waypoint (but need to assign it in onAppear)
        _workingWaypoint = State(initialValue: nil)
    }

    private var currentCoordinate: CLLocationCoordinate2D? {
        guard let waypoint = workingWaypoint else { return nil }
        return CLLocationCoordinate2D(
            latitude: waypoint.latitude ?? 0,
            longitude: waypoint.longitude ?? 0
        )
    }

    private var filteredPlaces: [Place] {
        guard let coordinate = currentCoordinate else { return [] }
        
        let allPlaces = searchText.isEmpty ? nearbyPlaces : PlaceManager.shared.getAllPlaces()
        let filtered = searchText.isEmpty ? allPlaces : allPlaces.filter {
            $0.name.matchesLiberalSearch(searchText) ||
            ($0.streetAddress?.matchesLiberalSearch(searchText) ?? false)
        }
        
        return filtered
            .sorted { place1, place2 in
                if place1 == selectedPlace { return true }
                if place2 == selectedPlace { return false }
                return coordinate.distance(to: place1.centerCoordinate) < coordinate.distance(to: place2.centerCoordinate)
            }
            .prefix(SettingsManager.shared.findClosePlacesLimit)
            .map { $0 }
    }

    private func formattedDistance(to place: Place) -> String {
        guard let coordinate = currentCoordinate else { return "" }
        let distance = coordinate.distance(to: place.centerCoordinate)
        if distance < 1000 {
            return String(format: "%.0f m", distance)
        } else {
            return String(format: "%.1f km", distance / 1000)
        }
    }
    
    private func dismissView() {
        if let duoDismiss {
            duoDismiss()
        } else {
            dismiss()
        }
    }

    var body: some View {
        ZStack {
            if duoMetrics.isSideBySide {
                DuoMapSplitView(mapIgnoresTopSafeArea: true) {
                    visitMapView
                } content: {
                    editVisitNavigationContent
                }
            } else {
                editVisitNavigationContent
            }
        }
        .duoSheet(isPresented: $showingNewPlaceSheet, style: .fullDuoSplit) {
            if let coordinate = currentCoordinate {
                let initialElevation = timelineObject.points.first?.elevation
                let existingVisitAddress = editedExtensions[GPXExtensionKey.address.rawValue] ?? originalWaypoint?.extensions?[GPXExtensionKey.address.rawValue].text

                EditPlaceView(
                    place: Place(
                        placeId: UUID().uuidString,
                        name: "",
                        center: Center(
                            latitude: coordinate.latitude,
                            longitude: coordinate.longitude
                        ),
                        radius: Double(SettingsManager.shared.defaultNewPlaceRadius),
                        streetAddress: existingVisitAddress,
                        secondsFromGMT: TimeZone.current.secondsFromGMT(),
                        elevation: initialElevation
                    ),
                    isNewPlace: true,
                    isFromEditVisit: true,
                    onSave: { newPlace in
                        // Set the new place as the currently selected place
                        self.selectedPlace = newPlace
                        
                        // Refresh nearby places list
                        if let coordinate = self.currentCoordinate {
                            self.nearbyPlaces = PlaceManager.shared.findClosePlaces(to: coordinate)
                        }
                        
                        // Dismiss the new place sheet
                        self.showingNewPlaceSheet = false
                    }
                )
            }
        }
        .duoSheet(item: $draftPlaceFromVisit, style: .fullDuoSplit) { draftPlace in
            EditPlaceView(
                place: draftPlace,
                isNewPlace: true,
                isFromEditVisit: true,
                onSave: { newPlace in
                    self.selectedPlace = newPlace
                    if let coordinate = self.currentCoordinate {
                        self.nearbyPlaces = PlaceManager.shared.findClosePlaces(to: coordinate)
                    }
                    self.draftPlaceFromVisit = nil
                }
            )
        }
        .duoSheet(isPresented: $showingEditPlaceSheet, style: .fullDuoSplit) {
            if let place = selectedPlace {
                EditPlaceView(
                    place: place,
                    isFromEditVisit: true,
                    onSave: { updatedPlace in
                        selectedPlace = updatedPlace
                        if let coordinate = self.currentCoordinate {
                            self.nearbyPlaces = PlaceManager.shared.findClosePlaces(to: coordinate)
                        }
                    },
                    onDelete: {
                        selectedPlace = nil
                        if let coordinate = self.currentCoordinate {
                            self.nearbyPlaces = PlaceManager.shared.findClosePlaces(to: coordinate)
                        }
                    }
                )
            }
        }
        .duoSheet(isPresented: $showingNewPlaceFromSearch, style: .fullDuoSplit) {
            if let result = pendingSearchResult, currentCoordinate != nil {
                let initialElevation = timelineObject.points.first?.elevation
                let finalAddress = computeNewPlaceAddress(forSearchResult: result)

                EditPlaceView(
                    place: Place(
                        placeId: UUID().uuidString,
                        name: result.name,
                        center: Center(latitude: result.latitude, longitude: result.longitude),
                        radius: Double(SettingsManager.shared.defaultNewPlaceRadius),
                        streetAddress: finalAddress,
                        secondsFromGMT: TimeZone.current.secondsFromGMT(),
                        mapboxPlaceId: result.provider == .mapbox ? result.id : nil,
                        mapboxCategoryId: result.provider == .mapbox ? result.primaryCategoryId : nil,
                        foursquareVenueId: result.provider == .foursquare ? result.id : nil,
                        foursquareCategoryId: result.provider == .foursquare ? result.primaryCategoryId : nil,
                        googlePlacesId: result.provider == .google ? result.id : nil,
                        googlePlacesCategoryId: result.provider == .google ? result.primaryCategoryId : nil,
                        yelpId: result.provider == .yelp ? result.id : nil,
                        yelpCategoryId: result.provider == .yelp ? result.primaryCategoryId : nil,
                        applePlaceId: result.provider == .apple ? result.id : nil,
                        appleCategoryId: result.provider == .apple ? result.primaryCategoryId : nil,
                        osmNodeId: result.provider == .openStreetMap ? result.id : nil,
                        osmCategoryId: result.provider == .openStreetMap ? result.primaryCategoryId : nil,
                        herePlaceId: result.provider == .here ? result.id : nil,
                        hereCategoryId: result.provider == .here ? result.primaryCategoryId : nil,
                        gaodePlaceId: result.provider == .gaode ? result.id : nil,
                        gaodeCategoryId: result.provider == .gaode ? result.primaryCategoryId : nil,
                        customIcon: result.resolvedIcon,
                        elevation: initialElevation
                    ),
                    isNewPlace: true,
                    isFromEditVisit: true,
                    onSave: { newPlace in
                        self.selectedPlace = newPlace
                        if let coord = self.currentCoordinate {
                            self.nearbyPlaces = PlaceManager.shared.findClosePlaces(to: coord)
                        }
                        self.showingNewPlaceFromSearch = false
                    }
                )
            }
        }
        .alert(
            "Are you sure you want to delete this visit?",
            isPresented: $showingDeleteConfirmation
        ) {
            Button("Delete Visit", role: .destructive) {
                if let originalWaypoint = self.originalWaypoint {
                    GPXManager.shared.deleteWaypoint(originalWaypoint: originalWaypoint, forDate: fileDate) { success in
                        if success {
                            NotificationManager.shared.cancelUnknownPlaceNotification(forWaypointTime: originalWaypoint.time)
                            onSave(nil, false)
                            dismissView()
                        } else {
                            localSaveErrorMessage = "Failed to delete visit from GPX file."
                            showLocalSaveError = true
                        }
                    }
                } else {
                    dismissView()
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .errorBanner(isPresented: $showLocalSaveError, message: localSaveErrorMessage)
        .alert(
            "Increase Place Radius?",
            isPresented: $showingRadiusIncreaseAlert
        ) {
            Button("Yes") {
                performSave(updatePlaceRadius: true)
            }
            Button("No") {
                performSave(updatePlaceRadius: false)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let warning = radiusIncreaseWarning {
                Text("The visit location is outside the radius of the place.\n\nWarning: \(warning)\n\nDo you want to increase the radius to include this visit?")
            } else {
                Text("The visit location is outside the radius of the place. Do you want to increase the radius to include this visit?")
            }
        }
        .onAppear {
            // Create a deep copy of the waypoint for editing
            if let firstPoint = timelineObject.points.first {
                self.workingWaypoint = GPXUtils.deepCopyPoint(firstPoint)
            }
            
            if let coordinate = currentCoordinate {
                let initialRegion = MKCoordinateRegion(
                    center: CoordinateConverter.forMapDisplay(coordinate),
                    span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)
                )
                region = initialRegion
                mapCameraPosition = .region(initialRegion)
                
                nearbyPlaces = PlaceManager.shared.findClosePlaces(to: coordinate)
                
                let allPlaces = PlaceManager.shared.getAllPlaces()
                let waypointPlaceId = self.originalWaypoint?.extensions?["PlaceId"].text
                
                if let waypointPlaceId = waypointPlaceId,
                   let matchingPlace = allPlaces.first(where: { $0.placeId == waypointPlaceId || ($0.previousIds?.contains(waypointPlaceId) ?? false) }) {
                    selectedPlace = matchingPlace
                } else if waypointPlaceId == "-1" {
                    selectedPlace = Place(
                        placeId: "-1",
                        name: timelineObject.name ?? self.originalWaypoint?.name ?? "",
                        center: Center(latitude: coordinate.latitude, longitude: coordinate.longitude),
                        radius: Double(SettingsManager.shared.defaultNewPlaceRadius),
                        streetAddress: self.originalWaypoint?.extensions?["Address"].text,
                        secondsFromGMT: TimeZone.current.secondsFromGMT(),
                        facebookPlaceId: self.originalWaypoint?.extensions?["FacebookPlaceId"].text,
                        mapboxPlaceId: self.originalWaypoint?.extensions?["MapboxPlaceId"].text,
                        mapboxCategoryId: self.originalWaypoint?.extensions?["MapboxCategoryId"].text,
                        foursquareVenueId: self.originalWaypoint?.extensions?["FoursquareVenueId"].text,
                        foursquareCategoryId: self.originalWaypoint?.extensions?["FoursquareCategoryId"].text,
                        googlePlacesId: self.originalWaypoint?.extensions?["GooglePlacesId"].text,
                        googlePlacesCategoryId: self.originalWaypoint?.extensions?["GooglePlacesCategoryId"].text,
                        yelpId: self.originalWaypoint?.extensions?["YelpId"].text,
                        yelpCategoryId: self.originalWaypoint?.extensions?["YelpCategoryId"].text,
                        applePlaceId: self.originalWaypoint?.extensions?["ApplePlaceId"].text,
                        appleCategoryId: self.originalWaypoint?.extensions?["AppleCategoryId"].text,
                        osmNodeId: self.originalWaypoint?.extensions?["OsmNodeId"].text,
                        osmCategoryId: self.originalWaypoint?.extensions?["OsmCategoryId"].text,
                        herePlaceId: self.originalWaypoint?.extensions?["HerePlaceId"].text,
                        hereCategoryId: self.originalWaypoint?.extensions?["HereCategoryId"].text,
                        gaodePlaceId: self.originalWaypoint?.extensions?["GaodePlaceId"].text,
                        gaodeCategoryId: self.originalWaypoint?.extensions?["GaodeCategoryId"].text,
                        customIcon: self.originalWaypoint?.symbol,
                        elevation: self.originalWaypoint?.elevation
                    )
                } else if let visitName = timelineObject.name {
                    selectedPlace = nearbyPlaces.first { $0.name == visitName }
                }
                DispatchQueue.main.async {
                    hasLoadedInitialPlace = true
                }
            } else {
                hasLoadedInitialPlace = true
            }
        }
        .onChange(of: selectedPlace) { _, newPlace in
            if hasLoadedInitialPlace {
                let placeRelatedKeys = [
                    GPXExtensionKey.placeId.rawValue,
                    GPXExtensionKey.address.rawValue,
                    GPXExtensionKey.facebookPlaceId.rawValue,
                    GPXExtensionKey.mapboxPlaceId.rawValue,
                    GPXExtensionKey.mapboxCategoryId.rawValue,
                    GPXExtensionKey.foursquareVenueId.rawValue,
                    GPXExtensionKey.foursquareCategoryId.rawValue,
                    GPXExtensionKey.googlePlacesId.rawValue,
                    GPXExtensionKey.googlePlacesCategoryId.rawValue,
                    GPXExtensionKey.yelpId.rawValue,
                    GPXExtensionKey.yelpCategoryId.rawValue,
                    GPXExtensionKey.applePlaceId.rawValue,
                    GPXExtensionKey.appleCategoryId.rawValue,
                    GPXExtensionKey.osmNodeId.rawValue,
                    GPXExtensionKey.osmCategoryId.rawValue,
                    GPXExtensionKey.herePlaceId.rawValue,
                    GPXExtensionKey.hereCategoryId.rawValue,
                    GPXExtensionKey.gaodePlaceId.rawValue,
                    GPXExtensionKey.gaodeCategoryId.rawValue
                ]
                
                for key in placeRelatedKeys {
                    editedExtensions.removeValue(forKey: key)
                }
                
                if let place = newPlace {
                    workingWaypoint?.name = place.name
                    workingWaypoint?.symbol = place.customIcon
                    editedExtensions[GPXExtensionKey.placeId.rawValue] = place.placeId
                    if let address = place.streetAddress, !address.isEmpty { editedExtensions[GPXExtensionKey.address.rawValue] = address }
                    if let fbId = place.facebookPlaceId, !fbId.isEmpty { editedExtensions[GPXExtensionKey.facebookPlaceId.rawValue] = fbId }
                    if let mapboxId = place.mapboxPlaceId, !mapboxId.isEmpty { editedExtensions[GPXExtensionKey.mapboxPlaceId.rawValue] = mapboxId }
                    if let mapboxCat = place.mapboxCategoryId, !mapboxCat.isEmpty { editedExtensions[GPXExtensionKey.mapboxCategoryId.rawValue] = mapboxCat }
                    if let foursquareId = place.foursquareVenueId, !foursquareId.isEmpty { editedExtensions[GPXExtensionKey.foursquareVenueId.rawValue] = foursquareId }
                    if let categoryId = place.foursquareCategoryId, !categoryId.isEmpty { editedExtensions[GPXExtensionKey.foursquareCategoryId.rawValue] = categoryId }
                    if let googleId = place.googlePlacesId, !googleId.isEmpty { editedExtensions[GPXExtensionKey.googlePlacesId.rawValue] = googleId }
                    if let googleCat = place.googlePlacesCategoryId, !googleCat.isEmpty { editedExtensions[GPXExtensionKey.googlePlacesCategoryId.rawValue] = googleCat }
                    if let yelpId = place.yelpId, !yelpId.isEmpty { editedExtensions[GPXExtensionKey.yelpId.rawValue] = yelpId }
                    if let yelpCat = place.yelpCategoryId, !yelpCat.isEmpty { editedExtensions[GPXExtensionKey.yelpCategoryId.rawValue] = yelpCat }
                    if let appleId = place.applePlaceId, !appleId.isEmpty { editedExtensions[GPXExtensionKey.applePlaceId.rawValue] = appleId }
                    if let appleCat = place.appleCategoryId, !appleCat.isEmpty { editedExtensions[GPXExtensionKey.appleCategoryId.rawValue] = appleCat }
                    if let osmId = place.osmNodeId, !osmId.isEmpty { editedExtensions[GPXExtensionKey.osmNodeId.rawValue] = osmId }
                    if let osmCat = place.osmCategoryId, !osmCat.isEmpty { editedExtensions[GPXExtensionKey.osmCategoryId.rawValue] = osmCat }
                    if let hereId = place.herePlaceId, !hereId.isEmpty { editedExtensions[GPXExtensionKey.herePlaceId.rawValue] = hereId }
                    if let hereCat = place.hereCategoryId, !hereCat.isEmpty { editedExtensions[GPXExtensionKey.hereCategoryId.rawValue] = hereCat }
                    if let gaodeId = place.gaodePlaceId, !gaodeId.isEmpty { editedExtensions[GPXExtensionKey.gaodePlaceId.rawValue] = gaodeId }
                    if let gaodeCat = place.gaodeCategoryId, !gaodeCat.isEmpty { editedExtensions[GPXExtensionKey.gaodeCategoryId.rawValue] = gaodeCat }
                } else {
                    workingWaypoint?.name = nil
                    workingWaypoint?.symbol = nil
                }
            }

            if let place = newPlace, let coordinate = currentCoordinate {
                let displayCoord = CoordinateConverter.forMapDisplay(coordinate)
                let displayPlace = CoordinateConverter.forMapDisplay(place.centerCoordinate)
                let radiusInDegrees = (place.radius * 2.2) / 111000.0
                let minimumSpan = 0.005 
                
                let latDelta = min(180.0, max(
                    abs(displayCoord.latitude - displayPlace.latitude) * 2.2,
                    radiusInDegrees,
                    minimumSpan
                ))
                let lonDelta = min(360.0, max(
                    abs(displayCoord.longitude - displayPlace.longitude) * 2.2,
                    radiusInDegrees,
                    minimumSpan
                ))
                
                let center = CLLocationCoordinate2D(
                    latitude: (displayCoord.latitude + displayPlace.latitude) / 2,
                    longitude: (displayCoord.longitude + displayPlace.longitude) / 2
                )
                
                let newRegion = MKCoordinateRegion(
                    center: center,
                    span: MKCoordinateSpan(
                        latitudeDelta: latDelta,
                        longitudeDelta: lonDelta
                    )
                )
                region = newRegion
                mapCameraPosition = .region(newRegion)
            }
        }
    }

    // MARK: - Extracted Subviews

    private func computeNewPlaceAddress(forSearchResult result: PlaceSearchResult?) -> String? {
        let existingVisitAddress = editedExtensions[GPXExtensionKey.address.rawValue] ?? originalWaypoint?.extensions?[GPXExtensionKey.address.rawValue].text
        guard let result = result else {
            return (existingVisitAddress?.isEmpty == false) ? existingVisitAddress : nil
        }
        let providerAddress = result.address
        if SettingsManager.shared.overwriteExistingAddressOnNewPlaceCreation {
            if let addr = providerAddress, !addr.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines).isEmpty {
                return addr
            }
            return (existingVisitAddress?.isEmpty == false) ? existingVisitAddress : nil
        } else {
            if let existing = existingVisitAddress, !existing.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines).isEmpty {
                return existing
            }
            return (providerAddress?.isEmpty == false) ? providerAddress : nil
        }
    }

    private func lookupAddressForVisit(completion: (() -> Void)? = nil) {
        guard let coord = currentCoordinate else {
            completion?()
            return
        }
        isLookingUpAddress = true
        Task {
            let address = await AddressLookupService.reverseGeocode(coordinate: coord)
            await MainActor.run {
                if let address = address {
                    editedExtensions[GPXExtensionKey.address.rawValue] = address
                }
                isLookingUpAddress = false
                completion?()
            }
        }
    }

    private func performSave(updatePlaceRadius: Bool = false) {
        guard !isSaving else { return }
        isSaving = true
        if (editedExtensions[GPXExtensionKey.address.rawValue]?.isEmpty ?? true) &&
            SettingsManager.shared.autoReverseLookupUnknownVisits &&
            (selectedPlace == nil || selectedPlace?.placeId == "-1") {
            lookupAddressForVisit {
                self.completePerformSave(updatePlaceRadius: updatePlaceRadius)
            }
            return
        }
        completePerformSave(updatePlaceRadius: updatePlaceRadius)
    }

    private func completePerformSave(updatePlaceRadius: Bool = false) {
        guard let waypoint = workingWaypoint else {
            isSaving = false
            return
        }
        
        waypoint.extensions = nil
        let nonEmptyExtensions = editedExtensions.filter { !$0.value.isEmpty }
        if !nonEmptyExtensions.isEmpty {
            let newExtensions = GPXExtensions()
            newExtensions.append(at: nil, contents: nonEmptyExtensions)
            waypoint.extensions = newExtensions
        }
        
        var finalPlace = selectedPlace
        
        if updatePlaceRadius, let place = finalPlace, place.placeId != "-1" {
            let updatedPlace = Place(
                placeId: place.placeId,
                name: place.name,
                center: place.center,
                radius: requiredRadius,
                streetAddress: place.streetAddress,
                secondsFromGMT: place.secondsFromGMT,
                lastSaved: place.lastSaved,
                facebookPlaceId: place.facebookPlaceId,
                mapboxPlaceId: place.mapboxPlaceId,
                mapboxCategoryId: place.mapboxCategoryId,
                foursquareVenueId: place.foursquareVenueId,
                foursquareCategoryId: place.foursquareCategoryId,
                googlePlacesId: place.googlePlacesId,
                googlePlacesCategoryId: place.googlePlacesCategoryId,
                yelpId: place.yelpId,
                yelpCategoryId: place.yelpCategoryId,
                applePlaceId: place.applePlaceId,
                appleCategoryId: place.appleCategoryId,
                osmNodeId: place.osmNodeId,
                osmCategoryId: place.osmCategoryId,
                herePlaceId: place.herePlaceId,
                hereCategoryId: place.hereCategoryId,
                gaodePlaceId: place.gaodePlaceId,
                gaodeCategoryId: place.gaodeCategoryId,
                previousIds: place.previousIds,
                lastVisited: place.lastVisited,
                isFavorite: place.isFavorite,
                customIcon: place.customIcon,
                elevation: place.elevation,
                perimeterPolygonPoints: place.perimeterPolygonPoints,
                isActive: place.isActive
            )
            do {
                try PlaceManager.shared.editPlace(original: place, edited: updatedPlace)
                finalPlace = updatedPlace
                selectedPlace = updatedPlace
            } catch {
                print("Failed to update place radius: \(error)")
                let msg = "Failed to update place radius: \(error.localizedDescription)"
                localSaveErrorMessage = msg
                showLocalSaveError = true
                NotificationCenter.default.post(name: .gpxSaveFailed, object: nil, userInfo: ["message": msg])
            }
        }
        
        // Preserve manual GPX Information edits; only ensure place name/symbol are set if missing when a place is selected
        let finalWaypoint = waypoint
        if let place = finalPlace {
            if (finalWaypoint.name ?? "").isEmpty {
                finalWaypoint.name = place.name
            }
            if (finalWaypoint.symbol ?? "").isEmpty, let icon = place.customIcon {
                finalWaypoint.symbol = icon
            }
        }
        
        NotificationManager.shared.cancelUnknownPlaceNotification(forWaypointTime: self.originalWaypoint?.time)
        
        if let customSave = customSaveAction {
            isSaving = false
            customSave(finalWaypoint, finalPlace, wasOriginallyUnknown)
            dismissView()
        } else if let originalWaypoint = self.originalWaypoint {
            GPXManager.shared.updateWaypoint(originalWaypoint: originalWaypoint, updatedWaypoint: finalWaypoint, forDate: fileDate) { success, errorMsg in
                self.isSaving = false
                if success {
                    self.timelineObject.startDate = self.visitDate
                    self.onSave(finalPlace, self.wasOriginallyUnknown)
                    self.dismissView()
                } else {
                    let msg = errorMsg ?? "Failed to save visit to GPX file."
                    self.localSaveErrorMessage = msg
                    self.showLocalSaveError = true
                    NotificationCenter.default.post(name: .gpxSaveFailed, object: nil, userInfo: ["message": msg])
                }
            }
        } else {
            isSaving = false
            onSave(finalPlace, wasOriginallyUnknown)
            dismissView()
        }
    }

    private var editVisitNavigationContent: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Tab", selection: $selectedTab) {
                    Text("Place").tag(EditVisitTab.place)
                    Text("GPX Information").tag(EditVisitTab.gpxInfo)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)
                .background(Color(UIColor.systemGroupedBackground))
                
                List {
                    if hasOutdatedPlaceInfo, let place = selectedPlace {
                        Section {
                            Button(action: {
                                updateAllFieldsFromPlace(place)
                            }) {
                                HStack {
                                    Image(systemName: "arrow.up.circle.fill")
                                        .font(.headline)
                                        .foregroundColor(.blue)
                                    Text("Update all place info")
                                        .bold()
                                        .foregroundColor(.blue)
                                    Spacer()
                                }
                            }
                        }
                        .listRowBackground(Color.blue.opacity(0.1))
                    }

                    if selectedTab == .gpxInfo {
                        if currentCoordinate != nil {
                            Section("Visit Details") {
                                Toggle("Show all fields and extensions", isOn: $showingAllExtensions.animation())
                                    .padding(.vertical, 8)

                                HStack {
                                    DatePicker("Date",
                                         selection: $visitDate,
                                         displayedComponents: [.date])
                                }
                                
                                HStack {
                                    DatePicker("Time",
                                         selection: $visitDate,
                                         displayedComponents: [.hourAndMinute])
                                    
                                    let seconds = calendar.component(.second, from: visitDate)
                                    Text(":")
                                        .font(.system(size: 17, weight: .regular))
                                    
                                    Button(action: {
                                        showingSecondsPicker = true
                                    }) {
                                        Text(String(format: "%02d", seconds))
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .background(Color(UIColor.tertiarySystemFill))
                                            .cornerRadius(6)
                                            .foregroundColor(.primary)
                                    }
                                    .popover(isPresented: $showingSecondsPicker) {
                                        Picker("Seconds", selection: Binding(
                                            get: { seconds },
                                            set: { newSeconds in
                                                var components = calendar.dateComponents(
                                                    [.year, .month, .day, .hour, .minute],
                                                    from: visitDate
                                                )
                                                components.second = newSeconds
                                                
                                                if let newDate = calendar.date(from: components) {
                                                    visitDate = newDate
                                                    if let waypoint = workingWaypoint {
                                                        waypoint.time = newDate
                                                    }
                                                }
                                            }
                                        )) {
                                            ForEach(0..<60) { second in
                                                Text(String(format: "%02d", second)).tag(second)
                                            }
                                        }
                                        .pickerStyle(.wheel)
                                        .labelsHidden()
                                        .frame(width: 80, height: 120)
                                        .padding(.vertical, 16)
                                        .padding(.horizontal, 8)
                                        .presentationCompactAdaptation(.popover)
                                    }
                                }
                                
                                HStack {
                                    Text("Timezone")
                                    Spacer()
                                    let binding = Binding<String>(
                                        get: { editedExtensions[GPXExtensionKey.timezoneOffset.rawValue] ?? "" },
                                        set: { editedExtensions[GPXExtensionKey.timezoneOffset.rawValue] = $0 }
                                    )
                                    SimpleTimezoneEditor(secondsOffsetString: binding, referenceDate: visitDate)
                                }
                                
                                LabeledContent("Latitude:") {
                                    TextField("", text: $latitudeString)
                                        .keyboardType(.numbersAndPunctuation)
                                        .focused($isInputActive)
                                        .multilineTextAlignment(.trailing)
                                }
                                
                                LabeledContent("Longitude:") {
                                    TextField("", text: $longitudeString)
                                        .keyboardType(.numbersAndPunctuation)
                                        .focused($isInputActive)
                                        .multilineTextAlignment(.trailing)
                                }
                                
                                LabeledContent("Elevation (m):") {
                                    TextField("", text: $elevationString)
                                        .keyboardType(.numbersAndPunctuation)
                                        .focused($isInputActive)
                                        .multilineTextAlignment(.trailing)
                                }
                                
                                basicFieldsList
                                
                                if hasVisibleExtensions {
                                    Text("Extensions")
                                        .bold()
                                        .frame(maxWidth: .infinity, alignment: .center)
                                        .padding(.top, 12)
                                        .padding(.bottom, 4)
                                        
                                    extensionsList
                                }
                            }
                        }
                    } else {
                        placeDetailsSection
                        
                        if let coordinate = currentCoordinate {
                            changePlaceSection(coordinate: coordinate)
                        }
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    if showingPlaceSearch {
                        Color.clear.frame(height: 100)
                    }
                }
            }
            .navigationTitle(navigationTitleText)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") {
                        dismissView()
                    }
                    .disabled(isSaving)
                }
                if customSaveAction == nil {
                    ToolbarItem(placement: .principal) {
                        Button(action: {
                            showingDeleteConfirmation = true
                        }) {
                            Image(systemName: "trash")
                                .foregroundColor(.red)
                        }
                        .disabled(isSaving)
                    }
                }
                
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Save") {
                        guard !isSaving, let waypoint = workingWaypoint else { return }
                        guard let newLat = latitudeString.parsedDecimalDouble(), newLat >= -90, newLat <= 90 else {
                            localSaveErrorMessage = "Invalid latitude. Please enter a number between -90 and 90."
                            showLocalSaveError = true
                            return
                        }
                        guard let newLon = longitudeString.parsedDecimalDouble(), newLon >= -180, newLon <= 180 else {
                            localSaveErrorMessage = "Invalid longitude. Please enter a number between -180 and 180."
                            showLocalSaveError = true
                            return
                        }
                        let trimmedEle = elevationString.trim()
                        if trimmedEle.isEmpty {
                            waypoint.elevation = nil
                        } else if let parsedEle = trimmedEle.parsedDecimalDouble() {
                            waypoint.elevation = parsedEle
                        } else {
                            localSaveErrorMessage = "Invalid elevation value."
                            showLocalSaveError = true
                            return
                        }
                        waypoint.latitude = newLat
                        waypoint.longitude = newLon
                        waypoint.time = visitDate
                        
                        if SettingsManager.shared.suggestIncreasePlaceRadius,
                           let place = selectedPlace,
                           place.placeId != "-1" {
                            let visitLocation = CLLocationCoordinate2D(latitude: newLat, longitude: newLon)
                            let insidePolygon: Bool
                            if let polygonPoints = place.perimeterPolygonPoints, polygonPoints.count >= 3 {
                                let polygon = polygonPoints.map { ($0.latitude, $0.longitude) }
                                insidePolygon = CoordinateConverter.pointInPolygon(lat: newLat, lng: newLon, polygon: polygon)
                            } else {
                                insidePolygon = false
                            }
                            let distance = visitLocation.distance(to: place.centerCoordinate)
                            if !insidePolygon && distance > place.radius {
                                requiredRadius = distance
                                let increase = distance - place.radius
                                
                                if increase > 500 {
                                    radiusIncreaseWarning = "This will increase the radius by more than 500m (from \(Int(place.radius))m to \(Int(distance))m)."
                                } else if distance > place.radius * 2 {
                                    radiusIncreaseWarning = "This will more than double the radius (from \(Int(place.radius))m to \(Int(distance))m)."
                                } else {
                                    radiusIncreaseWarning = nil
                                }
                                
                                showingRadiusIncreaseAlert = true
                                return
                            }
                        }
                        
                        performSave()
                    }
                    .disabled(isSaving)
                }
                
                ToolbarItem(placement: .keyboard) {
                    HStack {
                        Spacer()
                        Button("Done") {
                            isInputActive = false
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private var visitMapView: some View {
        ZStack(alignment: .bottomTrailing) {
            MapReader { reader in
                Map(position: $mapCameraPosition, interactionModes: [.pan, .zoom]) {
                    if let coordinate = currentCoordinate {
                        Annotation("Visit Location", coordinate: CoordinateConverter.forMapDisplay(coordinate)) {
                            ZStack {
                                Circle()
                                    .fill(Color.white)
                                Circle()
                                    .fill(Color.black)
                                    .padding(4)
                            }
                            .frame(width: 24, height: 24)
                        }
                    }

                    if let place = selectedPlace {
                        let placeDisplayCoord = CoordinateConverter.forMapDisplay(place.centerCoordinate)
                        Annotation(place.name, coordinate: placeDisplayCoord) {
                            ZStack {
                                Circle()
                                    .fill(Color.white)
                                Circle()
                                    .fill(Color.orange)
                                    .padding(4)
                            }
                            .frame(width: 24, height: 24)
                        }

                        if let polygonPoints = place.perimeterPolygonPoints, polygonPoints.count >= 3 {
                            let displayPoly = polygonPoints.map { CoordinateConverter.forMapDisplay(CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)) }
                            MapPolygon(coordinates: displayPoly)
                                .stroke(Color.blue.opacity(0.6), lineWidth: 2)
                                .foregroundStyle(Color.orange.opacity(0.35))
                        } else {
                            MapCircle(center: placeDisplayCoord, radius: place.radius)
                                .stroke(Color.blue.opacity(0.5), lineWidth: 2)
                                .foregroundStyle(Color.orange.opacity(0.5))
                        }
                    }
                }
                .onTapGesture { screenCoord in
                    if let mapCoordinate = reader.convert(screenCoord, from: .local) {
                        let coordinate = CoordinateConverter.fromMapDisplay(mapCoordinate)
                        if let waypoint = workingWaypoint {
                            waypoint.latitude = coordinate.latitude
                            waypoint.longitude = coordinate.longitude
                            latitudeString = String(format: "%.6f", coordinate.latitude)
                            longitudeString = String(format: "%.6f", coordinate.longitude)
                            nearbyPlaces = PlaceManager.shared.findClosePlaces(to: coordinate)
                        }
                    }
                }
            }

            Image(systemName: "location.viewfinder")
                .font(.title)
                .padding()
                .background(Color.blue)
                .foregroundColor(.white)
                .clipShape(Circle())
                .shadow(radius: 3)
                .scaleEffect(0.8)
                .contentShape(Circle())
                .onTapGesture {
                    withAnimation {
                        let newRegion = MKCoordinateRegion(
                            center: CoordinateConverter.forMapDisplay(currentCoordinate ?? CLLocationCoordinate2D()),
                            span: MKCoordinateSpan(latitudeDelta: 0.005, longitudeDelta: 0.005)
                        )
                        region = newRegion
                        mapCameraPosition = .region(newRegion)
                    }
                }
                .padding(.trailing, 16)
                .padding(.bottom, duoMetrics.isSideBySide ? max(16, duoMetrics.safeAreaInsets.bottom + 12) : 16)
        }
    }

    private var placeDetailsSection: some View {
        Section("Place Details") {
            if !duoMetrics.isSideBySide {
                visitMapView
                    .frame(height: 200)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            if let place = selectedPlace {
                selectedPlaceRow(place: place)
            } else if currentCoordinate != nil {
                createPlaceFromVisitRow
            }
        }
    }

    private var unlinkedVisitPlaceId: String? {
        guard selectedPlace == nil else { return nil }
        guard let pid = editedExtensions[GPXExtensionKey.placeId.rawValue]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !pid.isEmpty,
              pid != "-1" else {
            return nil
        }
        return pid
    }

    private var createPlaceFromVisitRow: some View {
        let rawName = (workingWaypoint?.name ?? timelineObject.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let hasDisplayName = !rawName.isEmpty &&
            rawName.caseInsensitiveCompare("Unknown Place") != .orderedSame &&
            rawName.caseInsensitiveCompare("Unknown") != .orderedSame
        let address = editedExtensions[GPXExtensionKey.address.rawValue]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                PlaceIconView(icon: workingWaypoint?.symbol, font: .title2, fallbackColor: .orange)

                VStack(alignment: .leading, spacing: 2) {
                    Text(hasDisplayName ? rawName : "Not in Places")
                        .font(.headline)
                    if !address.isEmpty {
                        Text(address)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    Text(unlinkedVisitPlaceId != nil
                         ? "This visit's Place ID is not in your Places library."
                         : "This visit is not linked to a saved Place.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Spacer(minLength: 4)
            }

            Button(action: {
                draftPlaceFromVisit = buildDraftPlaceFromCurrentVisit()
            }) {
                Label("Create Place from Visit", systemImage: "plus.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(.vertical, 4)
    }

    private func buildDraftPlaceFromCurrentVisit() -> Place? {
        guard let fallbackCoord = currentCoordinate else { return nil }
        let lat = latitudeString.parsedDecimalDouble() ?? fallbackCoord.latitude
        let lon = longitudeString.parsedDecimalDouble() ?? fallbackCoord.longitude
        let coord = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        let elevation = elevationString.trim().parsedDecimalDouble()
            ?? workingWaypoint?.elevation
            ?? timelineObject.points.first?.elevation
        let existingIds = Set(PlaceManager.shared.getAllPlaces().map(\.placeId))

        return PlaceDraftBuilder.makePlaceFromVisit(
            name: workingWaypoint?.name ?? selectedPlace?.name ?? timelineObject.name,
            coordinate: coord,
            elevation: elevation,
            symbol: workingWaypoint?.symbol ?? selectedPlace?.customIcon,
            extensions: editedExtensions,
            defaultRadius: Double(SettingsManager.shared.defaultNewPlaceRadius),
            existingPlaceIds: existingIds
        )
    }
    
    @ViewBuilder
    private var basicFieldsList: some View {
        if let point = workingWaypoint {
            let settings = SettingsManager.shared.gpxExportSettings.waypoints

            if settings.magneticVariation.visible || showingAllExtensions {
                let binding = Binding<Double>(
                    get: { point.magneticVariation ?? 0.0 },
                    set: { newValue in
                        workingWaypoint?.magneticVariation = newValue
                    }
                )
                LabeledContent("Magnetic Variation:") {
                    TextField("", value: binding, format: .number)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .foregroundColor(.secondary)
                }
            }
            if settings.geoidHeight.visible || showingAllExtensions {
                let binding = Binding<Double>(
                    get: { point.geoidHeight ?? 0.0 },
                    set: { newValue in
                        workingWaypoint?.geoidHeight = newValue
                    }
                )
                LabeledContent("Geoid Height:") {
                    TextField("", value: binding, format: .number)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .foregroundColor(.secondary)
                }
            }
            if settings.name.visible || showingAllExtensions {
                let binding = Binding<String>(
                    get: { point.name ?? "" },
                    set: { newValue in
                        workingWaypoint?.name = newValue.isEmpty ? nil : newValue
                    }
                )
                let nameDiffers = selectedPlace != nil && selectedPlace?.placeId != "-1" && (point.name ?? "") != selectedPlace!.name
                LabeledContent("Name:") {
                    HStack {
                        if nameDiffers, let place = selectedPlace {
                            Button(action: {
                                workingWaypoint?.name = place.name
                            }) {
                                Image(systemName: "arrow.up.circle.fill")
                                    .foregroundColor(.blue)
                            }
                            .buttonStyle(BorderlessButtonStyle())
                        }
                        TextField("", text: binding)
                            .multilineTextAlignment(.trailing)
                            .foregroundColor(.secondary)
                    }
                }
            }
            if settings.comment.visible || showingAllExtensions {
                let binding = Binding<String>(
                    get: { point.comment ?? "" },
                    set: { newValue in
                        workingWaypoint?.comment = newValue.isEmpty ? nil : newValue
                    }
                )
                LabeledContent("Comment:") {
                    TextField("", text: binding)
                        .multilineTextAlignment(.trailing)
                        .foregroundColor(.secondary)
                }
            }
            if settings.desc.visible || showingAllExtensions {
                let binding = Binding<String>(
                    get: { point.desc ?? "" },
                    set: { newValue in
                        workingWaypoint?.desc = newValue.isEmpty ? nil : newValue
                    }
                )
                LabeledContent("Description:") {
                    TextField("", text: binding)
                        .multilineTextAlignment(.trailing)
                        .foregroundColor(.secondary)
                }
            }
            if settings.source.visible || showingAllExtensions {
                let binding = Binding<String>(
                    get: { point.source ?? "" },
                    set: { newValue in
                        workingWaypoint?.source = newValue.isEmpty ? nil : newValue
                    }
                )
                LabeledContent("Source:") {
                    TextField("", text: binding)
                        .multilineTextAlignment(.trailing)
                        .foregroundColor(.secondary)
                }
            }
            if settings.symbol.visible || showingAllExtensions {
                let binding = Binding<String>(
                    get: { point.symbol ?? "" },
                    set: { newValue in
                        workingWaypoint?.symbol = newValue.isEmpty ? nil : newValue
                    }
                )
                let symbolDiffers = selectedPlace != nil && selectedPlace?.placeId != "-1" && (point.symbol ?? "") != (selectedPlace!.customIcon ?? "")
                LabeledContent("Symbol:") {
                    HStack {
                        if symbolDiffers, let place = selectedPlace {
                            Button(action: {
                                workingWaypoint?.symbol = place.customIcon
                            }) {
                                Image(systemName: "arrow.up.circle.fill")
                                    .foregroundColor(.blue)
                            }
                            .buttonStyle(BorderlessButtonStyle())
                        }
                        TextField("", text: binding)
                            .multilineTextAlignment(.trailing)
                            .foregroundColor(.secondary)
                    }
                }
            }
            if settings.type.visible || showingAllExtensions {
                let binding = Binding<String>(
                    get: { point.type ?? "" },
                    set: { newValue in
                        workingWaypoint?.type = newValue.isEmpty ? nil : newValue
                    }
                )
                LabeledContent("Type:") {
                    TextField("", text: binding)
                        .multilineTextAlignment(.trailing)
                        .foregroundColor(.secondary)
                }
            }
            if settings.satellites.visible || showingAllExtensions {
                let binding = Binding<Int>(
                    get: { point.satellites ?? 0 },
                    set: { newValue in
                        workingWaypoint?.satellites = newValue
                    }
                )
                LabeledContent("Satellites:") {
                    TextField("", value: binding, format: .number)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .foregroundColor(.secondary)
                }
            }
            if settings.horizontalDilution.visible || showingAllExtensions {
                let binding = Binding<Double>(
                    get: { point.horizontalDilution ?? 0.0 },
                    set: { newValue in
                        workingWaypoint?.horizontalDilution = newValue
                    }
                )
                LabeledContent("Horizontal Dilution:") {
                    TextField("", value: binding, format: .number)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .foregroundColor(.secondary)
                }
            }
            if settings.verticalDilution.visible || showingAllExtensions {
                let binding = Binding<Double>(
                    get: { point.verticalDilution ?? 0.0 },
                    set: { newValue in
                        workingWaypoint?.verticalDilution = newValue
                    }
                )
                LabeledContent("Vertical Dilution:") {
                    TextField("", value: binding, format: .number)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .foregroundColor(.secondary)
                }
            }
            if settings.positionDilution.visible || showingAllExtensions {
                let binding = Binding<Double>(
                    get: { point.positionDilution ?? 0.0 },
                    set: { newValue in
                        workingWaypoint?.positionDilution = newValue
                    }
                )
                LabeledContent("Position Dilution:") {
                    TextField("", value: binding, format: .number)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .foregroundColor(.secondary)
                }
            }
            if settings.ageofDGPSData.visible || showingAllExtensions {
                let binding = Binding<Double>(
                    get: { point.ageofDGPSData ?? 0.0 },
                    set: { newValue in
                        workingWaypoint?.ageofDGPSData = newValue
                    }
                )
                LabeledContent("Age of DGPS Data:") {
                    TextField("", value: binding, format: .number)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .foregroundColor(.secondary)
                }
            }
            if settings.DGPSid.visible || showingAllExtensions {
                let binding = Binding<Int>(
                    get: { point.DGPSid ?? 0 },
                    set: { newValue in
                        workingWaypoint?.DGPSid = newValue
                    }
                )
                LabeledContent("DGPS ID:") {
                    TextField("", value: binding, format: .number)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .foregroundColor(.secondary)
                }
            }
            if settings.fix.visible || showingAllExtensions {
                let binding = Binding<String>(
                    get: { point.fix?.rawValue ?? "" },
                    set: { newValue in
                        if let fix = GPXFix(rawValue: newValue) {
                            workingWaypoint?.fix = fix
                        } else if newValue.isEmpty {
                            workingWaypoint?.fix = nil
                        }
                    }
                )
                LabeledContent("Fix:") {
                    Picker("Fix", selection: binding) {
                        Text("Not set").tag("")
                        Text("none").tag("none")
                        Text("2d").tag("2d")
                        Text("3d").tag("3d")
                        Text("dgps").tag("dgps")
                        Text("pps").tag("pps")
                    }
                    .pickerStyle(.menu)
                }
            }
        }
    }

    @ViewBuilder
    private var extensionsList: some View {
        ForEach(GPXExtensionKey.waypointCases, id: \.self) { (key: GPXExtensionKey) in
            let hasValue = editedExtensions.keys.contains(key.rawValue)
            let isVisible = SettingsManager.shared.gpxExportSettings.waypoints.extensions[key.rawValue]?.visible == true
            let extensionDiffers = selectedPlace != nil && selectedPlace?.placeId != "-1" && isPlaceExtensionDiffers(key: key.rawValue, place: selectedPlace!)

            if isVisible || showingAllExtensions {
                let binding = Binding<String>(
                get: { editedExtensions[key.rawValue] ?? "" },
                set: { newValue in
                    if newValue.isEmpty {
                        editedExtensions.removeValue(forKey: key.rawValue)
                    } else {
                        editedExtensions[key.rawValue] = newValue
                    }
                }
            )
            
            HStack {
                if hasValue {
                    Button(action: {
                        editedExtensions.removeValue(forKey: key.rawValue)
                    }) {
                        Image(systemName: "minus.circle.fill").foregroundColor(.red)
                    }
                    .buttonStyle(BorderlessButtonStyle())
                } else {
                    Button(action: {
                        if key == .timezoneOffset {
                            editedExtensions[key.rawValue] = String(TimeZone.current.secondsFromGMT())
                        } else {
                            switch key.valueType {
                            case .boolean:
                                editedExtensions[key.rawValue] = "True"
                            case .activityConfidence:
                                editedExtensions[key.rawValue] = ActivityConfidenceValue.high.rawValue
                            case .integer:
                                editedExtensions[key.rawValue] = "0"
                            case .double:
                                editedExtensions[key.rawValue] = "0.0"
                            default:
                                editedExtensions[key.rawValue] = "New Value"
                            }
                        }
                    }) {
                        Image(systemName: "plus.circle.fill").foregroundColor(.green)
                    }
                    .buttonStyle(BorderlessButtonStyle())
                }
                
                LabeledContent(key.rawValue) {
                    HStack {
                        if extensionDiffers, let place = selectedPlace {
                            Button(action: {
                                updateSingleExtensionFromPlace(key: key.rawValue, place: place)
                            }) {
                                Image(systemName: "arrow.up.circle.fill")
                                    .foregroundColor(.blue)
                            }
                            .buttonStyle(BorderlessButtonStyle())
                        }

                        if !hasValue {
                            Text("nil").foregroundColor(.secondary)
                        } else if key == .timezoneOffset {
                            SimpleTimezoneEditor(secondsOffsetString: binding, referenceDate: visitDate)
                        } else {
                            switch key.valueType {
                            case .boolean:
                                Picker("", selection: binding) {
                                    Text("True").tag("True")
                                    Text("False").tag("False")
                                }
                                .pickerStyle(MenuPickerStyle())
                            case .activityConfidence:
                                Picker("", selection: binding) {
                                    ForEach(ActivityConfidenceValue.allCases) { conf in
                                        Text(conf.rawValue).tag(conf.rawValue)
                                    }
                                }
                                .pickerStyle(MenuPickerStyle())
                            default:
                                if key == .address {
                                    HStack {
                                        TextField("Value", text: binding)
                                            .focused($isInputActive)
                                            .multilineTextAlignment(.trailing)
                                            .foregroundColor(.secondary)
                                        
                                        Button(action: {
                                            lookupAddressForVisit()
                                        }) {
                                            if isLookingUpAddress {
                                                ProgressView()
                                                    .progressViewStyle(CircularProgressViewStyle())
                                            } else {
                                                Image(systemName: "location.fill")
                                                    .foregroundColor(.blue)
                                            }
                                        }
                                        .buttonStyle(BorderlessButtonStyle())
                                        .disabled(isLookingUpAddress)
                                    }
                                } else {
                                    TextField("Value", text: binding)
                                        .focused($isInputActive)
                                        .multilineTextAlignment(.trailing)
                                        .foregroundColor(.secondary)
                                        .keyboardType(key.valueType == .double || key.valueType == .integer ? .numbersAndPunctuation : .default)
                                }
                            }
                        }
                    }
                }
            }
            }
        }
    }

    private func selectedPlaceRow(place: Place) -> some View {
        let isOneTime = place.placeId == "-1"
        return VStack(spacing: 0) {
            HStack {
                PlaceIconView(icon: place.customIcon, font: .title2, fallbackColor: isOneTime ? .orange : .blue)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(place.name.isEmpty ? "One-time Visit" : place.name)
                            .font(.headline)
                        if isOneTime {
                            Text("One-time")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.18))
                                .foregroundColor(.orange)
                                .clipShape(Capsule())
                        }
                    }
                    if let address = place.streetAddress, !address.isEmpty {
                        Text(address)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    Text(isOneTime ? "Not saved in Places" : "Radius: \(Int(place.radius))m")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Spacer()

                Button(action: {
                    showingEditPlaceSheet = true
                }) {
                    Image(systemName: "square.and.pencil")
                        .foregroundColor(.blue)
                }
                .buttonStyle(.borderless)
            }

            if isOneTime {
                Button(action: {
                    draftPlaceFromVisit = buildDraftPlaceFromCurrentVisit()
                }) {
                    Label("Create Place from Visit", systemImage: "plus.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .padding(.top, 10)
            }

            HStack {
                if !isOneTime {
                    Button(action: {
                        // Update coordinates with place's coordinates
                        latitudeString = String(format: "%.6f", place.centerCoordinate.latitude)
                        longitudeString = String(format: "%.6f", place.centerCoordinate.longitude)
                        
                        // Update the waypoint coordinates
                        if let waypoint = workingWaypoint {
                            waypoint.latitude = place.centerCoordinate.latitude
                            waypoint.longitude = place.centerCoordinate.longitude
                        }
                        
                        // Update the map region to center on the place
                        withAnimation {
                            region = MKCoordinateRegion(
                                center: CoordinateConverter.forMapDisplay(place.centerCoordinate),
                                span: MKCoordinateSpan(latitudeDelta: 0.005, longitudeDelta: 0.005)
                            )
                        }
                    }) {
                        Text("Set to place center")
                            .font(.subheadline)
                            .foregroundColor(.blue)
                    }
                    .buttonStyle(.borderless)
                }

                Spacer()

                Button(action: { selectedPlace = nil }) {
                    Text("Clear Place")
                        .font(.subheadline)
                        .foregroundColor(.red)
                }
                .buttonStyle(.borderless)
            }
            .padding(.top, 12)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func changePlaceSection(coordinate: CLLocationCoordinate2D) -> some View {
        Section("Change Place") {
            changePlaceButtons

            if showingPlaceSearch {
                PlaceSearchView(
                    coordinate: coordinate,
                    selectedIds: [:],
                    onSelect: { result in
                        if let existingPlace = PlaceSearchService.shared.findExistingPlace(for: result) {
                            selectedPlace = existingPlace
                            showingPlaceSearch = false
                        } else {
                            pendingSearchResult = result
                            showingPlaceSearch = false
                            showingNewPlaceFromSearch = true
                        }
                    },
                    onDone: {
                        showingPlaceSearch = false
                    }
                )
                .frame(height: max(260, (duoMetrics.containerSize.height > 0 ? duoMetrics.containerSize.height : ActiveDisplayMetrics.screenBounds.height) * 0.48))
            } else {
                TextField("Search places", text: $searchText)
                    .focused($isInputActive)

                ForEach(filteredPlaces) { place in
                    placeRow(place: place)
                }
            }
        }
    }

    private var changePlaceButtons: some View {
        HStack {
            HStack {
                Image(systemName: "plus.circle.fill")
                Text("Add New Place")
            }
            .foregroundColor(.blue)
            .onTapGesture {
                showingPlaceSearch = false
                showingNewPlaceSheet = true
            }

            Spacer()

            HStack {
                Image(systemName: "magnifyingglass.circle.fill")
                Text("Find Place")
            }
            .foregroundColor(.purple)
            .onTapGesture {
                showingPlaceSearch.toggle()
            }
        }
    }

    private func placeRow(place: Place) -> some View {
        Button(action: {
            selectedPlace = place
        }) {
            HStack {
                PlaceIconView(icon: place.customIcon, font: .body, fallbackColor: .gray)
                    .frame(width: 24)
                VStack(alignment: .leading) {
                    Text(place.name)
                        .foregroundColor(.primary)
                    if let address = place.streetAddress {
                        Text(address)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                Spacer()
                Text(formattedDistance(to: place))
                    .foregroundColor(.secondary)
                    .font(.caption)
            }
        }
        .listRowBackground(place == selectedPlace ? Color.accentColor.opacity(0.2) : Color.clear)
    }

    // MARK: - Place Update Helpers

    private static let placeSyncExtensionKeys: [String] = [
        GPXExtensionKey.placeId.rawValue,
        GPXExtensionKey.address.rawValue,
        GPXExtensionKey.facebookPlaceId.rawValue,
        GPXExtensionKey.mapboxPlaceId.rawValue,
        GPXExtensionKey.mapboxCategoryId.rawValue,
        GPXExtensionKey.foursquareVenueId.rawValue,
        GPXExtensionKey.foursquareCategoryId.rawValue,
        GPXExtensionKey.googlePlacesId.rawValue,
        GPXExtensionKey.googlePlacesCategoryId.rawValue,
        GPXExtensionKey.yelpId.rawValue,
        GPXExtensionKey.yelpCategoryId.rawValue,
        GPXExtensionKey.applePlaceId.rawValue,
        GPXExtensionKey.appleCategoryId.rawValue,
        GPXExtensionKey.osmNodeId.rawValue,
        GPXExtensionKey.osmCategoryId.rawValue,
        GPXExtensionKey.herePlaceId.rawValue,
        GPXExtensionKey.hereCategoryId.rawValue,
        GPXExtensionKey.gaodePlaceId.rawValue,
        GPXExtensionKey.gaodeCategoryId.rawValue
    ]

    private var hasOutdatedPlaceInfo: Bool {
        guard let place = selectedPlace, place.placeId != "-1" else { return false }
        let currentName = workingWaypoint?.name ?? ""
        if currentName != place.name { return true }

        let currentSymbol = workingWaypoint?.symbol ?? ""
        let placeSymbol = place.customIcon ?? ""
        if currentSymbol != placeSymbol { return true }

        for key in Self.placeSyncExtensionKeys {
            if isPlaceExtensionDiffers(key: key, place: place) {
                return true
            }
        }

        return false
    }

    private func updateAllFieldsFromPlace(_ place: Place) {
        workingWaypoint?.name = place.name
        workingWaypoint?.symbol = place.customIcon

        for key in Self.placeSyncExtensionKeys {
            editedExtensions.removeValue(forKey: key)
        }

        editedExtensions[GPXExtensionKey.placeId.rawValue] = place.placeId
        if let address = place.streetAddress, !address.isEmpty { editedExtensions[GPXExtensionKey.address.rawValue] = address }
        if let fbId = place.facebookPlaceId, !fbId.isEmpty { editedExtensions[GPXExtensionKey.facebookPlaceId.rawValue] = fbId }
        if let mapboxId = place.mapboxPlaceId, !mapboxId.isEmpty { editedExtensions[GPXExtensionKey.mapboxPlaceId.rawValue] = mapboxId }
        if let mapboxCat = place.mapboxCategoryId, !mapboxCat.isEmpty { editedExtensions[GPXExtensionKey.mapboxCategoryId.rawValue] = mapboxCat }
        if let foursquareId = place.foursquareVenueId, !foursquareId.isEmpty { editedExtensions[GPXExtensionKey.foursquareVenueId.rawValue] = foursquareId }
        if let categoryId = place.foursquareCategoryId, !categoryId.isEmpty { editedExtensions[GPXExtensionKey.foursquareCategoryId.rawValue] = categoryId }
        if let googleId = place.googlePlacesId, !googleId.isEmpty { editedExtensions[GPXExtensionKey.googlePlacesId.rawValue] = googleId }
        if let googleCat = place.googlePlacesCategoryId, !googleCat.isEmpty { editedExtensions[GPXExtensionKey.googlePlacesCategoryId.rawValue] = googleCat }
        if let yelpId = place.yelpId, !yelpId.isEmpty { editedExtensions[GPXExtensionKey.yelpId.rawValue] = yelpId }
        if let yelpCat = place.yelpCategoryId, !yelpCat.isEmpty { editedExtensions[GPXExtensionKey.yelpCategoryId.rawValue] = yelpCat }
        if let appleId = place.applePlaceId, !appleId.isEmpty { editedExtensions[GPXExtensionKey.applePlaceId.rawValue] = appleId }
        if let appleCat = place.appleCategoryId, !appleCat.isEmpty { editedExtensions[GPXExtensionKey.appleCategoryId.rawValue] = appleCat }
        if let osmId = place.osmNodeId, !osmId.isEmpty { editedExtensions[GPXExtensionKey.osmNodeId.rawValue] = osmId }
        if let osmCat = place.osmCategoryId, !osmCat.isEmpty { editedExtensions[GPXExtensionKey.osmCategoryId.rawValue] = osmCat }
        if let hereId = place.herePlaceId, !hereId.isEmpty { editedExtensions[GPXExtensionKey.herePlaceId.rawValue] = hereId }
        if let hereCat = place.hereCategoryId, !hereCat.isEmpty { editedExtensions[GPXExtensionKey.hereCategoryId.rawValue] = hereCat }
        if let gaodeId = place.gaodePlaceId, !gaodeId.isEmpty { editedExtensions[GPXExtensionKey.gaodePlaceId.rawValue] = gaodeId }
        if let gaodeCat = place.gaodeCategoryId, !gaodeCat.isEmpty { editedExtensions[GPXExtensionKey.gaodeCategoryId.rawValue] = gaodeCat }
    }

    private func isPlaceExtensionDiffers(key: String, place: Place) -> Bool {
        let currentVal = editedExtensions[key] ?? ""
        let placeVal: String
        switch key {
        case GPXExtensionKey.placeId.rawValue: placeVal = place.placeId
        case GPXExtensionKey.address.rawValue: placeVal = place.streetAddress ?? ""
        case GPXExtensionKey.facebookPlaceId.rawValue: placeVal = place.facebookPlaceId ?? ""
        case GPXExtensionKey.mapboxPlaceId.rawValue: placeVal = place.mapboxPlaceId ?? ""
        case GPXExtensionKey.mapboxCategoryId.rawValue: placeVal = place.mapboxCategoryId ?? ""
        case GPXExtensionKey.foursquareVenueId.rawValue: placeVal = place.foursquareVenueId ?? ""
        case GPXExtensionKey.foursquareCategoryId.rawValue: placeVal = place.foursquareCategoryId ?? ""
        case GPXExtensionKey.googlePlacesId.rawValue: placeVal = place.googlePlacesId ?? ""
        case GPXExtensionKey.googlePlacesCategoryId.rawValue: placeVal = place.googlePlacesCategoryId ?? ""
        case GPXExtensionKey.yelpId.rawValue: placeVal = place.yelpId ?? ""
        case GPXExtensionKey.yelpCategoryId.rawValue: placeVal = place.yelpCategoryId ?? ""
        case GPXExtensionKey.applePlaceId.rawValue: placeVal = place.applePlaceId ?? ""
        case GPXExtensionKey.appleCategoryId.rawValue: placeVal = place.appleCategoryId ?? ""
        case GPXExtensionKey.osmNodeId.rawValue: placeVal = place.osmNodeId ?? ""
        case GPXExtensionKey.osmCategoryId.rawValue: placeVal = place.osmCategoryId ?? ""
        case GPXExtensionKey.herePlaceId.rawValue: placeVal = place.herePlaceId ?? ""
        case GPXExtensionKey.hereCategoryId.rawValue: placeVal = place.hereCategoryId ?? ""
        case GPXExtensionKey.gaodePlaceId.rawValue: placeVal = place.gaodePlaceId ?? ""
        case GPXExtensionKey.gaodeCategoryId.rawValue: placeVal = place.gaodeCategoryId ?? ""
        default: return false
        }
        return currentVal != placeVal
    }

    private func updateSingleExtensionFromPlace(key: String, place: Place) {
        let placeVal: String?
        switch key {
        case GPXExtensionKey.placeId.rawValue: placeVal = place.placeId
        case GPXExtensionKey.address.rawValue: placeVal = place.streetAddress
        case GPXExtensionKey.facebookPlaceId.rawValue: placeVal = place.facebookPlaceId
        case GPXExtensionKey.mapboxPlaceId.rawValue: placeVal = place.mapboxPlaceId
        case GPXExtensionKey.mapboxCategoryId.rawValue: placeVal = place.mapboxCategoryId
        case GPXExtensionKey.foursquareVenueId.rawValue: placeVal = place.foursquareVenueId
        case GPXExtensionKey.foursquareCategoryId.rawValue: placeVal = place.foursquareCategoryId
        case GPXExtensionKey.googlePlacesId.rawValue: placeVal = place.googlePlacesId
        case GPXExtensionKey.googlePlacesCategoryId.rawValue: placeVal = place.googlePlacesCategoryId
        case GPXExtensionKey.yelpId.rawValue: placeVal = place.yelpId
        case GPXExtensionKey.yelpCategoryId.rawValue: placeVal = place.yelpCategoryId
        case GPXExtensionKey.applePlaceId.rawValue: placeVal = place.applePlaceId
        case GPXExtensionKey.appleCategoryId.rawValue: placeVal = place.appleCategoryId
        case GPXExtensionKey.osmNodeId.rawValue: placeVal = place.osmNodeId
        case GPXExtensionKey.osmCategoryId.rawValue: placeVal = place.osmCategoryId
        case GPXExtensionKey.herePlaceId.rawValue: placeVal = place.herePlaceId
        case GPXExtensionKey.hereCategoryId.rawValue: placeVal = place.hereCategoryId
        case GPXExtensionKey.gaodePlaceId.rawValue: placeVal = place.gaodePlaceId
        case GPXExtensionKey.gaodeCategoryId.rawValue: placeVal = place.gaodeCategoryId
        default: placeVal = nil
        }
        if let val = placeVal, !val.isEmpty {
            editedExtensions[key] = val
        } else {
            editedExtensions.removeValue(forKey: key)
        }
    }
}

struct EditVisitView_Previews: PreviewProvider {
    static var previews: some View {
        let point = CoreGPX.GPXWaypoint(latitude: 40.785091, longitude: -73.968285)
        let previewTimelineObject = TimelineObject(
            type: .waypoint,
            startDate: Date(),
            endDate: Date().addingTimeInterval(3600),
            name: "Central Park",  // Match the place name
            coordinates: [
                IdentifiableCoordinates(coordinates: [
                    CLLocationCoordinate2D(latitude: 40.785091, longitude: -73.968285)
                ])
            ],
            points: [point]
        )
        
        
        NavigationStack {
            EditVisitView(
                timelineObject: previewTimelineObject,
                fileDate: Date(),
                onSave: { _, _ in }
            )
        }
    }
}

struct SimpleTimezoneEditor: View {
    @Binding var secondsOffsetString: String
    var referenceDate: Date?
    
    @FocusState private var isInputActive: Bool
    @State private var showingPicker = false
    
    private var commonOffsets: [Int] {
        let allOffsets = TimeZone.knownTimeZoneIdentifiers.compactMap { TimeZone(identifier: $0)?.secondsFromGMT() }
        return Array(Set(allOffsets)).sorted()
    }
    
    private func formatOffset(_ offset: Int) -> String {
        let hours = offset / 3600
        let minutes = abs((offset % 3600) / 60)
        let sign = hours >= 0 && offset >= 0 ? "+" : ""
        if minutes == 0 {
            return "GMT\(sign)\(hours)"
        } else {
            return String(format: "GMT%@%d:%02d", sign, hours, minutes)
        }
    }
    
    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            HStack {
                TextField("Seconds", text: $secondsOffsetString)
                    .keyboardType(.numbersAndPunctuation)
                    .multilineTextAlignment(.trailing)
                    .submitLabel(.done)
                    .focused($isInputActive)
                
                Button(action: {
                    showingPicker = true
                }) {
                    HStack(spacing: 4) {
                        if let offset = Int(secondsOffsetString) {
                            if commonOffsets.contains(offset) || offset % 3600 == 0 {
                                Text("\(formatOffset(offset))")
                            } else {
                                Text("Custom")
                            }
                        } else if !secondsOffsetString.isEmpty {
                            Text("Invalid")
                        } else {
                            Text("Select")
                        }
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 10))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color(UIColor.tertiarySystemFill))
                    .cornerRadius(6)
                    .foregroundColor(.primary)
                }
                .buttonStyle(BorderlessButtonStyle())
                .popover(isPresented: $showingPicker) {
                    Picker("GMT Offset", selection: Binding(
                        get: { Int(secondsOffsetString) ?? TimeZone.current.secondsFromGMT() },
                        set: { secondsOffsetString = String($0) }
                    )) {
                        ForEach(commonOffsets, id: \.self) { offset in
                            Text(formatOffset(offset)).tag(offset)
                        }
                    }
                    .pickerStyle(.wheel)
                    .labelsHidden()
                    .frame(width: 150, height: 180)
                    .padding()
                    .presentationCompactAdaptation(.popover)
                }
            }
            if let date = referenceDate, let offset = Int(secondsOffsetString), let tz = TimeZone(secondsFromGMT: offset) {
                Text("local time: \(formattedDate(date, timeZone: tz))")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
    }
    
    private func formattedDate(_ date: Date, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        formatter.timeZone = timeZone
        return formatter.string(from: date)
    }
}
