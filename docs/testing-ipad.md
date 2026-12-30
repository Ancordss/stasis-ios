# Testing Stasis iOS on iPad

## Requirements

- iPad with **iPadOS 17 or later**.
- Mac with Xcode installed (`xcode-select -p` should point to `/Applications/Xcode.app/Contents/Developer`).
- USB cable or Wi‑Fi debugging; iPad unlocked and "Trust This Computer" accepted.
- **Developer Mode** on the iPad: Settings → Privacy & Security → Developer Mode → turn on and restart (available after connecting to Xcode).
- Apple account in Xcode → Settings → Accounts.
- **Signing**:
  - Free Apple ID: installs the main app for about 7 days, but **App Groups and the Share Extension require a paid Apple Developer Program** (for `group.app.stasis.ios` and the `app.stasis.ios.share` extension). Without a paid account, to test only the main app you must temporarily remove `StasisShare` and the App Group entitlement.
  - Paid account: in Xcode, targets `Stasis` and `StasisShare` → Signing & Capabilities → Team; add App Group `group.app.stasis.ios` to both. CLI alternative: `DEVELOPMENT_TEAM=<TEAM_ID>` and `xcodegen generate`. If `app.stasis.ios` is taken, change `PRODUCT_BUNDLE_IDENTIFIER` for both targets in `project.yml` (the extension can be `<bundle>.share`).
- **Network to the Server**: the iPad must reach the Server's HTTPS base URL over TCP (for example `https://stasis.example.com`) and its direct UDP endpoint (for example `203.0.113.10:40000`; the Server returns `udp_host` in the session).
  - Make sure the UDP port is reachable on your network; the iPad can use Wi‑Fi or cellular data. Avoid networks that block UDP.
- **Pairing (recommended): QR.** On the Mac, generate and open a single-use QR (5 min TTL):
  ```bash
  STASIS_BASE_URL=https://stasis.example.com STASIS_TOKEN='<TOKEN>' STASIS_PIN='<TLS_FINGERPRINT>' \
    ./Tools/stasis-cli/.build/debug/stasis-cli pair
  ```
  On the iPad, open `Stasis` → **Scan QR** → point at the QR. The app validates TLS, redeems the code, and goes straight to Apps. If the QR expires or was already used, generate another. For direct self-signed TLS you can include the leaf pin in the QR; behind a public CA the system trust store is used (`system-ca:`) and the QR `pin` is informational.
- **Manual pairing (fallback):** base URL (for example `https://stasis.example.com`) and the Server bearer token. With a public CA certificate, the app trusts it through the system (`system-ca:`), validates chain and hostname with the iOS trust store, and survives renewals; the fingerprint shown on screen is informational and only needs confirmation. Open **Set Up Manually** to view URL/token/name.
- **Installing apps from F-Droid:** when installing an app and when opening any App Session, the Server runs `appops set <package> REQUEST_INSTALL_PACKAGES allow`, so an installed store can install other APKs without going through Settings; Android may still show its normal install confirmation dialog.
- **Test audio:** Install **Metronome** (`com.bobek.metronome`, available from F-Droid) to generate continuous clicks and verify the AAC stream. Other useful test apps include F-Droid, Diva (`jakhar.aseem.diva`), and **Aurora Store** (`com.aurora.store`, without GApps).
- **Apps from stores:** apps installed with Aurora Store or F-Droid inside Android appear in the Stasis list when you return from the session (the Server syncs `pm list packages -3` when listing Apps and extracts the label/icon from the installed APK). It may take a few seconds the first time.
- **Keyboard:** the virtual display uses `display_ime_policy=hide`: the Android keyboard does not appear. In the session, tap **Keyboard** in the controls to bring up the iPad/iPhone keyboard; typed text is injected into the focused field of the remote App (short keystrokes are coalesced over ~8 ms to reduce lag). Hardware keyboards and arrow/Tab/Enter/Delete keys also map to `TEXT`/`KEY`.
- **Debug mode:** in **Apps → … → Enable debug mode** or with the bug button in the session controls, a HUD shows fps, loss %, decode ms, RTT, pending input/timeouts, input queue, render queue, dropped frames, audio on/off, and active time. Use it to diagnose lag/hangs on the iPad.
- **Server logs:** **Apps → … → Server Logs** shows the latest backend entries (with automatic refresh); the same tail is available through `stasis-cli logs --limit 200` or `GET /v1/debug/logs`. When a session closes, the Server runs `am force-stop` on the App so it does not keep playing in the background.

## Install

1. Connect the iPad over USB or Wi‑Fi, unlock it, accept "Trust This Computer", and enable Developer Mode.
2. `DEVELOPMENT_TEAM=<TEAM_ID> xcodegen generate`. With a Personal Team (free account), build without `StasisShare` or the App Group entitlement.
3. Open `Stasis.xcodeproj`; select the iPad as the destination; sign with your Team; Run.
4. CLI alternative:

```bash
xcodebuild -project Stasis.xcodeproj -scheme Stasis -configuration Debug \
  -destination 'platform=iOS,id=<IPAD_UDID>' \
  -allowProvisioningUpdates build
```

## Device checklist

- Pairing: scan the QR (or Set Up Manually with URL `https://stasis.example.com` + token) → the Apps list appears.
- Keyboard: open an App with a text field, tap the remote field, open **Keyboard** in the overlay, and type; confirm the Android keyboard does not appear and the text reaches the App. Enable **Debug mode** and check input q/pend/timeouts, RTT, and fps while typing.
- Audio: open **Metronome**, start the click, and confirm AAC audio through the iPad; debug mode should show `audio on`.
- Upload from "+" (Files) and the Share Extension (Files → Share → Stasis → Close → Apps → Upload): verify the extension signs with the App Group and Diva/F-Droid appears installed.
- Open an App Session: H.264 video, AAC audio, touch/multi-touch, virtual keyboard (`TEXT`), `Back`, `Home`, `Recents`.
- Two-finger scroll in a list (for example Diva or F-Droid): content should scroll.
- Send the app to the background and return within `< session_grace_seconds` (60 s): the session should pause and return to `Active`; the Server should log `client_suspend` and reactivation.
- Let the grace period expire or close the session: `Closed`/`Error` state is visible and the app returns to Apps.
- Rotation/orientation on iPad and video letterbox layout.

## Diagnostics

- Network/error logs in Xcode → Console with the iPad selected.
- Server: check the Server logs and session state in the Server's database to confirm states/reasons.
- Detect the iPad: `xcrun devicectl list devices`. If it does not appear, check cable/Wi‑Fi, trust, and Developer Mode.
- If the iPad cannot connect: `curl https://stasis.example.com/healthz` should return `200`; video depends on the UDP endpoint being reachable without UDP blocking.
