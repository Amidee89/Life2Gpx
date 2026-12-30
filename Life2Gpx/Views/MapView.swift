//
//  MapView.swift
//  Life2Gpx
//
//  Created by Marco Carandente on 25.4.2024.
//

import Foundation
import SwiftUI
import MapKit
import os

struct MapView: View {
    @Binding var timelineObjects: [TimelineObject]
    @Binding var selectedTimelineObjectID: UUID?
    @Binding var selectedGroupIDs: Set<UUID>
    @Binding var cameraPosition: MapCameraPosition 
    @Binding var selectedDate: Date
    var safeAreaTop: CGFloat
    
    @AppStorage("showCurrentPositionMode") private var showCurrentPositionModeString: String = SettingsManager.shared.showCurrentPositionMode.rawValue

    @Environment(\.scenePhase) var scenePhase
    @EnvironmentObject var locationManager: LocationManager
    @State private var mapHeading: Double = 0.0
    @State private var lastRawMapHeading: Double?

    private var shouldShowPosition: Bool {
        let showPositionMode = ShowCurrentPositionMode(rawValue: showCurrentPositionModeString) ?? .onlyToday
        switch showPositionMode {
        case .always:
            return true
        case .onlyToday:
            return Calendar.autoupdatingCurrent.isDate(selectedDate, inSameDayAs: Date())
        case .never:
            return false
        }
    }

    private func isSelected(_ id: UUID) -> Bool {
        id == selectedTimelineObjectID || selectedGroupIDs.contains(id)
    }

    private func selectTimelineObject(_ object: TimelineObject) {
        for index in timelineObjects.indices {
            timelineObjects[index].selected = (timelineObjects[index].id == object.id)
        }
        selectedTimelineObjectID = object.id
        selectedGroupIDs = []
    }

    private func distanceToSegment(p: CLLocationCoordinate2D, a: CLLocationCoordinate2D, b: CLLocationCoordinate2D) -> Double {
        let latRad = (a.latitude + b.latitude) / 2.0 * .pi / 180.0
        let cosLat = max(0.05, cos(latRad))

        // Unwrap longitudes relative to `a` so segments crossing ±180° compute true shortest-arc distance.
        let dx = MapGeometryUtils.shortestLongitudeDelta(from: a.longitude, to: b.longitude) * cosLat
        let dy = b.latitude - a.latitude
        let px = MapGeometryUtils.shortestLongitudeDelta(from: a.longitude, to: p.longitude) * cosLat
        let py = p.latitude - a.latitude

        let segmentLengthSquared = dx * dx + dy * dy
        if segmentLengthSquared <= 1e-12 {
            return p.distance(to: a)
        }

        let t = max(0, min(1, (px * dx + py * dy) / segmentLengthSquared))
        let closestLat = a.latitude + t * dy
        let closestLon = MapGeometryUtils.wrapLongitude(a.longitude + (t * dx) / cosLat)
        let closestCoord = CLLocationCoordinate2D(latitude: closestLat, longitude: closestLon)
        return p.distance(to: closestCoord)
    }

