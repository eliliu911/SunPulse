import Foundation
import SunPulseKit

/// What the menu bar item shows. Pure formatting so every preset can be unit tested.
public enum MenuBarPreset: String, CaseIterable, Sendable, Identifiable {
    /// icon only
    case iconOnly
    /// ☀ 3.42 kW
    case solar
    /// ☀ 3.42 · ⌂ 1.20 kW
    case solarHome
    /// ↓ 1.60 kW (import) / ↑ 2.10 kW (export)
    case grid
    /// ☀ 3.42 kW · 18.6 kWh
    case solarToday
    /// ☀ 18.6 kWh
    case todaySolar
    /// ☀ 66%
    case selfSufficiency
    /// 3.4↑2.1 — PV, grid direction and grid power; no icon, no units
    case compact
    public var id: String { rawValue }
}

public enum MenuBarIcon: String, CaseIterable, Sendable, Identifiable {
    case sun, bolt, app, none
    public var id: String { rawValue }
}

public struct MenuBarOptions: Equatable, Sendable {
    public var preset: MenuBarPreset = .solar
    public var icon: MenuBarIcon = .sun
    /// 0, 1 or 2
    public var decimals: Int = 2
    public var showUnit = true
    /// With no PV production, show only the icon.
    public var nightIconOnly = true
    /// Off = icon only, whatever the preset.
    public var showData = true
    public init(preset: MenuBarPreset = .solar, icon: MenuBarIcon = .sun, decimals: Int = 2,
                showUnit: Bool = true, nightIconOnly: Bool = true, showData: Bool = true) {
        self.preset = preset; self.icon = icon; self.decimals = decimals
        self.showUnit = showUnit; self.nightIconOnly = nightIconOnly; self.showData = showData
    }
}

public struct MenuBarInput: Equatable, Sendable {
    public var pvKW: Double?
    public var loadKW: Double?
    /// > 0 import, < 0 export
    public var gridKW: Double?
    public var todayPVKWh: Double?
    public var selfSufficiency: Double?
    /// false when sunpulsed is not reachable.
    public var serviceRunning: Bool
    /// System rating, for the 1 % night threshold.
    public var ratedKW: Double?
    /// Sun position at the configured location (`DayPhase.current`); nil = no location set.
    public var phase: DayPhase?
    /// Unresolved alerts (panel low / offline, gateway offline, certificate …): drawn as a dot.
    public var openAlerts: Int
    /// Alert centre state: red (flashing / solid) or a yellow dot.
    public var alert: MenuBarAlert = .none
    public init(pvKW: Double? = nil, loadKW: Double? = nil, gridKW: Double? = nil, todayPVKWh: Double? = nil,
                selfSufficiency: Double? = nil, serviceRunning: Bool = true, ratedKW: Double? = nil, phase: DayPhase? = nil,
                openAlerts: Int = 0) {
        self.openAlerts = openAlerts
        self.pvKW = pvKW; self.loadKW = loadKW; self.gridKW = gridKW; self.todayPVKWh = todayPVKWh
        self.selfSufficiency = selfSufficiency; self.serviceRunning = serviceRunning
        self.ratedKW = ratedKW; self.phase = phase
    }
}

extension MenuBarInput {
    public func with(alert: MenuBarAlert) -> MenuBarInput { var c = self; c.alert = alert; return c }
}

public struct MenuBarContent: Equatable, Sendable {
    public enum Tone: String, Sendable { case solar, home, importing, exporting, neutral }
    public enum Piece: Equatable, Sendable {
        /// The configured icon (sun / bolt / app).
        case icon
        /// An inline SF Symbol, e.g. the house in "solar / home".
        case symbol(String, Tone)
        case text(String, Tone)
    }
    public var pieces: [Piece]
    /// sunpulsed not running: draw greyed out.
    public var dimmed: Bool
    /// Picks the sun icon's symbol (moon at night, sunrise / sunset in twilight).
    public var phase: DayPhase = .day
    /// Alert indicator next to the item (also when only the icon is shown).
    public var alertLevel: MenuBarAlert = .none
    public var alert: Bool { alertLevel != .none }

