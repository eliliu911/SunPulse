import Foundation
import SunPulseKit
import SunPulseStore

/// The alert centre's observations: each rule looks at the collector's state and the database,
/// the pure `AlertEngine` decides, and the actions are written to the `alert` table — so alerts are
/// recorded whether or not the app is open. `service.stopped` is judged by the app.
///
/// An open alert ends only on evidence of recovery. When a rule cannot tell (night, clouds, a panel
/// that does not report, sunpulsed just started) its alert is marked `unknown` and stays as it is.
extension Collector {
    func evaluateAlerts(now: Date) {
        lastAlertRun = now
        do {
            let open = try db.openAlertStates()
            let evaluations = try alertEvaluations(now: now, open: open)
            let actions = alerts.evaluate(evaluations, open: open, now: now)
            try db.apply(actions, now: now)
        } catch {
            maintenanceError = "alerts: \(error)"
        }
    }

    static func stages(_ rule: AlertRule, _ c: AlertRuleConfig) -> [AlertEngine.Stage] {
        guard c.on else { return [] }
        return [AlertEngine.Stage(after: c.minutes, level: rule.level)]
    }

    func alertEvaluations(now: Date, open: [AlertEngine.Open]) throws -> [AlertEngine.Evaluation] {
        let cfg = config
        var out: [AlertEngine.Evaluation] = []
        func opened(_ rule: AlertRule) -> [AlertEngine.Open] { open.filter { $0.key.code == rule.code } }
        func minutes(_ d: TimeInterval) -> String { String(Int(max(0, d) / 60)) }
        let loc = cfg.location
        let tz = cfg.resolvedTimeZone
        let daytime = AlertDaytime.contains(now, latitude: loc.latitude, longitude: loc.longitude, timeZone: tz)
        let elevation = SolarClock.elevation(at: now, latitude: loc.latitude, longitude: loc.longitude)

        // Gateway offline: yellow (pending) after 5 min, critical after 15.
        do {
            var stages: [AlertEngine.Stage] = []
            let pending = cfg.rule(.gatewayOfflinePending), main = cfg.rule(.gatewayOffline)
            if pending.on { stages.append(.init(after: pending.minutes, level: .warning, status: .pending)) }
            if main.on { stages.append(.init(after: main.minutes, level: .critical)) }
            // Offline until real data arrives again: while probing or recovering, or after a failed
            // live poll. The first successful data poll ends it at once (no debounce), dated then;
            // a later outage is a new alert with its own start.
            var e = AlertEngine.Evaluation(code: AlertRule.ID.gatewayOffline.rawValue, stages: stages, resolvesAtOnce: true)
            let key = AlertKey(e.code)
            if link.state != .online || status.live.consecutiveFailures > 0 {
                // After a restart during an outage, the open alert knows when it began.
                let since = status.live.lastSuccess.map { Date(timeIntervalSince1970: TimeInterval($0)) }
                    ?? open.first { $0.key == key }?.startedAt ?? Date(timeIntervalSince1970: TimeInterval(status.startedAt))
                e.conditions[key] = .init(params: ["minutes": minutes(now.timeIntervalSince(since))], since: since)
            } else if status.live.lastSuccess == nil {
                e.unknown.insert(key) // just started, not asked yet
            }
            out.append(e)
        }

        // Meter readings frozen. The production meter is legitimately still at night.
        do {
            let rule = AlertRule.rule(.meterStale), c = cfg.rule(.meterStale)
            var e = AlertEngine.Evaluation(code: rule.code, stages: Self.stages(rule, c), dependsOnGateway: true)
            for (serial, m) in meterChanged {
                let kind = meterKinds[serial] ?? "unknown"
                if kind == "production" && elevation <= SolarClock.horizon { continue }
                let held = now.timeIntervalSince(m.at)
                guard held >= c.minutes else { continue }
                e.conditions[AlertKey(rule.code, serial)] = .init(params: ["meter": kind, "minutes": minutes(held)], since: m.at)
            }
            // Recovered once the readings change. Still frozen at night (production meter), or no
            // change seen yet since the start: not known.
            for o in opened(rule) where e.conditions[o.key] == nil {
                guard let serial = o.key.device else { continue }
                if let m = meterChanged[serial] {
                    if !meterMoved.contains(serial) || now.timeIntervalSince(m.at) >= c.minutes { e.unknown.insert(o.key) }
                } else if meterChanged.isEmpty { e.unknown.insert(o.key) }
            }
            out.append(e)
        }

        // Panels: offline / low (daytime window only; low also needs a high sun and a working array).
        do {
            let silentRule = AlertRule.rule(.panelSilent), lowRule = AlertRule.rule(.panelLow), hotRule = AlertRule.rule(.panelHotspot)
            let silentCfg = cfg.rule(.panelSilent), lowCfg = cfg.rule(.panelLow), hotCfg = cfg.rule(.panelHotspot)
            var silent = AlertEngine.Evaluation(code: silentRule.code, stages: Self.stages(silentRule, silentCfg), judged: daytime,
                                                dependsOnGateway: true)
            var low = AlertEngine.Evaluation(code: lowRule.code, stages: Self.stages(lowRule, lowCfg), judged: daytime,
                                             dependsOnGateway: true)
            var hot = AlertEngine.Evaluation(code: hotRule.code, stages: Self.stages(hotRule, hotCfg), judged: daytime,
                                             dependsOnGateway: true)
            let window = cfg.panelAlertMinutes * 60
            let openSilent = Dictionary(opened(silentRule).map { ($0.key, $0.startedAt) }, uniquingKeysWith: min)
            func silencePanels(_ rows: [InverterRow], labels: [String: String]) -> [PanelSilence.Panel] {
                rows.map { p in
                    .init(serial: p.serial, label: labels[p.serial] ?? p.serial,
                          lastReport: Date(timeIntervalSince1970: TimeInterval(p.ts)),
                          offline: p.status == PanelState.offline.rawValue)
                }
            }
            if !daytime, !openSilent.isEmpty {
                silent.recovered = PanelSilence.recovered(code: silentRule.code, panels: silencePanels(try db.latestInverters(now: now), labels: [:]),
                                                          open: openSilent, silentAfter: window)
            }
            if daytime {
                let (panels, peers, judged, keys) = try PanelInventory.evaluate(db: db, config: cfg, now: now)
                let labels = PanelAnalysis.labels(serials: panels.map(\.serial))
                if !judged { low.judged = false }
                let held = alerts.since.filter { $0.key.code == silentRule.code }.merging(openSilent) { a, _ in a }
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = tz
                silent.conditions = PanelSilence.conditions(
                    code: silentRule.code, panels: silencePanels(panels, labels: labels),
                    dayStart: calendar.startOfDay(for: now),
                    daytimeSince: try db.daytimeSince(thresholdKW: cfg.daylightRatedKW * PanelAnalysis.daytimeShare),
                    held: held, open: Set(openSilent.keys), silentAfter: window, now: now)
                for p in panels {
                    let label = labels[p.serial] ?? p.serial
                    switch PanelState(rawValue: p.status ?? "") ?? .sleeping {
                    case .low:
                        guard let median = peers[p.serial], median > 0 else { break }
                        low.conditions[AlertKey(lowRule.code, p.serial)] = .init(params: [
                            "panel": label, "percent": String(Int((p.acKW / median * 100).rounded())),
                            "threshold": String(Int(lowCfg.value ?? 70))])
                    default: break
                    }
                }
                // Held for the rule's minutes (30 by default) since the first report above the
                // threshold. A one-report output dip leaves a heat tail of 15–20 minutes, which
                // must not raise an alert; a heat sink that stays hot does.
                let openHot = opened(hotRule)
                /// The lowest output at which an open alert's panel was hot.
                func hotKW(_ key: AlertKey) -> Double? { openHot.first { $0.key == key }?.params["kw"].flatMap { Double($0) } }
                for (serial, h) in hotStreak {
                    let key = AlertKey(hotRule.code, serial)
                    hot.conditions[key] = .init(params: [
                        "panel": labels[serial] ?? serial, "delta": String(format: "%.1f", h.delta),
                        "readings": String(h.count), "kw": String(format: "%.3f", min(h.kW, hotKW(key) ?? h.kW))], since: h.since)
                }

                // Which open alerts cannot be told recovered now. A panel that can never be compared
                // (not placed on the roof, or fewer than 3 facing its way) is outside these rules, so
                // its alert ends.
                let comparable = Set(PanelAnalysis.peerMedians(panels.map { ($0.serial, keys[$0.serial], 1) }).keys)
                let rows = Dictionary(panels.map { ($0.serial, $0) }, uniquingKeysWith: { a, _ in a })
                func reports(_ serial: String) -> Bool { rows[serial].map { now.timeIntervalSince1970 - Double($0.ts) < window } ?? false }
                for o in opened(lowRule) {
                    guard let serial = o.key.device, comparable.contains(serial) else { continue }
                    if !reports(serial) || (peers[serial] ?? 0) < PanelAnalysis.minMedianKW { low.unknown.insert(o.key) }
                }
                for o in openHot {
                    guard let serial = o.key.device, comparable.contains(serial), keys[serial] != nil else { continue }
                    // The heat comes with the load: normal at less output than it was hot at proves nothing.
                    if !reports(serial) || (hotCool[serial].map { $0 < hotKW(o.key) ?? 0 } ?? true) { hot.unknown.insert(o.key) }
                }
            }
            out += [silent, low, hot]
        }

        // Gateway health.
        do {
            let rule = AlertRule.rule(.gatewayReboots), c = cfg.rule(.gatewayReboots)
            var e = AlertEngine.Evaluation(code: rule.code, stages: Self.stages(rule, c))
            let n = SunPulseDatabase.reboots(try db.gatewayUptimeSamples(since: now.addingTimeInterval(-86_400)))
            if Double(n) >= (c.value ?? 3) { e.conditions[AlertKey(rule.code)] = .init(params: ["count": String(n)]) }
            out.append(e)
        }
        do {
            let rule = AlertRule.rule(.gatewayFlashFull), c = cfg.rule(.gatewayFlashFull)
            var e = AlertEngine.Evaluation(code: rule.code, stages: Self.stages(rule, c))
            if let f = try db.latestGateway()?.flashPercent, f > (c.value ?? 90) {
                e.conditions[AlertKey(rule.code)] = .init(params: ["percent": String(Int(f.rounded()))])
            }
            out.append(e)
        }

        // Night-time grid import.
        do {
            let rule = AlertRule.rule(.nightImport), c = cfg.rule(.nightImport)
            var e = AlertEngine.Evaluation(code: rule.code, stages: Self.stages(rule, c), dependsOnGateway: true)
            if elevation <= SolarClock.horizon, let live = try db.latestLive(), let g = live.gridKW, g > (c.value ?? 3),
               now.timeIntervalSince1970 - Double(live.ts) < 120 {
                let key = AlertKey(rule.code)
                let since = alerts.since[key] ?? now
                e.conditions[key] = .init(params: ["kw": String(format: "%.1f", g), "minutes": minutes(now.timeIntervalSince(since))])
            }
            out.append(e)
        }
        return out
    }
}
