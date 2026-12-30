# Stasis iOS

Native iOS/iPadOS client for **Stasis** — *Your space never moves.* A native client for the self-hosted Server with TLS-pinned Pairing, an Apps list, APK upload, a Share Extension, and App Sessions with H.264 video, AAC audio, and UDP v1 input.

See `CONTEXT.md` for the product glossary. The Server lives in the separate `stasis-server` repository; this repository does not modify its protocol.

## Requirements

- Xcode 16+ (verified with Xcode 26 / iOS 27.3 Simulator) and an iOS 17+ Simulator runtime.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`.
- `DEVELOPMENT_TEAM` is empty by default: configure your Team in Xcode or in `project.yml` for a physical device.

## Structure

- `App/Stasis`: SwiftUI app (Pairing, Apps, Upload/Share, App Session, input, and controls).
- `App/StasisShare`: Share Extension that copies files into the App Group `group.app.stasis.ios`.
- `Packages/StasisProtocol`: UDP v1 codecs, handshake/HKDF/AES-GCM, FEC, video/audio/input/feedback.
- `Packages/StasisTransport`: REST with TLS pinning, Keychain, WSS signaling, `SessionCoordinator`, UDP, input/feedback, and `SharedUploadStore`.
- `Packages/StasisMedia`: VideoToolbox H.264, Metal renderer (`CAMetalLayer`), AudioToolbox AAC.
- `Packages/StasisPlayback`: orchestrates media and session phases.
- `Packages/StasisShared`: App Group layouts and Shared Upload manifest.
- `Tools/stasis-cli`: macOS/CLI harness for E2E testing against a real Server.
- `Tests/StasisUITests`: UI tests with optional credentials supplied through the environment.

## Generate, build, and test

`Stasis.xcodeproj` is generated and ignored by git. The source of truth is `project.yml`.

```bash
xcodegen generate
open Stasis.xcodeproj
```

Package tests (macOS, no Xcode UI):

```bash
./Scripts/test-packages.sh
```

Build for the Simulator:

```bash
xcodebuild -project Stasis.xcodeproj -scheme Stasis -configuration Debug \
  -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
```

## E2E UI tests (Simulator + real Server)

The tests skip when credentials are missing. Never commit tokens or credentials.

```bash
export STASIS_UI_BASE_URL="https://stasis.example.com:8443"
export STASIS_UI_TOKEN="<TOKEN>"
export STASIS_UI_PIN="<TLS_FINGERPRINT>"
export STASIS_SIMULATOR_UDID="<booted-simulator-udid>"
# Fixture for Share Extension -> Diva (jakhar.aseem.diva)
export STASIS_UI_SHARE_APK="/path/to/diva-beta.apk"
./Scripts/run-ui-tests.sh
```

The script:

1. Regenerates `Stasis.xcodeproj` and injects the variables only into the generated scheme (ignored by git).
2. Uninstalls the app from the simulator and copies `diva-beta.apk` into the simulator's "On My iPhone".
3. Runs in order: Pairing+Apps+Session, Share Extension→upload→Diva installed, Input+background/keyboard/Back/Home/Recents+close.
4. Regenerates the scheme at the end so the token is not left on disk.

Without `STASIS_UI_SHARE_APK`, the Share Extension test fails because it expects the Diva APK in Files; to run only other tests, use `xcodebuild ... -only-testing:StasisUITests/StasisUITests/<test>` with a custom scheme.

## Reference E2E verification (test Server)

- Pairing TOFU → fingerprint confirmation → Apps with F-Droid/Diva.
- Share Extension: Files share sheet → copy to App Group → confirmation in Stasis → multipart upload → Diva installed.
- App Session: `active` 720x1600@30 H.264/AAC, real video rendered in Metal, scheduled AAC audio, `TEXT`/`KEY`/touch input with ACK, background→`suspended`→foreground→`active`.
- `stasis-cli` validates the UDP handshake, FEC, NACK/PLI, stats, keepalive, suspension/resumption, and close.

## Known limitations

- **Pro** (StoreKit 2, 1080p60 hardware HEVC, multi-Instance, PiP, clipboard, advanced input) is out of scope for this phase; it requires a hardware HEVC encoder spike.
- On the test Redroid, `Back` works; `Home` and `Recents` send `KEY` and the Server responds with ACK, but the launcher/recents view does not always appear on the virtual scrcpy display. Validate on a real device/Server.
- Two-finger scroll is implemented and covered by protocol/input tests; XCUITest cannot synthesize a real `two-finger pan` (only pinch with a fixed centroid), so visual scroll verification is left to a physical device.
- `Info.plist` uses `NSAllowsArbitraryLoads` because every self-hosted Server uses self-signed TLS; security validation is leaf SHA-256 pinning in `URLSessionDelegate`.

## iPad

See `docs/testing-ipad.md` for signing, App Groups, network/firewall setup, and the physical-device checklist.
