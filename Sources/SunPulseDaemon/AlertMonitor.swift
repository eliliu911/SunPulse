import Foundation
import SunPulseKit
import SunPulseStore

/// The alert centre's observations: each rule looks at the collector's state and the database,
/// the pure `AlertEngine` decides, and the actions are written to the `alert` table — so alerts are
/// recorded whether or not the app is open. `service.stopped` is judged by the app.
///
/// An open alert ends only on evidence of recovery. When a rule cannot tell (night, clouds, a panel
/// that does not report, sunpulsed just started) its alert is marked `unknown` and stays as it is.
///
/// Every rule runs on its own. One that fails (its data cannot be read) says nothing: its open alerts
/// stay as they are, and `service.rule_failed` names it once it has failed for `AlertRule.failedAfter`.
extension Collector {
    func evaluateAlerts(now: Date) {
        lastAlertRun = now
        do {
            let open = try db.openAlertStates()
            let actions = alerts.evaluate(alertEvaluations(now: now, open: open), open: open, now: now)
            try db.apply(actions, now: now)
            if status.alertError != nil { onLinkChange?("alerts can be recorded again") }
            status.alertError = nil
        } catch {
            // The alerts themselves cannot be read or written: only the status can tell.
            if status.alertError == nil { onLinkChange?("alerts cannot be recorded: \(error)") }
            status.alertError = Self.brief(error)
        }
    }

    static func brief(_ error: Error) -> String { String("\(error)".prefix(300)) }

    static func stages(_ rule: AlertRule, _ c: AlertRuleConfig) -> [AlertEngine.Stage] {
        guard c.on else { return [] }
        return [AlertEngine.Stage(after: c.minutes, level: rule.level)]
    }