    /// Plain text for tests and accessibility: icon → ☀ (or ⚡︎ / ◉), house → ⌂.
    public func plain(icon: MenuBarIcon) -> String {
        pieces.map { p -> String in
            switch p {
            case .icon: icon == .bolt ? "⚡︎" : icon == .app ? "◉" : "☀"
            case .symbol(let s, _): s.hasPrefix("house") ? "⌂" : "•"
            case .text(let t, _): t
            }
        }.joined()
    }
}

public enum MenuBarFormat {
    /// PV below this (or below 1 % of the rating, whichever is higher) counts as night.
    public static let nightThresholdKW = 0.05

    /// Night = PV under the threshold, or the sun is down at the configured location.
    /// Without a location only the power threshold applies.
    public static func isNight(_ input: MenuBarInput) -> Bool {
        if input.phase == .night { return true }
        let threshold = max(nightThresholdKW, (input.ratedKW ?? 0) * 0.01)
        return (input.pvKW ?? 0) < threshold
    }

    public static func number(_ v: Double, _ decimals: Int) -> String {
        String(format: "%.\(min(max(decimals, 0), 2))f", locale: Locale(identifier: "en_US_POSIX"), v)
    }

    /// Icon phase: the location's phase, else day / night from the power threshold.
    public static func phase(_ input: MenuBarInput) -> DayPhase {
        if let p = input.phase { return p }
        return isNight(input) ? .night : .day
    }

    public static func content(_ input: MenuBarInput, _ o: MenuBarOptions) -> MenuBarContent {
        var c = body(input, o)
        c.phase = phase(input)
        c.alertLevel = input.alert
        return c
    }

    static func body(_ input: MenuBarInput, _ o: MenuBarOptions) -> MenuBarContent {
        let iconOnly = MenuBarContent(pieces: [.icon], dimmed: !input.serviceRunning)
        guard input.serviceRunning else { return iconOnly }
        let night = isNight(input)
        if !o.showData || o.preset == .iconOnly || (o.nightIconOnly && night && o.preset != .compact) { return iconOnly }
        if o.preset == .compact && o.nightIconOnly && night { return iconOnly }

        func n(_ v: Double) -> String { number(v, o.decimals) }
        func unit(_ u: String) -> String { o.showUnit ? " " + u : "" }
        let lead: [MenuBarContent.Piece] = o.icon == .none ? [] : [.icon, .text(" ", .neutral)]
        var pieces: [MenuBarContent.Piece]

        switch o.preset {
        case .iconOnly:
            return iconOnly
        case .solar:
            guard let pv = input.pvKW else { return iconOnly }
            pieces = lead + [.text(n(pv) + unit("kW"), .solar)]
        case .solarHome:
            guard let pv = input.pvKW else { return iconOnly }
            pieces = lead + [.text(n(pv), .solar), .text(" · ", .neutral), .symbol("house.fill", .home),
                             .text(" " + (input.loadKW.map(n) ?? "—") + unit("kW"), .home)]
        case .grid:
            guard let g = input.gridKW else { return iconOnly }
            let (arrow, tone): (String, MenuBarContent.Tone) = switch NetDirection(g) {
            case .importing: ("↓ ", .importing)
            case .exporting: ("↑ ", .exporting)
            case .balanced: ("", .neutral)
            }
            pieces = lead + [.text(arrow + n(abs(g)) + unit("kW"), tone)]
        case .solarToday:
            guard let pv = input.pvKW else { return iconOnly }
            pieces = lead + [.text(n(pv) + unit("kW"), .solar)]
            if let e = input.todayPVKWh {
                pieces += [.text(" · ", .neutral), .text(number(e, 1) + unit("kWh"), .solar)]
            }
        case .todaySolar:
            guard let e = input.todayPVKWh else { return iconOnly }
            pieces = lead + [.text(n(e) + unit("kWh"), .solar)]
        case .selfSufficiency:
            guard let s = input.selfSufficiency else { return iconOnly }
            pieces = lead + [.text(String(Int((s * 100).rounded())) + (o.showUnit ? "%" : ""), .solar)]
        case .compact:
            guard let pv = input.pvKW else { return iconOnly }
            pieces = [.text(n(pv), .solar)]
            if let g = input.gridKW {
                switch NetDirection(g) {
                case .importing: pieces.append(.text("↓" + n(g), .importing))
                case .exporting: pieces.append(.text("↑" + n(-g), .exporting))
                case .balanced: break
                }
            }
        }
        return MenuBarContent(pieces: pieces, dimmed: false)
    }
}
