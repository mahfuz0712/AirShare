# Air Share Desktop

Standalone Kotlin/JVM + Compose Desktop application for Windows, macOS and Linux.

## Build locally

Use JDK 17 and Gradle 8.7 or newer:

- Windows: `gradle -p desktop packageMsi`
- macOS: `gradle -p desktop packageDmg`
- Linux: `gradle -p desktop packageDeb`

Native packaging must run on its matching operating system. GitHub Actions does this with a three-OS matrix.

## Architecture status

This is the first desktop application foundation, not a completed SHAREit-compatible transport implementation.

The intended transport priority is:

1. Bluetooth discovery.
2. Wi-Fi Direct / platform Wi-Fi P2P for bulk transfer.
3. A temporary hotspot fallback when direct P2P is unavailable.
4. Existing LAN as an optional fallback only.

The desktop source currently contains the UI shell and shared transport contracts. Native Bluetooth and Wi-Fi P2P adapters, secure pairing, file picker, transfer protocol integration and end-to-end tests remain to be implemented. Platform capabilities differ: Windows, Linux and macOS need separate adapters even though the Kotlin protocol and UI can be shared.
