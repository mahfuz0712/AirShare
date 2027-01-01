# Air Share for iOS

Native SwiftUI app, bundle ID `com.mux.ios.airshare`, iOS 17+.
Build and signing: [docs/IOS_BUILD_AND_SIGNING.md](../docs/IOS_BUILD_AND_SIGNING.md).
Protocol and compatibility: [docs/TRANSFER_PROTOCOL.md](../docs/TRANSFER_PROTOCOL.md), [root README](../README.md).

## Layout (`AirShare/`)
`App` entry point · `Views` SwiftUI and pickers · `ViewModels` app state · `Models` data and transfer states ·
`Networking` ASTP session, TCP (Network.framework), Bonjour · `Bluetooth` CoreBluetooth discovery ·
`Security` CryptoKit and Keychain identity · `Storage` files, history, paired devices ·
`Services` speed and time estimates · `Utilities` path rules. Tests are in `AirShareTests/`.

## Design choices
- **No MultipeerConnectivity.** Network.framework with `includePeerToPeer` already gives Apple-to-Apple
  links with no network, using the same protocol as every other platform.
- **Share sheet:** Air Share registers as a handler for files ("Open in" / copy to Air Share), and received
  files can be shared out. There is no Share Extension, which would need a second App ID and profile.
- **Received files** are in Files → On My iPhone → Air Share → Received.
- Picked items are copied to a temporary outbox first, so sending large videos needs that much free space.

## Platform limits
- iOS has no public API for Wi-Fi Direct or for creating a hotspot. The user joins or enables the hotspot.
- Transfers and visibility stop shortly after the app leaves the foreground. Use Resume afterwards.
- BLE advertising only works in the foreground.

## Physical-device testing still required
The simulator has no Bluetooth or AWDL. Check on real hardware:
1. iPhone↔iPhone with Wi-Fi and Bluetooth on but joined to no network.
2. BLE discovery and the permission prompts (Bluetooth, Local Network).
3. iPhone↔Android on the iPhone's Personal Hotspot and on the Android hotspot, both directions.
4. iPhone↔Windows, macOS and Linux on a hotspot, including firewall prompts.
5. Multi-GB transfers, locking the screen mid-transfer, then Resume.
6. Photos, videos, contacts, folders, "Open in Air Share".

## Not implemented
Share Extension · background transfer · queueing or parallel sessions · QR pairing · a radar animation like
Android's (the list is used instead) · localisation · per-file pause · BLE discovery of Android or desktop peers.