    private func handleMapTap(at screenPoint: CGPoint, proxy: MapProxy) {
        guard let tappedCoordinate = proxy.convert(screenPoint, from: .local) else {
            return
        }
        
        var closestObject: TimelineObject? = nil
        var minDistance: Double = Double.infinity
        
        for obj in timelineObjects {
            if obj.type == .waypoint {
                if let coord = obj.identifiableCoordinates.first?.coordinates.first {
                    let displayCoord = CoordinateConverter.forMapDisplay(coord)
                    let distance = tappedCoordinate.distance(to: displayCoord)
                    if distance < minDistance {
                        minDistance = distance
                        closestObject = obj
                    }
                }
            } else if obj.type == .track {
                for segment in obj.identifiableCoordinates {
                    let coords = segment.coordinates
                    guard !coords.isEmpty else { continue }
                    
                    if coords.count == 1 {
                        let displayCoord = CoordinateConverter.forMapDisplay(coords[0])
                        let distance = tappedCoordinate.distance(to: displayCoord)
                        if distance < minDistance {
                            minDistance = distance
                            closestObject = obj
                        }
                    } else {
                        for i in 0..<(coords.count - 1) {
                            let displayA = CoordinateConverter.forMapDisplay(coords[i])
                            let displayB = CoordinateConverter.forMapDisplay(coords[i+1])
                            let distance = distanceToSegment(p: tappedCoordinate, a: displayA, b: displayB)
                            if distance < minDistance {
                                minDistance = distance
                                closestObject = obj
                            }
                        }
                    }
                }
                
                if let extPrev = obj.extensionToPrevious, extPrev.count == 2 {
                    let displayA = CoordinateConverter.forMapDisplay(extPrev[0])
                    let displayB = CoordinateConverter.forMapDisplay(extPrev[1])
                    let distance = distanceToSegment(p: tappedCoordinate, a: displayA, b: displayB)
                    if distance < minDistance {
                        minDistance = distance
                        closestObject = obj
                    }
                }
                
                if let extNext = obj.extensionToNext, extNext.count == 2 {
                    let displayA = CoordinateConverter.forMapDisplay(extNext[0])
                    let displayB = CoordinateConverter.forMapDisplay(extNext[1])
                    let distance = distanceToSegment(p: tappedCoordinate, a: displayA, b: displayB)
                    if distance < minDistance {
                        minDistance = distance
                        closestObject = obj
                    }
                }
            }
        }
        
        let p1 = screenPoint
        let p2 = CGPoint(x: screenPoint.x + 22, y: screenPoint.y)
        let toleranceInMeters: Double
        if let c1 = proxy.convert(p1, from: .local),
           let c2 = proxy.convert(p2, from: .local) {
            toleranceInMeters = c1.distance(to: c2)
        } else {
            toleranceInMeters = 100.0 // fallback
        }
        
        if minDistance <= toleranceInMeters, let object = closestObject {
            withAnimation(.easeInOut(duration: 0.3)) {
                selectTimelineObject(object)
            }
        }
    }

    var body: some View {
        let _ = Self._logBodyEvaluation()
        MapReader { mapProxy in
            Map(
                position: $cameraPosition,
                interactionModes: [.pan, .zoom, .rotate]
            ) {
                if scenePhase == .active || scenePhase == .inactive {
                    if shouldShowPosition,
                   let location = locationManager.currentRawLocation?.coordinate
                {
                    Annotation(coordinate: CoordinateConverter.forMapDisplay(location)) {
                        ZStack {
                            Image(systemName: "location.north.fill")
                                .resizable()
                                .frame(width: 20, height: 20)
                                .foregroundColor(.blue.opacity(0.8))
                                .offset(y: -14)
                                .rotationEffect(Angle(degrees: locationManager.heading - mapHeading))
                                .animation(.linear, value: locationManager.heading)
                                .animation(.linear, value: mapHeading)
                            
                            Circle()
                                .fill(Color.white)
                                .frame(width: 22, height: 22)
                                .shadow(radius: 2)
                            
                            Circle()
                                .fill(Color.blue)
                                .frame(width: 16, height: 16)
                        }
                    } label: {
                        EmptyView()
                    }
                    //trying to make sure it's not covering eventual current visit's label by putting it at a lower priority. 
                    .mapOverlayLevel(level: .aboveRoads)
                }
                ForEach(timelineObjects.filter { $0.type == .track && !isSelected($0.id) }, id: \.id) { trackObject in
                    ForEach(trackObject.identifiableCoordinates, id: \.id) { identifiableCoordinates in
                        let splitChunks = MapGeometryUtils.splitAntimeridianPolyline(
                            CoordinateConverter.forMapDisplay(identifiableCoordinates.coordinates)
                        )
                        ForEach(Array(splitChunks.enumerated()), id: \.offset) { _, chunk in
                            MapPolyline(coordinates: chunk)
                                .stroke(PreferencesManager.shared.color(for: trackObject.trackType),
                                       style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .miter, miterLimit: 1))
                        }
                    }
                    if let ext = trackObject.extensionToPrevious {
                        let splitExt = MapGeometryUtils.splitAntimeridianPolyline(CoordinateConverter.forMapDisplay(ext))
                        ForEach(Array(splitExt.enumerated()), id: \.offset) { _, chunk in
                            MapPolyline(coordinates: chunk)
                                .stroke(PreferencesManager.shared.color(for: trackObject.trackType).opacity(0.5),
                                       style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .miter, miterLimit: 1))
                        }
                    }
                    if let ext = trackObject.extensionToNext {
                        let splitExt = MapGeometryUtils.splitAntimeridianPolyline(CoordinateConverter.forMapDisplay(ext))
                        ForEach(Array(splitExt.enumerated()), id: \.offset) { _, chunk in
                            MapPolyline(coordinates: chunk)
                                .stroke(PreferencesManager.shared.color(for: trackObject.trackType).opacity(0.5),
                                       style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .miter, miterLimit: 1))
                        }
                    }
                }
                ForEach(timelineObjects.filter { $0.type == .track && isSelected($0.id) }, id: \.id) { selectedObject in
                    ForEach(selectedObject.identifiableCoordinates, id: \.id) { identifiableCoordinates in
                        let splitChunks = MapGeometryUtils.splitAntimeridianPolyline(
                            CoordinateConverter.forMapDisplay(identifiableCoordinates.coordinates)
                        )
                        ForEach(Array(splitChunks.enumerated()), id: \.offset) { _, displayCoords in
                            MapPolyline(coordinates: displayCoords)
                                .stroke(.white,
                                        style: StrokeStyle(lineWidth: 11, lineCap: .round, lineJoin: .miter, miterLimit: 1))
                            MapPolyline(coordinates: displayCoords)
                                .stroke(.black,
                                        style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .miter, miterLimit: 1))
                            MapPolyline(coordinates: displayCoords)
                                .stroke(PreferencesManager.shared.color(for: selectedObject.trackType),
                                       style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .miter, miterLimit: 1))
                        }
                    }
                    
