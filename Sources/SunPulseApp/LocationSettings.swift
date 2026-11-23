import CoreLocation
import SwiftUI
import SunPulseKit

/// Settings › Location: latitude / longitude (2 decimals) for sunrise, sunset and the day / night icon.
struct LocationSettingsSection: View {
    @Environment(AppModel.self) private var model
    @State private var locator = OneShotLocator()

    var body: some View {
        @Bindable var model = model
        Section(L("settings.location")) {
            TextField(L("settings.latitude"), value: $model.latitude, format: .number.precision(.fractionLength(2)),
                      prompt: Text(L("location.latitude.prompt"))).font(T.mono(12))
            TextField(L("settings.longitude"), value: $model.longitude, format: .number.precision(.fractionLength(2)),
                      prompt: Text(L("location.longitude.prompt"))).font(T.mono(12))
            HStack {
                Button(L("settings.location.useCurrent")) {
                    locator.request { lat, lon in model.latitude = AppModel.round2(lat); model.longitude = AppModel.round2(lon) }
                }
                .disabled(locator.busy)
                if locator.busy { ProgressView().controlSize(.small) }
                if model.coordinate != nil {
                    Button(L("settings.location.clear")) { model.latitude = nil; model.longitude = nil }
                }
                Spacer()
            }
            if let err = locator.error { Text(err).font(.caption).foregroundStyle(T.warn) }
            Text(summary).font(.caption).foregroundStyle(T.text3)
        }
    }

    private var summary: String {
        guard let d = model.solarDay() else { return L("settings.location.hint") }
        switch d.kind {
        case .midnightSun: return L("settings.location.midnightSun")
        case .polarNight: return L("settings.location.polarNight")
        case .normal:
            return String(format: L("settings.location.today"), d.sunrise.map(Clock.hm) ?? "—", d.sunset.map(Clock.hm) ?? "—")
        }
    }
}

/// Reads the location once, only when the user clicks the button. Nothing is kept but the rounded
/// coordinates the caller stores.
@MainActor @Observable
final class OneShotLocator: NSObject, CLLocationManagerDelegate {
    var busy = false
    var error: String?
    @ObservationIgnored private var manager: CLLocationManager?
    @ObservationIgnored private var done: ((Double, Double) -> Void)?

    func request(_ completion: @escaping (Double, Double) -> Void) {
        error = nil
        busy = true
        done = completion
        let m = CLLocationManager()
        m.delegate = self
        m.desiredAccuracy = kCLLocationAccuracyKilometer
        manager = m
        switch m.authorizationStatus {
        case .notDetermined: m.requestWhenInUseAuthorization()
        case .denied, .restricted: finish(L("settings.location.denied"))
        default: m.requestLocation()
        }
    }

    private func finish(_ message: String?) {
        error = message
        busy = false
        manager?.delegate = nil
        manager = nil
        done = nil
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            guard self.busy, let m = self.manager else { return }
            switch status {
            case .notDetermined: break
            case .denied, .restricted: self.finish(L("settings.location.denied"))
            default: m.requestLocation()
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let c = locations.last?.coordinate else { return }
        let lat = c.latitude, lon = c.longitude
        Task { @MainActor in
            guard self.busy else { return }
            self.done?(lat, lon)
            self.finish(nil)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let text = error.localizedDescription
        Task { @MainActor in
            guard self.busy else { return }
            self.finish(String(format: L("settings.location.failed"), text))
        }
    }
}
