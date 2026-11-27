**English** | [简体中文](README.zh-CN.md)

# SunPulse

Local, read-only monitoring for a SunPower PVS6 solar gateway: a native macOS app, a background collector (`sunpulsed`) with a local API, and a SQLite database on your Mac. Nothing goes to the cloud.

Current version: see [`VERSION`](VERSION) and [`CHANGELOG.md`](CHANGELOG.md) (0.11.10 at the time of writing).

## Features

- **Live monitoring.** Solar production, home use and grid import / export about every 10–20 seconds, an animated energy flow, self-consumption and self-sufficiency, today's energy and net import, and a day timeline you can scrub back through.
- **Per-panel view.** Every microinverter with power, share of nameplate, DC / AC voltage and current, temperature, today's and lifetime energy, and today's curve against its array's median. Panels can be grouped into arrays with a facing and tilt. SunPulse can suggest which panel belongs to which array from a clear day's power curves, but it never applies a suggestion on its own.
- **Roof hologram.** A 3D view of the roof with the panels in their real slots and the sun's path. It includes:
  - a heat map coloured by panel output;
  - a **Thermal** layer showing microinverter heat-sink temperatures;
  - the **moon track** with phase, rise / transit / set and lunar eclipses, all computed locally;
  - a replay of the day on the timeline.
- **History.** Day / week / month / year calendar, stacked daily bars, power curves and a clear-sky estimate. Data gaps are shown as gaps and never filled in.
- **Alert centre.** Rules for:
  - the gateway being offline, rebooting or running out of flash;
  - stale meters;
  - silent, low or hot panels;
  - low production;
  - night-time import;
  - the background service stopping.

  There are three levels (critical, warning, info). Alerts go through pending → active → acknowledged → resolved, and can be muted. You can set quiet hours and change every rule's duration and threshold. The history is kept for a year, with filters and CSV export. Notifications and the menu bar icon follow the alert level.
- **Gateway health log.** The PVS6's CPU, memory, flash use and flash wear, uptime and restarts are recorded every hour and kept for a year. The page also shows clock offset and both meters' full readings (per phase, reactive power, power factor and lifetime totals).
- **Menu bar.** Production and use at a glance, with a popover. With the window closed, SunPulse can live in the menu bar only.
- **Local API.** A token-protected JSON API on `127.0.0.1` for your own scripts and dashboards (see below).
- **Liquid Glass look.** On macOS 26 and later the window is translucent, and cards, banners and buttons use system glass. Menus and date choices use the borderless System Settings style. The app follows the system's Reduce Transparency setting (opaque look) and Increase Contrast setting (stronger borders).
- **Languages.** English and Simplified Chinese. The app follows the system language, or you can choose one in Settings.

## Screenshots

All screenshots show a made-up demo site (simulated data, fake serials shown masked, gateway `pvs6.local`). They were drawn by the app itself, so the window's Liquid Glass translucency is not visible in them.

| | |
| --- | --- |
| ![Overview](docs/screenshots/overview-en.png) | ![Panels](docs/screenshots/panels-en.png) |
| **Overview**: live power, energy flow, self-consumption and self-sufficiency, and the day timeline | **Panels**: every panel with its readings, and the inspector for one panel |
| ![Roof hologram](docs/screenshots/roof-en.png) | ![Alerts](docs/screenshots/alerts-en.png) |
| **Roof hologram**: panels in their slots coloured by output, the sun's path, array summary and the moon | **Alerts**: open alerts, history filters with borderless menus and dates, and CSV export |
| ![Gateway & meters](docs/screenshots/gateway-en.png) | ![Settings](docs/screenshots/settings-en.png) |
| **Gateway & meters**: PVS6 health, flash wear, clock offset, the hourly health record and both meters | **Settings**: device, polling and the local API, in the System Settings style |

## Requirements

