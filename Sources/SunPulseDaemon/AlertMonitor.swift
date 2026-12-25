import Foundation
import SunPulseKit
import SunPulseStore

/// The alert centre's observations: each rule looks at the collector's state and the database,
/// the pure `AlertEngine` decides, and the actions are written to the `alert` table — so alerts are
/// recorded whether or not the app is open. `service.stopped` is judged by the app.
extension Collector {
    func evaluateAlerts(now: Date) {
        lastAlertRun = now
        do {
            let evaluations = try alertEvaluations(now: now)
            let open = try db.openAlertStates()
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

    func alertEvaluations(now: Date) throws -> [AlertEngine.Evaluation] {
        let cfg = config
        var out: [AlertEngine.Evaluation] = []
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
            if link.state != .online || status.live.consecutiveFailures > 0 {
                let since = Date(timeIntervalSince1970: TimeInterval(status.live.lastSuccess ?? status.startedAt))
                e.conditions[AlertKey(e.code)] = .init(params: ["minutes": minutes(now.timeIntervalSince(since))], since: since)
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
            if daytime {
                let (panels, peers, judged) = try PanelInventory.evaluate(db: db, config: cfg, now: now)
                let labels = PanelAnalysis.labels(serials: panels.map(\.serial))
                if !judged { low.judged = false }
                let window = cfg.panelAlertMinutes * 60
                var held = alerts.since.filter { $0.key.code == silentRule.code }
                for o in try db.openAlertStates() where o.key.code == silentRule.code && held[o.key] == nil { held[o.key] = o.startedAt }
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = tz
                silent.conditions = PanelSilence.conditions(
                    code: silentRule.code,
                    panels: panels.map { p in
                        .init(serial: p.serial, label: labels[p.serial] ?? p.serial,
                              lastReport: Date(timeIntervalSince1970: TimeInterval(p.ts)),
                              offline: p.status == PanelState.offline.rawValue)
                    },
                    dayStart: calendar.startOfDay(for: now),
                    daytimeSince: try db.daytimeSince(thresholdKW: cfg.daylightRatedKW * PanelAnalysis.daytimeShare),
                    held: held, silentAfter: window, now: now)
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
                for (serial, h) in hotStreak {
                    hot.conditions[AlertKey(hotRule.code, serial)] = .init(params: [
                        "panel": labels[serial] ?? serial, "delta": String(format: "%.1f", h.delta),
                        "readings": String(h.count)], since: h.since)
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
