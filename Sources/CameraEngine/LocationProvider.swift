@preconcurrency import CoreLocation
import Foundation
@preconcurrency import ImageIO
import Observation

/// Lightweight, Sendable geographic coordinate snapshot for opt-in EXIF `{GPS}` tagging.
public struct GeoCoordinateSnapshot: Sendable, Equatable, Codable {
    public let latitude: Double
    public let longitude: Double
    public let altitudeMeters: Double?
    public let horizontalAccuracyMeters: Double
    public let timestamp: Date

    public init(
        latitude: Double,
        longitude: Double,
        altitudeMeters: Double? = nil,
        horizontalAccuracyMeters: Double = 0.0,
        timestamp: Date = Date()
    ) {
        self.latitude = min(max(latitude.isFinite ? latitude : 0.0, -90.0), 90.0)
        self.longitude = min(max(longitude.isFinite ? longitude : 0.0, -180.0), 180.0)
        if let alt = altitudeMeters, alt.isFinite {
            self.altitudeMeters = alt
        } else {
            self.altitudeMeters = nil
        }
        self.horizontalAccuracyMeters = max(0.0, horizontalAccuracyMeters.isFinite ? horizontalAccuracyMeters : 0.0)
        self.timestamp = timestamp
    }
}

/// Pure EXIF `{GPS}` metadata dictionary builder and diagnostic privacy sanitizer.
public enum GPSExifMetadataBuilder {
    /// Formats a `GeoCoordinateSnapshot` into a standard ImageIO `{GPS}` dictionary.
    public static func makeGPSDictionary(for coordinate: GeoCoordinateSnapshot) -> [String: Any] {
        var gps: [String: Any] = [
            kCGImagePropertyGPSLatitude as String: abs(coordinate.latitude),
            kCGImagePropertyGPSLatitudeRef as String: coordinate.latitude >= 0 ? "N" : "S",
            kCGImagePropertyGPSLongitude as String: abs(coordinate.longitude),
            kCGImagePropertyGPSLongitudeRef as String: coordinate.longitude >= 0 ? "E" : "W"
        ]

        if let altitude = coordinate.altitudeMeters {
            gps[kCGImagePropertyGPSAltitude as String] = abs(altitude)
            gps[kCGImagePropertyGPSAltitudeRef as String] = altitude >= 0 ? 0 : 1
        }

        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)

        formatter.dateFormat = "HH:mm:ss.SS"
        gps[kCGImagePropertyGPSTimeStamp as String] = formatter.string(from: coordinate.timestamp)

        formatter.dateFormat = "yyyy:MM:dd"
        gps[kCGImagePropertyGPSDateStamp as String] = formatter.string(from: coordinate.timestamp)

        return gps
    }

    /// Removes `{GPS}` entries from an image metadata dictionary (used for privacy-safe diagnostic exports).
    public static func strippingGPS(from metadata: [String: Any]) -> [String: Any] {
        var sanitized = metadata
        sanitized.removeValue(forKey: kCGImagePropertyGPSDictionary as String)
        sanitized.removeValue(forKey: "{GPS}")
        return sanitized
    }
}

/// Main-actor opt-in location provider using `CLLocationManager` solely when the user enables GPS geotagging.
@MainActor
@Observable
public final class LocationProvider: NSObject, CLLocationManagerDelegate {
    public private(set) var isGeotaggingEnabled: Bool = false
    public private(set) var authorizationStatus: CLAuthorizationStatus = .notDetermined
    public private(set) var latestCoordinate: GeoCoordinateSnapshot?

    private let manager = CLLocationManager()

    public override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.distanceFilter = 15.0
        authorizationStatus = manager.authorizationStatus
    }

    /// Enables or disables opt-in GPS geotagging. Requests When-In-Use permission only when toggled on.
    public func setGeotaggingEnabled(_ enabled: Bool) {
        isGeotaggingEnabled = enabled
        if enabled {
            authorizationStatus = manager.authorizationStatus
            switch authorizationStatus {
            case .notDetermined:
                manager.requestWhenInUseAuthorization()
            case .authorizedWhenInUse, .authorizedAlways:
                manager.startUpdatingLocation()
            default:
                break
            }
        } else {
            manager.stopUpdatingLocation()
            latestCoordinate = nil
        }
    }

    public var isAuthorized: Bool {
        authorizationStatus == .authorizedWhenInUse || authorizationStatus == .authorizedAlways
    }

    // MARK: - CLLocationManagerDelegate

    public nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.authorizationStatus = status
            if self.isGeotaggingEnabled && self.isAuthorized {
                self.manager.startUpdatingLocation()
            } else if !self.isAuthorized {
                self.manager.stopUpdatingLocation()
                self.latestCoordinate = nil
            }
        }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last, loc.horizontalAccuracy >= 0 else { return }
        let snapshot = GeoCoordinateSnapshot(
            latitude: loc.coordinate.latitude,
            longitude: loc.coordinate.longitude,
            altitudeMeters: loc.verticalAccuracy >= 0 ? loc.altitude : nil,
            horizontalAccuracyMeters: loc.horizontalAccuracy,
            timestamp: loc.timestamp
        )
        Task { @MainActor [weak self] in
            guard let self, self.isGeotaggingEnabled else { return }
            self.latestCoordinate = snapshot
        }
    }
}
