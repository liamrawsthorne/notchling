# Notchling

A tiny pet that lives in your MacBook's notch. It also keeps an eye on Spotify and on your Claude usage.

## The pet

It peeks out from under the camera with two glowing eyes:

- **Watches you.** Its eyes follow your cursor and blink now and then.
- **Eats your typing.** Each key press makes it chomp, and tiny keycaps fly into its mouth. Type fast and it squints with joy.
- **Gets hungry.** The belly empties over about 30 minutes. A hungry pet has amber eyes and stares at your keyboard.
- **Naps.** After about a minute with no input it tucks itself back into the notch, and z's drift out. Typing or moving the cursor near it wakes it up.
- **Gets dizzy.** Shake the mouse hard and its eyes spin.
- **Likes being petted.** Hover over the notch to open the panel, then click its face for hearts.

## Spotify

While Spotify plays, the album cover sits on the left of the pet's chin, little equalizer bars bounce on the right, and the pet bobs along (it won't fall asleep during music). Hover over the notch to see the track, a progress bar, and back / play-pause / skip buttons.

- Seeing what's playing needs no permission, because Notchling listens to the notification Spotify broadcasts whenever the track changes.
- The buttons, and reading the exact position, use AppleScript. The first time, macOS asks whether Notchling (or Terminal, if you're using `swift run`) may control Spotify. If you said no, turn it on under System Settings → Privacy & Security → Automation.
- It never launches Spotify by itself, except through the **Open Spotify** button.

## Claude usage

A small ring on the right of the chin shows whichever Claude limit is closest to running out: mint is fine, amber is getting close, red is nearly out. The panel lists every account with its 5-hour and weekly bars and when each resets. API organizations show spend for this month and today instead. If a limit is at 90% or more, the pet starts sweating. When a limit resets, it celebrates.

Accounts come from three places. Click **Accounts…** in the panel to manage them.

| Source | How it's found | What it shows |
| --- | --- | --- |
| **Claude Code logins** | Automatically: Claude Code's Keychain items (`Claude Code-credentials…`) and `~/.claude*/.credentials.json` | Session and weekly limits |
| **claude.ai accounts** | You paste each account's `sessionKey` cookie once; it's kept in your Keychain | Session and weekly limits for each org on that account |
| **API organizations** | You paste an Admin API key (`sk-ant-admin…`); it's kept in your Keychain | Spend this month and today, from the Cost Report API |

Notes:

- **Several Claude Code accounts:** give each its own config folder, for example `CLAUDE_CONFIG_DIR=~/.claude-work claude` and then `/login`. Notchling finds them on its next refresh, which happens every 3 minutes or whenever you open the panel.
- **Claude Code logins are read-only.** Notchling never refreshes or rewrites them, so it can't sign Claude Code out. If a token has expired, the row says so. Open Claude Code once and it'll refresh.
- **Keychain prompts:** the first read of Claude Code's login may ask whether `security` can access it. Choose **Always Allow**. Keys you add yourself may prompt again after you rebuild the app, because each build is signed differently.
- **Plan limits use endpoints that aren't officially documented.** These are the same ones Claude Code's `/usage` and claude.ai's usage page use. They could change without notice. claude.ai is behind Cloudflare and sometimes challenges requests; when that happens the row says so and tries again later.
- **Admin API keys** only exist for Console organizations, not individual accounts.

## Run it

You need macOS 13 or later and Swift 5.9 or later: Xcode 15+, or the Command Line Tools (`xcode-select --install`).

```bash
cd Notchling
swift run
```

The pet stays alive as long as that command keeps running. Stop it with Ctrl-C, or hover the notch and click **Quit**.

### Or download a build

Every push to `main` is built on a Mac by GitHub Actions. To get the app, open the latest run on the repo's **Actions** tab and download **Notchling-app** under Artifacts. These builds aren't notarized, so the first time you open one, right-click it and choose **Open**. Or clear the quarantine flag with `xattr -dr com.apple.quarantine Notchling.app`.

### Make it a real app

```bash
bash make-app.sh
open Notchling.app
```

That builds `Notchling.app`, which has no Dock icon. To start it automatically, add it in System Settings → General → Login Items.

## Privacy

- **Typing:** it never sees which keys you press. It reads the system's "seconds since the last key went down" timer, and that's the only keyboard information it has. The letters it eats are random. If it doesn't react to typing, allow your terminal (or Notchling.app) under Privacy & Security → Input Monitoring.
- **Spotify:** track info stays on your Mac. Covers are fetched from Spotify's servers.
- **Claude:** tokens and keys are only sent to `api.anthropic.com` or `claude.ai`. The secrets you add live in your Keychain, under `dev.notchling.secrets`.

## Tweaks

- **Rename the pet:** `defaults write dev.notchling.pet name "Mochi"`
- **Reset its stats and saved account list:** `defaults delete dev.notchling.pet`
- **Behaviour:** edit the `Tuning` values in `Sources/Notchling/PetBrain.swift`, which control sleepiness, hunger, when the ring shows during sleep, and when it sweats.
- **Panel size:** edit `PanelLayout` in `NotchController.swift`.

## Files

| File | What it does |
| --- | --- |
| `NotchController.swift` | Finds the notch, floats the click-through panel above the menu bar, runs the 30 Hz heartbeat, and opens the Accounts window |
| `PetBrain.swift` | The pet's state machine (moods, sleep, hunger, gaze, particles), plus its reactions to music and usage |
| `PetViews.swift` | The notch-shaped body, the eyes, the chin widgets (cover, equalizer, usage ring) and the particles |
| `PanelViews.swift` | The panel you get when hovering: pet stats, Now Playing and Claude usage |
| `SpotifyMonitor.swift` | Spotify's notifications, AppleScript controls and cover art |
| `UsageMonitor.swift` | Claude Code login discovery, the claude.ai and Admin API calls, and Keychain storage |
| `AccountsView.swift` | The Accounts window |
