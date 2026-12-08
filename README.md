# MyFi

An Android-first Flutter utility for monitoring portable 4G/5G MiFi routers and Nigerian telecom data balances entirely over local Wi-Fi — with zero cloud servers, zero external analytics, and strict RFC1918 local-LAN-only networking.

---

## Features

- **Automatic MiFi Discovery & Wake-Up:** Detects the active Wi-Fi SSID and DHCP gateway IP (with optional manual RFC1918 IP entry), automatically wakes sleeping battery-powered router daemons (e.g., `mini_httpd` `302` / `Connection refused` handoffs), and probes 7 hardware drivers in parallel.
- **Live Foreground Telemetry (5 s Auto-Refresh):** Automatically updates battery percentage, charging / on-battery state, signal bars, network generation (`2G`/`3G`/`4G`/`4G+`/`5G`), connected device count, and session/total traffic every 5 seconds while open — pausing automatically when backgrounded.
- **Battery Drain & Runtime Estimation:** Tracks discharging samples across a 60-minute window to compute live `%/hr` drain rate and estimated remaining runtime.
- **Multi-Bundle Nigerian Carrier Balance Sync:**
  - **Passive SMS Sync:** Parses recent balance notifications already in the router's SMS inbox.
  - **Active USSD + `"More details via SMS"` Merge + SMS Fallback:** Dials harmonized NCC USSD codes, automatically fetches follow-up detailed SMS breakdowns (such as MTN's `323` multi-bundle SMS), and falls back to SMS triggers when USSD is unavailable or returns an empty/truncated reply.
  - **Multi-Bundle Summing:** Accurately combines concurrent bundles (e.g., `60 GB Monthly Broadband + 21.91 GB MiFi Offer = 81.91 GB` main + `5 GB` bonus) without double-counting plan tier names.
- **Connected Devices Manager:** Lists active Wi-Fi and USB/tethered clients with hostname, IP, and MAC address.
- **Background Monitoring & Alerts:** Runs as an Android `connectedDevice` foreground service (never `dataSync`) with a compact ongoing status-bar notification, configurable polling intervals (`30s`–`300s`), exponential backoff, auto-pause when off the MiFi Wi-Fi, and low-battery / fully-charged / low-data alerts.
- **Multi-Profile Support:** Save multiple MiFi routers and automatically switch profiles when connecting to another saved MiFi SSID.
- **Built-in Redacted Diagnostics Console:** Inspect live redacted logs and run safe gateway probes directly in-app.

---

## Supported MiFi Hardware Drivers

| Driver | Protocol / Endpoints | Typical Devices |
| --- | --- | --- |
| **Tozed ZLT** | Modern `mini_httpd` JSON CGI (`POST /cgi-bin/http.cgi`, SHA-256 token auth) + legacy `/reqproc/proc_get` & `/reqproc/proc_post` | MTN Broadband 4G MiFi `ZLT M80 PLUS`, `ZLT M30 / M30S / M60 / S10G / S20` |
| **Huawei HiLink** | XML API (`/api/webserver/SesTokInfo`, `/api/monitoring/status`, `/api/sms/*`, `/api/ussd/*`) | `E5573`, `E5577`, `E5785`, `E8372`, `B315` |
| **ZTE Mobile WiFi** | `/goform/goform_get_cmd_process` & `goform_set_cmd_process` (Base64 & `LD`/`RD` salted SHA-256) | `MF920`, `MF927U`, `MF971` |
| **Alcatel / TCL LinkZone** | JSON-RPC `/jrd/webapi` | `MW40`, `MW41`, `MW42`, `LinkZone` |
| **TP-Link Mobile WiFi** | `/cgi-bin/auth_cgi` & `/cgi-bin/web_cgi` | `M7200`, `M7350`, `M7450` |
| **Boosteven / M028T** | `/xml_action.cgi` & `/cgi-bin/http.cgi` | `M028T`, `M028AT`, carrier-rebranded MiFis |
| **D-Link Mobile WiFi** | `/cgi-bin/qcmap_web_cgi` & status endpoints | `DWR-932`, `DWR-933` |

All 7 drivers share:
- **`LocalOnlyHttpInterceptor`:** Blocks any non-RFC1918 host (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`) before a socket opens.
- **`RouterWakeUpInterceptor`:** Recovers from sleeping `302` stubs / transient `Connection refused` errors and transparently falls back to `https://<same-rfc1918-ip>` for HTTPS-only portals.
- **Ephemeral Admin Sessions:** Uses `AsyncMutex` to enforce strict `login → action → logout` cycles so single-session MiFi portals are never locked out.

---

## Supported Nigerian Telecom Providers

| Provider | Data USSD | Airtime USSD | SMS Fallback | Known Sender IDs |
| --- | --- | --- | --- | --- |
| **MTN** | `*323*4#` (fallback `*323#`) | `*310#` | `2` → `323` | `MTN`, `131`, `323`, `MTN-NG`, `MTN NG`, `MTNN` |
| **Airtel** | `*323#` | `*310#` (bonus `*310*1#`) | Passive SMS | `Airtel`, `141`, `323`, `AirtelNG`, `AIRTEL` |
| **Glo** | `*323#` | `*310#` | `INFO` → `312` | `Glo`, `127`, `312`, `323`, `GLO`, `GloNG` |
| **9mobile (T2)** | `*323#` (fallback `*228#`) | `*310#` | `INFO` → `228` | `9mobile`, `Etisalat`, `228`, `323`, `T2` |
| **Spectranet** | — | — | Passive SMS | `Spectranet`, `SPECTRANET`, `SpecNet` |
| **Smile** | — | — | Passive SMS | `Smile`, `SmileNG`, `SMILE` |

*Unrecognized SMS/USSD templates are never discarded — they are preserved with `isUnparsed: true` and displayed as raw text.*

---

## Security & Privacy Architecture

- **100% Local LAN Only:** Every router HTTP client enforces RFC1918-only destinations (`LocalOnlyHttpInterceptor`) and bypasses system HTTP proxies (`DIRECT`).
- **Encrypted Credential Storage:** Router admin usernames/passwords are stored exclusively in Android Keystore via `flutter_secure_storage` v10+ (never in SQLite or `SharedPreferences`).
- **Zero Plaintext Secret Logging:** `MyFiLog` and diagnostic probes automatically redact passwords, cookies, CSRF tokens, session IDs, IMEI, ICCID, and serial numbers.
- **Android 14/15 Compliant Background Service:** Uses `foregroundServiceType="connectedDevice"` (never `dataSync`) and never starts a foreground service from `BOOT_COMPLETED`.

---

## Tech Stack

- **Framework:** Flutter (`Dart ^3.8.1`, Android `minSdk 23` / `targetSdk 35` / `compileSdk 36`)
- **UI:** `shadcn_ui` (Zinc light/dark theme), `lucide_icons_flutter`, `google_fonts`, edge-to-edge glassmorphic navigation bar
- **State & Routing:** `flutter_riverpod` v3, `go_router`
- **Networking:** `dio`, `dio_cookie_manager`, `cookie_jar`, `xml`, `crypto`
- **Local Discovery & Storage:** `network_info_plus`, `connectivity_plus`, `sqflite`, `flutter_secure_storage`, `shared_preferences`
- **Background & Alerts:** `flutter_foreground_task`, `flutter_local_notifications`, `permission_handler`

---

## Project Structure

```text
lib/
├── core/
│   ├── constants/        # RFC1918 validation, timeouts, Nigerian carrier metadata
│   ├── errors/           # Typed MiFi & USSD exceptions
│   ├── network/          # LocalOnlyHttpInterceptor, RouterWakeUpInterceptor, GatewayDetector
│   ├── security/         # Encrypted CredentialStore (flutter_secure_storage)
│   └── utils/            # Formatters, UCS-2 hex codec, AsyncMutex, redacted MyFiLog
├── data/
│   ├── carriers/         # Multi-bundle parser engine + MTN/Airtel/Glo/9mobile/Spectranet/Smile
│   ├── drivers/          # MiFiDriver interface, DriverDetector, and 7 hardware drivers
│   └── repositories/     # SQLite database, profiles, balance history, battery drain analytics
├── domain/
│   ├── entities/         # MiFiProfile, MiFiStatus, BatteryInfo, SignalInfo, DataBalance, SMS, Clients
│   └── usecases/         # AutoDetectMiFi, PollMiFiStatus, RefreshCarrierBalance
├── presentation/
│   ├── providers/        # Riverpod state, 5s foreground live timer, lifecycle hooks
│   ├── router/           # GoRouter shell & frosted glass navigation bar
│   ├── screens/          # Splash, Onboarding, Dashboard, Balances, Devices, Settings, Diagnostics
│   ├── theme/            # Zinc design system tokens & typography
│   └── widgets/          # Telemetry cards, permission primer sheet, logo mark
└── services/             # ForegroundMonitorService (connectedDevice), NotificationService, PermissionService
```

---

## Getting Started

### Prerequisites
- Flutter SDK `3.32+` (Dart `3.8.1+`)
- Android Studio / Android SDK (Compile SDK `36`, NDK `27.0.12077973`)
- An Android device (API 23+) connected to a supported portable MiFi Wi-Fi network

### Install & Run

```bash
flutter pub get
flutter run
```

### Static Analysis & Tests

```bash
flutter analyze
flutter test
```

> All 81 unit & widget tests run offline using mock HTTP adapters (no physical router required for CI/local testing).

---

## Android Permissions Used

| Permission | Purpose |
| --- | --- |
| `ACCESS_FINE_LOCATION` / `ACCESS_COARSE_LOCATION` | Required by Android to read the connected Wi-Fi SSID for automatic profile matching and off-network pause. |
| `POST_NOTIFICATIONS` | Persistent status-bar telemetry notification and battery/data alerts (Android 13+). |
| `FOREGROUND_SERVICE` & `FOREGROUND_SERVICE_CONNECTED_DEVICE` | Keeps local LAN telemetry polling active while the screen is off. |
| `ACCESS_WIFI_STATE` / `ACCESS_NETWORK_STATE` / `CHANGE_NETWORK_STATE` | Detects Wi-Fi network transitions and gateway IP. |
| `INTERNET` | Required by Android for local LAN HTTP sockets to `192.168.x.x` / `10.x.x.x` / `172.16-31.x.x` gateways. |
