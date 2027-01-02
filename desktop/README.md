# Air Share Desktop

Standalone Kotlin/JVM + Compose Desktop application for Windows, macOS and Linux.

## Version and platform identity

The desktop version is read directly from the repository-root `metadata.json`. Android and desktop therefore share one version source.

Platform identifiers follow the Android application ID pattern `com.mux.android.airshare`:
- Windows: `com.mux.windows.airshare` (stable MSI upgrade identity is configured separately).
- macOS: `com.mux.macos.airshare` (macOS bundle identifier).
- Linux: `com.mux.linux.airshare` (Debian package identifier).

Release asset names:
- `airShare-windows-<version>.msi`
- `airShare-macos-<version>.dmg`
- `airShare-linux-<version>.deb`

## Signed releases — required GitHub Actions secrets

Pull requests and ordinary code pushes produce unsigned CI artifacts. When `metadata.json` changes on `main`, all three release packages must pass signing before they are uploaded to the GitHub Release. A missing certificate/key or failed signature stops the release.

### Windows Authenticode
- `AIRSHARE_WINDOWS_CERTIFICATE_BASE64`: Base64-encoded code-signing PFX certificate.
- `AIRSHARE_WINDOWS_CERTIFICATE_PASSWORD`: PFX password.

### macOS Developer ID and notarization
- `AIRSHARE_MACOS_CERTIFICATE_BASE64`: Base64-encoded Developer ID Application certificate in P12 format.
- `AIRSHARE_MACOS_CERTIFICATE_PASSWORD`: P12 password.
- `AIRSHARE_MACOS_SIGNING_IDENTITY`: exact Developer ID Application identity.
- `AIRSHARE_APPLE_ID`: Apple Developer account email.
- `AIRSHARE_APPLE_APP_SPECIFIC_PASSWORD`: Apple app-specific password.
- `AIRSHARE_APPLE_TEAM_ID`: Apple Developer Team ID.

### Linux package signature
- `AIRSHARE_LINUX_GPG_PRIVATE_KEY`: armored GPG private signing key.
- `AIRSHARE_LINUX_GPG_PASSPHRASE`: GPG key passphrase.

Linux DEB package signatures are made with dpkg-sig/GPG. Publish the matching public GPG key so users can verify downloaded packages. macOS notarization requires an eligible Apple Developer account and Developer ID credentials. Windows signing requires a trusted Authenticode code-signing certificate for normal SmartScreen reputation.

## Local build

Use JDK 17 and Gradle 8.9:
- Windows: `gradle -p desktop packageMsi`
- macOS: `gradle -p desktop packageDmg`
- Linux: `gradle -p desktop packageDeb`

The desktop app sends and receives with ASTP ([protocol](../docs/TRANSFER_PROTOCOL.md)) over a hotspot or local
network: mDNS discovery, manual address, code pairing, approval, folders, resume and cancel. Received files go to
`Downloads/AirShare`. Allow it through the firewall when asked (TCP 47530, UDP 5353).
Not implemented: Bluetooth discovery, Wi-Fi Direct, automatic hotspot, history screen.
