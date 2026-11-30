# Feedbaq for iOS

Open [Feedbaq](https://feedbaq.to) studies inside your iOS app. People answer by voice, on video or in text, in a sheet over your app, and each response shows who answered and where.

Swift, UIKit or SwiftUI, iOS 15 or later. No dependencies.

## Install

In Xcode, choose File → Add Package Dependencies and enter:

```
https://github.com/feedbaq-to/feedbaq-ios
```

Or in `Package.swift`:

```swift
.package(url: "https://github.com/feedbaq-to/feedbaq-ios", from: "1.0.0")
```

## Set up

When your app starts, with the workspace ID from Settings → Connect product in Feedbaq:

```swift
import Feedbaq

// In your App's init, or in application(_:didFinishLaunchingWithOptions:)
Feedbaq.configure(workspace: "your-workspace-id")
```

Where your app knows who is signed in:

```swift
Feedbaq.identify(["email": user.email, "name": user.name, "plan": user.plan])

// When they sign out:
Feedbaq.reset()
```

Open a study with its link from the Share dialog:

```swift
Feedbaq.open("https://feedbaq.to/acme/feedback", trigger: "settings", once: true)
```

## Open a study automatically

Report a moment in your app, after it succeeds:

```swift
Feedbaq.track("signup_done")
```

In Feedbaq, turn on **Open automatically** for a live study (Share → Open automatically) and pick the event. When it happens, a small card asks the person; Start opens the study. Feedbaq decides who sees it and how often, so the line stays as it is when you change the study. Each event name is reported once an hour, so you can pick it in Feedbaq; its properties go only with a response.

To try it, pass `test: true` to `configure` in a debug build: the card then shows each time, and the log says why a study opens or not.

## Voice and video answers

iOS asks for the microphone and the camera on behalf of your app, the first time a study needs them. Add these to `Info.plist`, in your own words:

```xml
<key>NSMicrophoneUsageDescription</key>
<string>Answer questions by voice.</string>
<key>NSCameraUsageDescription</key>
<string>Answer questions on video.</string>
```

Without them, the study offers to type instead, and the log says which key is missing.

## API

| Call | What it does |
| --- | --- |
| `Feedbaq.configure(workspace:app:origin:test:)` | Sets Feedbaq up. Call it once, when the app starts. |
| `Feedbaq.open(_:trigger:once:context:)` | Opens the study in a sheet. `once` stops it from opening again for a person who finished it. |
| `Feedbaq.close()` | Closes the sheet. |
| `Feedbaq.identify(_:)` | Who is signed in. Later calls add to earlier ones. |
| `Feedbaq.setContext(_:)` | More attributes, or `replayUrl` from your session replay tool. |
| `Feedbaq.setScreen(_:)` | The screen the person is on. Stored with the response. |
| `Feedbaq.track(_:properties:)` | Something happened, such as `"signup_done"`. A study set to open after it shows its card. |
| `Feedbaq.reset()` | The person signed out. |
| `Feedbaq.on(_:_:)` | `.open`, `.ready`, `.started`, `.completed` or `.close`. Returns a subscription you can cancel. |

Every call is safe from any thread. `configure` also takes `app: AppInfo(name:id:version:build:)` when the values in `Info.plist` are not the ones to show.

Each response records the app version and build, the iOS version, the device model and the screen. Lines in the log that start with `[feedbaq]` say what to fix.

Guide: https://feedbaq.to/help/in-product#apps
