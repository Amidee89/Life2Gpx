import Foundation
import CoreLocation

/// Converts between WGS-84 (GPS / storage) and GCJ-02 (China map tiles & Gaode API).
///
/// Display rule: shift overlays only when MapKit is serving GCJ-02 tiles — inferred from
/// device location in mainland China, with an optional settings override — AND the plotted
/// coordinate itself lies inside mainland China (outside mainland China, e.g. HK/Macau/Taiwan/
/// Myanmar/Europe, MapKit serves WGS-84 tiles).
///
/// Storage rule: always WGS-84. Gaode (and other GCJ-02 providers) are converted on ingest.
struct CoordinateConverter {

  private static let lastDeviceLatitudeKey = "coordinateConverter.lastDeviceLatitude"
  private static let lastDeviceLongitudeKey = "coordinateConverter.lastDeviceLongitude"
  private static let stateLock = NSLock()
  private static var _deviceInMainlandChina = false

  /// Whether the device's last known position is inside mainland China.
  static var deviceInMainlandChina: Bool {
    stateLock.withLock { _deviceInMainlandChina }
  }

  /// True when overlays should be shifted for the current map tiles.
  static var mapUsesGcj02: Bool {
    switch SettingsManager.shared.mapCoordinateSystemMode {
    case .auto:
      return deviceInMainlandChina
    case .forceGCJ02:
      return true
    case .forceWGS84:
      return false
    }
  }

  static func updateDeviceLocation(_ coordinate: CLLocationCoordinate2D) {
    let inMainland = isInMainlandChina(
      lat: coordinate.latitude, lng: coordinate.longitude)
    stateLock.withLock { _deviceInMainlandChina = inMainland }
    let defaults = UserDefaults.standard
    defaults.set(coordinate.latitude, forKey: lastDeviceLatitudeKey)
    defaults.set(coordinate.longitude, forKey: lastDeviceLongitudeKey)
  }

  /// Call on launch before the first live GPS fix (uses CLLocationManager's cached location or persisted coords).
  static func restoreLastKnownDeviceLocation(from coordinate: CLLocationCoordinate2D?) {
    if let coordinate {
      updateDeviceLocation(coordinate)
      return
    }
    let defaults = UserDefaults.standard
    guard defaults.object(forKey: lastDeviceLatitudeKey) != nil else { return }
    let lat = defaults.double(forKey: lastDeviceLatitudeKey)
    let lng = defaults.double(forKey: lastDeviceLongitudeKey)
    let inMainland = isInMainlandChina(lat: lat, lng: lng)
    stateLock.withLock { _deviceInMainlandChina = inMainland }
  }

  // MARK: - Map display (WGS-84 storage → map tile space)

  static func forMapDisplay(_ coord: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
    guard mapUsesGcj02, isInMainlandChina(lat: coord.latitude, lng: coord.longitude) else {
      return coord
    }
    return wgs84ToGcj02(coord)
  }

  static func forMapDisplay(_ coords: [CLLocationCoordinate2D]) -> [CLLocationCoordinate2D] {
    guard mapUsesGcj02 else { return coords }
    return coords.map { coord in
      isInMainlandChina(lat: coord.latitude, lng: coord.longitude) ? wgs84ToGcj02(coord) : coord
    }
  }

  static func fromMapDisplay(_ coord: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
    guard mapUsesGcj02 else { return coord }
    let candidate = gcj02ToWgs84(coord)
    guard isInMainlandChina(lat: candidate.latitude, lng: candidate.longitude) else {
      return coord
    }
    return candidate
  }

  // MARK: - GCJ-02 ↔ WGS-84 math (eviltransform)

  static func wgs84ToGcj02(_ coord: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
    let lat = coord.latitude
    let lng = coord.longitude
    if isOutsideChinaTransformRegion(lat: lat, lng: lng) { return coord }
    let (dLat, dLng) = delta(lat: lat, lng: lng)
    return CLLocationCoordinate2D(latitude: lat + dLat, longitude: lng + dLng)
  }

