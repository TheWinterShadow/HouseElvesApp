import CoreLocation
import Foundation
import MapKit

/// Roughly where the phone is, sent with each message so a question like "what's the
/// weather?" needs no "where are you?" back. City-level accuracy, refreshed when the app
/// comes to the front and before a message goes out if the last fix is over ten minutes old.
/// If you say no to location, messages simply go without it.
final class LocationProvider: NSObject, CLLocationManagerDelegate {
    static let shared = LocationProvider()

    private let manager = CLLocationManager()
    private var latest: CLLocation?
    private var place: String?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    /// Asks for permission the first time (the system shows its prompt), then gets a fix.
    func start() {
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else {
            refreshIfStale()
        }
    }

    func refreshIfStale() {
        guard isAllowed else { return }
        if let latest, latest.timestamp.timeIntervalSinceNow > -600 { return }
        manager.requestLocation()
    }

    /// What goes in a message: {"place": "Alexandria, VA, United States", "latitude": …, "longitude": …}.
    var payload: [String: Any]? {
        guard isAllowed, let latest else { return nil }
        var result: [String: Any] = ["latitude": latest.coordinate.latitude,
                                     "longitude": latest.coordinate.longitude]
        if let place { result["place"] = place }
        return result
    }

    /// The same "Alexandria, VA, United States (38.80, -77.05)" the server builds from a message.
    var summary: String? {
        guard isAllowed, let latest else { return nil }
        let coordinates = String(format: "%.2f, %.2f", latest.coordinate.latitude, latest.coordinate.longitude)
        return place.map { "\($0) (\(coordinates))" } ?? coordinates
    }

    private var isAllowed: Bool {
        [.authorizedWhenInUse, .authorizedAlways].contains(manager.authorizationStatus)
    }

    private func update(_ location: CLLocation) async {
        latest = location
        // Named once per move of a few kilometers; the server only needs the town.
        let request = MKReverseGeocodingRequest(location: location)
        if let mapItems = try? await request.reverseGeocode(), let placemark = mapItems.first {
            place = [placemark.locality, placemark.administrativeArea, placemark.country]
                .compactMap { $0 }
                .joined(separator: ", ")
        }
    }

    // MARK: CLLocationManagerDelegate

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in self.refreshIfStale() }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        Task { @MainActor in await self.update(location) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // No fix this time (indoors, airplane mode): messages go without a location.
    }
}