- macOS 14 or later. The Liquid Glass look needs macOS 26; older systems use a material look.
- Xcode 16 or later (Swift 6 compiler) to build. On the first build, Swift Package Manager downloads [GRDB.swift](https://github.com/groue/GRDB.swift) and [Hummingbird](https://github.com/hummingbird-project/hummingbird).
- A SunPower PVS6 reachable from your Mac on the local network, and its local login (user name and password).

## Installation

There are no prebuilt downloads. Build and install from source:

```sh
git clone https://github.com/eliliu911/SunPulse.git
cd SunPulse
swift test                      # optional: run the unit tests
scripts/make-app.sh --install   # builds build/SunPulse.app and installs it to /Applications (or ~/Applications)
```

The app bundle contains `sunpulsed` (`SunPulse.app/Contents/Helpers/sunpulsed`). The app registers it as a login-item background service, `app.sunpulse.sunpulsed`.

**Updates.** The installed app checks a local build every 60 seconds. By default that is `~/WorkSpace/SunPulse/build/SunPulse.app`; you can change it in Settings › About. When the build there is newer, a banner offers to update. If the app is idle, it installs the update by itself after about 2 minutes. The old version is kept until the new background service is running; if it does not start within 3 minutes, the old version is put back. Your database, settings, token and password are not touched.

## Configuration

On first launch a setup wizard asks for:

1. **Gateway**: the address (for example `https://<pvs6-host>`), user name and password. **Test connection** logs in once (read-only), shows the model, firmware and the last 4 characters of the serial, then logs out.
2. **Rated power**, with an estimate based on the highest production seen so far.
3. **Location** (optional). You can search an offline list of cities, use your current location once (rounded to 2 decimals), or enter coordinates by hand. The location is only used to compute the sun and moon positions.

Everything can be changed later in **Settings**:

- device and polling intervals;
- background service (status, start / stop, logs);
- menu bar;
- alert notifications, quiet hours and alert rules;
- location and time zone;
- panel groups;
- display and language.

Site settings live in the `setting` table of the local database, which the app and `sunpulsed` share. Secrets are never stored in the database. The gateway password is a 0600 file (`~/Library/Application Support/SunPulse/pvs-password`) or a Keychain item. The API token is `api-token` (0600) in the same folder.

## Architecture

| Part | What it does |
| --- | --- |
| **SunPulse.app** (`SunPulseApp`, SwiftUI) | The window, the menu bar item and Settings. It reads data through the local API and the shared database. |
| **sunpulsed** (`SunPulseDaemon`) | A background service that runs as a login item. It polls the PVS6, works out power and energy, evaluates the alert rules and serves the local API. Only one instance runs at a time. |
| **SunPulseKit** | The PVS6 client (login, `/vars` queries, re-login only when the gateway rejects the session, certificate pinning), data models, varserver parsing, power / energy derivation, alert rules, sun and moon positions, and localized strings. |
| **SunPulseStore** | SQLite through GRDB 7: schema migrations, writes, history queries and retention. |
| **sunpulse-probe** | A read-only command-line probe (`swift run sunpulse-probe https://<pvs6-host> > probe.json`). Serials in its output are masked to the last 4 characters. |
| **sunpulse-stress** | A stress test against a simulated PVS6 (no network), and a demo site for screenshots. |

**Polling.** Requests to the gateway go out one at a time and share one login session.

- Live data and meters: every 10–20 s.
- Devices: every 60 s.
- Gateway info: every 5 min.
- Health log: every hour.

If the gateway stops answering, SunPulse stops regular polling and sends one light probe at a time, backing off up to a 5-minute cap.

**Data.**

- Times are the Mac's receive time, in UTC seconds.
- Energy comes only from cumulative counters.
- Data is summarized every 15 minutes and per local day.
- Retention: live samples 30 days; raw meter / inverter / gateway samples 7 days; energy totals and alerts long term; the gateway health log 1 year.

### Local API

Base URL `http://127.0.0.1:8787/api/v1`. Every request needs `Authorization: Bearer <token>`, where the token is the contents of `~/Library/Application Support/SunPulse/api-token`. Responses are `{"data": …}`, with times in UTC epoch seconds and no localized text: alerts carry a code and parameters, which each client translates. Requests are rate-limited.

| Path | Returns |
| --- | --- |
| `GET /status` | Collector status (last success / failure of each task, link state) |
| `POST /poll` | Ask the collector to poll now |
| `GET /live` | Latest live sample (production, grid, use in kW) |
| `GET /meters`, `GET /inverters`, `GET /gateway` | Latest meter, inverter and gateway readings |
| `GET /gateway/health?days=` | Hourly gateway health log |
| `GET /inverters/:serial/history` | One panel's history |
| `GET /history/power?from=&to=&step=` | Power curve |
| `GET /history?period=&start=` | History page report |
| `GET /history/energy?period=day\|month\|year&from=&to=` | Energy totals |
| `GET /history/energy/slots`, `GET /history/energy/gaps` | 15-minute energy slots and data gaps |
| `GET /history/inverter`, `GET /history/inverters/median` | Per-panel and median panel curves (including heat-sink temperature) |
| `GET /panels/assignment` | Suggested panel → array assignment with confidence |
| `GET /alerts?open=&level=&code=&from=&to=&limit=` | Alerts |
| `POST /alerts/:id/ack`, `/mute`, `/unmute` | Acknowledge or mute an alert |
| `GET /alerts/rules`, `PUT /alerts/rules/:id` | Alert rules and their settings |
| `GET /diagnostics/inventory` | Read-only device-list diagnostics (serials masked) |

## Privacy

- **Everything stays on your Mac.** The data, the settings and the secrets are local, and there is no account, cloud service or telemetry. Sun and moon positions, city search and time zones all work offline.
- **Read-only access to the PVS6.** SunPulse only logs in, reads (`/vars?match=…` and similar GET requests) and logs out. It never writes gateway variables or changes the gateway's configuration.
- **The API only listens on `127.0.0.1`** and needs the token.
- **Diagnostics and probes** mask serial numbers to the last 4 characters and never include the password or Wi-Fi settings.

## Development

```sh
swift build
swift test
scripts/make-app.sh --dev   # "SunPulse Dev.app" in build/dev (separate bundle id, never installed)
```

Every release gets a new version (`scripts/bump-version.sh patch|minor`) and a dated entry in `CHANGELOG.md`, in both Chinese and English. `scripts/make-app.sh` refuses a release build without one. The app shows the latest entries in Settings › About.

The strings are in `Sources/SunPulseApp/Resources/Localizable.xcstrings` and `Sources/SunPulseKit/Resources`. The source language is Simplified Chinese; English is the second language. A test checks that every alert has a translation in every language.

## References

- [pypvs LocalAPI.md](https://github.com/SunStrong-Management/pypvs/blob/main/doc/LocalAPI.md)
- [PVS6 varserver variables](https://github.com/SunStrong-Management/pypvs/blob/main/doc/varserver-variables-public-pvs6.csv)

## License

[MIT](LICENSE). You may use, modify and distribute SunPulse freely, including commercially, as long as the copyright notice and the license text are kept in all copies or substantial portions.