  static func gcj02ToWgs84(_ coord: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
    let lat = coord.latitude
    let lng = coord.longitude
    if isOutsideChinaTransformRegion(lat: lat, lng: lng) { return coord }
    var wgsLat = lat
    var wgsLng = lng
    var prevLat = wgsLat
    var prevLng = wgsLng
    for _ in 0..<5 {
      let gcj = wgs84ToGcj02(CLLocationCoordinate2D(latitude: wgsLat, longitude: wgsLng))
      wgsLat -= gcj.latitude - lat
      wgsLng -= gcj.longitude - lng
      if abs(wgsLat - prevLat) < 1e-9 && abs(wgsLng - prevLng) < 1e-9 { break }
      prevLat = wgsLat
      prevLng = wgsLng
    }
    return CLLocationCoordinate2D(latitude: wgsLat, longitude: wgsLng)
  }

  // MARK: - Device-in-China detection (polygon)

  static func isInMainlandChina(lat: Double, lng: Double) -> Bool {
    guard lat >= 18.0 && lat <= 53.7 && lng >= 73.4 && lng <= 135.2 else { return false }
    return pointInPolygon(lat: lat, lng: lng, polygon: mainlandChinaPolygon)
  }

  /// Standard GCJ-02 transform bounding box — used only by the math, not for map-tile decisions.
  private static func isOutsideChinaTransformRegion(lat: Double, lng: Double) -> Bool {
    lng < 72.004 || lng > 137.8347 || lat < 0.8293 || lat > 55.8271
  }

  private static let a: Double = 6378245.0
  private static let ee: Double = 0.00669342162296594323

  private static func delta(lat: Double, lng: Double) -> (Double, Double) {
    var dLat = transformLat(x: lng - 105.0, y: lat - 35.0)
    var dLng = transformLng(x: lng - 105.0, y: lat - 35.0)
    let radLat = lat / 180.0 * .pi
    var magic = sin(radLat)
    magic = 1 - ee * magic * magic
    let sqrtMagic = sqrt(magic)
    dLat = (dLat * 180.0) / ((a * (1 - ee)) / (magic * sqrtMagic) * .pi)
    dLng = (dLng * 180.0) / (a / sqrtMagic * cos(radLat) * .pi)
    return (dLat, dLng)
  }

  private static func transformLat(x: Double, y: Double) -> Double {
    var ret = -100.0 + 2.0 * x + 3.0 * y + 0.2 * y * y + 0.1 * x * y + 0.2 * sqrt(abs(x))
    ret += (20.0 * sin(6.0 * x * .pi) + 20.0 * sin(2.0 * x * .pi)) * 2.0 / 3.0
    ret += (20.0 * sin(y * .pi) + 40.0 * sin(y / 3.0 * .pi)) * 2.0 / 3.0
    ret += (160.0 * sin(y / 12.0 * .pi) + 320.0 * sin(y * .pi / 30.0)) * 2.0 / 3.0
    return ret
  }

  private static func transformLng(x: Double, y: Double) -> Double {
    var ret = 300.0 + x + 2.0 * y + 0.1 * x * x + 0.1 * x * y + 0.1 * sqrt(abs(x))
    ret += (20.0 * sin(6.0 * x * .pi) + 20.0 * sin(2.0 * x * .pi)) * 2.0 / 3.0
    ret += (20.0 * sin(x * .pi) + 40.0 * sin(x / 3.0 * .pi)) * 2.0 / 3.0
    ret += (150.0 * sin(x / 12.0 * .pi) + 300.0 * sin(x / 30.0 * .pi)) * 2.0 / 3.0
    return ret
  }

