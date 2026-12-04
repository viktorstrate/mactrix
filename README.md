<img width="128" height="128" src="./docs/mactrix-icon.webp">

# Mactrix

[![Mactrix chatroom](https://img.shields.io/badge/matrix-%23mactrix-blue?logo=matrix)](https://matrix.to/#/%23mactrix:qpqp.dk)

A native macOS client for [Matrix](https://matrix.org) – an open protocol for decentralised, secure communications.

## Overview

Mactrix is built with Apple's native [AppKit](https://developer.apple.com/documentation/appkit) and [SwiftUI](https://developer.apple.com/swiftui/) frameworks to provide seamless native integration with macOS. It leverages the robust [matrix-rust-sdk](https://github.com/matrix-org/matrix-rust-sdk) for stability and performance.

Feel free to join our Matrix room at [#mactrix:qpqp.dk](https://matrix.to/#/#mactrix:qpqp.dk).

![Screenshot of the app](docs/screenshot-main.png)

## Installation

You can download the latest stable release from the [releases page](https://github.com/viktorstrate/mactrix/releases) under Assets.
Keep in mind that Mactrix does not have an auto-updating system yet, so you will have to download updates manually. You can subscribe to Github releases to stay notified for new releases.

If you want to test out unreleased features, you can download automatically built versions of every commit to the main branch from the [actions page](https://github.com/viktorstrate/mactrix/actions/workflows/xcode-build.yml?query=branch%3Amain+event%3Apush) under Artifacts.

> [!NOTE]
> Mactrix is not notarized by Apple, so macOS may block it the first time you open it. If you get a popup stating that Apple could not verify the program, go to **System Settings → Privacy & Security** and click **Open Anyway**.
> Alternatively, run this command in the terminal:
>
> ```bash
> xattr -d com.apple.quarantine /Applications/Mactrix.app
> ```

## Build From Source

### Requirements

- macOS 15 or later
- Up-to-date Xcode installed

Xcode will automatically download all dependencies when building the project for the first time.

### Building

```bash
git clone https://github.com/viktorstrate/mactrix.git
cd mactrix
xed Mactrix.xcworkspace
```

Then open the project in Xcode and build using `Cmd+B`.

### Command Line

Common tasks are also available as [just](https://github.com/casey/just) recipes (`brew install just`):

```bash
just build      # Debug build
just run        # Build and launch the app
just test       # Run all tests
just fmt        # Format Swift sources with swift-format
just ci         # Build, analyze and test, like CI
```

Run `just` to list every recipe. Output is piped through [xcbeautify](https://github.com/cpisciotta/xcbeautify) when it is installed.

### Translations

Mactrix is available in English and German. All translations live in a single string catalog in the app target, `Mactrix/Localizable.xcstrings`, because the UI code in the Swift package looks up strings in the app's main bundle. Xcode doesn't add strings from the package to this catalog by itself, so after adding or changing user-facing strings, run:

```bash
scripts/sync-strings.sh
```

The script builds the app and syncs the catalog with the strings found in the package sources. New strings then show up in Xcode's catalog editor for translation.

### Completed Feature List

- [ ] Authentication
  - [x] Password
  - [x] OAuth
  - [ ] Email and Phone
  - [ ] Legacy SSO
- [ ] Multi account
- [ ] Timeline
  - [x] Messages
    - [x] Send attachments
    - [x] Markdown formatting
    - [x] Mention users
  - [x] Message actions
    - [x] Add reactions, Reply to, Pin, Edit, Delete
    - [x] Download to file
    - [x] View source
  - [x] Show reactions
  - [x] Group timeline state items
  - [x] Show read receipts
  - [ ] Attachments
    - [x] Support file, image, video, gallery
    - [ ] Support audio playback
    - [x] Preview attachments
- [ ] Rooms
  - [x] New room,
  - [ ] Room settings,
  - [ ] Invite to room
- [x] Threads
  - [x] Focus thread
  - [x] Reply in thread
- [ ] Spaces
  - [x] Show spaces in sidebar
  - [ ] Details view when selecting a space
  - [ ] Drag and drop to organize spaces
- [x] Searching
  - [x] Search in joined rooms and directs (Quick navigation)
  - [x] Search for users
  - [x] Search for public rooms
  - [x] Search for messages
  - [x] Search for room or user ID directly
- [ ] Settings
  - [x] Account details
  - [x] Sign out
  - [ ] Sessions
    - [x] Emoji verification
    - [x] See verified / unverified status
    - [x] Verify with recovery key
    - [ ] Change recovery key
    - [ ] Rename current and other sessions
    - [ ] Sign out other sessions
    - [ ] Send only to verified users
    - [ ] Export / import encryption keys
  - [ ] Start on login
  - [ ] Presence
    - [ ] Read receipts and typing indicator toggles
- [ ] Notifications
  - [x] Message notification
  - [ ] Verify session notification
- [x] Multiple windows and tabs
- [ ] Navigation: forwards and backwards button
- [x] Support matrix URLs
- [ ] Keyboard navigation and accessibility
- [ ] Video and voice chat

## Screenshots

### Main Chat Interface

![Screenshot of the app](docs/screenshot-main.png)

### Device Verification

The app supports device verification by comparing emojis with another client.

![Screenshot of device emoji verification](docs/screenshot-verification.png)

### Create Room

Creation

![Screenshot of room creation page](docs/screenshot-create-room.png)

### Search

Find specific rooms, users, and public communities from the search bar.

![Screenshot of search for specific room](docs/screenshot-search.png)
