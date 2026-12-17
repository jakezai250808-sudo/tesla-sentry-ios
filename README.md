# Watchpost

Native iPhone and iPad client for [tesla-sentry-f50](https://github.com/baicyber/tesla-sentry-f50), the
self-hosted Tesla Sentry and dashcam viewer. It talks only to the server you run yourself: you
type its address and the admin password, and Watchpost lists your events, plays them with the
driving telemetry, and exports clips to share.

简体中文说明见 [README.zh-Hans.md](README.zh-Hans.md).

## What it does

- **Connect** to your own server over `http://` or `https://`, port included. Addresses are
  saved on the device so you can switch between servers.
- **Events** grouped by day, with category, date and reason filters, and the server's storage
  summary.
- **Multi-camera playback** in a synchronized four- or six-camera grid, a main view with live
  thumbnails, or a zoomable full-screen view. One event timeline marks recording gaps and known
  Sentry triggers. Jump back to ten seconds before a trigger, step by 5 or 15 seconds, or change
  playback speed. Telemetry follows the playhead; values the recording does not contain stay blank.
- **Export and share** a trimmed range from one camera or a multi-camera layout. Watchpost composes
  the video on the device with optional timestamps and camera labels. Save to Photos or use the
  system share sheet. Server export is still available for a single whole clip with its watermark.
- **Demo mode** with sample footage drawn entirely from code, plus one real recording: twenty
  seconds of a drive from a public data set, its six cameras already composed into one picture. It
  is marked “Real recording” and credited on screen, and cannot be switched between cameras. A “Demo
  data” badge stays on screen so sample events are never mistaken for real ones.

## Camera names

Watchpost names the side cameras by where they are mounted: the `*_pillar` files are the B-pillar
cameras and the `*_repeater` files are the fender cameras. The upstream web viewer (v2.8.45)
shows those two the other way round. Watchpost does not change the server; it only labels what it
is given by position.

## Requirements

- A tesla-sentry-f50 server of your own, with its address and admin password.
- To build: Xcode 26 or newer (built and tested with Xcode 27.1). The app runs on iOS 18.0 or
  later, on iPhone and iPad.

## Run it

Open `WatchpostApp.xcodeproj`, choose the `WatchpostApp` scheme and an iPhone or iPad simulator, and
press ⌘R. On the connect screen, choose **Try demo** to look around without a server.

From a terminal, with a simulator already booted:

```sh
xcodebuild -project WatchpostApp.xcodeproj -scheme WatchpostApp -sdk iphonesimulator \
  CONFIGURATION_BUILD_DIR="$PWD/build/Debug-iphonesimulator" build &&
xcrun simctl install booted build/Debug-iphonesimulator/WatchpostApp.app &&
xcrun simctl launch booted com.jakezai.watchpost-pwvw
```

Unit tests (they run against a loopback server inside the test process; no tesla-sentry-f50
server is needed):

```sh
xcodebuild -project WatchpostApp.xcodeproj -scheme WatchpostApp -sdk iphonesimulator \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' test
```

## Tips

Tips are voluntary in-app purchases that unlock nothing. To try them without paying, select
`WatchpostAppTests/Tips.storekit` as the scheme's StoreKit Configuration (Product ▸ Scheme ▸ Edit
Scheme…, Run ▸ Options) and run: purchases then go through StoreKit Testing, and nothing is charged.
A tip bought that way is reported like any other, with StoreKit Testing's receipt. How the tip store
behaves is covered by the unit tests, which run it against that same file
(`WatchpostAppTests/StoreKitTipStoreTests.swift`): a tip bought on another device, Restore finding a
tip that was refunded while still unfinished, Ask to Buy, and a purchase the App Store could not
verify. Nothing a test buys is reported. A refund that arrives while the app runs, through the
listener, is not covered: in StoreKit Testing a running listener was handed one in some runs and
not in others, and never for a tip already finished, so that is left to a real device.

## Privacy

- No account and no cloud service of its own. Besides the address you type, the app talks only to
  the developer's report service at `apps.air.build`: usage statistics you can switch off, crash
  reports, feedback you choose to send, and tip purchases. There is no advertising SDK.
- Usage statistics count which screens are opened and how often the app runs, under a random number
  made anew for each install. Never the server address, the password or the recordings. On by
  default; the switch is on the Servers page. Turning it off stops the statistics at once and deletes
  what had not been handed to the network yet, together with that number. One batch that was already
  on its way can still arrive.
- A crash report carries the app version, device model, system version and language, and the crash
  text, with any address in it that the app recognises replaced by `<address>`, under a random number
  made anew for each install, to count affected installs. It may also carry a device proof
  identifier. Feedback includes what you typed, the pictures you picked, and the app version, device
  model, system version, language and region. It may also include a device proof identifier to
  verify that it came from this app. This identifier can link feedback and crash reports from the
  same app installation. A tip purchase is reported with Apple's receipt.
- The server address and password stay on the device: the password in the iOS Keychain, the rest
  in the app's own preferences.
- Plain `http://` is allowed because home servers are often reached that way on a local network.
  Reaching a server on your local network makes iOS ask for the Local Network permission.

## Project layout

| Path | What is in it |
| --- | --- |
| `WatchpostApp/Data` | Models, decoding of the server's replies, the server session, export and playback logic |
| `WatchpostApp/Views` | The three screens: connect, events, playback |
| `WatchpostApp/DemoAssets` | Sample footage, thumbnails and telemetry for the demo mode; the export samples and place names once per language; the real recording `watchpost-real-six-camera-20s*` with `ATTRIBUTION.txt` |
| `WatchpostAppTests` | Unit tests, including a loopback server that answers like the real one |
| `Tools` | Strings, demo-media generator and a local server helper. See [Tools/README.md](Tools/README.md) |

UI text is written in English in the code and translated to Simplified Chinese in
`Tools/Strings/*.json`. After changing any user-facing text, run `python3 Tools/Strings/merge.py`
to regenerate the catalogs and audit the keys.

## License

MIT. See [LICENSE](LICENSE). tesla-sentry-f50 is a separate project by baicyber, also under MIT.

The demo's one real recording comes from *Tesla FSD Drive (5 min, 6 cameras)* by cfahlgren1, under
the Creative Commons Attribution 4.0 International license (CC BY 4.0). Watchpost shortened it, put its
six cameras, each with its name, into one picture and added the credit. The credit is on screen in the
demo and in `WatchpostApp/DemoAssets/ATTRIBUTION.txt`, and the licence's legal code ships beside it.
Everything else in the demo is drawn from code.

Watchpost is a hobby project and is not affiliated with Tesla, Inc. “Tesla” and “Tesla Sentry”
are trademarks of Tesla, Inc.