                    if let ext = selectedObject.extensionToPrevious {
                        let splitExt = MapGeometryUtils.splitAntimeridianPolyline(CoordinateConverter.forMapDisplay(ext))
                        ForEach(Array(splitExt.enumerated()), id: \.offset) { _, displayExt in
                            MapPolyline(coordinates: displayExt)
                                .stroke(.white.opacity(0.5),
                                        style: StrokeStyle(lineWidth: 11, lineCap: .round, lineJoin: .miter, miterLimit: 1))
                            MapPolyline(coordinates: displayExt)
                                .stroke(.black.opacity(0.5),
                                        style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .miter, miterLimit: 1))
                            MapPolyline(coordinates: displayExt)
                                .stroke(PreferencesManager.shared.color(for: selectedObject.trackType).opacity(0.5),
                                       style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .miter, miterLimit: 1))
                        }
                    }
                    if let ext = selectedObject.extensionToNext {
                        let splitExt = MapGeometryUtils.splitAntimeridianPolyline(CoordinateConverter.forMapDisplay(ext))
                        ForEach(Array(splitExt.enumerated()), id: \.offset) { _, displayExt in
                            MapPolyline(coordinates: displayExt)
                                .stroke(.white.opacity(0.5),
                                        style: StrokeStyle(lineWidth: 11, lineCap: .round, lineJoin: .miter, miterLimit: 1))
                            MapPolyline(coordinates: displayExt)
                                .stroke(.black.opacity(0.5),
                                        style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .miter, miterLimit: 1))
                            MapPolyline(coordinates: displayExt)
                                .stroke(PreferencesManager.shared.color(for: selectedObject.trackType).opacity(0.5),
                                       style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .miter, miterLimit: 1))
                        }
                    }
                }
        
                ForEach(timelineObjects.filter { $0.type == .waypoint }, id: \.id) { waypointObject in
                    if let coordinate = waypointObject.identifiableCoordinates.first?.coordinates.first
                    {
                        let displayCoord = CoordinateConverter.forMapDisplay(coordinate)
                        if isSelected(waypointObject.id) {
                            Annotation(waypointObject.name ?? "", coordinate: displayCoord)
                            {
                                ZStack {
                                    Circle()
                                        .fill(Color.white)
                                    Circle()
                                        .fill(Color.orange)
                                        .padding(4)
                                }
                                .contentShape(Circle())
                                .onTapGesture {
                                    selectTimelineObject(waypointObject)
                                }
                            }
                        }
                        else
                        {
                            Annotation(waypointObject.name ?? "", coordinate: displayCoord)
                            {
                                ZStack {
                                    Circle()
                                        .fill(Color.white)
                                    Circle()
                                        .fill(Color.black)
                                        .padding(4)
                                }
                                .contentShape(Circle())
                                .onTapGesture {
                                    selectTimelineObject(waypointObject)
                                }
                            }
                        }

                    }
                }
                }
            }
            .mapControls {
                MapCompass()
                MapScaleView()
            }
            .onMapCameraChange(frequency: .continuous) { context in
                let rawHeading = context.camera.heading
                if let lastRaw = lastRawMapHeading {
                    var diff = rawHeading - lastRaw
                    if diff > 180 { diff -= 360 }
                    else if diff < -180 { diff += 360 }
                    guard abs(diff) >= 0.5 else { return }
                    mapHeading += diff
                } else {
                    mapHeading = rawHeading
                }
                lastRawMapHeading = rawHeading
            }
            .onTapGesture { screenPoint in
                handleMapTap(at: screenPoint, proxy: mapProxy)
            }
        }
        .safeAreaPadding(.top, safeAreaTop)
        .edgesIgnoringSafeArea(.all)
        .background {
            Color.clear
                .task(id: mapDiagnosticsToken) {
                    logMapOverlayDiagnostics(reason: "Map diagnostics token changed")
                }
        }
        .onAppear {
            logMapOverlayDiagnostics(reason: "MapView appeared")
        }
        .onDisappear {
            ResourceDiagnostics.logRuntime(
                context: "MapView",
                detail: "MapView disappeared."
            )
        }

    }

    private static func _logBodyEvaluation() {
        os_signpost(.event, log: diagnosticsLog, name: "MapView.body")
    }

    private var mapDiagnosticsToken: String {
        let trackSummaries = timelineObjects
            .filter { $0.type == .track }
            .map { track in
                let pointCount = track.identifiableCoordinates.reduce(0) { $0 + $1.coordinates.count }
                return "\(track.id.uuidString.prefix(8)):\(pointCount)"
            }
        return trackSummaries.joined(separator: "|")
    }

    private func logMapOverlayDiagnostics(reason: String) {
        let tracks = timelineObjects.filter { $0.type == .track }
        let waypointCount = timelineObjects.filter { $0.type == .waypoint }.count
        let polylineCount = tracks.reduce(0) { $0 + $1.identifiableCoordinates.count }
        let maxPolylinePoints = tracks.flatMap(\.identifiableCoordinates).map(\.coordinates.count).max() ?? 0
        let totalPolylinePoints = tracks.flatMap(\.identifiableCoordinates).reduce(0) { $0 + $1.coordinates.count }
        let selectedTrackPoints = tracks
            .filter { isSelected($0.id) }
            .flatMap(\.identifiableCoordinates)
            .reduce(0) { $0 + $1.coordinates.count }

        let snapshot = "\(reason). selectedDate=\(selectedDate), tracks=\(tracks.count), polylines=\(polylineCount), maxPolylinePoints=\(maxPolylinePoints), totalPolylinePoints=\(totalPolylinePoints), selectedTrackPoints=\(selectedTrackPoints), waypoints=\(waypointCount), selectedObject=\(selectedTimelineObjectID?.uuidString ?? "nil"), selectedGroups=\(selectedGroupIDs.count), \(ResourceDiagnostics.memorySnapshot()), network={\(NetworkDiagnostics.shared.snapshot())}"
        DiagnosticsStateStore.shared.update(section: "MapView", detail: snapshot)
        LogManager.shared.logData(
            context: "MapView",
            content: snapshot,
            verbosity: 5
        )

        if maxPolylinePoints >= 5_000 || totalPolylinePoints >= 20_000 {
            ResourceDiagnostics.logMemory(
                context: "MapView",
                detail: "Heavy map overlay: tracks=\(tracks.count) polylines=\(polylineCount) maxPolylinePoints=\(maxPolylinePoints) totalPolylinePoints=\(totalPolylinePoints) selectedTrackPoints=\(selectedTrackPoints) waypoints=\(waypointCount). Large polylines can exhaust GPU memory and stop MapKit tile loading. network={\(NetworkDiagnostics.shared.snapshot())}"
            )
        }
    }
}
