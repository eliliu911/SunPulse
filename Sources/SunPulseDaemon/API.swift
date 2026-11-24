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

/// Simple global token bucket (the API only listens on localhost; this just stops a runaway client
/// from turning sunpulsed into a busy loop). Over the limit → 429.
public actor RateLimiter {
    let capacity: Double
    let perSecond: Double
    var tokens: Double
    var last = Date()
    public init(perSecond: Double = 20, burst: Double = 40) { self.perSecond = perSecond; capacity = burst; tokens = burst }
    public func allow(now: Date = Date()) -> Bool {
        tokens = min(capacity, tokens + now.timeIntervalSince(last) * perSecond)
        last = now
        guard tokens >= 1 else { return false }
        tokens -= 1
        return true
    }
}

public struct RateLimitMiddleware<Context: RequestContext>: RouterMiddleware {
    let limiter: RateLimiter
    public func handle(_ request: Request, context: Context,
                       next: (Request, Context) async throws -> Response) async throws -> Response {
        guard await limiter.allow() else { throw HTTPError(.tooManyRequests) }
        return try await next(request, context)
    }
}

/// Read-only JSON API. Times are UTC epoch seconds; alerts are code + params (no text).
public enum SunPulseAPI {
    public static func router(db: SunPulseDatabase, collector: Collector?, token: String,
                              inventory: InventoryProbe? = nil,
                              now: @escaping @Sendable () -> Date = { Date() }) -> Router<BasicRequestContext> {
        let router = Router(context: BasicRequestContext.self)
        let api = router.group("api/v1")
            .add(middleware: RateLimitMiddleware(limiter: RateLimiter()))
            .add(middleware: BearerAuthMiddleware(token: token))

        api.get("status") { _, _ -> Envelope<CollectorStatus?> in
            Envelope(data: await collector?.currentStatus())
        }
        api.get("live") { _, _ in Envelope(data: try db.latestLive()) }
        // Retry: poll the gateway now instead of after the current back-off wait. Reads only.
        api.post("poll") { _, _ -> Envelope<Bool> in
            collector?.pollNow()
            return Envelope(data: collector != nil)
        }
        api.get("meters") { _, _ -> Envelope<[MeterRow]> in
            let extras = await collector?.meterExtras ?? [:]
            return Envelope(data: try db.latestMeters().map { m in
                var m = m
                if let x = extras[m.serial] { m.ctScaleFactor = x.ctScaleFactor; m.model = x.model.isEmpty ? nil : x.model }
                return m
            })
        }
        // Full panel inventory, each with status producing | sleeping | low | offline.
        api.get("inverters") { _, _ in
            Envelope(data: try PanelInventory.rows(db: db, config: collector?.config ?? DaemonConfig(host: ""), now: now()))
        }
        // /inverters/{serial}/history?from&to&step — power curve plus daily energy (local days in range).
        api.get("inverters/:serial/history") { req, ctx -> Envelope<PanelHistory> in
            guard let serial = ctx.parameters.get("serial") else { throw HTTPError(.badRequest) }
            let (from, to, step) = try SunPulseAPI.range(req.uri.queryParameters, now: now())
            return Envelope(data: PanelHistory(
                power: try db.inverterHistory(serial: serial, from: from, to: to, step: step),
                daily: try db.panelDaily(serial: serial, from: db.dayString(from), to: db.dayString(to))))
        }
        api.get("gateway") { _, _ -> Envelope<GatewayRow?> in
            var g = try db.latestGateway()
            g?.serialMasked = await collector?.gatewaySerialMasked
            return Envelope(data: g)
        }
        // Suggested panel → array assignment (never applied here; the app asks the user).
        api.get("panels/assignment") { _, _ -> Envelope<AssignmentReport> in
            Envelope(data: try PanelAssignment.report(db: db, config: collector?.config ?? DaemonConfig(host: ""), now: now()))
        }

        // /history/power?from=<epoch>&to=<epoch>&step=<seconds>; default: last 24 h, 5-minute steps.
        api.get("history/power") { req, _ -> Envelope<[PowerPoint]> in
            let (from, to, step) = try SunPulseAPI.range(req.uri.queryParameters, now: now())
            return Envelope(data: try db.powerHistory(from: from, to: to, step: step))
        }

        // /history/energy?period=day|month|year[&from=YYYY-MM-DD&to=YYYY-MM-DD]
        // /history?period=day|week|month|year&start=YYYY-MM-DD — the History page in one call.
        api.get("history") { req, _ -> Envelope<HistoryReport> in
            let q = req.uri.queryParameters
            guard let period = HistoryReport.Period(rawValue: q.get("period").map { String($0) } ?? "day"),
                  let start = q.get("start").map({ String($0) }), start.count == 10, db.dayBounds(start) != nil else {
                throw HTTPError(.badRequest, message: "period must be day, week, month or year; start YYYY-MM-DD")
            }
            return Envelope(data: try HistoryReport.build(db: db, config: collector?.config ?? DaemonConfig(host: ""),
                                                          period: period, start: start, now: now()))
        }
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
            guard from < to, to.timeIntervalSince(from) <= SunPulseAPI.maxSlotSpan else {
                throw HTTPError(.badRequest, message: "invalid range (at most 92 days of 15-minute slots)")
            }
            return Envelope(data: try db.energySlotRows(from: from, to: to))
        }

        // /history/energy/gaps?from&to — energy across stretches without samples (total only).
        api.get("history/energy/gaps") { req, _ -> Envelope<[EnergyGapRow]> in
            let q = req.uri.queryParameters
            let to = q.get("to", as: Double.self).map(Date.init(timeIntervalSince1970:)) ?? now()
            let from = q.get("from", as: Double.self).map(Date.init(timeIntervalSince1970:)) ?? to.addingTimeInterval(-86_400)
            return Envelope(data: try db.energyGaps(from: from, to: to))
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

        // Read-only diagnostic: which device lists the gateway answers (also saved as inventory.json).
        api.get("diagnostics/inventory") { _, _ -> Response in
            guard let inventory else { throw HTTPError(.notFound) }
            let data = try await inventory.run()
            return Response(status: .ok, headers: [.contentType: "application/json"],
                            body: .init(byteBuffer: ByteBuffer(bytes: data)))
        }
        return router
    }

    /// Longest history range (1 year), most points per series, longest 15-minute slot range.
    public static let maxSpan: TimeInterval = 366 * 86_400
    public static let maxPoints = 2000
    public static let maxSlotSpan: TimeInterval = 92 * 86_400

    /// from/to (epoch s, default last 24 h) and step (s, default 300). Ranges over a year are
    /// rejected; a step that would return more than `maxPoints` buckets is raised (downsampled).
    static func range(_ q: Parameters, now: Date) throws -> (Date, Date, Int) {
        let to = q.get("to", as: Double.self).map(Date.init(timeIntervalSince1970:)) ?? now
        let from = q.get("from", as: Double.self).map(Date.init(timeIntervalSince1970:)) ?? to.addingTimeInterval(-86_400)
        guard from < to else { throw HTTPError(.badRequest, message: "from must be before to") }
        let span = to.timeIntervalSince(from)
        guard span <= maxSpan else { throw HTTPError(.badRequest, message: "range is limited to one year") }
        let requested = max(q.get("step", as: Int.self) ?? 300, 60)
        let step = max(requested, Int((span / Double(maxPoints)).rounded(.up)))
        return (from, to, step)
    }
}
