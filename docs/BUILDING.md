# Building Harmony

Use Xcode 27 and Swift 6.4 or later. Open `Harmony.xcodeproj`, choose a signing team, and run the Harmony scheme on an iPhone or iPad with iOS 27 or later.

Regenerate the project after adding or removing Swift files or changing the version. Set the version in both `Harmony/Info.plist` and `HarmonyWidgets/Info.plist`:

```sh
swift Scripts/GenerateXcodeProject.swift
```

On Linux, use xtool with a compatible iOS 27 SDK. This writes `xtool/Harmony.ipa`:

```sh
xtool dev build -c release --triple arm64-apple-ios27.0 --ipa
```

Run the core tests and format checks:

```sh
swift test --package-path Core
swift format lint --strict --recursive Harmony HarmonyWidgets Core/Sources Core/Tests Scripts Package.swift Core/Package.swift
```

To check FLAC extraction against a known file, run the tests with `HARMONY_METADATA_FIXTURE` pointing to a FLAC and `HARMONY_METADATA_EXPECTED` pointing to a JSON `TrackMetadata` document. The test is skipped without them.

## App icon

Xcode uses the Icon Composer source `HarmonyIcon.icon`, which provides the dark and tinted versions. xtool uses the flattened `AppIcon.png`. Keep appearance overrides inside `fill-specializations`: a top-level `fill` silently disables the dark and tinted variants.

## TestFlight

`Scripts/UploadToTestFlight.sh` tests, archives with automatic signing through an App Store Connect API key, checks the CarPlay, Siri and App Group entitlements and uploads the build. It needs a Mac, so it runs by hand from either:

- **GitHub:** the **Upload to TestFlight** workflow in the Actions tab, with the repository secrets below.
- **Codemagic:** the `testflight` workflow in `codemagic.yaml`, with the secrets in a variable group named `app_store_connect`.

Both need `ASC_KEY_ID`, `ASC_ISSUER_ID`, and `ASC_PRIVATE_KEY` (the whole `.p8` file). The build number is the minutes since the start of 2026, so it always goes up; the version comes from `Harmony/Info.plist`.
