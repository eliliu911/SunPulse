import Foundation
import Hummingbird
import SunPulseKit
import SunPulseStore

extension LiveRow: ResponseEncodable {}
extension MeterRow: ResponseEncodable {}
extension InverterRow: ResponseEncodable {}
extension GatewayRow: ResponseEncodable {}
extension PowerPoint: ResponseEncodable {}
extension EnergyRow: ResponseEncodable {}
extension AlertRow: ResponseEncodable {}
extension EnergySlotRow: ResponseEncodable {}
extension InverterPoint: ResponseEncodable {}
extension PanelHistory: ResponseEncodable {}
extension CollectorStatus: ResponseEncodable {}

/// `{"data": …}` so every response is a JSON object; `null` when nothing has been collected yet.
public struct Envelope<T: Encodable & Sendable>: ResponseEncodable, Sendable {
    public var data: T
}

extension Envelope: Decodable where T: Decodable {}

/// Rejects requests without `Authorization: Bearer <token>` (constant-time compare).
public struct BearerAuthMiddleware<Context: RequestContext>: RouterMiddleware {
    let token: String
    public init(token: String) { self.token = token }

    public func handle(_ request: Request, context: Context,
                       next: (Request, Context) async throws -> Response) async throws -> Response {
        let header = request.headers[.authorization] ?? ""
        let prefix = "Bearer "
        guard header.hasPrefix(prefix), Self.equal(String(header.dropFirst(prefix.count)), token) else {
            throw HTTPError(.unauthorized)
        }
        return try await next(request, context)
    }

    static func equal(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        return zip(x, y).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

/// Read-only JSON API. Times are UTC epoch seconds; alerts are code + params (no text).
public enum SunPulseAPI {
    public static func router(db: SunPulseDatabase, collector: Collector?, token: String,
                              now: @escaping @Sendable () -> Date = { Date() }) -> Router<BasicRequestContext> {
        let router = Router(context: BasicRequestContext.self)
        let api = router.group("api/v1").add(middleware: BearerAuthMiddleware(token: token))

        api.get("status") { _, _ -> Envelope<CollectorStatus?> in
            Envelope(data: await collector?.currentStatus())
        }
        api.get("live") { _, _ in Envelope(data: try db.latestLive()) }
        api.get("meters") { _, _ in Envelope(data: try db.latestMeters()) }
        // Full panel inventory, each with status producing | sleeping | low | offline.
        let config = collector?.config ?? DaemonConfig(host: "")
        api.get("inverters") { _, _ in Envelope(data: try PanelInventory.rows(db: db, config: config, now: now())) }
        // /inverters/{serial}/history?from&to&step — power curve plus daily energy (local days in range).
        api.get("inverters/:serial/history") { req, ctx -> Envelope<PanelHistory> in
            guard let serial = ctx.parameters.get("serial") else { throw HTTPError(.badRequest) }
            let (from, to, step) = try SunPulseAPI.range(req.uri.queryParameters, now: now())
            return Envelope(data: PanelHistory(
                power: try db.inverterHistory(serial: serial, from: from, to: to, step: step),
                daily: try db.panelDaily(serial: serial, from: db.dayString(from), to: db.dayString(to))))
        }
        api.get("gateway") { _, _ in Envelope(data: try db.latestGateway()) }

        // /history/power?from=<epoch>&to=<epoch>&step=<seconds>; default: last 24 h, 5-minute steps.
        api.get("history/power") { req, _ -> Envelope<[PowerPoint]> in
            let q = req.uri.queryParameters
            let to = q.get("to", as: Double.self).map(Date.init(timeIntervalSince1970:)) ?? now()
            let from = q.get("from", as: Double.self).map(Date.init(timeIntervalSince1970:))
                ?? to.addingTimeInterval(-86_400)
            let step = q.get("step", as: Int.self) ?? 300
            guard from < to else { throw HTTPError(.badRequest, message: "from must be before to") }
            guard to.timeIntervalSince(from) / Double(max(step, 10)) <= 10_000 else {
                throw HTTPError(.badRequest, message: "too many points; increase step")
            }
            return Envelope(data: try db.powerHistory(from: from, to: to, step: step))
        }

        // /history/energy?period=day|month|year[&from=YYYY-MM-DD&to=YYYY-MM-DD]
        api.get("history/energy") { req, _ -> Envelope<[EnergyRow]> in
            let q = req.uri.queryParameters
            let raw = q.get("period").map { String($0) } ?? "day"
            guard let period = EnergyPeriod(rawValue: raw) else {
                throw HTTPError(.badRequest, message: "period must be day, month or year")
            }
            return Envelope(data: try db.energy(period, from: q.get("from").map { String($0) },
                                                to: q.get("to").map { String($0) }))
        }

        // /history/energy/slots?from=<epoch>&to=<epoch>; 15-minute energy, default: last 24 h.
        api.get("history/energy/slots") { req, _ -> Envelope<[EnergySlotRow]> in
            let q = req.uri.queryParameters
            let to = q.get("to", as: Double.self).map(Date.init(timeIntervalSince1970:)) ?? now()
            let from = q.get("from", as: Double.self).map(Date.init(timeIntervalSince1970:))
                ?? to.addingTimeInterval(-86_400)
            guard from < to, to.timeIntervalSince(from) <= 400 * 86_400 else {
                throw HTTPError(.badRequest, message: "invalid range")
            }
            return Envelope(data: try db.energySlotRows(from: from, to: to))
        }

        // /history/inverter?serial=…&from&to&step — one panel; /history/inverters/median — array median.
        api.get("history/inverter") { req, _ -> Envelope<[InverterPoint]> in
            guard let serial = req.uri.queryParameters.get("serial") else {
                throw HTTPError(.badRequest, message: "serial is required")
            }
            let (from, to, step) = try SunPulseAPI.range(req.uri.queryParameters, now: now())
            return Envelope(data: try db.inverterHistory(serial: String(serial), from: from, to: to, step: step))
        }
        api.get("history/inverters/median") { req, _ -> Envelope<[InverterPoint]> in
            let (from, to, step) = try SunPulseAPI.range(req.uri.queryParameters, now: now())
            return Envelope(data: try db.inverterMedianHistory(from: from, to: to, step: step))
        }

        // /alerts[?open=true&limit=n]
        api.get("alerts") { req, _ -> Envelope<[AlertRow]> in
            let q = req.uri.queryParameters
            let open = q.get("open").map { $0 == "true" || $0 == "1" } ?? false
            let limit = min(max(q.get("limit", as: Int.self) ?? 200, 1), 1000)
            return Envelope(data: try db.alerts(openOnly: open, limit: limit))
        }
        return router
    }

    static func range(_ q: Parameters, now: Date) throws -> (Date, Date, Int) {
        let to = q.get("to", as: Double.self).map(Date.init(timeIntervalSince1970:)) ?? now
        let from = q.get("from", as: Double.self).map(Date.init(timeIntervalSince1970:)) ?? to.addingTimeInterval(-86_400)
        let step = q.get("step", as: Int.self) ?? 300
        guard from < to, to.timeIntervalSince(from) / Double(max(step, 60)) <= 10_000 else {
            throw HTTPError(.badRequest, message: "invalid range or step")
        }
        return (from, to, step)
    }
}
