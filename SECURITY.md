# Security

## Reporting a vulnerability

Please report it privately with **Report a vulnerability** on this repository's **Security** tab. Do not post it in public issues, pull requests or video comments, where anyone could use it before there is a fix.

Say what you found, how to reproduce it, and what an attacker could do with it. Responses are best effort. Only the `main` branch is supported.

A problem in Orgo itself, rather than in this app, goes to [contact@orgo.ai](mailto:contact@orgo.ai).

## What the app does

- **API key.** Kept in the phone's Keychain as "when unlocked, this device only": not in backups, not in iCloud. Saved only after Orgo accepts it.
- **Screen password.** It gives full control of the computer, so it is fetched for each connection and never saved. Orgo takes it in the address of the WebSocket, inside TLS; the app never logs or shows that address.
- **Requests.** Orgo requests go only to `www.orgo.ai`, over TLS. They use a session with no disk cache, cookies or saved credentials, and follow no redirects.
- **Direct VNC.** Host names and user names are saved on the phone. The password is kept in the Keychain as "when unlocked, this device only". The RFB session uses the Mac's own sign-in: no password, a VNC password, or the Mac account over Apple's Diffie-Hellman login.
- **Commands.** The app runs a few small commands on your computer through Orgo's API: to see which program is in front, read or set the clipboard, take a screenshot, and open a Mac's Apps view. They are fixed in [OrgoClient.swift](OrgoKit/Sources/OrgoKit/OrgoClient.swift). The only thing of yours that goes into one is the text you paste, encoded so that it can't run.
- **App switcher.** The app blanks itself in the background, so the picture iOS saves does not show the desktop.
- **The computer is not trusted.** Anything can run on a cloud computer, and what it sends could be made to attack the phone. Every size it claims is limited before memory is set aside, nothing can be drawn outside the screen, and pictures are opened only if they are JPEG. `HostileComputerTests` covers this, with thousands of corrupted streams.
- **No third-party code**, so no dependency can be tampered with.

## What it does not protect you from

- **Someone holding your unlocked phone.** The app has no lock of its own.
- **The clipboard.** After you press ⌘C or ⌘X, or click on a Linux computer, the computer can put text on the phone's clipboard for a few seconds. A compromised computer could put something you did not copy there. Check what you paste.
- **What you do on the computer.** Anything typed or signed in to there is as safe as that computer is.

## Using it safely

- **Use a narrow key.** Orgo keys can be [limited to one workspace](https://docs.orgo.ai/api-reference/authentication) and can expire. An account-wide key reaches every computer you have.
- **Remove the key before removing the app**, or delete it on orgo.ai. iOS keeps Keychain items when an app is deleted.
- **Keep keys off screen** when you record or stream. If one was shown, delete it and make a new one; cutting it from the video is not enough.
- **Lost phone?** Delete the key on orgo.ai so it can no longer be used.
