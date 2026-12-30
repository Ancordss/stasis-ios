# Stasis iOS

iOS/iPadOS client for **Stasis** — *Your space never moves.*

This repository contains only the client. The Server, protocol, and Host live in the `stasis-server` repository. The canonical glossary for **Host**, **Server**, **Instance**, **App**, **App Session**, **Free**, **Pro**, and **Managed** is in the server's `CONTEXT.md` and applies unchanged here.

## Language

**Pairing**:
Persistent link between this device and a Server: HTTPS base URL, bearer token, and confirmed TLS fingerprint.
_Avoid_: login, account, connection.

**TLS Pin** / **pin**:
Lowercase hex SHA-256 of the Server's leaf certificate, pinned during Pairing. Every REST/WSS connection to the Server is validated against it.
_Avoid_: certificate, fingerprint.

**Server Profile**:
Saved data for a paired Server: name, base URL, and pin; the token lives in Keychain. Free works with one active Server Profile.
_Avoid_: Host (that is the machine), account.

**Apps** *(screen)*:
Main client screen listing the Apps installed in the Server's default Instance.
_Avoid_: Library, launcher, catalog.

**App Session Screen**:
Fullscreen view of an App Session in any state (`preparing`, `active`, `suspended`, `closed`): video, audio, input, and floating controls.
_Avoid_: player, stream.

**Shared Upload**:
File received through the Share Extension and copied into the App Group container (`group.app.stasis.ios`) before the main app uploads it through the multipart endpoint.
_Avoid_: inbox, drop.

**Install Job**:
Client-side tracking of an asynchronous Server `AppInstall` (`validating` → `installing` → `installed | failed`).
_Avoid_: download, local install.
