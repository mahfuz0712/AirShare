# iOS build, signing and publishing

## Requirements
- Xcode 16 or newer (the project uses folder-synchronised groups). CI uses the default Xcode on `macos-26`.
- iOS 17.0 or newer on devices. No third-party Swift packages.

## Build locally
Open `ios/AirShare.xcodeproj`, choose the `AirShare` scheme and a simulator, then Run, or Test with ⌘U.
For a real device, select your team under Signing & Capabilities.

## Versioning
`metadata.json` is the only version source. The build phase `ios/apply-version.sh` writes:
- `CFBundleShortVersionString` = `version`
- `CFBundleVersion` = `<major*10000 + minor*100 + patch>.<run number>.<run attempt>` for signed CI builds
  (`.0` for local builds). It rises with each version and each CI run. MINOR and PATCH must be 0–99.

## GitHub Actions (`.github/workflows/ios-build.yml`)
| Event | What runs |
|---|---|
| Pull request | Version check, Java core tests, simulator build, unit and Swift↔Java tests, unsigned device compile |
| Push to `main` / `feature/**` | Same, plus an unsigned simulator app artifact |
| Push to `main` that changes the version | Also a signed archive and IPA, if signing secrets exist, attached to the Release |
| Manual run with `release` | Signed IPA artifact; fails if secrets are missing |

The IPA is `airShare-ios-<version>.ipa`. The iOS job never creates the GitHub Release. It waits for the one the
Android workflow creates and adds only its own file. Unsigned builds are never attached to a Release.

## Apple Developer requirements
1. A paid Apple Developer Program membership.
2. An App ID `com.mux.ios.airshare` (no extra capabilities are needed).
3. An **Apple Distribution** certificate, exported from Keychain Access as `.p12`.
4. A distribution provisioning profile for that App ID: App Store (TestFlight / App Store) or Ad Hoc
   (registered devices). The workflow detects which. Development profiles are not supported.

## Repository secrets
| Secret | Required | Purpose |
|---|---|---|
| `IOS_CERTIFICATE_BASE64` | for IPA | `base64 -i dist.p12` |
| `IOS_CERTIFICATE_PASSWORD` | for IPA | Password of the `.p12` |
| `IOS_PROVISIONING_PROFILE_BASE64` | for IPA | `base64 -i AirShare.mobileprovision` |
| `IOS_TEAM_ID` | optional | Cross-checked against the profile |
| `APP_STORE_CONNECT_KEY_ID` | TestFlight | API key ID |
| `APP_STORE_CONNECT_ISSUER_ID` | TestFlight | API issuer ID |
| `APP_STORE_CONNECT_PRIVATE_KEY` | TestFlight | Full text of the `.p8` file |

`IOS_BUNDLE_IDENTIFIER` is not used: the identifier is fixed at `com.mux.ios.airshare`.

## TestFlight and App Store
1. In App Store Connect create the app with bundle ID `com.mux.ios.airshare`.
2. Create an API key (Users and Access → Integrations) with the App Manager role and add the three secrets.
3. Run the workflow manually with `release` and `testflight`, or set the repository variable
   `IOS_UPLOAD_TESTFLIGHT` to `true` to upload on every release.
4. For the App Store, in App Store Connect add screenshots, description, privacy policy URL, App Privacy
   answers (the app collects no data) and the export compliance answer (it uses standard encryption:
   CryptoKit ECDH, ECDSA, AES-GCM), then pick the uploaded build and submit it. Submission is manual.

Signed archive, TestFlight and App Store steps have **not** been run: no Apple credentials exist yet.
