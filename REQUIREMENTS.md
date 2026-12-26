# Codex Usage for macOS

## Product decision

Build a native, menu bar–only utility that answers two questions at a glance. How many tokens has Codex used on this Mac today? What would that usage cost at published API rates?

Version 1 covers token usage recorded in readable local Codex sessions, across projects and concurrent clients. It requires no API key or account connection. The app must work offline and generate zero billable requests. A read-only observer still consumes some CPU, disk bandwidth and memory, so measure its impact before release.

## Interaction

| Action | Expected behavior |
| --- | --- |
| Launch | Show a monochrome robot head with an antenna and two distinct eyes. Use an 18-point template image that follows the menu bar appearance. No Dock icon or main window. |
| Hover | Show a native tooltip such as “Today · 1.28M tokens · ≈ $1.53 API equivalent”. Use the latest in-memory snapshot. Moving away dismisses it. |
| Click | Toggle a roughly 360-point popover anchored to the robot. Show the daily total, estimated USD equivalent, graph, uncached input, cached input, output, session count and last recorded activity. |
| Inspect the graph | Default to the last 60 minutes in one-minute bars. Switch to Today for hourly bars since local midnight. Inspect a bar for its interval and count. The current bucket grows as records arrive. The daily headline stays fixed to Today. |
| Dismiss | Click outside, press Escape or click the robot again. Stop chart rendering while closed. Keep collecting usage. |
| Manage | Offer launch at login as an opt-in, a session folder picker, rate details and Quit. Support keyboard navigation, VoiceOver summaries and light and dark appearances. |

Use the Mac’s current calendar day, including daylight-saving changes. Count usage at its recorded timestamp. Work spanning midnight goes to the day of the update. The rolling hour can include yesterday. Recompute on wake, midnight and time zone changes.

**Trust states.** Show “Reading sessions…” during initial indexing. A successful scan with no usage shows zero. Missing access offers a folder picker. A damaged record, unknown format or ambiguous baseline marks totals as partial. If prices are missing, retain token counts and show the priced subtotal with coverage, or “Estimate unavailable” if nothing is priced. Distinguish an idle session from a disconnected watcher.

## Data source and boundaries

Local inspection found session metadata, model context and timestamped `event_msg` records of type `token_count` with cumulative and last-use counters. Treat these files as an evolving format. Start with `~/.codex/sessions` and include `archived_sessions` if present. Support a custom [Codex home](https://learn.chatgpt.com/docs/config-file/config-advanced) through explicit selection of `sessions` and optionally `archived_sessions`, never their parent directory. Request read-only access to the relevant folders if required. Reject symlinks and special files, validate open descriptors, cap scan work and retained metadata, and mark excluded usage as partial.

Test desktop, CLI, IDE and subagent sessions independently. Include each distinct recorded contribution once. Remote runs, other machines, ephemeral sessions, missing log events and charges for separate tools can escape observation. Do not claim account-wide coverage. The documented [app-server usage notification](https://learn.chatgpt.com/docs/app-server) concerns the active thread. It does not establish a global feed.

## Proposed implementation

Use Swift, AppKit [NSStatusItem](https://developer.apple.com/documentation/appkit/nsstatusitem) with a [tooltip](https://developer.apple.com/documentation/appkit/nsview/tooltip), [NSPopover](https://developer.apple.com/documentation/appkit/nspopover), SwiftUI and [Swift Charts](https://developer.apple.com/documentation/charts). Assume macOS 13 or later. No third-party dependencies.

1. **Discover and observe.** Start [FSEvents](https://developer.apple.com/documentation/coreservices/file_system_events) before indexing. Scan file metadata for recently modified rollouts, including older sessions resumed today. Coalesce events for about 500 ms. Read appended bytes on one background worker with bounded buffers. Retry incomplete lines after the next write. Reconcile on wake, dropped events, replacement or truncation. Never lock a session, modify Codex settings, install hooks or interpose on a request.
2. **Count once.** Track file identity and byte position separately from logical session identity. Compute per-category differences between consecutive cumulative snapshots for each session. Use the last snapshot before the window as baseline. Count the first cumulative value only for a verified fresh session. Ignore identical totals, including [repeated usage records](https://github.com/openai/codex/issues/14489). On rollback or a copied fork, establish a new baseline and flag any unresolved gap. Verify whether parent totals include children before combining them. Archive moves and app restarts must leave totals unchanged.
3. **Price each update.** Associate usage with its recorded model and provider. Use a bundled, dated [OpenAI API rate table](https://developers.openai.com/api/docs/pricing/) in USD per million tokens. Default to Standard and label that assumption. Apply request-length tiers per request where supported. Never apply a threshold to a whole session. Mark ambiguous tiers or unsupported categories as unpriced.
4. **Refresh prices on request.** Default to offline operation. Allow opt-in daily checks and manual refreshes of OpenAI's public Standard prices. Send no session data or credentials. Validate the full set of supported rates and tier assumptions before replacing the local table. Recalculate today's estimate when prices change. Keep the last valid table or bundled fallback offline.
5. **Publish a snapshot.** Keep minute aggregates and cursor state in memory for the first version. Rebuild on launch. Persist only preferences, folder permissions, validated prices and check timestamps. Skip unrelated record types, discard raw bytes after parsing and never log prompts, code, paths or credentials. Allow network requests only for enabled price checks. Disable analytics. Publish at most once per second to the main thread.

For ordinary text records where cached input is included in input and reasoning is included in output, use the following calculation. Verify these relationships per supported format. Account separately for cache writes if the model distinguishes them.

```text
tokens = input + output
USD = ((input − cached) × inputRate + cached × cachedRate + output × outputRate) / 1,000,000
```

Round only for display. For example, 320k uncached, 880k cached and 80k output tokens at illustrative rates of $2, $0.10 and $10 per million yield 1.28M tokens and $1.528, displayed as ≈ $1.53. [Reasoning tokens](https://developers.openai.com/api/docs/guides/reasoning/) already included in output must never be added again. [Codex allowances, credits and speed multipliers](https://learn.chatgpt.com/docs/pricing) can make the actual charge different, including zero incremental spend.

## Delivery order and release checks

| Phase | Acceptance criteria |
| --- | --- |
| 1. Prove coverage | Compare sanitized fixtures with hand-calculated totals for concurrent sessions, model changes, resumes, forks, subagents, repeated events, missing data and midnight. Document which clients expose reliable counters. No paid test runs. |
| 2. Build the observer | Replay synthetic appends, partial lines, archive moves, truncation, restarts and dropped events. Results must match a clean replay. Verify no writes to Codex, no outbound connections by default and no stored conversation content. |
| 3. Build the menu bar UI | Verify tooltip and popover agree, graph buckets reconcile, keyboard dismissal works and all trust states are legible. Target a warm popover opening within 100 ms and 95% of updates visible within two seconds of a complete local write. |
| 4. Profile and ship | Use Instruments with the observer on and off against the same local replay. Target under 0.1% of one CPU core averaged over ten idle minutes, no periodic full scans during normal event-driven operation (bounded polling only when FSEvents is unavailable) and less than 1% median slowdown of the writer over repeated runs. Check energy, memory and large histories before signing and notarization. |

Treat these timings as proposed release targets. If cold starts prove expensive, add a local cache of aggregates and checkpoints with bounded retention. Defer account reconciliation, estimates of remaining quota and multi-device sync until there is a reliable data source for each.
