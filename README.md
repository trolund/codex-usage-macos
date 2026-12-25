# Codex Usage for macOS

Hover over the robot in your Mac’s menu bar to see today’s Codex token count and estimated API cost in USD. Click it for a live chart and a breakdown of input, cached input, output and sessions.

**Local and read-only.** No API key, network requests or extra Codex calls. [Install on another Mac](#install-on-another-mac) · [First launch](#first-launch) · [Troubleshooting](#troubleshooting)

<p align="center">
  <img src="docs/screenshots/hour.png" alt="Light mode with a minute-by-minute graph for the last hour and today’s usage below" width="46%">
  <img src="docs/screenshots/today.png" alt="Dark mode with hourly activity since midnight and the same daily totals" width="46%">
</p>

The screenshots show sample data. **1 hour** and **Today** change the graph. The headline and **Today’s usage** always cover local midnight through now.

## Install on another Mac

You’ll need macOS 13 or later, a Swift 5.9 or newer toolchain, and access to this private repository. Install a compatible version of Xcode and open it once to finish setup. The installer builds and signs the app on your Mac without an Apple Developer membership or administrator privileges.

### Download a ZIP

1. Sign in to GitHub and [download the source ZIP](https://github.com/trolund/codex-usage-macos/archive/refs/heads/main.zip). Double-click it in Downloads to unpack it if needed.
2. Open **Terminal** and run the following command. If you unpacked the ZIP elsewhere, type `cd `, drag the extracted folder into Terminal, press Return, then run `bash install.sh`.

```sh
cd ~/Downloads/codex-usage-macos-main && bash install.sh
```

The installer puts **Codex Usage.app** in your personal Applications folder (`~/Applications`) and opens it. It leaves existing installations untouched. To install without starting, use `bash install.sh --no-launch`.

### Or clone with GitHub CLI

If you already use GitHub CLI, sign in with `gh auth login` if needed and run the following.

```sh
gh repo clone trolund/codex-usage-macos && cd codex-usage-macos && bash install.sh
```

## First launch

1. Look for the robot in the menu bar. Codex Usage has no Dock icon. Hover for a summary or click to open the popover.
2. The app checks the default Codex folders automatically. If prompted, click **Choose Folder…**, press **Shift-Command-G**, enter `~/.codex/sessions` and select **Observe**. For a custom location, choose your Codex home folder containing `sessions`.
3. To start automatically after signing in, open the gear menu and enable **Launch at Login**. Approve it in System Settings if macOS asks.

Press Escape to dismiss the popover. To reopen the app after quitting, use Spotlight or run `open "$HOME/Applications/Codex Usage.app"`.

## Reading the numbers

- **1 hour** shows the current minute and the previous 59 minutes. **Today** shows hourly totals since midnight. Hover over a bar for its start time and token count.
- **API equivalent** estimates what the recorded requests would cost at Standard API rates. Your actual bill depends on your plan, credits and speed. Click **Standard API rates** to see the bundled prices.
- **Partial session history** means some logs were incomplete or had an ambiguous starting count. **Priced subtotal** covers only requests with a known price. Expand the disclosure for details.

## Troubleshooting

| Symptom | What to do |
| --- | --- |
| The robot is hard to find | Reopen Codex Usage from Spotlight to show the popover. |
| No usage appears | Check that Codex has recorded local activity on this Mac today. Choose **Gear → Choose Sessions Folder…** if you use a custom location, then **Rescan Sessions**. |
| The watcher is offline | Click **Retry**. If the folder has moved, select it again. |
| The build cannot find Swift | Open Xcode, finish setup and select its toolchain under **Xcode → Settings → Locations → Command Line Tools**. |
| GitHub returns 404 | Sign in with an account that can access this private repository. |

## Update or uninstall

Quit via **Gear → Quit Codex Usage**. In Finder press **Shift-Command-G** and enter `~/Applications`. To update, move the existing app to a backup location and repeat the install steps with the latest source. To uninstall, disable **Launch at Login** first and move the app to the Trash. Your Codex session files stay in place.

## Data and privacy

The signed app runs in the macOS App Sandbox without a network entitlement. It reads local Codex rollout logs under `~/.codex/sessions` and `~/.codex/archived_sessions`. It never invokes Codex, installs hooks, edits logs, sends telemetry or queries an account. macOS can request folder access. If the default scan fails, choose the sessions folder. For a custom Codex home, choose its parent folder containing both session directories.

A selected folder is remembered with a read-only security-scoped bookmark. The app retains session identities, file positions, model metadata and per-minute totals in memory. It discards raw records after parsing and rebuilds on launch. Quitting stops observation. A missing log cannot be reconstructed, so local totals may differ from account-wide reports.

FSEvents discovers file changes. Direct write notifications cover the 64 most recently modified indexed logs to handle continuously open writers. Other logs rely on FSEvents and can update later. A serial worker reads appended bytes in bounded blocks, skips individual lines over 2 MiB with a partial-data warning and publishes at most once per second during ordinary updates. A minute timer rolls the graph forward without rescanning the history. Rescan manually if the watcher reports an error.

Desktop, CLI, IDE and subagent clients are supported when they emit the expected session metadata, model context and cumulative token counters. The automated suite exercises synthetic client records. Independently validate a client version against its logs before relying on its totals. Parent and child sessions are treated as independent streams apart from identifiable inherited history. A client that aggregates child work into a parent without marking it can produce double counting.

## Build and test

Use Xcode with a Swift 5.9 or newer toolchain. The Swift package has no external dependencies.

```sh
swift test -c release -Xswiftc -warnings-as-errors
xcrun swift-format lint --strict -r Sources Packaging Tests
./build-app.sh
open "dist/Codex Usage.app"
```

The build script creates an app for the host architecture, generates the robot icon, applies the sandbox entitlements and verifies the local ad hoc signature. Use the bundle to test sandbox permissions and login registration. Running the bare Swift package executable skips packaging.

For distribution, supply an installed Developer ID Application identity as the first argument to the build script. Verify the bundle identifier and entitlement requirements for the signing team. Submit the signed bundle to Apple for notarization and staple the ticket before distribution. The local ad hoc build is intended for use on the build Mac.

## Maintenance

The bundled [standard rates](https://developers.openai.com/api/docs/pricing/) are dated December 25, 2026. Update `Rate.models` in `Sources/CodexUsage/Usage.swift`, the displayed rate date in `UsageView.swift` and the pricing tests together. Rates are per million tokens. Cached tokens are a subset of input. Reasoning already included in output is counted once. Unknown providers, models, write tiers and ambiguous request sizes retain their token counts without an invented price.

See [REQUIREMENTS.md](REQUIREMENTS.md) for the acceptance criteria and design decisions.