    func alertEvaluations(now: Date, open: [AlertEngine.Open]) -> [AlertEngine.Evaluation] {
        let cfg = config
        var out: [AlertEngine.Evaluation] = []
        var failed: [(id: AlertRule.ID, error: String)] = []
        /// Runs one rule. Switched off, it reads nothing and cannot fail.
        func judge(_ id: AlertRule.ID, _ observe: (AlertRule, AlertRuleConfig, inout AlertEngine.Evaluation) throws -> Void) {
            let rule = AlertRule.rule(id), c = cfg.rule(id)
            var e = AlertEngine.Evaluation(code: rule.code, stages: Self.stages(rule, c), dependsOnGateway: rule.dependsOnGateway)
            do {
                if c.on { try observe(rule, c, &e) }
                out.append(e)
            } catch {
                failed.append((id, Self.brief(error)))
                // Failing for longer, it is not judged: a condition seen before does not count as held
                // meanwhile. A short failure (no evaluation) leaves the waiting times alone.
                if let since = failedRules[id], now.timeIntervalSince(since) >= AlertRule.failedAfter {
                    e.judged = false; e.conditions = [:]; e.unknown = []
                    out.append(e)
                }
            }
        }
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
        judge(.meterStale) { rule, c, e in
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
        }

        // Panels: offline / low / hot (daytime window only; low also needs a high sun and a working
        // array). What they read is read at night too, so that a failure is not taken for over at dusk.
        // Whether a panel reports has nothing to do with its facing: only low and hot need those.
        let window = cfg.panelAlertMinutes * 60
        let facings = Result { try PanelInventory.orientationKeys(db: db) }
        let inventory = Result { try PanelInventory.evaluate(db: db, config: cfg, now: now, keys: (try? facings.get()) ?? [:]) }
        let labels = PanelAnalysis.labels(serials: (try? inventory.get())?.rows.map(\.serial) ?? [])
        let rows = Dictionary(((try? inventory.get())?.rows ?? []).map { ($0.serial, $0) }, uniquingKeysWith: { a, _ in a })
        func reports(_ serial: String) -> Bool { rows[serial].map { now.timeIntervalSince1970 - Double($0.ts) < window } ?? false }
        /// Open alerts of a panel that can never be compared (not placed on the roof, or fewer than 3
        /// facing its way) are outside low and hot, so they end.
        func comparable(_ panels: [InverterRow], _ keys: [String: String]) -> Set<String> {
            Set(PanelAnalysis.peerMedians(panels.map { ($0.serial, keys[$0.serial], 1) }).keys)
        }

        judge(.panelSilent) { rule, _, e in
            let panels = try inventory.get().rows
            let openSilent = Dictionary(opened(rule).map { ($0.key, $0.startedAt) }, uniquingKeysWith: min)
            func silencePanels(_ rows: [InverterRow], labels: [String: String]) -> [PanelSilence.Panel] {
                rows.map { p in
                    .init(serial: p.serial, label: labels[p.serial] ?? p.serial,
                          lastReport: Date(timeIntervalSince1970: TimeInterval(p.ts)),
                          offline: p.status == PanelState.offline.rawValue)
                }
            }
            e.judged = daytime
            guard daytime else {
                e.recovered = PanelSilence.recovered(code: rule.code, panels: silencePanels(panels, labels: [:]),
                                                     open: openSilent, silentAfter: window)
                return
            }
            let held = alerts.since.filter { $0.key.code == rule.code }.merging(openSilent) { a, _ in a }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = tz
            e.conditions = PanelSilence.conditions(
                code: rule.code, panels: silencePanels(panels, labels: labels),
                dayStart: calendar.startOfDay(for: now),
                daytimeSince: try db.daytimeSince(thresholdKW: cfg.daylightRatedKW * PanelAnalysis.daytimeShare),
                held: held, open: Set(openSilent.keys), silentAfter: window, now: now)
        }

        judge(.panelLow) { rule, c, e in
            let keys = try facings.get()
            let (panels, peers, judged, _) = try inventory.get()
            e.judged = daytime && judged
            guard daytime else { return }
            for p in panels where p.status == PanelState.low.rawValue {
                guard let median = peers[p.serial], median > 0 else { continue }
                e.conditions[AlertKey(rule.code, p.serial)] = .init(params: [
                    "panel": labels[p.serial] ?? p.serial, "percent": String(Int((p.acKW / median * 100).rounded())),
                    "threshold": String(Int(c.value ?? 70))])
            }
            // Which open alerts cannot be told recovered now.
            let compared = comparable(panels, keys)
            for o in opened(rule) {
                guard let serial = o.key.device, compared.contains(serial) else { continue }
                if !reports(serial) || (peers[serial] ?? 0) < PanelAnalysis.minMedianKW { e.unknown.insert(o.key) }
            }
        }

        // Held for the rule's minutes (30 by default) since the first report above the threshold. A
        // one-report output dip leaves a heat tail of 15–20 minutes, which must not raise an alert; a
        // heat sink that stays hot does.
        judge(.panelHotspot) { rule, _, e in
            let keys = try facings.get(), panels = try inventory.get().rows
            e.judged = daytime
            guard daytime else { return }
            let openHot = opened(rule)
            /// The lowest output at which an open alert's panel was hot.
            func hotKW(_ key: AlertKey) -> Double? { openHot.first { $0.key == key }?.params["kw"].flatMap { Double($0) } }
            for (serial, h) in hotStreak {
                let key = AlertKey(rule.code, serial)
                e.conditions[key] = .init(params: [
                    "panel": labels[serial] ?? serial, "delta": String(format: "%.1f", h.delta),
                    "readings": String(h.count), "kw": String(format: "%.3f", min(h.kW, hotKW(key) ?? h.kW))], since: h.since)
            }
            let compared = comparable(panels, keys)
            for o in openHot {
                guard let serial = o.key.device, compared.contains(serial), keys[serial] != nil else { continue }
                // The heat comes with the load: normal at less output than it was hot at proves nothing.
                if !reports(serial) || (hotCool[serial].map { $0 < hotKW(o.key) ?? 0 } ?? true) { e.unknown.insert(o.key) }
            }
        }

        // Gateway health.
        judge(.gatewayReboots) { rule, c, e in
            let n = SunPulseDatabase.reboots(try db.gatewayUptimeSamples(since: now.addingTimeInterval(-86_400)))
            if Double(n) >= (c.value ?? 3) { e.conditions[AlertKey(rule.code)] = .init(params: ["count": String(n)]) }
        }
        judge(.gatewayFlashFull) { rule, c, e in
            if let f = try db.latestGateway()?.flashPercent, f > (c.value ?? 90) {
                e.conditions[AlertKey(rule.code)] = .init(params: ["percent": String(Int(f.rounded()))])
            }
        }

        // Night-time grid import.
        judge(.nightImport) { rule, c, e in
            let live = try db.latestLive()
            if elevation <= SolarClock.horizon, let live, let g = live.gridKW, g > (c.value ?? 3),
               now.timeIntervalSince1970 - Double(live.ts) < 120 {
                let key = AlertKey(rule.code)
                let since = alerts.since[key] ?? now
                e.conditions[key] = .init(params: ["kw": String(format: "%.1f", g), "minutes": minutes(now.timeIntervalSince(since))])
            }
        }

        for f in failed where failedRules[f.id] == nil { onLinkChange?("alert rule \(f.id.rawValue) failed: \(f.error)") }
        for id in Set(failedRules.keys).subtracting(failed.map(\.id)) { onLinkChange?("alert rule \(id.rawValue) works again") }
        failedRules = Dictionary(uniqueKeysWithValues: failed.map { ($0.id, failedRules[$0.id] ?? now) })

        // The rules that failed, as one alert. All of them working again (or switched off) ends it.
        let code = AlertEvent.Code.ruleFailed.rawValue, key = AlertKey(code)
        var e = AlertEngine.Evaluation(code: code, stages: [.init(after: AlertRule.failedAfter, level: .warning)], resolvesAtOnce: true)
        if let first = failed.first {
            let since = open.first { $0.key == key }?.startedAt ?? failedRules.values.min() ?? now
            e.conditions[key] = .init(params: ["count": String(failed.count), "rules": failed.map(\.id.rawValue).joined(separator: ","),
                                               "error": first.error, "minutes": minutes(now.timeIntervalSince(since))], since: since)
        }
        out.append(e)
        return out
    }
}