  static func pointInPolygon(lat: Double, lng: Double, polygon: [(Double, Double)]) -> Bool {
    guard polygon.count >= 3 else { return false }

    // Unwrap consecutive polygon vertices so polygons straddling ±180° stay geometrically continuous.
    var unwrapped: [(Double, Double)] = []
    unwrapped.reserveCapacity(polygon.count)
    var prevLon = polygon[0].1
    unwrapped.append((polygon[0].0, prevLon))
    var lonSum = prevLon
    for idx in 1..<polygon.count {
      let step = MapGeometryUtils.shortestLongitudeDelta(from: prevLon, to: polygon[idx].1)
      let nextLon = prevLon + step
      unwrapped.append((polygon[idx].0, nextLon))
      lonSum += nextLon
      prevLon = nextLon
    }

    // Align test longitude to the unwrapped polygon's longitude cycle.
    let meanLon = lonSum / Double(unwrapped.count)
    var testLng = lng
    while testLng - meanLon > 180.0 { testLng -= 360.0 }
    while testLng - meanLon < -180.0 { testLng += 360.0 }

    var inside = false
    var j = unwrapped.count - 1
    for i in 0..<unwrapped.count {
      let (yi, xi) = unwrapped[i]
      let (yj, xj) = unwrapped[j]
      if (yi > lat) != (yj > lat), testLng < (xj - xi) * (lat - yi) / (yj - yi) + xi {
        inside.toggle()
      }
      j = i
    }
    return inside
  }

  /// Mainland China + Hainan boundary polygon excluding Hong Kong, Macau, Taiwan,
  /// Mongolia, Kazakhstan, Kyrgyzstan, Bhutan, Nepal, Myanmar, Laos, Vietnam, Korea, Japan, and Russia.
  private static let mainlandChinaPolygon: [(Double, Double)] = [
    // Guangxi & Hainan
    (21.45, 108.05),   // Fangchenggang / Vietnam border coast
    (19.95, 108.50),   // West of Hainan
    (18.10, 108.60),   // SW Hainan
    (18.10, 110.70),   // SE Hainan
    (20.20, 111.30),   // NE Hainan / Qiongzhou Strait
    (21.35, 111.70),   // Western Guangdong coast
    (22.12, 113.45),   // Zhuhai SW (west of Macau)
    (22.22, 113.52),   // Zhuhai border west of Macau
    (22.23, 113.58),   // Just north of Macau peninsula
    (22.465, 113.86),  // Shenzhen Bay / Shekou (north of HK airport)
    (22.475, 113.96),  // Shenzhen Nanshan / Shenzhen Bay
    (22.505, 114.12),  // Shenzhen Futian / Luohu (north of HK)
    (22.55, 114.48),   // Dapeng Peninsula east of HK
    // East coast (Guangdong → Fujian → Zhejiang → Shanghai → Jiangsu → Shandong → Liaoning)
    (22.75, 116.50),   // Eastern Guangdong coast
    (23.55, 117.60),   // Fujian south coast
    (25.20, 119.80),   // Fujian coast (west of Taiwan Strait)
    (27.50, 121.30),   // Zhejiang south coast
    (30.70, 122.90),   // Zhoushan / Shanghai East China Sea
    (34.50, 121.50),   // Jiangsu coast
    (37.50, 122.90),   // Shandong peninsula east
    (38.75, 121.95),   // Dalian / Liaodong south tip
    (39.80, 124.25),   // Yalu River mouth (includes Dandong)
    // China – North Korea – Russia (NE)
    (40.15, 124.50),   // Dandong east
    (41.40, 126.50),   // Jilin / Yalu river
    (42.00, 128.10),   // Changbai / Baekdu
    (42.45, 130.65),   // Hunchun / Tumen (excludes Vladivostok)
    (44.40, 131.25),   // Suifenhe
    (45.20, 133.15),   // Xingkai / Khanka
    (48.45, 135.10),   // Fuyuan / Heixiazi (easternmost China)
    (49.50, 127.60),   // Heihe / Amur
    (53.56, 123.50),   // Mohe (northernmost China)
    (53.20, 120.50),   // Hulunbuir north
    (49.80, 116.65),   // Manzhouli (China–Russia–Mongolia tripoint)
    // China – Mongolia border (curves south around Mongolia)
    (47.80, 119.50),   // Hulunbuir east bulge
    (46.60, 119.70),   // Eastern Inner Mongolia
    (45.20, 116.50),   // Xilin Gol
    (43.65, 111.95),   // Erenhot
    (42.45, 105.00),   // Alxa north
    (42.80, 96.40),    // Gansu / Hami north
    (44.95, 91.50),    // Barkol / Mori
    (47.90, 90.50),    // Altay east
    (49.20, 87.75),    // Kanas (China–Russia–Mongolia–Kazakhstan)
    // China – Kazakhstan – Kyrgyzstan – Tajikistan
    (47.00, 82.80),    // Tacheng
    (45.15, 80.00),    // Alataw / Bortala
    (44.20, 80.35),    // Khorgos / Ili
    (42.20, 80.20),    // Khan Tengri
    (40.15, 74.85),    // Torugart / Wuqia
    (39.45, 73.85),    // Irkeshtam (westernmost Xinjiang)
    (37.20, 74.90),    // Taxkorgan / Wakhan
    // Tibet / Himalaya / Yunnan / Guangxi (excludes Nepal, Bhutan, Myanmar, Laos, Vietnam)
    (35.30, 77.90),    // Karakoram / Aksai Chin
    (32.50, 78.90),    // Ngari west
    (30.20, 81.10),    // Burang
    (28.20, 85.90),    // Gyirong (north of Kathmandu)
    (27.95, 88.85),    // Yadong / Sikkim border
    (28.35, 91.90),    // North of Bhutan (excludes Thimphu)
    (28.90, 96.60),    // Zayu / SE Tibet
    (27.80, 98.25),    // Nujiang north
    (24.00, 97.60),    // Ruili / Dehong (western Yunnan)
    (21.15, 100.30),   // Xishuangbanna SW
    (21.55, 101.85),   // Xishuangbanna SE / Laos border
    (22.60, 103.95),   // Hekou / Vietnam border
    (22.90, 106.70),   // Pingxiang / Guangxi–Vietnam border
  ]

