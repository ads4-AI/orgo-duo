<p align="center">
  <img src="docs/hero.jpg" alt="Duo Mini Mac on a half-folded iPhone Duo: a Linux desktop above the crease, a keyboard and trackpad below." width="100%">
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

Duo Mini Mac turns an iPhone Duo into a laptop. The computer can be a cloud desktop on [Orgo](https://www.orgo.ai), or a Mac mini reached directly over Tailscale or the local network with Screen Sharing. Pick a computer, and fold the phone halfway.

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
- an [Orgo](https://www.orgo.ai) account with a computer, and an [API key](https://www.orgo.ai/settings/api-keys), **or** a Mac with Screen Sharing on, reachable by Tailscale or the local network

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

**4. Open Duo Mini Mac.** For Orgo, paste your API key. Use a key [limited to one workspace](https://docs.orgo.ai/api-reference/authentication), not one for your whole account. For a Mac mini, open **Mac mini (Tailscale)**, enter the Mac user name and password, and connect. The default host is `adams-mac-mini.tail7fb18e.ts.net` on port `5900`.

No iPhone Duo? Run `xcodegen generate`, open `OrgoDuo.xcodeproj`, and pick the iPhone Duo simulator.

## Using it

The trackpad works like a MacBook's:

| Fingers | Gesture | What it does |
| --- | --- | --- |
| One | Slide | Move the pointer |
| | Tap, or press | Click |
| | Press or hold, then slide | Drag |
| Two | Tap, or press | Right-click |
| | Slide | Scroll, with momentum |
| | Flick sideways | Back and forward in browsers and file windows |
| | Pinch | Zoom in the app. On the desktop above, magnify the picture |
| | Double-tap | Magnify, if you turn on Smart zoom |
| Three | Tap | Look up on a Mac, middle click elsewhere |
| | Swipe up or down | Mission Control or this app's windows on a Mac, Task View on Windows, a window picker on Linux |
| | Swipe sideways | Next or previous desktop |
| Four | Draw together, or spread | Show all apps, or the desktop |

The desktop above the fold takes the same touches, and a tap there also moves the pointer to your finger.

**Click buttons.** Under the trackpad are a left and a right button, as laptops used to have. Hold one with your thumb and slide with another finger to drag. Hide them under ⋯ → Trackpad for a taller trackpad.

**Pressing.** The iPhone Duo has no force sensor. The app watches how much of your fingertip touches the glass instead, which grows as you press. Set it to Light, Medium, Firm or Off under ⋯ → Trackpad, where you can also try it out. Tapping always clicks.

**Keyboard:** hold a modifier, or tap it to apply it to the next key. A Mac gets every shortcut as it is. For Linux and Windows the app translates, and looks at which program is in front to do it:

| You press | Linux and Windows get |
| --- | --- |
| ⌘C in a browser, ⌘C in a terminal | Copy in both. In a terminal, ⌃C still stops the program |
| ⌘←, ⌥←, ⌘⌫, ⌥⌫ | Start of line, one word back, delete to the start of the line, delete a word |
| ⌘⇥, ⌘Q, ⌘M, ⌘Space | Switch, close, minimize, search |
| ⌘[, ⌘1 to ⌘9, ⇧⌘T | Back, that tab, reopen a tab |
| ⇧⌘3, ⇧⌘4 | A screenshot of everything, or of an area |
| ⌥ with a letter | The Mac's symbol or accent: ⌥E, then E, types é |

[Shortcuts.swift](OrgoKit/Sources/OrgoKit/Shortcuts.swift) has the whole list. Shortcuts whose plain translation would log out, lock or delete something do nothing.

**Clipboard:** the paste button sends the phone's clipboard to the computer. Text you copy on the computer lands on the phone's. On Windows and Mac computers that takes ⌘C or ⌘X; Copy in a menu stays on the computer.

**Waking and sleeping:** opening a stopped computer starts it, which can use Orgo credit. The stream pauses when you leave the app, and after 30 minutes without input. The computer itself keeps running, unless you set it to sleep when idle on orgo.ai.

**Fit Screen to Duo**, in the ⋯ menu of Linux computers, gives the desktop the shape of the phone's upper half. Anyone else on that computer, agents included, sees the new size.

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
  K -- "RFB (VNC) over TCP" --> M["Mac mini on Tailscale"]
```

- **The fold.** iOS reports where the crease is, and the layout splits there: nothing important sits on the bend.
- **The screen.** `OrgoKit` speaks RFB, the VNC protocol, and decodes its Tight encoding straight into surfaces the phone can show.
- **The program in front** decides what a shortcut means. The app asks the computer after a click or a shortcut, with a small fixed command sent through Orgo's API.
- **The pointer** is drawn by the phone, so it follows your finger at once instead of waiting for the network.
- **Dropped connections** are noticed within about 12 seconds, even when the network says nothing, and the app reconnects by itself. It does not restart a computer that someone turned off while you were using it.

## Security

An Orgo API key can control your computers, so the app is careful with it:

- The key lives in the phone's Keychain. It is left out of backups and iCloud, and can be read only while the phone is unlocked.
- The computer's screen password is fetched for each connection and never saved.
- Orgo connections talk to `www.orgo.ai`. Direct VNC talks only to the host you saved. There is no analytics, no server of the app's own, and no third-party code.
- Direct VNC passwords live in the Keychain, never in UserDefaults.
- What a cloud computer sends is treated as untrusted, and tests play a hostile one.

**Removing the app does not remove the key**, because iOS keeps Keychain items. Tap the key button in the computer list first, or delete the key on orgo.ai.

[SECURITY.md](SECURITY.md) covers what the app does not protect you from, and how to report a problem privately.

## Limits

- Phones on Orgo can't be opened.
- No sideways scrolling on Mac computers: their screen sharing has no such message.
- ⌘⌫ in files asks before deleting for good on Linux computers, which have no Trash.
- Scrolling moves in steps on Linux and Windows computers. On a Mac it is smooth.
- No sound.
- One screen per computer.
- Direct VNC needs Screen Sharing on the Mac, and Tailscale on both the phone and the Mac when you are not on the same LAN.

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

Duo Mini Mac is not affiliated with, endorsed by or sponsored by Apple. iPhone, Xcode and other Apple names are trademarks of Apple Inc.
