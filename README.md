# Notchling

A tiny pet that lives in your MacBook's notch. It also keeps an eye on Spotify and on your Claude usage, and it pops out to tell you when Claude Code needs you.

## The pet

It peeks out from under the camera with two glowing eyes:

- **Watches you.** Its eyes follow your cursor and blink now and then.
- **Eats your typing.** Each key press makes it chomp, and tiny keycaps fly into its mouth. Type fast and it squints with joy.
- **Gets hungry.** The belly empties over about 30 minutes. A hungry pet has amber eyes and stares at your keyboard.
- **Naps.** After about a minute with no input it tucks itself back into the notch, and z's drift out. Typing or moving the cursor near it wakes it up.
- **Gets dizzy.** Shake the mouse hard and its eyes spin.
- **Likes being petted.** Hover over the notch to open the panel, then click its face for hearts.

## Spotify

While Spotify plays, the album cover sits on the left of the pet's chin, little equalizer bars bounce on the right, and the pet bobs along (it won't fall asleep during music). Hover over the notch for the full player:

- **A draggable progress bar:** drag the knob, or click anywhere on the bar, to jump. The time updates as you drag.
- **Shuffle, back, play/pause, skip and repeat**, plus the save-to-playlist heart.
- **A volume slider** that changes Spotify's volume as you drag.

- Seeing what's playing needs no permission, because Notchling listens to the notification Spotify broadcasts whenever the track changes.
- The buttons, and reading the exact position, use AppleScript. The first time, macOS asks whether Notchling (or Terminal, if you're using `swift run`) may control Spotify. If you said no, turn it on under System Settings → Privacy & Security → Automation.
- It never launches Spotify by itself, except through the **Open Spotify** button.

## Claude Code alerts

When a Claude Code session needs your permission, or has a question, the pet pops out of the notch with the project name and what it wants ("my-app · wants to use Bash"), and keeps tapping on the glass until you deal with it. When a session finishes, you get a brief "finished — your turn". Click an alert to jump to the terminal that session runs in. Click × to dismiss it.

To turn it on, open **Settings… → Claude Code alerts → Connect Claude Code**. This adds a small hook to the `settings.json` in `~/.claude`, and in any other `~/.claude-*` config folder. Your other settings and hooks are left alone, and the original is kept as `settings.json.notchling-backup`. The hook just drops each event into `~/.notchling/events` and returns immediately, so it never slows Claude Code down. **Disconnect** removes only Notchling's entries.

## Spotify: save to your playlist

A heart on the Now Playing card adds the current track to a playlist you choose, and fills in if the track is already there. Setting it up takes about a minute:

1. In the [Spotify Developer Dashboard](https://developer.spotify.com/dashboard), open your app (or create one) and add the redirect URI `http://127.0.0.1:43821/callback`.
2. In **Settings… → Spotify**, paste the app's Client ID and click **Connect Spotify**. Approve in the browser tab that opens.
3. Pick the playlist the heart should save to.

Sign-in uses PKCE, so no client secret is needed. The refresh token is stored in your Keychain. Since February 2026, an app in Spotify's Development Mode only works for its owner and the people on its user list, and the owner needs Premium.

## Claude usage

A small ring on the right of the chin shows whichever Claude limit is closest to running out: mint is fine, amber is getting close, red is nearly out. The panel lists every account with its 5-hour and weekly bars and when each resets. API organizations show spend for this month and today instead. If a limit is at 90% or more, the pet starts sweating. When a limit resets, it celebrates.

It also watches your pace. If you're on track to run out before a limit resets, the bar shows when (for example "out 15:40"), and you get an alert once you're within an hour of it. You also get alerts at 80% and 95%, and when a limit refills. A small graph shows the last few hours of the 5-hour limit.

Accounts come from three places. Click **Settings…** in the panel to manage them.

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

**[Download the latest Notchling.zip](https://github.com/liamrawsthorne/notchling/releases/latest/download/Notchling.zip)**. Unzip it and move `Notchling.app` to Applications.

The app isn't notarized, so macOS blocks the first launch. Try opening it once, then go to System Settings → Privacy & Security, scroll to **Security**, click **Open Anyway** and confirm. You only need to do this once. On macOS 15 or later, right-clicking and choosing Open no longer works for this. Alternatively, run `xattr -dr com.apple.quarantine /Applications/Notchling.app` in Terminal.

### Updates

Every push to `main` is built on a Mac by GitHub Actions and published as a release (`build-N`). Notchling checks for new releases every few hours. When there's one, it pops up "Update ready". Click it, or **Update** in the panel, and it downloads the new build, checks it, swaps itself out and relaunches. If anything goes wrong, the old copy is put back. Settings → Updates shows your build number and has **Check now**.

- Updates only work for `Notchling.app` in a folder you can write to, such as Applications. They don't apply to `swift run`.
- Each build is signed ad hoc, not with an Apple Developer ID, so to macOS every update looks like a new app. It may ask once more to let Notchling control Spotify. Keys you've saved stay readable, because they're stored for your own apps rather than locked to one build.

### Make it a real app

```bash
bash make-app.sh
open Notchling.app
```

That builds `Notchling.app`, which has no Dock icon. To start it automatically, add it in System Settings → General → Login Items.

## Privacy

- **Typing:** it never sees which keys you press. It reads the system's "seconds since the last key went down" timer, and that's the only keyboard information it has. The letters it eats are random. If it doesn't react to typing, allow your terminal (or Notchling.app) under Privacy & Security → Input Monitoring.
- **Spotify:** track info stays on your Mac. Covers are fetched from Spotify's servers.
- **Claude and Spotify keys:** they're only sent to `api.anthropic.com`, `claude.ai` or Spotify. They live in your login keychain under `dev.notchling.secrets`, and are readable by apps you run without a prompt. That's the same protection as a private file in your home folder. It's needed because unsigned builds can't hold a stricter keychain lock across updates.

## Tweaks

- **Rename the pet:** `defaults write dev.notchling.pet name "Mochi"`
- **Reset its stats and saved account list:** `defaults delete dev.notchling.pet`
- **Behaviour:** edit the `Tuning` values in `Sources/Notchling/PetBrain.swift`, which control sleepiness, hunger, when the ring shows during sleep, and when it sweats.
- **Panel size:** edit `PanelLayout` in `NotchController.swift`.

## Files

| File | What it does |
| --- | --- |
| `NotchController.swift` | Finds the notch, floats the click-through panel above the menu bar, runs the 30 Hz heartbeat, and opens Settings |
| `PetBrain.swift` | The pet's state machine (moods, sleep, hunger, gaze, particles), plus its reactions to music and usage |
| `PetViews.swift` | The notch-shaped body, the eyes, the chin widgets (cover, equalizer, usage ring) and the particles |
| `PanelViews.swift` | The panel you get when hovering: pet stats, Now Playing and Claude usage |
| `SpotifyMonitor.swift` | Spotify's notifications, AppleScript controls and cover art |
| `UsageMonitor.swift` | Claude Code login discovery, the claude.ai and Admin API calls, and Keychain storage |
| `AccountsView.swift` | The Settings window |
| `Alerts.swift` | The alert queue that the notch banner shows |
| `ClaudeSessions.swift` | Installs the Claude Code hook and turns hook events into alerts |
| `UsageInsights.swift` | Usage history, pace forecasts and limit alerts |
| `Updater.swift` | Checks GitHub Releases, downloads and verifies the new build, and swaps it in |
| `SpotifyLibrary.swift` | Spotify Web API sign-in (PKCE with a local callback) and saving to a playlist |
