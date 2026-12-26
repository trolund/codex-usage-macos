# Codex Usage for macOS

Hover over the robot in your Mac’s menu bar to see today’s Codex token count and estimated API cost in USD. Click it for a live chart and a breakdown of input, cached input, output and sessions.

**Local and read-only.** Works offline without an API key or extra Codex calls. [Daily price checks](#automatic-rate-updates) are optional and off by default. [Installation guide](#installation-guide) · [First launch](#first-launch) · [Troubleshooting](#troubleshooting)

<p align="center">
  <img src="docs/screenshots/hour.png" alt="Light mode with a minute-by-minute graph for the last hour and today’s usage below" width="46%">
  <img src="docs/screenshots/today.png" alt="Dark mode with hourly activity since midnight and the same daily totals" width="46%">
</p>

The screenshots show sample data. **1 hour** and **Today** change the graph. The headline and **Today’s usage** always cover local midnight through now.

## Installation guide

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
2. The app checks the default Codex folders automatically. If prompted, click **Choose Folder…**, press **Shift-Command-G**, enter `~/.codex/sessions` and select **Observe**. For a custom location, select the `sessions` and optionally `archived_sessions` folders themselves (use Command-click to select both if present). Never select the Codex home directory.
3. To start automatically after signing in, open the gear menu and enable **Launch at Login**. Approve it in System Settings if macOS asks.

Press Escape to dismiss the popover. To reopen the app after quitting, use Spotlight or run `open "$HOME/Applications/Codex Usage.app"`.

## Reading the numbers

- **1 hour** shows the current minute and the previous 59 minutes. **Today** shows hourly totals since midnight. Hover over a bar for its start time and token count.
- **API equivalent** estimates what the recorded requests would cost at Standard API rates. Your actual bill depends on your plan, credits and speed. Click **Standard API rates** to see the prices in use.
- **Partial session history** means some logs were incomplete or had an ambiguous starting count. **Priced subtotal** covers only requests with a known price. Expand the disclosure for details.

## Automatic rate updates

Open **Gear → API Rates…** and enable **Update daily from OpenAI**. The first check runs immediately. The app checks again every 24 hours while running or on the next launch if overdue. **Check Now** starts a manual refresh.

The app downloads [OpenAI’s public pricing page](https://developers.openai.com/api/docs/pricing.md) over HTTPS. It sends no session data, model names or credentials. A successful check saves the rates and check time locally. If prices change, the app recalculates today's estimate using the new rates for the entire day.

If offline or unable to verify the complete Standard table, the app keeps the last successful rates or uses bundled prices if no check has succeeded. Turning updates off stops requests and keeps those prices available offline. New models and changes to how long requests are priced require an app update.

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

The signed app runs in the macOS App Sandbox with an outgoing network entitlement for optional price checks. It makes no requests by default. It reads local Codex rollout logs under `~/.codex/sessions` and `~/.codex/archived_sessions`. It never invokes Codex, installs hooks, edits logs, sends telemetry or queries an account. macOS can request folder access. If the default scan fails, choose the sessions folder. For a custom Codex home, select the session directories themselves, not the parent directory that may contain credentials. Existing bookmarks for a parent directory are discarded and must be reselected.

Each selected session folder is remembered with a read-only security-scoped bookmark. Files must be regular files opened read-only without following symbolic links; the app validates identity and size on the opened descriptor. The app retains session identities, file positions, model metadata and per-minute totals in memory. It discards raw records after parsing and rebuilds on launch. Quitting stops observation. A missing log cannot be reconstructed, so local totals may differ from account-wide reports.

FSEvents discovers file changes. Direct write notifications cover the 64 most recently modified indexed logs to handle continuously open writers. Other logs rely on FSEvents and can update later. A serial worker reads appended bytes in bounded blocks, skips individual lines over 2 MiB with a partial-data warning and publishes at most once per second during ordinary updates. To bound resource consumption, a scan visits at most 100,000 directory entries, tracks at most 2,048 rollout files and 200,000 minute buckets, reads at most 512 MiB per file and 1 GiB per refresh batch. Exceeding these limits, invalid token sums, malformed records or timestamps more than five minutes in the future marks the history partial. Rescan manually to retry omitted files. A minute timer rolls the graph forward without rescanning the history. If FSEvents cannot start, the watcher shows its offline state and falls back to bounded reconciliation after two seconds, then every ten seconds. Retry manually to reconnect live discovery.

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

For distribution, use an installed Developer ID Application signing identity and an Apple notarization keychain profile. Create the profile locally with `xcrun notarytool store-credentials` (do not put credentials in this repository), then run:

```sh
./release-app.sh "Developer ID Application: NAME (TEAMID)" my-notary-profile
```

This produces `dist/Codex Usage-notarized.zip` only after a clean signed build, successful notarization, stapling, signature verification and Gatekeeper assessment. Verify the bundle identifier and entitlement requirements for your signing team. The local ad hoc build is intended for use on the build Mac and does not require an Apple Developer membership.

## Maintenance

The bundled [standard rates](https://developers.openai.com/api/docs/pricing/) are dated December 25, 2026. Update `Rate.models` in `Sources/CodexUsage/Usage.swift`, the displayed rate date in `UsageView.swift` and the pricing tests together. Rates are per million tokens. Cached tokens are a subset of input. Reasoning already included in output is counted once. Unknown providers, models, write tiers and ambiguous request sizes retain their token counts without an invented price.

See [REQUIREMENTS.md](REQUIREMENTS.md) for the acceptance criteria and design decisions.
