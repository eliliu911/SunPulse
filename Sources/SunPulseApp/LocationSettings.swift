import CoreLocation
import SwiftUI
import SunPulseKit

/// Settings › 位置 (also the optional onboarding step): city search from the bundled offline list,
/// time zone, "use current location (once)", manual coordinates under Advanced, and a live preview of
/// today's sunrise / sunset. Everything is stored in the settings table.
struct LocationSettingsSection: View {
    @Environment(AppModel.self) private var model
    @State private var locator = OneShotLocator()
    @State private var query = ""
    @State private var advanced = false

    var body: some View {
        @Bindable var model = model
        Section(L("settings.location")) {
            LabeledContent(L("location.current")) {
                Text(currentText).font(.system(size: 12)).foregroundStyle(model.location.estimated ? T.warn : T.text2)
                    .multilineTextAlignment(.trailing)
            }
            TextField(L("location.search"), text: $query, prompt: Text(L("location.search.prompt")))
                .formRow(L("location.search"), width: 260)
            let results = CityCatalog.search(query, limit: 8)
            if !results.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(results) { c in
                        Button { model.setLocation(city: c); query = "" } label: {
                            HStack {
                                Text(cityName(c)).foregroundStyle(T.text)
                                Spacer()
                                Text("\(c.country) · \(c.timeZone)").font(T.mono(10)).foregroundStyle(T.text3)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.vertical, 2)
                    }
                }
            } else if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                Text(L("location.search.none")).font(.caption).foregroundStyle(T.text3)
            }
            Picker(L("location.timeZone"), selection: Binding(get: { model.site.settings[SiteSettings.Key.timeZone] ?? "" },
                                                            set: { model.setTimeZone($0.isEmpty ? nil : $0) })) {
                Text(String(format: L("location.timeZone.system"), TimeZone.current.identifier)).tag("")
                ForEach(zoneChoices, id: \.self) { Text($0).tag($0) }
            }
            .formRow(L("location.timeZone"))
            HStack {
                Button(L("settings.location.useCurrent")) {
                    locator.request { lat, lon in model.setLocation(latitude: lat, longitude: lon, source: "gps") }
                }
                .disabled(locator.busy)
                if locator.busy { ProgressView().controlSize(.small) }
                if model.coordinate != nil {
                    Button(L("settings.location.clear")) { model.clearLocation() }
                }
                Spacer()
            }
            if let err = locator.error { Text(err).font(.caption).foregroundStyle(T.warn) }
            DisclosureGroup(L("location.advanced"), isExpanded: $advanced) {
                TextField(L("settings.latitude"), value: Binding(get: { model.latitude }, set: { v in
                    model.setLocation(latitude: v, longitude: model.longitude, source: "manual") }),
                          format: .number.precision(.fractionLength(2)), prompt: Text(L("location.latitude.prompt"))).formRow(L("settings.latitude"), width: 120)
                TextField(L("settings.longitude"), value: Binding(get: { model.longitude }, set: { v in
                    model.setLocation(latitude: model.latitude, longitude: v, source: "manual") }),
                          format: .number.precision(.fractionLength(2)), prompt: Text(L("location.longitude.prompt"))).formRow(L("settings.longitude"), width: 120)
            }
            Text(summary).font(.caption).foregroundStyle(T.text3)
        }
    }

    /// Known zones plus the stored one (city zones may use a newer alias, e.g. Asia/Kolkata).
    private var zoneChoices: [String] {
        var z = TimeZone.knownTimeZoneIdentifiers
        if let cur = model.site.settings[SiteSettings.Key.timeZone], !z.contains(cur) { z.append(cur) }
        return z.sorted()
    }

    private func cityName(_ c: City) -> String {
        uiIsEnglish ? c.nameEN : "\(c.nameZH)  \(c.nameEN)"
    }

    private var currentText: String {
        let loc = model.location
        let coords = String(format: "%.2f, %.2f", loc.latitude, loc.longitude)
        if loc.estimated {
            return String(format: L("location.estimated"), model.siteTimeZone.identifier) + " · " + coords
        }
        let st = model.site.settings
        let place = st[SiteSettings.Key.locationCity]
            ?? CityCatalog.nearest(latitude: loc.latitude, longitude: loc.longitude).map(cityName)
        let source: String? = switch st[SiteSettings.Key.locationSource] {
        case "drawings": L("location.source.drawings")
        case "gps": L("location.source.gps")
        case "satellite": L("location.source.satellite")
        case "city": nil
        case "manual": L("location.source.manual")
        default: nil
        }
        return [place, coords, source].compactMap { $0 }.joined(separator: " · ")
    }

    private var summary: String {
        guard let d = model.solarDay() else { return L("settings.location.hint") }
        let suffix = model.location.estimated ? " " + L("sun.estimated") : ""
        switch d.kind {
        case .midnightSun: return L("settings.location.midnightSun")
        case .polarNight: return L("settings.location.polarNight")
        case .normal:
            return String(format: L("settings.location.today"), d.sunrise.map(Clock.hm) ?? "—", d.sunset.map(Clock.hm) ?? "—") + suffix
        }
    }
}

/// Overview: one line while the sun is computed from the time zone only.
struct LocationPrompt: View {
    @Environment(AppModel.self) private var model
    @State private var locator = OneShotLocator()

    var body: some View {
        if model.location.estimated {
            HStack(spacing: 10) {
                Image(systemName: "location.slash").foregroundStyle(T.warn)
                Text(String(format: L("location.prompt"), model.siteTimeZone.identifier))
                    .font(.system(size: 12)).foregroundStyle(T.text2).lineLimit(2)
                Spacer()
                if locator.busy { ProgressView().controlSize(.small) }
                Button(L("settings.location.useCurrent")) {
                    locator.request { lat, lon in model.setLocation(latitude: lat, longitude: lon, source: "gps") }
                }
                .disabled(locator.busy)
                Button(L("location.prompt.settings")) { model.section = .settings }
            }
            .controlSize(.small)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 10).fill(T.warn.opacity(0.08)))
            if let err = locator.error { Text(err).font(.caption).foregroundStyle(T.warn) }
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

/// The app's strings resolve to English (city names then show in English only).
var uiIsEnglish: Bool { Bundle.module.preferredLocalizations.first?.hasPrefix("en") ?? false }