  // MARK: - Polygon Simplification

  /// Simplifies a drawn path into a polygon with at most `maxPoints` vertices using Douglas-Peucker.
  /// Properly handles closed or near-closed loops by splitting at the vertex farthest from the start.
  static func simplifyPolygon(points: [CLLocationCoordinate2D], maxPoints: Int = 10) -> [CLLocationCoordinate2D] {
    guard maxPoints >= 2 else { return Array(points.prefix(max(0, maxPoints))) }

    // Strip redundant closing vertex if the input explicitly repeats the start point.
    var working = points
    var isExplicitlyClosed = false
    while working.count > 2,
          let first = working.first,
          let last = working.last,
          squaredDegreeDistance(first, last) < 1e-12 {
      working.removeLast()
      isExplicitlyClosed = true
    }

    guard working.count > maxPoints else { return working }

    // Compute bounding-box diagonal to scale epsilon search reliably for any polygon size.
    var minLat = Double.greatestFiniteMagnitude
    var maxLat = -Double.greatestFiniteMagnitude
    var minLng = Double.greatestFiniteMagnitude
    var maxLng = -Double.greatestFiniteMagnitude
    for pt in working {
      minLat = min(minLat, pt.latitude)
      maxLat = max(maxLat, pt.latitude)
      minLng = min(minLng, pt.longitude)
      maxLng = max(maxLng, pt.longitude)
    }
    let bboxDiag = sqrt(pow(maxLat - minLat, 2) + pow(maxLng - minLng, 2))
    let upperBoundEpsilon = max(bboxDiag * 2.0, 1e-6)

    // Detect closed/near-closed polygon rings so DP doesn't collapse them when start ≈ end.
    var farthestIndex = 0
    var maxDistSq = 0.0
    for i in 1..<working.count {
      let dSq = squaredDegreeDistance(working[0], working[i])
      if dSq > maxDistSq {
        maxDistSq = dSq
        farthestIndex = i
      }
    }
    let endDistSq = squaredDegreeDistance(working[0], working[working.count - 1])
    let treatAsClosedRing = working.count >= 3 && farthestIndex > 0 && (
      isExplicitlyClosed || endDistSq < maxDistSq * 0.25
    )

    func simplify(with epsilon: Double) -> [CLLocationCoordinate2D] {
      if treatAsClosedRing {
        let chain1 = Array(working[0...farthestIndex])
        var chain2 = Array(working[farthestIndex..<working.count])
        chain2.append(working[0])
        let r1 = douglasPeucker(chain1, epsilon: epsilon)
        let r2 = douglasPeucker(chain2, epsilon: epsilon)
        return Array(r1.dropLast()) + Array(r2.dropLast())
      } else {
        return douglasPeucker(working, epsilon: epsilon)
      }
    }

    var minEpsilon = 0.0
    var maxEpsilon = upperBoundEpsilon
    var epsilon = upperBoundEpsilon * 0.01
    var bestResult: [CLLocationCoordinate2D]?

    // Binary search for the smallest epsilon yielding <= maxPoints vertices.
    for _ in 0..<24 {
      let simplified = simplify(with: epsilon)

      if simplified.count == maxPoints {
        return simplified
      } else if simplified.count > maxPoints {
        minEpsilon = epsilon
        epsilon = (epsilon + maxEpsilon) / 2.0
      } else {
        if bestResult == nil || simplified.count > bestResult!.count {
          bestResult = simplified
        }
        maxEpsilon = epsilon
        epsilon = (minEpsilon + epsilon) / 2.0
      }
    }

    if let best = bestResult, best.count <= maxPoints {
      return best
    }

    // Fallback: uniformly downsample to guarantee <= maxPoints even for degenerate inputs.
    let stride = Double(working.count) / Double(maxPoints)
    return (0..<maxPoints).map { idx in
      working[min(Int(Double(idx) * stride), working.count - 1)]
    }
  }

