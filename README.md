# Air Share

Sci-fi HUD styled **offline file sharing** for Android 5.0+, iOS 17+, Windows, macOS and Linux. No internet or cloud.
Two Android phones (or two Apple devices) need no network at all; mixed pairs share a hotspot or Wi-Fi network.

Package `com.mux.android.airshare` - Version: see `metadata.json`

## Platforms
| Platform | App | Transport |
|---|---|---|
| Android | `app/` | Nearby Connections (Android↔Android); ASTP for iPhone and PC (SYS tab → IPHONE / PC TRANSFER) |
| iOS | [`ios/`](ios/README.md) | ASTP |
| Windows, macOS, Linux | [`desktop/`](desktop/README.md) | ASTP |

## Compatibility
"Build verified" means it compiles in CI. No combination has been tested between two physical devices.

| Pair | Status | Connection |
|---|---|---|
| Android ↔ Android | Implemented (existing Nearby path, unchanged) | Automatic |
| Android ↔ iOS | Protocol interop tested on one machine (Swift↔Java). Requires physical-device testing | User-assisted: one hotspot or LAN |
| Android ↔ Windows / macOS / Linux | Same Java core on both ends. Requires physical-device testing | User-assisted |
| iOS ↔ iOS | Loopback tests only. Requires physical-device testing | Automatic (Apple peer-to-peer) |
| iOS ↔ macOS | Requires physical-device testing | User-assisted (the desktop app does not use Apple peer-to-peer) |
| iOS ↔ Windows / Linux | Protocol interop tested. Requires physical-device testing | User-assisted |
| Windows ↔ macOS, Windows ↔ Linux, macOS ↔ Linux | Java core tested on Linux. Requires testing across computers | User-assisted |

"User-assisted" means: turn on a hotspot on one phone (or use any Wi-Fi network), join it from the other device,
then pick the device from the list or type its address. No internet or mobile data is used.
Wi-Fi Direct and automatic hotspot creation are available only on the Android↔Android path.
Desktop and Android do not yet implement BLE discovery for ASTP.

## How it works (Android ↔ Android)
- Built on Google **Nearby Connections**: phones find each other over **Bluetooth / BLE**, then Android moves the
  transfer to **Wi-Fi Direct or a temporary hotspot** for speed (Bluetooth stays as the fallback). All traffic is encrypted.
- **Receiver**: opens the *RECV* tab (visible while the app is open) -> shows up on other phones' radar under their name.
- **Sender**: picks files / text on *SEND*, sees nearby receivers on an animated radar (+ list), taps one.
- The receiver gets a full-screen **ACCEPT / REJECT** request (sender name, file list, size, pairing code).
  ACCEPT -> files are sent. REJECT -> the sender sees "RECEIVER REJECTED THE REQUEST" and nothing is sent.
- Either side can cancel a running transfer. History (*LOG*), open received files, copy received text.
- "Share > Air Share" from the gallery / file manager puts the files straight on the SEND tab.
- Received files are saved in `Downloads/AirShare`.
- SYS tab: device name, visibility, permissions, how it works, update check (GitHub releases), developer info.

## Requirements / limits
- **Google Play services** on both phones (Nearby Connections). Phones without it (e.g. some Huawei) can't use the app.
- Bluetooth + Wi-Fi switched ON (no network connection needed). Android 11 and older also need Location ON.
- Receiver must keep the app open to be found. One transfer at a time (send many files in one request).
- Speed depends on the phones: Wi-Fi Direct / hotspot upgrade is automatic, Bluetooth-only is much slower.

## Build
Open in Android Studio, or `gradle assembleDebug` (Gradle 8.9, JDK 17). CI: `.github/workflows/build.yml`.
Updates are read from GitHub releases of `mahfuz0712/AirShare` (edit `AppInfo.kt`).

### Signed release APK from GitHub Actions
In the repository, open **Settings > Secrets and variables > Actions > New repository secret** and add:

- `AIRSHARE_KEYSTORE_BASE64`: Base64-encoded contents of your release `.jks`/`.keystore` file.
- `AIRSHARE_KEYSTORE_PASSWORD`: Keystore password.
- `AIRSHARE_KEY_ALIAS`: The signing key alias.
- `AIRSHARE_KEY_PASSWORD`: The signing key password.

Create and safely back up a release keystore before configuring these secrets; keep the keystore and its passwords out of the repository. On Windows PowerShell, copy the Base64 value with:
`[Convert]::ToBase64String([IO.File]::ReadAllBytes("C:\path\to\release.jks")) | Set-Clipboard`

In **Actions > Build Android APK > Run workflow**, select `release` to build a signed release APK. **Automatic release:** raise `version` in `metadata.json` and push to `main`. If no tag with that version exists, the workflow builds a signed release, creates the tag (no `v`) and publishes a GitHub Release with `airShare-arm64-v8a-<version>.apk`. Other pushes and pull requests only build debug.
