# Pixel Buds across a Pixel and two Macs

How Pixel Buds Pro 2 behave when they are shared between a Pixel phone and two Macs, and the design Gremlin follows because of it. Everything here was measured on real devices in December 2026:

- a Mac Studio and a MacBook Air, both on macOS 27.2.1 with Apple N1 Bluetooth;
- a Pixel 10 Pro XL on Android 17;
- Pixel Buds Pro 2 on firmware 5.203, with Multipoint on.

## Design

- **Multipoint stays on.** The Pixel keeps one of the buds' two slots, and the other slot moves between the Macs.
- **Always release first.** The Mac holding the buds closes its connection. Only after that does the other Mac open one. A Mac never connects while the other Mac still holds the buds.
- **No moves during calls.** The buds stay put while the holding Mac has any mic in use, or while the Pixel is in a call.
- **The releasing Mac goes quiet first.** It pauses its playback before letting go. Otherwise its audio falls back to the built-in speakers.
- **Moves happen on intent only.** Gremlin moves the buds when there's a clear sign, such as audio starting on the other Mac or the user asking. It doesn't move them on keyboard or mouse focus alone, because every move between Macs is audible.

- **Takeover between the Pixel and a Mac works by pausing the other side.** The buds never take the audio away from a device that is playing. Gremlin does it instead:
  - When a Mac starts playing while the Pixel plays, Gremlin pauses the Pixel's player through KDE Connect.
  - When the Pixel starts playing while the Mac plays, Gremlin pauses the Mac's player and resumes the Pixel's, because the buds pause the Pixel's player when they refuse it.
  - Short sounds, such as notifications, shouldn't trigger a takeover. A player starting should.

## Measurements

### Moving between the Macs, release first

The holding Mac calls `closeConnection()`. When its IOBluetooth disconnect notification arrives, it waits 0.5 s, and then the other Mac calls `openConnection()`. A move is done once the buds' output device on the new Mac reports stereo 44.1 kHz.

| Situation | Link down | Connect to stereo | Total |
| --- | --- | --- | --- |
| Idle, 6 runs | 1.2–2.5 s | 1.6–2.5 s | 3.5–5.4 s |
| Holder playing, 2 runs | 1.3–1.4 s | 2.1–3.6 s | 3.9–5.5 s |
| Pixel on LE Audio, 6 runs | 1.2–1.6 s | 1.1–2.2 s | 2.9–4.2 s |

- `closeConnection()` returns at once. The CoreAudio devices disappear after about 0.3 s, and the disconnect notification arrives after 1.2–1.5 s.
- The Pixel stayed connected through every release-first move.
- **Every move makes two sounds.** The buds play a disconnect sound and a connect sound each time. Neither the Pixel Buds app nor the settings reachable over the Maestro protocol can turn them off.

### Moving between the Macs without a release

In this test the second Mac connected while the first still held the buds, which made three hosts for two slots.

- **When all three were idle**, stereo came up in 1.5–2.3 s (5 runs). The buds always dropped the other Mac and kept the Pixel, even though the Pixel's connection was the oldest.
- **When the holding Mac was playing**, the buds kept that Mac and **dropped the Pixel**. The Pixel didn't reconnect on its own within 30 s and had to be reconnected from its Bluetooth settings.

The buds drop whichever host is idle, and that can be the Pixel. This is why moves are always release first.

### The Pixel and a Mac, both connected

- **Switching is silent and immediate when one side stops first.** Pausing music on the Pixel and starting audio on the Mac switched with no gap and no sound effect. It works the other way too: the Mac suspends its A2DP stream about 30 ms after its audio stops, and Pixel music started then comes straight through.
- **Nothing takes over.** Whichever side is already playing keeps the buds.
  - Mac audio started over Pixel music isn't heard at all. The Mac's output device still reports that it's running, so the Mac can't tell its audio isn't reaching the buds.
  - Pixel playback started over Mac audio gets paused within a few seconds.
