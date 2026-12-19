import CoreLocation
import Foundation
import UIKit

struct SFLocationSnapshot {
  let lat: Double
  let lon: Double
  let headingDeg: Double
  let speedKmh: Double
  let hasFix: Bool
}

final class SFLocationTracker: NSObject, CLLocationManagerDelegate {
  static let shared = SFLocationTracker()

  private let manager = CLLocationManager()
  private let lock = NSLock()

  private var rawLat: Double = 21.028511
  private var rawLon: Double = 105.854444
  private var targetLat: Double = 21.028511
  private var targetLon: Double = 105.854444
  private var smoothedLat: Double = 21.028511
  private var smoothedLon: Double = 105.854444
  private var targetHeadingDeg: Double = 0.0
  private var smoothedHeadingDeg: Double = 0.0
  private var lastSpeedMps: Double = 0.0
  private var hasFix: Bool = false
  private var lastFixAt: Date = .distantPast
  private var lastStepAt: Date = Date()

  private override init() {
    super.init()
    UIDevice.current.isBatteryMonitoringEnabled = true
    manager.delegate = self
    manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
    manager.distanceFilter = kCLDistanceFilterNone
    manager.headingFilter = 2.0
    manager.pausesLocationUpdatesAutomatically = false
    manager.activityType = .automotiveNavigation
    if Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") is [String],
       (Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String])?.contains("location") == true {
      manager.allowsBackgroundLocationUpdates = true
      manager.showsBackgroundLocationIndicator = true
    }
  }

  func start() {
    DispatchQueue.main.async { [weak self] in
      guard let self = self else { return }
      let status = self.manager.authorizationStatus
      if status == .notDetermined {
        self.manager.requestAlwaysAuthorization()
      }
      self.manager.startUpdatingLocation()
      self.manager.startUpdatingHeading()
    }
  }

  func stop() {
    DispatchQueue.main.async { [weak self] in
      self?.manager.stopUpdatingLocation()
      self?.manager.stopUpdatingHeading()
    }
  }

  func currentBatteryPercent() -> Int {
    let raw = UIDevice.current.batteryLevel
    if raw >= 0 {
      return min(100, max(0, Int((raw * 100.0).rounded())))
    }
    return 85
  }

  func interpolatedSnapshot() -> SFLocationSnapshot {
    lock.lock()
    defer { lock.unlock() }
    let now = Date()
    let dtSec = min(0.25, max(0.0, now.timeIntervalSince(lastStepAt)))
    lastStepAt = now

    if hasFix {
      let fixAge = now.timeIntervalSince(lastFixAt)
      if fixAge < 2.2 && lastSpeedMps > 1.2 {
        let dist = lastSpeedMps * dtSec * 0.96
        let rad = targetHeadingDeg * .pi / 180.0
        let dLat = (dist * cos(rad)) / 111320.0
        let cosLat = max(0.2, cos(targetLat * .pi / 180.0))
        let dLon = (dist * sin(rad)) / (111320.0 * cosLat)
        targetLat += dLat
        targetLon += dLon
      }
      let posAlpha = 1.0 - exp(-dtSec * 8.5)
      let headAlpha = 1.0 - exp(-dtSec * 7.5)
      smoothedLat += (targetLat - smoothedLat) * posAlpha
      smoothedLon += (targetLon - smoothedLon) * posAlpha
      let deltaHead = shortestAngleDelta(from: smoothedHeadingDeg, to: targetHeadingDeg)
      smoothedHeadingDeg = normalizeDeg(smoothedHeadingDeg + deltaHead * headAlpha)
    }

    return SFLocationSnapshot(
      lat: smoothedLat,
      lon: smoothedLon,
      headingDeg: smoothedHeadingDeg,
      speedKmh: max(0.0, lastSpeedMps * 3.6),
      hasFix: hasFix
    )
  }

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    guard let loc = locations.last, loc.horizontalAccuracy >= 0 && loc.horizontalAccuracy < 120 else {
      return
    }
    lock.lock()
    let newLat = loc.coordinate.latitude
    let newLon = loc.coordinate.longitude
    let speed = max(0.0, loc.speed)
    var nextHeading = targetHeadingDeg
    if loc.course >= 0 && speed > 1.2 {
      nextHeading = normalizeDeg(loc.course)
    } else if hasFix {
      let moved = haversineMeters(rawLat, rawLon, newLat, newLon)
      if moved >= 3.0 {
        nextHeading = bearingDeg(fromLat: rawLat, fromLon: rawLon, toLat: newLat, toLon: newLon)
      }
    }
    rawLat = newLat
    rawLon = newLon
    targetLat = newLat
    targetLon = newLon
    targetHeadingDeg = nextHeading
    lastSpeedMps = speed
    lastFixAt = Date()
    if !hasFix {
      smoothedLat = newLat
      smoothedLon = newLon
      smoothedHeadingDeg = nextHeading
      hasFix = true
    }
    lock.unlock()
  }

  func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
    let h = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
    guard h >= 0 else { return }
    lock.lock()
    if lastSpeedMps < 1.2 {
      targetHeadingDeg = normalizeDeg(h)
    }
    lock.unlock()
  }

  private func normalizeDeg(_ deg: Double) -> Double {
    var d = deg.truncatingRemainder(dividingBy: 360.0)
    if d < 0 { d += 360.0 }
    return d
  }

  private func shortestAngleDelta(from: Double, to: Double) -> Double {
    var delta = (to - from).truncatingRemainder(dividingBy: 360.0)
    if delta > 180.0 { delta -= 360.0 }
    if delta < -180.0 { delta += 360.0 }
    return delta
  }

  private func haversineMeters(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
    let r = 6371000.0
    let p1 = lat1 * .pi / 180.0
    let p2 = lat2 * .pi / 180.0
    let dp = (lat2 - lat1) * .pi / 180.0
    let dl = (lon2 - lon1) * .pi / 180.0
    let a = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
    return 2.0 * r * atan2(sqrt(a), sqrt(1.0 - a))
  }

  private func bearingDeg(fromLat: Double, fromLon: Double, toLat: Double, toLon: Double) -> Double {
    let p1 = fromLat * .pi / 180.0
    let p2 = toLat * .pi / 180.0
    let dl = (toLon - fromLon) * .pi / 180.0
    let y = sin(dl) * cos(p2)
    let x = cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dl)
    return normalizeDeg(atan2(y, x) * 180.0 / .pi)
  }
}
