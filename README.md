<p align="center">
  <img src="docs/hero.jpg" alt="Orgo Duo on a half-folded iPhone Duo: a Linux desktop above the crease, a keyboard and trackpad below." width="100%">
</p>

<p align="center">
  <a href="#get-started">Get started</a> ·
  <a href="#using-it">Using it</a> ·
  <a href="#how-it-works">How it works</a> ·
  <a href="#security">Security</a> ·
  <a href="#limits">Limits</a> ·
  <a href="#development">Development</a>
</p>

<p align="center">
  <img alt="iOS 27.1 or later" src="https://img.shields.io/badge/iOS-27.1%2B-1c1c1c">
  <img alt="Swift 6" src="https://img.shields.io/badge/Swift-6-f05138">
  <img alt="No third-party dependencies" src="https://img.shields.io/badge/dependencies-none-3c873a">
  <a href="LICENSE"><img alt="MIT license" src="https://img.shields.io/badge/license-MIT-1c1c1c"></a>
  <img alt="Status: experimental" src="https://img.shields.io/badge/status-experimental-fd690f">
</p>

Orgo Duo turns an iPhone Duo into a laptop. The computer itself runs in the cloud on [Orgo](https://www.orgo.ai): a full Linux desktop with a browser, files and a terminal. Paste an Orgo API key, pick a computer, and fold the phone halfway.

It is a native Swift app that streams the desktop itself, not a web page in a wrapper.

| Phone | What you get |
| --- | --- |
| **Half-folded, or flat and upright** | Desktop on top, keyboard and trackpad below |
| **Sideways, open or closed** | Desktop fills the screen, and a button brings up the keyboard |
| **Closed and upright** | The laptop layout, smaller |

## Get started

You need:

- an iPhone Duo on iOS 27.1 or later
- a Mac with Xcode 27.1 or later, signed in to your Apple Account
- an [Orgo](https://www.orgo.ai) account with a Linux computer, and an [API key](https://www.orgo.ai/settings/api-keys)

**1. Get the code**

```sh
brew install xcodegen
git clone https://github.com/nickvasilescu/orgo-duo.git
cd orgo-duo
```

**2. Set up signing, once**

- On the phone, turn on Developer Mode: Settings → Privacy & Security → Developer Mode.
- In Xcode, make a certificate: Settings → Apple Accounts → your account → Manage Certificates → **+** → Apple Development.

**3. Plug in the phone and install**

```sh
scripts/install.sh
```

The script finds your Apple team, gives the app an ID of its own, and prints the date the app stops opening. With a free Apple Account that is [7 days away](https://developer.apple.com/support/compare-memberships); run the script again to renew. If the phone says the developer isn't trusted, allow it under Settings → General → VPN & Device Management.

**4. Open Orgo Duo and paste your API key.** Use a key [limited to one workspace](https://docs.orgo.ai/api-reference/authentication), not one for your whole account.

No iPhone Duo? Run `xcodegen generate`, open `OrgoDuo.xcodeproj`, and pick the iPhone Duo simulator.

## Using it

| Trackpad | |
| --- | --- |
| Slide one finger | Move the pointer |
| Tap | Click |
| Tap with two fingers | Right-click |
| Slide two fingers | Scroll |
| Hold, or tap and then slide | Drag |

The desktop takes the same touches, and a tap there also moves the pointer to your finger.

**Keyboard:** hold a modifier, or tap it to apply it to the next key. ⌘ sends Ctrl, so ⌘C and ⌘V do what your hands expect on Linux.

**Clipboard:** the paste button sends the phone's clipboard to the computer. Text you copy on the computer lands on the phone's.

**Waking and sleeping:** opening a stopped computer starts it, which can use Orgo credit. The stream pauses when you leave the app, and after 30 minutes without input. The computer itself keeps running, unless you set it to sleep when idle on orgo.ai.

**Fit Screen to Duo**, in the ⋯ menu, gives the desktop the shape of the phone's upper half. Anyone else on that computer, agents included, sees the new size.

## How it works

```mermaid
flowchart LR
  subgraph Phone
    A["App<br/>SwiftUI + UIKit"] --> K["OrgoKit<br/>API client · screen stream · keyboard and trackpad"]
    KC[("Keychain<br/>API key")] --- A
  end
  K -- "HTTPS" --> O["www.orgo.ai"]
  K -- "RFB (VNC) over secure WebSocket" --> O
  O --> C["Your cloud computer"]
```

- **The fold.** iOS reports where the crease is, and the layout splits there: nothing important sits on the bend.
- **The screen.** `OrgoKit` speaks RFB, the VNC protocol, and decodes its Tight encoding straight into surfaces the phone can show.
- **The pointer** is drawn by the phone, so it follows your finger at once instead of waiting for the network.
- **Dropped connections** are noticed within about 12 seconds, even when the network says nothing, and the app reconnects by itself. It does not restart a computer that someone turned off while you were using it.

## Security

An Orgo API key can control your computers, so the app is careful with it:

- The key lives in the phone's Keychain. It is left out of backups and iCloud, and can be read only while the phone is unlocked.
- The computer's screen password is fetched for each connection and never saved.
- The app talks to `www.orgo.ai` and nowhere else. It has no analytics, no server of its own, and no third-party code.
- What a cloud computer sends is treated as untrusted, and tests play a hostile one.

**Removing the app does not remove the key**, because iOS keeps Keychain items. Tap the key button in the computer list first, or delete the key on orgo.ai.

[SECURITY.md](SECURITY.md) covers what the app does not protect you from, and how to report a problem privately.

## Limits

- Linux computers only. Windows and Mac computers are listed but can't be opened yet.
- No sound.
- One screen per computer.
- Not on the App Store: you build and install it yourself.

## Development

```
App/                          the SwiftUI app
OrgoKit/Sources/OrgoKit/      no UI: Orgo's API, the screen stream, keyboard and trackpad logic
OrgoKit/Sources/orgo-probe/   drives a computer from the Mac's terminal
scripts/install.sh            builds, signs and installs on a connected phone
```

```sh
cd OrgoKit
swift test
ORGO_KEY_FILE=~/path/to/key swift run orgo-probe list
```

`project.yml` is the project; `OrgoDuo.xcodeproj` is generated from it and not committed. To pick the Apple team or app ID yourself, set `TEAM` and `BUNDLE_ID`, or put them in `scripts/local.env`, which git ignores.

Issues and pull requests are welcome. Never include an API key, or a screenshot that shows one.

## License

[MIT](LICENSE) © 2026 Nick Vasilescu

Orgo Duo is not affiliated with, endorsed by or sponsored by Apple. iPhone, Xcode and other Apple names are trademarks of Apple Inc.
