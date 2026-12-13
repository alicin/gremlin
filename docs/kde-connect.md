# KDE Connect between a Pixel and the Macs

Notes on what the stock KDE Connect Android app does when a Mac speaks its protocol, and what Gremlin's implementation has to handle. A throwaway Swift app on the Mac Studio implemented just enough of the protocol from KDE's protocol documentation. It ran against:

- a Mac Studio on macOS 27.2.1;
- a Pixel 10 Pro XL on Android 17, with KDE Connect 1.37.6 from the Play Store and Tailscale.

Everything was tried on these devices in December 2026.

## The four checks

| Check | Result |
| --- | --- |
| Protocol version | **Confirmed: 8.** |
| Adding a Mac by its tailnet name | **Works at home, in both directions.** Away from home wasn't tested: the Pixel has no SIM and no other network was available. |
| adb log permission for automatic Pixel to Mac clipboard | **Ruled out on Android 17.** Pixel to Mac stays a tap on KDE Connect's send-clipboard button. |
| macOS 27 pasteboard privacy alert | **None.** A background app reading the pasteboard on every change got no alert or prompt. |

Pairing survived a restart of the Mac app, a restart of KDE Connect, and both at once. Each time the link came back paired within 0.3 s of launch.

## Connection

- **Discovery.** The Pixel sends its identity over UDP port 1716 at these times:
  - when KDE Connect starts;
  - when the network changes;
  - when its device list comes to the front;
  - on Refresh.

  It sends to the broadcast address and to every entry in Add devices by IP. It also browses mDNS for `_kdeconnect._udp`. When the Mac broadcasts its own identity, the Pixel connects back within about 0.1 s.
- **Roles.** Whoever receives the UDP packet opens the TCP connection and becomes the TLS server. Both directions worked.
- **TLS.**
  - Version: TLS 1.2. Both sides require a certificate from the other.
  - The Pixel's certificate: self-signed EC P-256, with the device ID as its common name. The Mac's self-signed RSA 2048 certificate, built the same way, was accepted.
  - Cipher: ECDHE-ECDSA-AES128-GCM-SHA256 when the Mac is the TLS client, ECDHE-RSA-AES256-GCM-SHA384 when it is the server.
- **No Network.framework.** It can't start TLS on a TCP connection that is already open, let alone with the roles swapped. The spike used BSD sockets and SecureTransport with its own read and write callbacks. SecureTransport is deprecated but still in the macOS 27 SDK.
- **SIGPIPE.** Writing to a socket the Pixel has closed raises SIGPIPE and kills the app unless the signal is ignored.
- **Local Network permission.** The first broadcast fails with `EHOSTUNREACH` until the user allows the Local Network prompt. The app needs `NSLocalNetworkUsageDescription`.
- **Pairing.**
  - A pair request from the Mac shows on the Pixel. After the user accepts, each side pins the other's certificate.
  - Unpairing from the Mac removes the Mac from the Pixel's list.
  - The verification code is the first 8 hex digits, in uppercase, of SHA-256 over both public keys (DER SubjectPublicKeyInfo), larger key first by unsigned byte order, followed by the pair request's timestamp written as decimal text. The protocol documentation doesn't spell this out. It was checked against the Pixel in both directions: with the smaller key first, the codes differ.

## Tailnet

- **Pixel to Mac by name.**
  - Add devices by IP accepted the Mac's MagicDNS name and showed a ping time for it. A first attempt hadn't saved, so check that the entry is listed.
  - After that, the Pixel sent its identity to the Mac's tailnet address. The Mac connected back, and the link was paired.
  - After KDE Connect restarted, it reconnected over the tailnet unaided.
- **Mac to Pixel.** Sending the Mac's identity to the Pixel's tailnet address made the Pixel connect back over the tailnet. Broadcasts don't cross the tailnet, so Gremlin has to send to the Pixel's address directly.
- **Pairing is per device, not per network.** The same pinned certificates work on the LAN and on the tailnet.
- At home, Tailscale routed directly over the LAN. Away from home is still untested.

## Clipboard

- **Mac to Pixel is automatic.** The Mac checks the pasteboard's `changeCount` every 0.5 s and sends `kdeconnect.clipboard`. The text is ready to paste on the Pixel at once.
- **No pasteboard alert on macOS 27.2.1.**
  - The app was new, self-signed and had no Dock icon. `NSPasteboard.general.accessBehavior` was `alwaysAllow` from its first launch, and reads took under 1 ms.
  - Gremlin is a different app, so check its own `accessBehavior` once.
- **Pixel to Mac by tap.** KDE Connect's send-clipboard button delivers `kdeconnect.clipboard`.
- **Every connection sends the Pixel's old clipboard.** Each time a link comes up, the Pixel sends `kdeconnect.clipboard.connect` with the last text KDE Connect saw and when it was copied. Apply it only if it is newer than the Mac's own last copy.
- **Automatic Pixel to Mac doesn't work on Android 17:**
  - `pm grant` over adb gave KDE Connect `READ_LOGS`, and it started reading the log.
  - Android 17 also asks the user, in a System UI dialog, before an app may read the full log. That dialog appeared once, on its own. It didn't return across four KDE Connect restarts or a reset of the permission. Without that consent KDE Connect sees no copy events, and copies on the Pixel never reached the Mac.
  - The one time KDE Connect tried to open its clipboard-reading screen, Android blocked it as a background activity launch. Allowing "Display over other apps" couldn't be tested without log access.
  - Both permissions were taken back afterwards.

## Media control

This is what the Pixel Buds takeover between the Pixel and a Mac depends on.

- **KDE Connect needs notification access.** Android's record still held the receiver name from an older KDE Connect release, so the Settings toggle didn't take. Granting it with `adb shell cmd notification allow_listener org.kde.kdeconnect_tp/org.kde.kdeconnect.plugins.notifications.NotificationReceiver` worked.
- **Player list.** The Pixel sends `kdeconnect.mpris` with its player list right after connecting, and again on request.
- **Status.** Each status carries the player and `isPlaying`, plus title, artist, position and the `canPlay`/`canPause` flags.
- **Commands.** Measured to the status the Pixel reports back, Pause took 1.3 s and Play 0.9 s.
- **Changes made on the phone** reach the Mac unprompted about 1.3 s later. Each change arrives about six times, so ignore repeats.
- Call signals (`kdeconnect.telephony`) weren't tried, because the Pixel has no SIM.
