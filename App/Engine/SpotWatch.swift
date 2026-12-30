import CoreLocation
import Foundation
import LankCore

/// Knows roughly where the phone is while Bluetooth is listening, and only if the person allowed it. Keeps nothing. Main thread only.
final class SpotWatch: NSObject, CLLocationManagerDelegate {
    enum Access: Equatable { case notAsked, allowed, imprecise, refused }

    var onAccess: ((Access) -> Void)?
    private(set) var current: Spot?
    private let manager = CLLocationManager()
    private var isWanted = false
    private var isRunning = false
    private var stopped = Date.distantPast

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.distanceFilter = 25
    }

    var access: Access {
        switch manager.authorizationStatus {
        case .notDetermined: return .notAsked
        case .authorizedWhenInUse, .authorizedAlways: return manager.accuracyAuthorization == .fullAccuracy ? .allowed : .imprecise
        default: return .refused
        }
    }

    func ask() { manager.requestWhenInUseAuthorization() }

    func run(_ wanted: Bool) {
        isWanted = wanted
        let run = wanted && access == .allowed
        guard run != isRunning else { return }
        isRunning = run
        if run {
            // After a longer break the phone may be somewhere else.
            if Date().timeIntervalSince(stopped) > 30 { current = nil }
            manager.startUpdatingLocation()
        } else {
            manager.stopUpdatingLocation()
            stopped = Date()
        }
    }

    func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        run(isWanted)
        onAccess?(access)
    }

    func locationManager(_ m: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard isRunning, let l = locations.last, abs(l.timestamp.timeIntervalSinceNow) < 30, (0...100).contains(l.horizontalAccuracy) else { return }
        current = Spot(latitude: l.coordinate.latitude, longitude: l.coordinate.longitude, accuracy: l.horizontalAccuracy)
    }

    func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {}
}
