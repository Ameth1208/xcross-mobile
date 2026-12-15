# XCross Mobile

**Build the app on your PC with xtool and WSL; then sign, install, and renew IPA files from the iPhone.**

Development version **0.2.0** contains a new SwiftUI app, organized as a SwiftPM package, with JSON storage and the real **SideSign** and **Minimuxer** engines. The local product is `XCrossMobile`, with base identity `com.xcross.mobile`, for iOS **17 or later**.

**The build is local.** It does not require uploading the project, creating a repository, installing GitHub CLI, or using GitHub Actions. Public tools and dependencies are downloaded; your sources are compiled on your PC.

> **Status of this release:** code implemented and checks for scripts, manifests, and Swift logic executed. The iOS build and link have not been completed in this environment, which does not have an imported Apple SDK. The app has also not been signed or tested on an iPhone. The ZIP contains source code; the IPA is generated on your machine if the full build completes successfully. The precise scope is in [VALIDATION.md](docs/VALIDATION.md).

## Getting started on Windows

You need XCross CLI **v1.5.4**, an initialized Ubuntu distribution in WSL, and the **Xcode 27.1.xip** file downloaded personally from [Apple](https://developer.apple.com/download/all/?q=Xcode). xtool imports the iOS SDK from that file and uses it inside WSL. Building does not require signing in to Apple in xtool; your account is used later for personal signing.

### 1. Update the integration

Extract this version and open PowerShell in the folder containing `Package.swift`, `xtool.yml`, and `xcross-project.json`:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\integration\install-xcm-mobile.ps1
```

Repeat this step if you already used integration 0.1.0 or 0.1.1. The installer recognizes those versions, saves a backup before updating, and rejects incompatible local modifications. If XCross is installed in another folder, you can specify it with `-XcmDirectory`.

### 2. Prepare the tools and build

With WSL initialized and the XIP downloaded:

```powershell
xcm deps --xcode-xip "$env:USERPROFILE\Downloads\Xcode_27.1.xip"
xcm mobile build-doctor
xcm build --configuration release
```

Use the real path to your XIP. `xcm deps` prepares Swift Linux **6.4.3**, xtool **1.24.0**, and the required tools. If the compatible SDK is already installed, you can use `xcm deps` without repeating `--xcode-xip`. The first preparation downloads several large components and may ask for the local Ubuntu password to install packages.

When the build completes successfully, the helper verifies the result and stores it in:

- `dist/XCrossMobile.ipa`.
- `dist/SHA256SUMS`.
- `dist/build-manifest.json`.

Instructions for installing WSL, choosing another distribution, reading errors, or running directly from Linux are in [WINDOWS.md](docs/WINDOWS.md) and [BUILD.md](docs/BUILD.md).

### 3. Sign and install over USB

Prepare the XCross signing environment, connect the iPhone, unlock it, and accept **Trust**. Run:

```powershell
xcm mobile setup .\dist\XCrossMobile.ipa
```

The wizard uses XCross authentication, requests a new signature, installs a prepared copy of the IPA, and transfers pairing over USB. The original IPA is preserved. On iOS 27 it uses the Remote Pairing flow described in [WINDOWS.md](docs/WINDOWS.md).

### 4. Complete the test on the iPhone

1. Install **LocalDevVPN** from the link in the [SideStore documentation](https://docs.sidestore.io/docs/installation/prerequisites.html) and enable its connection. Use Wi-Fi for the first test.
2. If iOS requests it, authorize the developer and enable Developer Mode.
3. Open XCross Mobile and go to **Settings**. Sign in with the same Apple account and select the same team used on Windows. The PC and iPhone sessions are independent.
4. To pair from the iPhone, tap **Enlazar** on Home and wait for “XCross está listo.” Then open **Settings → Privacy & Security → Developer Mode → Paired Macs** and tap **XCross Mobile**. The PIN is generated when iOS starts that connection; on iOS 26+, XCross keeps the pairing active while Settings is open.
5. Check the local connection and tap **Renew apps**. If XCross Mobile is reinstalled, follow the prompt to go to Home and reopen it afterward.
6. Use **Install an IPA** to add another app. Verify that it installs and opens.
7. Review **Activity**: an attempt stays pending until installed profiles are checked. The full plan is in [TESTING.md](docs/TESTING.md).

## What the local app contains

| Component | Implemented behavior |
|---|---|
| Home and Apps | Account status, pairing, connection, managed apps, and recorded expiry. |
| Apple account | Authentication and team selection through SideSign; session and signing material protected with Keychain. |
| Installation | IPA import, provisioning, signing, and transfer through the device engine. |
| Renewal | One app at a time; XCross Mobile itself is processed last. |
| Automatic policy | Review with a 48-hour margin or after five days, when the app can run. |
| Recovery | Persisted attempt state, retry waits, and verification after an interruption. |
| Verification | Reading installed profiles; for the app itself, the real signer of the executable is also checked. |
| Notices | Local reminders about known expiry, if you authorize notifications. |
| Background | Update task registration plus a user-started continuous task that keeps pairing alive across Settings on iOS 26+. |
| Shortcuts | The URL `xcross://refresh` opens the app and starts a manual renewal. |

The Storyboards, Core Data, widgets, and App Intents of the inherited app are not part of the new local target. Sources and notices from the previous base are kept for traceability; the local manifest compiles `Mobile/Sources` and the libraries listed in it.

## Automation on the phone

Enable automatic renewal in **Settings** and keep LocalDevVPN available. The app checks signatures when opened and when iOS grants background execution.

You can add an execution opportunity with Shortcuts:

1. Open **Shortcuts → Automation → Charger → Is Connected**.
2. Add a **URL** action with `xcross://refresh` and an **Open URLs** action.
3. Choose immediate execution if your iOS version offers that option.

This automation opens XCross Mobile. It may require the phone to be unlocked and does not guarantee a renewal if iOS does not allow it to run, the connection fails, or Apple requests authentication.

**Free signatures still expire.** If XCross Mobile expires and stops opening, sign and install its IPA again from Windows using the same account and identity. Keep the existing installation if you want to preserve its data. Read the guide before changing account, team, or bundle ID.

## Main commands

```powershell
xcm mobile build-doctor
xcm build --configuration release
xcm build --configuration debug
xcm mobile setup .\dist\XCrossMobile.ipa
xcm mobile doctor --ipa .\dist\XCrossMobile.ipa
xcm mobile repair
xcm mobile install .\MyApp.ipa
```

Import into XCross Mobile the IPA files you want to manage from the phone. An independent USB installation is not automatically added to its local list.

## Documentation and attribution

- [Local preparation and build](docs/BUILD.md)
- [Windows, installation, diagnostics, and repair](docs/WINDOWS.md)
- [Test plan](docs/TESTING.md)
- [Validation performed and limits](docs/VALIDATION.md)
- [Notices and provenance](NOTICE.md)
- [AGPL-3.0 License](LICENSE)

XCross Mobile is an independent derivative based on work from **SideStore/AltStore**, **SideSign**, **Minimuxer**, and their dependencies. It is not an official distribution of those projects. Their notices and corresponding code are preserved. Source revisions are in `upstream.lock.json`; the original README is in `docs/UPSTREAM_README.md`.
