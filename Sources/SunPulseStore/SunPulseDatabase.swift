import Foundation
import GRDB
import SunPulseKit

/// SQLite storage for SunPulse. All timestamps are local receive time, UTC epoch seconds.
/// Device clocks (`time`, `msmtEps`) are kept only as `measured_at` for change detection.
public final class SunPulseDatabase: Sendable {
    public let writer: any DatabaseWriter
    /// Time zone used for daily/monthly/yearly energy buckets.
    public let timeZone: TimeZone

    /// File-backed database (WAL mode). Creates the parent directory.
    public convenience init(path: String, timeZone: TimeZone = .current) throws {
        try FileManager.default.createDirectory(at: URL(fileURLWithPath: path).deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        var config = Configuration()
        config.maximumReaderCount = 2 // one API reader plus one spare; keeps memory and file handles small
        // Bound the page cache per connection (default ~2 MB): it fills as the file grows, so cap it.
        config.prepareDatabase { db in try db.execute(sql: "PRAGMA cache_size = -1024") }
        let pool = try DatabasePool(path: path, configuration: config)
        try Self.backupBeforeMigrating(pool, path: path, timeZone: timeZone)
        try self.init(writer: pool, timeZone: timeZone)
    }

    /// An existing database that is about to get a schema migration is first copied (online
    /// backup, consistent even while the other process writes) to `<path>.pre-<migration>.bak`,
    /// named after the newest migration it already has. Only the newest such copy is kept.
    static func backupBeforeMigrating(_ pool: DatabasePool, path: String, timeZone: TimeZone) throws {
        let migrator = migrator(timeZone: timeZone)
        let (applied, done) = try pool.read { (try migrator.appliedIdentifiers($0), try migrator.hasCompletedMigrations($0)) }
        guard !applied.isEmpty, !done else { return }
        let last = migrator.migrations.last(where: applied.contains) ?? "unknown"
        let url = URL(fileURLWithPath: path)
        let dir = url.deletingLastPathComponent(), prefix = url.lastPathComponent + ".pre-"
        let target = dir.appendingPathComponent(prefix + last + ".bak")
        let fm = FileManager.default
        // Write the new copy first (to a temporary name); only once it exists are older copies removed.
        let tmp = dir.appendingPathComponent(prefix + last + ".bak.tmp")
        try? fm.removeItem(at: tmp)
        do {
            try pool.backup(to: try DatabaseQueue(path: tmp.path))
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
        for old in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where old.hasPrefix(prefix) && old.hasSuffix(".bak") {
            try? fm.removeItem(at: dir.appendingPathComponent(old))
        }
        try fm.moveItem(at: tmp, to: target)
    }

    /// In-memory database, for tests.
    public static func inMemory(timeZone: TimeZone = .current) throws -> SunPulseDatabase {
        try SunPulseDatabase(writer: DatabaseQueue(), timeZone: timeZone)
    }

    init(writer: any DatabaseWriter, timeZone: TimeZone) throws {
        self.writer = writer
        self.timeZone = timeZone
        try Self.migrator(timeZone: timeZone).migrate(writer)
    }

    static func migrator(timeZone tz: TimeZone) -> DatabaseMigrator {
        var m = DatabaseMigrator()
        m.registerMigration("v1") { db in
            try db.execute(sql: """
                CREATE TABLE device (
                    serial TEXT PRIMARY KEY,
                    type TEXT NOT NULL,          -- meter | inverter | gateway
                    kind TEXT,                   -- production | consumption | unknown (meters)
                    model TEXT,
                    first_seen INTEGER NOT NULL,
                    last_seen INTEGER NOT NULL
                );
                CREATE TABLE live_sample (
                    ts INTEGER PRIMARY KEY,
                    pv_kw REAL NOT NULL,
                    grid_kw REAL,
                    load_kw REAL,
                    pv_source TEXT NOT NULL,
                    grid_source TEXT,
                    ess_kw REAL,
                    soc REAL,
                    pv_kwh REAL,                 -- lifetime counters at this moment
                    imported_kwh REAL,
                    exported_kwh REAL
                );
                CREATE TABLE meter_sample (
                    ts INTEGER NOT NULL,
                    serial TEXT NOT NULL,
                    kind TEXT NOT NULL,
                    measured_at INTEGER,
                    total_kw REAL NOT NULL,
                    l1_kw REAL, l2_kw REAL,
                    kvar REAL, kva REAL, pf REAL,
                    l1n_v REAL, l2n_v REAL, l12_v REAL,
                    l1_a REAL, l2_a REAL, hz REAL,
                    imported_kwh REAL, exported_kwh REAL, net_kwh REAL,
                    PRIMARY KEY (ts, serial)
                );
                CREATE TABLE inverter_sample (
                    ts INTEGER NOT NULL,
                    serial TEXT NOT NULL,
                    measured_at INTEGER,
                    ac_kw REAL NOT NULL,
                    ac_v REAL, ac_a REAL, hz REAL, heatsink_c REAL,
                    dc_v REAL, dc_a REAL, dc_kw REAL,
                    lifetime_kwh REAL,
                    PRIMARY KEY (ts, serial)
                );
                CREATE INDEX inverter_sample_serial ON inverter_sample(serial, ts);
                CREATE TABLE gateway_sample (
                    ts INTEGER PRIMARY KEY,
                    model TEXT, sw_rev TEXT, hw_rev TEXT,
                    uptime_s REAL, cpu_pct REAL, ram_pct REAL, flash_pct REAL, flash_wear_pct REAL
                );
                CREATE TABLE energy_15min (
                    slot INTEGER PRIMARY KEY,    -- start of the 15-minute slot
                    pv_kwh REAL NOT NULL DEFAULT 0,
                    imported_kwh REAL NOT NULL DEFAULT 0,
                    exported_kwh REAL NOT NULL DEFAULT 0
                );
                CREATE TABLE energy_daily (
                    day TEXT PRIMARY KEY,        -- local date YYYY-MM-DD
                    pv_kwh REAL NOT NULL DEFAULT 0,
                    imported_kwh REAL NOT NULL DEFAULT 0,
                    exported_kwh REAL NOT NULL DEFAULT 0
                );
                CREATE TABLE alert (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    code TEXT NOT NULL,
                    level TEXT NOT NULL,
                    device_serial TEXT,
                    params TEXT NOT NULL,        -- JSON object; text is produced by front ends
                    raised_at INTEGER NOT NULL,
                    resolved_at INTEGER
                );
                CREATE INDEX alert_open ON alert(code, device_serial, resolved_at);
                """)
        }
        m.registerMigration("v2") { db in
            // Gateway clock (for the offset display) and poll round-trip time.
            try db.execute(sql: "ALTER TABLE live_sample ADD COLUMN device_ts INTEGER")
            try db.execute(sql: "ALTER TABLE live_sample ADD COLUMN latency_ms INTEGER")
        }
        m.registerMigration("v3") { db in
            // Panel inventory: the device row keeps the last known reading so panels stay listed
            // (with history) when the gateway stops reporting them at night.
            for col in ["roof TEXT", "last_report INTEGER", "last_measured_at INTEGER", "last_ac_kw REAL",
                        "last_ac_v REAL", "last_hz REAL", "last_heatsink_c REAL", "last_dc_v REAL",
                        "last_dc_a REAL", "last_lifetime_kwh REAL"] {
                try db.execute(sql: "ALTER TABLE device ADD COLUMN \(col)")
            }
            try db.execute(sql: """
                CREATE TABLE inverter_daily (
                    serial TEXT NOT NULL,
                    day TEXT NOT NULL,           -- local date YYYY-MM-DD
                    kwh REAL NOT NULL DEFAULT 0, -- sum of lifetime_kwh differences that day
                    PRIMARY KEY (serial, day)
                )
                """)
            // Backfill from the raw samples still on disk.
            let rows = try Row.fetchAll(db, sql: "SELECT * FROM inverter_sample ORDER BY serial, ts")
            var prev: (serial: String, kwh: Double?)?
            for r in rows {
                let serial: String = r["serial"]
                let lifetime: Double? = r["lifetime_kwh"]
                let ts: Int64 = r["ts"]
                let day = Self.dayString(Date(timeIntervalSince1970: TimeInterval(ts)), tz)
                let d = prev?.serial == serial ? Derivation.delta(from: prev?.kwh, to: lifetime) : 0
                try addPanelEnergy(db, serial: serial, day: day, kWh: d)
                prev = (serial, lifetime ?? prev?.kwh)
                try setLastReading(db, serial: serial, row: r)
            }
        }
        m.registerMigration("v4") { db in
            // Site configuration lives in the user's database, not in code: key → value text.
            // Secrets are never stored here (password / token stay in their 0600 files).
            try db.execute(sql: """
                CREATE TABLE setting (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL,
                    updated_at INTEGER NOT NULL
                );
                CREATE TABLE panel_group (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    name TEXT NOT NULL,
                    orientation TEXT,
                    position INTEGER NOT NULL DEFAULT 0
                );
                """)
        }
        m.registerMigration("v5") { db in
            // Energy across data gaps, and the meter snapshot behind grid / load (the PVS6 refreshes
            // meters every 5 minutes while PV is live every 10 s).
            try db.execute(sql: """
                CREATE TABLE energy_gap (
                    start_ts INTEGER PRIMARY KEY,   -- last sample before the gap
                    end_ts INTEGER NOT NULL,        -- first sample after it
                    pv_kwh REAL NOT NULL, imported_kwh REAL NOT NULL, exported_kwh REAL NOT NULL
                );
                ALTER TABLE live_sample ADD COLUMN snap_pv_kw REAL;
                ALTER TABLE live_sample ADD COLUMN grid_measured_at INTEGER;
                -- Arrays from the installation drawings: orientation, tilt, panel count.
                ALTER TABLE panel_group ADD COLUMN azimuth REAL;
                ALTER TABLE panel_group ADD COLUMN alt_azimuth REAL;
                ALTER TABLE panel_group ADD COLUMN tilt REAL;
                ALTER TABLE panel_group ADD COLUMN expected_count INTEGER;
                """)
            try repairGaps(db, timeZone: tz)
            try resetAutoGroups(db)
        }
        m.registerMigration("v6") { db in
            // Per-day rollup for the History page: peak PV and data coverage of finished days, kept
            // after the live samples behind them are deleted (30 days), so year views stay fast.
            try db.execute(sql: """
                CREATE TABLE day_summary (
                    day TEXT PRIMARY KEY,           -- local date YYYY-MM-DD
                    peak_pv_kw REAL, peak_ts INTEGER,
                    data_from INTEGER, data_to INTEGER,
                    missing_min INTEGER NOT NULL DEFAULT 0, gap_min INTEGER NOT NULL DEFAULT 0
                );
                CREATE INDEX IF NOT EXISTS inverter_daily_day ON inverter_daily(day);
                """)
        }
        m.registerMigration("v7") { db in
            // Roof hologram: the drawn roof (one JSON document, imported once from roof-layout.json)
            // and, per panel, orientation probabilities, its array / slot and whether the user confirmed it.
            try db.execute(sql: """
                CREATE TABLE roof_layout (
                    id INTEGER PRIMARY KEY CHECK (id = 1),
                    json TEXT NOT NULL,
                    updated INTEGER NOT NULL
                );
                CREATE TABLE panel_orientation (
                    serial TEXT PRIMARY KEY,
                    p_south REAL NOT NULL, p_west REAL NOT NULL, p_east REAL NOT NULL, p_north REAL NOT NULL,
                    array TEXT NOT NULL, slot INTEGER NOT NULL,
                    confirmed INTEGER NOT NULL DEFAULT 0,
                    source TEXT, updated INTEGER NOT NULL
                );
                """)
        }
        m.registerMigration("v8") { db in
            // Facing / array confirmed (curves can tell) vs slot confirmed (only shading or the user can).
            // Placements the user confirmed in a correction file were exact: their slots count as confirmed.
            try db.execute(sql: """
                ALTER TABLE panel_orientation ADD COLUMN slot_confirmed INTEGER NOT NULL DEFAULT 0;
                UPDATE panel_orientation SET slot_confirmed = 1 WHERE confirmed = 1
                    AND source IN (SELECT value FROM setting WHERE key LIKE 'roof.correction.%');
                """)
        }
        m.registerMigration("v9") { db in
            // Array confirmed without its slot (same-facing arrays, e.g. AR-01 / AR-02), and why a
            // placeholder slot was chosen (e.g. "shading": inferred from the shadow order).
            try db.execute(sql: """
                ALTER TABLE panel_orientation ADD COLUMN array_confirmed INTEGER NOT NULL DEFAULT 0;
                ALTER TABLE panel_orientation ADD COLUMN slot_basis TEXT;
                UPDATE panel_orientation SET array_confirmed = 1 WHERE slot_confirmed = 1;
                """)
        }
        m.registerMigration("v10") { db in
            // Alert centre: lifecycle (pending → active → acknowledged → resolved), when the
            // condition began, acknowledgement, mute, recovery debounce and grouping under a parent
            // (gateway offline).
            try db.execute(sql: """
                ALTER TABLE alert ADD COLUMN status TEXT NOT NULL DEFAULT 'active';
                ALTER TABLE alert ADD COLUMN started_at INTEGER;
                ALTER TABLE alert ADD COLUMN acked_at INTEGER;
                ALTER TABLE alert ADD COLUMN muted_until INTEGER;
                ALTER TABLE alert ADD COLUMN mute_kind TEXT;
                ALTER TABLE alert ADD COLUMN clearing_since INTEGER;
                ALTER TABLE alert ADD COLUMN parent_id INTEGER;
                ALTER TABLE alert ADD COLUMN updated_at INTEGER;
                UPDATE alert SET started_at = raised_at, updated_at = COALESCE(resolved_at, raised_at);
                UPDATE alert SET status = 'resolved' WHERE resolved_at IS NOT NULL;
                CREATE INDEX alert_time ON alert(raised_at);
                """)
        }
        m.registerMigration("v11") { db in
            // Gateway health record (hourly, kept for a year): what the PVS6 looked like before it
            // hung or restarted. Seeded from the gateway samples still on disk (last 7 days).
            try db.execute(sql: """
                CREATE TABLE gateway_health (
                    ts INTEGER PRIMARY KEY,
                    uptime_s REAL, cpu_pct REAL, ram_pct REAL, flash_pct REAL, flash_wear_pct REAL,
                    sw_rev TEXT
                );
                INSERT OR IGNORE INTO gateway_health (ts, uptime_s, cpu_pct, ram_pct, flash_pct, flash_wear_pct, sw_rev)
                    SELECT ts, uptime_s, cpu_pct, ram_pct, flash_pct, flash_wear_pct, sw_rev FROM gateway_sample;
                """)
            try dropFasterPollSettings(db)
        }
        m.registerMigration("v12") { db in
            // Per-panel 15-minute curves, kept long term (raw inverter samples live 7 days). Filled by
            // the hourly housekeeping; its first run backfills the raw samples still on disk.
            try db.execute(sql: """
                CREATE TABLE inverter_15min (
                    slot INTEGER NOT NULL,
                    serial TEXT NOT NULL,
                    kw_avg REAL NOT NULL, kw_max REAL NOT NULL,
                    kwh REAL,
                    heatsink_avg REAL, heatsink_max REAL,
                    samples INTEGER NOT NULL,
                    PRIMARY KEY (slot, serial)
                );
                CREATE INDEX inverter_15min_serial ON inverter_15min(serial, slot);
                """)
        }
        m.registerMigration("v13") { db in
            // 0.11.26: energy that earlier builds lost or put on the wrong day (see EnergyRepair.swift).
            try repairGridEnergy(db, timeZone: tz)
            try repairPanelSlots(db, timeZone: tz)
        }
        return m
    }

    /// Earlier builds created two roof groups ("S" and "W") and split the panels between them by
    /// serial order — not their real orientation. Remove exactly that layout (two groups, S then W,
    /// nothing else) and leave the panels unassigned; the user confirms an assignment instead.
    static func resetAutoGroups(_ db: Database) throws {
        let rows = try Row.fetchAll(db, sql: "SELECT id, orientation FROM panel_group ORDER BY position, id")
        guard rows.count == 2, rows[0]["orientation"] as String? == "S", rows[1]["orientation"] as String? == "W" else { return }
        try db.execute(sql: "UPDATE device SET roof = NULL WHERE type = 'inverter'")
        try db.execute(sql: "DELETE FROM panel_group")
        try db.execute(sql: "DELETE FROM setting WHERE key = 'groups.pendingSplit'")
    }

    /// One-time repair: energy accounted before v5 put a gap's whole counter difference into the
    /// 15-minute slot after the gap. Move it out of the slot into `energy_gap`.
    static func repairGaps(_ db: Database, timeZone tz: TimeZone) throws {
        let rows = try Row.fetchAll(db, sql: "SELECT ts, pv_kwh, imported_kwh, exported_kwh FROM live_sample ORDER BY ts")
        var prev: Row?
        for r in rows {
            defer { prev = r }
            guard let p = prev else { continue }
            let t0: Int64 = p["ts"], t1: Int64 = r["ts"]
            guard Double(t1 - t0) > gapThreshold else { continue }
            func c(_ row: Row) -> EnergyCounters {
                EnergyCounters(time: Date(timeIntervalSince1970: TimeInterval(row["ts"] as Int64)),
                               pvKWh: row["pv_kwh"], importedKWh: row["imported_kwh"], exportedKWh: row["exported_kwh"])
            }
            let d = Derivation.delta(from: c(p), to: c(r))
            try db.execute(sql: """
                INSERT OR REPLACE INTO energy_gap (start_ts, end_ts, pv_kwh, imported_kwh, exported_kwh) VALUES (?, ?, ?, ?, ?)
                """, arguments: [t0, t1, d.pvKWh, d.importedKWh, d.exportedKWh])
            let slot = Int64(Derivation.quarterHourStart(Date(timeIntervalSince1970: TimeInterval(t1))).timeIntervalSince1970)
            try db.execute(sql: """
                UPDATE energy_15min SET pv_kwh = MAX(0, pv_kwh - ?), imported_kwh = MAX(0, imported_kwh - ?),
                                        exported_kwh = MAX(0, exported_kwh - ?) WHERE slot = ?
                """, arguments: [d.pvKWh, d.importedKWh, d.exportedKWh, slot])
            // A gap across midnight cannot be given to either day.
            let day1 = dayString(Date(timeIntervalSince1970: TimeInterval(t1)), tz)
            if dayString(Date(timeIntervalSince1970: TimeInterval(t0)), tz) != day1 {
                try db.execute(sql: """
                    UPDATE energy_daily SET pv_kwh = MAX(0, pv_kwh - ?), imported_kwh = MAX(0, imported_kwh - ?),
                                            exported_kwh = MAX(0, exported_kwh - ?) WHERE day = ?
                    """, arguments: [d.pvKWh, d.importedKWh, d.exportedKWh, day1])
            }
        }
    }

    static func addPanelEnergy(_ db: Database, serial: String, day: String, kWh: Double) throws {
        try db.execute(sql: """
            INSERT INTO inverter_daily (serial, day, kwh) VALUES (?, ?, ?)
            ON CONFLICT(serial, day) DO UPDATE SET kwh = kwh + excluded.kwh
            """, arguments: [serial, day, kWh])
    }

    static func setLastReading(_ db: Database, serial: String, row r: Row) throws {
        try db.execute(sql: """
            UPDATE device SET last_report = ?, last_measured_at = ?, last_ac_kw = ?, last_ac_v = ?, last_hz = ?,
                last_heatsink_c = ?, last_dc_v = ?, last_dc_a = ?,
                last_lifetime_kwh = COALESCE(?, last_lifetime_kwh)
            WHERE serial = ?
            """, arguments: [r["ts"] as Int64, r["measured_at"] as Int64?, r["ac_kw"] as Double, r["ac_v"] as Double?,
                             r["hz"] as Double?, r["heatsink_c"] as Double?, r["dc_v"] as Double?, r["dc_a"] as Double?,
                             r["lifetime_kwh"] as Double?, serial])
    }

    static func dayString(_ d: Date, _ tz: TimeZone) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

// MARK: - Writes

extension SunPulseDatabase {
    /// `deviceTime` is the gateway's own clock (livedata `time`), kept only to show its offset.
    public func insertLive(_ p: SitePower, live: LiveData?, counters: EnergyCounters,
                           deviceTime: Date? = nil, latencyMs: Int? = nil) throws {
        try recordLive(p, live: live, counters: counters, previous: nil, deviceTime: deviceTime, latencyMs: latencyMs)
    }

    /// One live poll in one transaction: the sample and the energy since `previous` are written
    /// together or not at all, so a failure between them can neither drop nor double-count energy
    /// (the next poll's `previous` is the newest stored sample, which always matches the energy tables).
    public func recordLive(_ p: SitePower, live: LiveData?, counters: EnergyCounters, previous: EnergyCounters?,
                           deviceTime: Date? = nil, latencyMs: Int? = nil) throws {
        try writer.write { db in
            if let previous { try addEnergy(db, from: previous, to: counters) }
            try db.execute(sql: """
                INSERT OR REPLACE INTO live_sample
                (ts, pv_kw, grid_kw, load_kw, pv_source, grid_source, ess_kw, soc, pv_kwh, imported_kwh, exported_kwh,
                 device_ts, latency_ms, snap_pv_kw, grid_measured_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [Self.ts(p.time), p.pvKW, p.gridKW, p.loadKW, p.pvSource.rawValue,
                                 p.gridSource?.rawValue, live?.essKW, live?.soc,
                                 counters.pvKWh, counters.importedKWh, counters.exportedKWh,
                                 deviceTime.map(Self.ts), latencyMs, p.snapshotPVKW, p.gridMeasuredAt.map(Self.ts)])
        }
    }

    public func insertMeters(_ meters: [MeterReading], at time: Date) throws {
        let ts = Self.ts(time)
        try writer.write { db in
            for m in meters {
                try Self.touchDevice(db, serial: m.serial, type: "meter", kind: m.kind.rawValue, model: m.model, ts: ts)
                try db.execute(sql: """
                    INSERT OR REPLACE INTO meter_sample
                    (ts, serial, kind, measured_at, total_kw, l1_kw, l2_kw, kvar, kva, pf, l1n_v, l2n_v, l12_v,
                     l1_a, l2_a, hz, imported_kwh, exported_kwh, net_kwh)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [ts, m.serial, m.kind.rawValue, m.measuredAt.map(Self.ts), m.totalKW,
                                     m.l1KW, m.l2KW, m.reactiveKVar, m.apparentKVA, m.powerFactor,
                                     m.l1nVolts, m.l2nVolts, m.l12Volts, m.l1Amps, m.l2Amps, m.frequencyHz,
                                     m.importedKWh, m.exportedKWh, m.netKWh])
            }
        }
    }

    /// Stores only inverters whose device report (`measuredAt`) changed since the last stored sample.
    /// Returns the number of rows written.
    @discardableResult
    public func insertInverters(_ inverters: [InverterReading], at time: Date) throws -> Int {
        let ts = Self.ts(time)
        return try writer.write { db in
            var written = 0
            for inv in inverters {
                try Self.touchDevice(db, serial: inv.serial, type: "inverter", kind: nil, model: inv.model, ts: ts)
                let measured = inv.measuredAt.map(Self.ts)
                if let measured {
                    let last = try Int64.fetchOne(db, sql: """
                        SELECT measured_at FROM inverter_sample WHERE serial = ? ORDER BY ts DESC LIMIT 1
                        """, arguments: [inv.serial])
                    if last == measured { continue }
                }
                try db.execute(sql: """
                    INSERT OR REPLACE INTO inverter_sample
                    (ts, serial, measured_at, ac_kw, ac_v, ac_a, hz, heatsink_c, dc_v, dc_a, dc_kw, lifetime_kwh)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [ts, inv.serial, measured, inv.acKW, inv.acVolts, inv.acAmps, inv.frequencyHz,
                                     inv.heatsinkC, inv.dcVolts, inv.dcAmps, inv.dcKW, inv.lifetimeKWh])
                // Daily panel energy from lifetime-counter differences (the day of the receive time).
                let previous = try Double.fetchOne(db, sql: "SELECT last_lifetime_kwh FROM device WHERE serial = ?",
                                                   arguments: [inv.serial])
                try Self.addPanelEnergy(db, serial: inv.serial, day: dayString(time),
                                        kWh: Derivation.delta(from: previous, to: inv.lifetimeKWh))
                if let row = try Row.fetchOne(db, sql: "SELECT * FROM inverter_sample WHERE ts = ? AND serial = ?",
                                              arguments: [ts, inv.serial]) {
                    try Self.setLastReading(db, serial: inv.serial, row: row)
                }
                written += 1
            }
            return written
        }
    }

    /// Gentler polling (0.11.4): stored intervals faster than the new defaults go back to the
    /// default; slower ones are kept.
    static func dropFasterPollSettings(_ db: Database) throws {
        for (key, value) in SiteSettings.pollMigration {
            try db.execute(sql: "DELETE FROM setting WHERE key = ? AND CAST(value AS REAL) < ?", arguments: [key, value])
        }
    }

    public func insertGateway(_ g: GatewayInfo, at time: Date) throws {
        let ts = Self.ts(time)
        try writer.write { db in
            if let sn = g.serial, !sn.isEmpty {
                try Self.touchDevice(db, serial: sn, type: "gateway", kind: nil, model: g.model, ts: ts)
            }
            try db.execute(sql: """
                INSERT OR REPLACE INTO gateway_sample
                (ts, model, sw_rev, hw_rev, uptime_s, cpu_pct, ram_pct, flash_pct, flash_wear_pct)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [ts, g.model, g.softwareVersion, g.hardwareVersion, g.uptimeSeconds,
                                 g.cpuPercent, g.ramPercent, g.flashPercent, g.flashWearPercent])
            try db.execute(sql: """
                INSERT OR REPLACE INTO gateway_health (ts, uptime_s, cpu_pct, ram_pct, flash_pct, flash_wear_pct, sw_rev)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """, arguments: [ts, g.uptimeSeconds, g.cpuPercent, g.ramPercent, g.flashPercent, g.flashWearPercent,
                                 g.softwareVersion])
        }
    }

    /// Health records since `since`, oldest first.
    public func gatewayHealth(since: Date) throws -> [GatewayHealthRow] {
        try writer.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM gateway_health WHERE ts >= ? ORDER BY ts", arguments: [Self.ts(since)]).map { r in
                GatewayHealthRow(ts: r["ts"], uptimeSeconds: r["uptime_s"], cpuPercent: r["cpu_pct"], ramPercent: r["ram_pct"],
                                 flashPercent: r["flash_pct"], flashWearPercent: r["flash_wear_pct"], softwareVersion: r["sw_rev"])
            }
        }
    }

    /// Longer than this between two samples is a data gap: its energy cannot be placed in time.
    public static let gapThreshold: TimeInterval = 20 * 60

    /// Adds the counter difference between two samples to the 15-minute slot and local day of `current`.
    /// Across a gap (> 20 min without samples) the energy is never put into one slot: it is kept in
    /// `energy_gap` (shown as "离线期间 X kWh") and counted in the day only when the gap lies within
    /// one local day.
    public func addEnergy(from previous: EnergyCounters, to current: EnergyCounters) throws {
        let d = Derivation.delta(from: previous, to: current)
        let gap = current.time.timeIntervalSince(previous.time) > Self.gapThreshold
        guard gap || d.pvKWh > 0 || d.importedKWh > 0 || d.exportedKWh > 0 else { return }
        try writer.write { db in try addEnergy(db, from: previous, to: current) }
    }

    /// PV counters come with every live poll, import / export only with a meter reading (about every
    /// 5 minutes). After an outage the first live poll still carries the readings from before it, so
    /// the grid part of the outage arrives later: it goes to the gap it belongs to, not to the slot
    /// and day in which the meters happened to answer again.
    func addEnergy(_ db: Database, from previous: EnergyCounters, to current: EnergyCounters) throws {
        let d = Derivation.delta(from: previous, to: current)
        let gap = current.time.timeIntervalSince(previous.time) > Self.gapThreshold
        guard gap || d.pvKWh > 0 || d.importedKWh > 0 || d.exportedKWh > 0 else { return }
        let slot = Self.ts(Derivation.quarterHourStart(current.time))
        let day = dayString(current.time)
        let pv = EnergyTotals(pvKWh: d.pvKWh), grid = EnergyTotals(importedKWh: d.importedKWh, exportedKWh: d.exportedKWh)
        if gap {
            try db.execute(sql: """
                INSERT OR REPLACE INTO energy_gap (start_ts, end_ts, pv_kwh, imported_kwh, exported_kwh)
                VALUES (?, ?, ?, 0, 0)
                """, arguments: [Self.ts(previous.time), Self.ts(current.time), d.pvKWh])
            if dayString(previous.time) == day { try Self.addToDay(db, day, pv) }
        } else if d.pvKWh > 0 {
            try Self.addToSlot(db, slot, pv)
            try Self.addToDay(db, day, pv)
        }
        guard d.importedKWh > 0 || d.exportedKWh > 0 else { return }
        if let g = try Self.gapSince(db, Self.ts(previous.gridTime ?? previous.time), before: Self.ts(current.time)) {
            try Self.addToGap(db, g.start, grid)
            if let day = Self.singleDay(g, timeZone) { try Self.addToDay(db, day, grid) }
        } else {
            try Self.addToSlot(db, slot, grid)
            try Self.addToDay(db, day, grid)
        }
    }

    /// The longest recorded gap that ended after `since` and began before `before`: the one a grid
    /// counter first read at `since` and changed at `before` has been standing still across.
    static func gapSince(_ db: Database, _ since: Int64, before: Int64) throws -> (start: Int64, end: Int64)? {
        try Row.fetchOne(db, sql: """
            SELECT start_ts, end_ts FROM energy_gap WHERE end_ts > ? AND start_ts < ? ORDER BY end_ts - start_ts DESC LIMIT 1
            """, arguments: [since, before]).map { ($0["start_ts"], $0["end_ts"]) }
    }

    /// The local day a gap lies in; nil when it crosses midnight (its energy belongs to no single day).
    static func singleDay(_ g: (start: Int64, end: Int64), _ tz: TimeZone) -> String? {
        let a = dayString(Date(timeIntervalSince1970: TimeInterval(g.start)), tz)
        return a == dayString(Date(timeIntervalSince1970: TimeInterval(g.end)), tz) ? a : nil
    }

    static func addToSlot(_ db: Database, _ slot: Int64, _ e: EnergyTotals) throws {
        try addTotals(db, table: "energy_15min", key: "slot", slot.databaseValue, e)
    }
    static func addToDay(_ db: Database, _ day: String, _ e: EnergyTotals) throws {
        try addTotals(db, table: "energy_daily", key: "day", day.databaseValue, e)
    }
    private static func addTotals(_ db: Database, table: String, key: String, _ value: DatabaseValue, _ e: EnergyTotals) throws {
        try db.execute(sql: """
            INSERT INTO \(table) (\(key), pv_kwh, imported_kwh, exported_kwh) VALUES (?, ?, ?, ?)
            ON CONFLICT(\(key)) DO UPDATE SET
                pv_kwh = pv_kwh + excluded.pv_kwh,
                imported_kwh = imported_kwh + excluded.imported_kwh,
                exported_kwh = exported_kwh + excluded.exported_kwh
            """, arguments: [value, e.pvKWh, e.importedKWh, e.exportedKWh])
    }
    static func addToGap(_ db: Database, _ start: Int64, _ e: EnergyTotals) throws {
        try db.execute(sql: """
            UPDATE energy_gap SET pv_kwh = pv_kwh + ?, imported_kwh = imported_kwh + ?, exported_kwh = exported_kwh + ?
            WHERE start_ts = ?
            """, arguments: [e.pvKWh, e.importedKWh, e.exportedKWh, start])
    }

    /// The last known counters, so energy accounting continues across restarts: `time` of the newest
    /// live sample, and per counter the newest sample that has it (a sample may lack the meters).
    public func lastCounters() throws -> EnergyCounters? {
        try writer.read { db in
            guard let newest = try Int64.fetchOne(db, sql: "SELECT ts FROM live_sample ORDER BY ts DESC LIMIT 1") else { return nil }
            var c = EnergyCounters(time: Date(timeIntervalSince1970: TimeInterval(newest)))
            c.pvKWh = try Double.fetchOne(db, sql: "SELECT pv_kwh FROM live_sample WHERE pv_kwh IS NOT NULL ORDER BY ts DESC LIMIT 1")
            let hasGrid = "(imported_kwh IS NOT NULL OR exported_kwh IS NOT NULL)"
            if let g = try Row.fetchOne(db, sql: "SELECT imported_kwh, exported_kwh FROM live_sample WHERE \(hasGrid) ORDER BY ts DESC LIMIT 1") {
                c.importedKWh = g["imported_kwh"]; c.exportedKWh = g["exported_kwh"]
                // First received right after the newest sample with another reading.
                let other = try Int64.fetchOne(db, sql: """
                    SELECT ts FROM live_sample WHERE \(hasGrid) AND (imported_kwh IS NOT ? OR exported_kwh IS NOT ?)
                    ORDER BY ts DESC LIMIT 1
                    """, arguments: [c.importedKWh, c.exportedKWh]) ?? Int64.min
                c.gridTime = try Int64.fetchOne(db, sql: "SELECT ts FROM live_sample WHERE \(hasGrid) AND ts > ? ORDER BY ts LIMIT 1",
                                                arguments: [other]).map { Date(timeIntervalSince1970: TimeInterval($0)) }
            }
            return c
        }
    }

    // MARK: Alerts

    /// Opens an alert unless the same code is already open for the same device. Returns true if new.
    @discardableResult
    public func raiseAlert(_ a: AlertEvent) throws -> Bool {
        let params = String(decoding: try JSONSerialization.data(withJSONObject: a.params, options: [.sortedKeys]),
                            as: UTF8.self)
        return try writer.write { db in
            let open = try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM alert WHERE code = ? AND device_serial IS ? AND resolved_at IS NULL
                """, arguments: [a.code.rawValue, a.deviceSerial]) ?? 0
            guard open == 0 else { return false }
            try db.execute(sql: """
                INSERT INTO alert (code, level, device_serial, params, raised_at, started_at, updated_at, status)
                VALUES (?, ?, ?, ?, ?, ?, ?, 'active')
                """, arguments: [a.code.rawValue, a.level.rawValue, a.deviceSerial, params, Self.ts(a.raisedAt),
                                 Self.ts(a.raisedAt), Self.ts(a.raisedAt)])
            return true
        }
    }

    public func resolveAlerts(code: AlertEvent.Code, deviceSerial: String? = nil, at time: Date) throws {
        try writer.write { db in
            try db.execute(sql: """
                UPDATE alert SET resolved_at = ?1, updated_at = ?1, status = 'resolved', clearing_since = NULL
                WHERE code = ?2 AND device_serial IS ?3 AND resolved_at IS NULL
                """, arguments: [Self.ts(time), code.rawValue, deviceSerial])
        }
    }

    /// Resolves every open alert with `code`, whatever device it belongs to.
    public func resolveAllAlerts(code: AlertEvent.Code, at time: Date) throws {
        try writer.write { db in
            try db.execute(sql: """
                UPDATE alert SET resolved_at = ?1, updated_at = ?1, status = 'resolved', clearing_since = NULL
                WHERE code = ?2 AND resolved_at IS NULL
                """, arguments: [Self.ts(time), code.rawValue])
        }
    }

    // MARK: Retention

    public struct Retention: Sendable {
        public var live: TimeInterval = 30 * 86_400
        public var raw: TimeInterval = 7 * 86_400
        public var alerts: TimeInterval = AlertRule.retention
        public var health: TimeInterval = 400 * 86_400
        public init() {}
    }

    /// Deletes live samples older than `live` and meter/inverter/gateway samples older than `raw`.
    /// Energy tables and per-panel 15-minute slots are kept; resolved alerts for a year. Live samples of a day that has no
    /// `day_summary` yet (its roll-up failed or has not run) are kept until it has one.
    public func applyRetention(_ r: Retention = Retention(), now: Date = Date()) throws {
        let rawCut = Self.ts(now.addingTimeInterval(-r.raw))
        let alertCut = Self.ts(now.addingTimeInterval(-r.alerts))
        try writer.write { db in
            try db.execute(sql: "DELETE FROM alert WHERE resolved_at IS NOT NULL AND resolved_at < ?", arguments: [alertCut])
            let liveCut = try liveRetentionCut(db, wanted: now.addingTimeInterval(-r.live))
            try db.execute(sql: "DELETE FROM live_sample WHERE ts < ?", arguments: [liveCut])
            for t in ["meter_sample", "gateway_sample"] {
                try db.execute(sql: "DELETE FROM \(t) WHERE ts < ?", arguments: [rawCut])
            }
            // Inverter samples only once their 15-minute slots are in `inverter_15min`.
            try db.execute(sql: "DELETE FROM inverter_sample WHERE ts < ?",
                           arguments: [try inverterRetentionCut(db, wanted: rawCut)])
            try db.execute(sql: "DELETE FROM gateway_health WHERE ts < ?", arguments: [Self.ts(now.addingTimeInterval(-r.health))])
        }
    }

    /// `wanted`, moved back to the start of the oldest day before it that still has live samples
    /// but no summary.
    func liveRetentionCut(_ db: Database, wanted: Date) throws -> Int64 {
        let cut = Self.ts(wanted)
        guard let first = try Int64.fetchOne(db, sql: "SELECT MIN(ts) FROM live_sample"), first < cut else { return cut }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
        var day = cal.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(first)))
        while Self.ts(day) < cut {
            guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
            let has = try Bool.fetchOne(db, sql: "SELECT 1 FROM day_summary WHERE day = ?", arguments: [dayString(day)]) ?? false
            if !has {
                let any = try Bool.fetchOne(db, sql: "SELECT 1 FROM live_sample WHERE ts >= ? AND ts < ? LIMIT 1",
                                            arguments: [Self.ts(day), Self.ts(next)]) ?? false
                if any { return min(cut, Self.ts(day)) }
            }
            day = next
        }
        return cut
    }

    /// Folds the WAL back into the database and truncates it, so the -wal file cannot keep growing.
    public func checkpoint() throws {
        guard writer is DatabasePool else { return } // in-memory queues have no WAL
        try writer.writeWithoutTransaction { db in try db.checkpoint(.truncate) }
    }

    // MARK: Helpers

    static func ts(_ d: Date) -> Int64 { Int64(d.timeIntervalSince1970.rounded(.down)) }

    public func dayString(_ d: Date) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func touchDevice(_ db: Database, serial: String, type: String, kind: String?, model: String?, ts: Int64) throws {
        try db.execute(sql: """
            INSERT INTO device (serial, type, kind, model, first_seen, last_seen) VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(serial) DO UPDATE SET last_seen = excluded.last_seen,
                kind = COALESCE(excluded.kind, kind), model = COALESCE(excluded.model, model)
            """, arguments: [serial, type, kind, model, ts, ts])
    }
}