  private static func squaredDegreeDistance(
    _ a: CLLocationCoordinate2D,
    _ b: CLLocationCoordinate2D
  ) -> Double {
    let dLat = a.latitude - b.latitude
    let dLng = a.longitude - b.longitude
    return dLat * dLat + dLng * dLng
  }

  private static func douglasPeucker(_ points: [CLLocationCoordinate2D], epsilon: Double) -> [CLLocationCoordinate2D] {
    guard points.count > 2 else { return points }

    var dmax = 0.0
    var index = 0
    let end = points.count - 1

    for i in 1..<end {
      let d = perpendicularDistance(pt: points[i], lineStart: points[0], lineEnd: points[end])
      if d > dmax {
        index = i
        dmax = d
      }
    }

    if dmax > epsilon {
      let recResults1 = douglasPeucker(Array(points[0...index]), epsilon: epsilon)
      let recResults2 = douglasPeucker(Array(points[index...end]), epsilon: epsilon)
      return Array(recResults1.dropLast()) + recResults2
    } else {
      return [points[0], points[end]]
    }
  }

  private static func perpendicularDistance(pt: CLLocationCoordinate2D, lineStart: CLLocationCoordinate2D, lineEnd: CLLocationCoordinate2D) -> Double {
    let x0 = pt.longitude, y0 = pt.latitude
    let x1 = lineStart.longitude, y1 = lineStart.latitude
    let x2 = lineEnd.longitude, y2 = lineEnd.latitude

    let area = abs(0.5 * (x1 * (y2 - y0) + x2 * (y0 - y1) + x0 * (y1 - y2)))
    let bottom = sqrt(pow(x1 - x2, 2) + pow(y1 - y2, 2))
    return bottom > 0 ? (area / bottom) * 2.0 : 0.0
  }
}