- **Pausing the side that's playing hands the buds over instantly, in both directions.** In this test adb stood in for KDE Connect on the Pixel:
  - Mac audio that had been ignored came in as soon as the Pixel's music was paused. The Pixel closed its stream about 3 s later, but the buds didn't wait for that.
  - When Pixel playback was refused, stopping the Mac and pressing play on the Pixel again brought the music in at once.
- **A call on the Mac keeps the buds.** We tested with Meet in Chrome, using the buds as mic and speaker:
  - the Mac's output dropped to mono 16 kHz (HFP), and the buds' input started;
  - the Pixel couldn't play during the call, and Spotify kept pausing itself;
  - when the call ended, stereo came back about 2.3 s later.
- **Phone calls on the Pixel weren't tested**, because the test phone has no SIM. The design treats them like Mac calls.

### What a Mac can see

- **Bluetooth.** IOBluetooth reports connect and disconnect notifications and `isConnected()`. Both `openConnection()` and `closeConnection()` are still available in the macOS 27 SDK. If the buds are in their case, `openConnection()` completes with status 10 after about 16 s.
- **Audio devices.** CoreAudio shows the buds as two Bluetooth devices, and both UIDs contain the buds' address:
  - an output, 2 channels at 44.1 kHz (A2DP), which drops to 1 channel at 16 kHz during a call;
  - an input, 1 channel at 16 kHz (HFP).
  `kAudioDevicePropertyDeviceIsRunningSomewhere` tells whether a device is in use.
- **Default devices.** When the buds connect, macOS makes them both the default output and the default input. When they leave, the default output falls back to the built-in speakers.
- **Mic use.** `kAudioHardwarePropertyProcessObjectList` with `kAudioProcessPropertyIsRunningInput` names each app using a mic and the device it uses. Chrome showed up on the buds' mic within 0.15 s of the call starting. Apps also use virtual mics, so Gremlin has to check every input device, not only the buds.
- **Permission.** Reaching the buds needs `NSBluetoothAlwaysUsageDescription` in the app bundle, and the user has to allow Bluetooth on each Mac.

### Settings

- **Premium Audio:** the Pixel Buds app has no such switch for the Pro 2 on this firmware, so there is nothing to keep off.
- **LE Audio:** turning it on moves the Pixel's connection to LE Audio in about 4.5 s. Multipoint and the moves between Macs keep working.
  - The Macs stay on classic Bluetooth. macOS 27.2.1 offers no LE Audio for these buds.
  - It's left off: the Macs gain nothing from it, and the call and overlap results above were measured with it off.
- **Multipoint:** a computer can read and change this setting over the Maestro protocol, so Gremlin could check that it is on.

## What the build needs

- **The two Macs have to talk.** The Mac that wants the buds has to ask the holder to let go, and the holder must be able to refuse while a mic is in use.
- **KDE Connect can tell Gremlin what the Pixel is doing:**
  - its telephony messages show when the Pixel is in a call;
  - its media control has to report when the Pixel's player starts, and pause and resume that player.
- **Gremlin has to pause the Mac's player** when the Pixel takes over.
- **The buds' own switch command doesn't help here.** Maestro has a `Multipoint.ForceMultipointSwitch` call. But according to PixelBudsMacOS, the buds close a Mac's control channel while the phone has the audio, and may refuse to reopen it. So a Mac couldn't use the command to take the audio back.

## Prior work

| Project | What it does | Licence | Use |
| --- | --- | --- | --- |
| akbehera5000/earhop | Earbud switching between Mac, Windows and Android with IOBluetooth and CoreAudio | MIT | May borrow, keeping the notice |
| KashaMalaga/PixelBudsMacOS | macOS menu bar app that talks Maestro over RFCOMM | MIT | May borrow, keeping the notice |
| qzed/pbpctrl | Maestro protocol definitions and a Linux CLI | MIT or Apache-2.0 | May borrow, keeping the notice |
| hddq/bluehop | Release-and-connect handoff between hosts over the LAN | GPL-3.0 | Read only |
| steam3d/MagicPodsCore | Linux headphone backend, including Pixel Buds | GPL-3.0 | Read only |

bluehop relies on Android 17 letting ordinary apps connect and disconnect paired Bluetooth devices. Gremlin doesn't use that, because it has no Android app.
