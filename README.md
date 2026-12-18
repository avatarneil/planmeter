# PlanMeter

A native macOS app that shows local AI coding-agent usage split by subscription: personal plans on
one side and work plans on the other. It reads Codex, Claude Code, Antigravity, Grok Build, OpenCode, and Cursor usage,
and includes a CLI, a read-only MCP server, and optional iPhone, iPad, Apple Watch, and web clients.
On Linux, the headless `planmeterd` host and a native GNOME app do the same job, and an Android
companion joins the iPhone over Tailscale.

**T3 Code is optional.** PlanMeter works by itself with each provider's standard home directory and
environment variables. When it finds T3 Code settings, it uses T3's provider instances to discover
additional account homes and preserve their names and colors.

PlanMeter reads local files and never modifies provider transcripts or credentials. Cursor is the
exception to local-only reading: it stores no token counts on disk, so PlanMeter reads its usage log
from cursor.com with the login Cursor saved (see [Cursor](#cursor)). Pricing is
fetched from LiteLLM and cached locally; remote access is off by default.

## Supported platforms

| Component | Supported platform | Notes |
| --- | --- | --- |
| Mac app, CLI, MCP server | macOS 14 or newer on Apple silicon | A host. Intel Macs are not currently supported. |
| `planmeterd`, CLI, MCP server | Linux (x86-64, arm64) with glibc, e.g. Ubuntu 24.04 or Debian 13 | A headless host, run as a systemd user service. See [Linux](#linux). |
| Linux desktop app | GTK 4.14 and libadwaita 1.5 or newer | Optional; a native GNOME client of `planmeterd`. |
| iPhone/iPad companion | iOS/iPadOS 17 or newer | Optional; requires a host, with iCloud (Mac only) or Tailscale. |
| Apple Watch app and complication | watchOS 10 or newer | Optional; reads iCloud directly, with an iPhone relay fallback. |
| Android companion | Android 9 (API 28) or newer | Optional; requires a host and Tailscale. See [Android](#android-companion-over-tailscale). |
| Web client | A current browser with WebCrypto and IndexedDB | Optional; intended for a Tailscale HTTPS URL served by a host. |

Windows is not supported yet; [docs/cross-platform.md](docs/cross-platform.md) describes the
cross-platform architecture and the path to it.

## Requirements

For the Mac app, CLI, and MCP server:

- macOS 14 or newer.
- An Apple silicon Mac.
- Xcode 16 or newer, including the Swift 6 toolchain and command-line build tools.
- `make`, supplied by the Xcode command-line tools.

Sparkle 2 is the sole third-party Swift package dependency and provides signed, in-app macOS
updates. Tailscale is not needed for the desktop app, CLI, MCP server, or update checks. It is
required only for remote access:

- Install and connect either the Tailscale macOS app or the Homebrew `tailscale` package.
- The native iOS client only needs both devices on the same tailnet.
- The web client additionally needs MagicDNS and HTTPS certificates enabled for the tailnet so
  `tailscale serve` can provide a secure origin.

T3 Code is not a build or runtime dependency. Local transcript reporting does not require a
provider CLI. Codex account-wide readings use its CLI when available; the optional
`make install-mcp` step also consults provider CLIs to register PlanMeter.

## Quick start

From a checkout:

```sh
make test
make app
open dist/PlanMeter.app
```

`make app` creates an ad-hoc-signed local build. To copy it to `/Applications`, run `make install`.

The macOS app checks GitHub Releases for updates daily and presents an update when one is available.
Use **PlanMeter → Check for Updates…** to check immediately. Update archives are verified with both
Sparkle's EdDSA signature and Apple code signing before installation; automatic installation is off
by default.

### Signed macOS releases

Distributing the app outside the Mac App Store requires an Apple Developer Program membership and a
`Developer ID Application` certificate installed with its private key. The normal build remains
ad-hoc signed so contributors do not need Apple credentials. Maintainers can create a hardened,
timestamped build by passing their identity explicitly:

```sh
security find-identity -v -p codesigning
make signed-app SIGNING_IDENTITY='Developer ID Application: Your Name (TEAMID)'
```

Before publishing, archive the app, submit it to Apple's notarization service, staple the accepted
ticket to the app, and recreate the archive so the stapled app is the GitHub Release asset:

```sh
ICLOUD_PROVISIONING_PROFILE='/path/to/PlanMeter.provisionprofile' make release-macos SIGNING_IDENTITY='Developer ID Application: Your Name (TEAMID)'
```

This produces an Apple-Silicon-only, notarized ZIP, Sparkle appcast, and SHA-256 checksum under
`dist/`. Upload all three files to the matching GitHub Release; the app reads `appcast.xml` through
GitHub's stable `releases/latest/download` URL. Create the
`planmeter-notary` Keychain profile once with
`xcrun notarytool store-credentials planmeter-notary`. `VERSION` is the release source of truth;
`BUILD_NUMBER` is Sparkle's monotonically increasing comparison version. `make check-version`
verifies that the macOS app, iOS/watchOS targets, and MCP server are aligned before building or
testing. Sparkle's private EdDSA update key remains in the release maintainer's Keychain.

## What it reads

| Provider | Standalone location | How an account is identified |
| --- | --- | --- |
| Codex | `$CODEX_HOME`, otherwise `~/.codex`; reads `sessions` and `archived_sessions` | `rate_limits.plan_type` on every usage event, matched to the plan in `auth.json` |
| Claude Code | `$CLAUDE_CONFIG_DIR`, otherwise the standard `~/.claude` data | The transcript directory; identity from `.claude.json` when available |
| Antigravity | `$ANTIGRAVITY_DATA_DIR`, otherwise `~/.gemini/antigravity*` and `~/.config/antigravity` `conversations/*.db` | Each conversation directory or T3 instance profile; identity from `settings.json` / `google_accounts.json` |
| Grok Build | `$GROK_HOME` or `~/.grok`. Reads `agent-host/sessions/*/usage.json`, `agent-host-daemon/sessions/*/usage.json`, and legacy `sessions/*/updates.jsonl`. Sessions with only `session.sqlite` are flagged as missing usage data. | One local account |
| OpenCode | `$XDG_DATA_HOME/opencode/opencode.db`, otherwise `~/.local/share/opencode/opencode.db` | One local account; token counts and cost per assistant message |
| Cursor | cursor.com usage log, signed in with the editor's saved login (`~/Library/Application Support/Cursor/User/globalStorage/state.vscdb`; `~/.config/Cursor/…` on Linux) or the CLI's `auth.json` | Each distinct login's user ID; email and plan from the editor's cached profile |

In standalone mode PlanMeter discovers one configured home per provider. If
`$T3CODE_HOME/userdata/settings.json` or `~/.t3/userdata/settings.json` contains T3 Code
`providerInstances`, those instances take precedence. This enables multiple Codex, Claude, or
Antigravity homes, custom display names, colors, and disabled-provider settings. T3 Cursor instances
name and color Cursor logins; an instance's `homePath` points at another login (see [Cursor](#cursor)).

### Plan limits

Codex writes its rate-limit windows into each session transcript, so its readings reflect the last
turn each account ran. PlanMeter checks Claude Code and Cursor for limits at most once every five
minutes per login (**Refresh** forces a new reading).

- **Claude Code**: PlanMeter runs the installed `claude` CLI with that login's `CLAUDE_CONFIG_DIR` and
  sends only the `initialize` and `get_usage` control requests. No prompt is sent, so no model turn
  runs. Settings, hooks, MCP servers, and session persistence are disabled. The CLI handles its own
  authentication, so PlanMeter never reads Claude credentials. If the CLI reports a different login
  than the discovered account, no limits are shown.
- **Cursor**: PlanMeter reads the billing cycle from cursor.com's `usage-summary` with the saved
  login: included usage (total, Auto + Composer, and API models) and on-demand budgets with a
  limit, all resetting at the cycle's end. On-demand spend without a limit is shown as a note.

Antigravity usage history comes from local conversation databases. To see remaining quota and reset
times, run `/usage` in Google's Antigravity CLI.

The iPhone, watch, and web clients receive windows that have a reset time; quotas without one are
shown only on the Mac. `planmeter-cli --limits` prints the same readings as JSON.

Environment overrides are naturally available to the CLI and MCP server. To use them with the Mac
app, launch the `PlanMeter` executable from that environment or expose the variables to GUI apps
with `launchctl setenv`; apps opened from Finder otherwise use the standard home locations.

Parsers are ports of T3 Code's `usageTranscripts.ts` and `antigravityUsageReader.ts` (fork-copy suppression, duplicate token_count
suppression, per-content-block dedup for Claude, Antigravity protobuf trajectory decoding and deduplication, Grok cost pro-rating), so totals match T3's Usage
page where the inputs overlap. Pricing uses LiteLLM's `model_prices_and_context_window.json`, read
from T3 Code's cached copy when present and fetched directly otherwise.

PlanMeter resolves Antigravity's numeric Gemini 4 Carbon and Neon IDs and uses their LiteLLM rates.
For account-scoped OpenAI sessions, PlanMeter counts `codex-auto-review` tokens at $0 because
[OpenAI makes auto-review free for ChatGPT sign-ins](https://help.openai.com/en/articles/11369540-using-codex-with-your-chatgpt-plan).
API-key reviews retain the rate of the model recorded in the transcript.

## Cursor

Cursor's chat records keep token counts at zero and its CLI stores none, so local transcripts can't
measure Cursor usage. PlanMeter instead reads the per-request usage log behind Cursor's dashboard
(`cursor.com/api/dashboard/get-filtered-usage-events`). Each event has a time, model, input, cache
read and write, and output tokens, and Cursor's API-rate cost (`tokenUsage.totalCents`). Those
figures enter charts, model breakdowns, widgets, CLI/MCP reports, and companion reports, the same as
transcript usage. Requests are grouped into sessions by Cursor conversation. Plan-included events
still carry their API-rate cost. That matches the token-price estimates used for other providers,
not what Cursor bills.

- **Sign-in.** PlanMeter uses the access token the Cursor editor saved in `state.vscdb`, or the
  Cursor CLI's `auth.json` (`$XDG_CONFIG_HOME/cursor/auth.json` on Linux, `~/.cursor/auth.json` on
  macOS when the CLI can't use the Keychain). The token is read for each request and is sent only
  to `https://cursor.com`, with redirects refused. It is never refreshed, copied, or stored. An
  expired login asks you to open Cursor. PlanMeter does not read the CLI's macOS Keychain entry.
- **Encrypted logins.** Cursor 3.x encrypts the editor's saved token (`cursor-safe-storage:v1:`)
  with Electron's safeStorage. On macOS, PlanMeter decrypts it in memory for each request with the
  "Cursor Safe Storage" key from your login Keychain. Only the derived key is kept, in memory, until
  PlanMeter quits. macOS's own dialog can't say why it's asking, so PlanMeter explains first: the
  app checks silently, and only if access hasn't been granted does it show what the key is for
  before macOS asks (choose **Always Allow**). **Not Now** leaves an **Allow Keychain Access…**
  button under Cursor in Subscription limits. `planmeter-cli` prints the same explanation before
  the dialog. `planmeter-mcp` never asks, since an agent's request would stall on the dialog; it
  shows the app's last Cursor reading instead. Accounts are found without the Keychain, from the
  login's plain-text `cursorAuth/stripeMembershipAuthId`, so a login that can't be decrypted still
  appears with the reason. Encrypted logins on Linux aren't decrypted.
- **Refresh.** At most once per five minutes per login; **Refresh** forces a reading. Fetched
  events (never credentials) are cached in `cursor-usage.json` (mode 0600) under PlanMeter's state
  directory. Later refreshes re-read only the last six hours. The 90-day window is read in pages of
  500 events, up to 30,000; a larger log is marked incomplete.
- **Several logins.** Each distinct Cursor login (by user ID) is its own account. Saved copies of
  the same login (the editor and the CLI) merge into one. A second login can live in:
  - a T3 Code Cursor instance's `homePath`;
  - a comma-separated `PLANMETER_CURSOR_HOMES` list;
  - for the standalone CLI, `CURSOR_CONFIG_DIR`.

  Each folder can be an editor `--user-data-dir`, a CLI config folder, or an `XDG_CONFIG_HOME`
  holding either. If a saved login later signs in as someone else, its readings stop instead of
  being credited to the wrong account.
- These dashboard routes are not a public API. If Cursor changes them, readings become unavailable
  with an explicit message; local data for other providers is unaffected. `--offline` on
  `planmeterd` skips them.

## Account-wide usage

- Account-wide Codex usage requires a signed-in ChatGPT account and a Codex CLI that
  supports `account/usage/read` (verified with 0.160.0). PlanMeter finds the CLI on
  PATH, common installation paths, or inside the ChatGPT/Codex Mac app. It uses each
  configured login's own home, checks its identity, and polls every five minutes;
  Refresh also forces a new reading. An unavailable CLI or failed request leaves
  local transcript reporting available.
- Workspace logins also read the dated workspace-user credit and token analytics
  through the existing CLI access token. The last 90 provider dates include credits
  by product (Work, Codex, Chat) and model, plus Work/Codex text-model usage split by
  speed and uncached input, cached input, and output. USD estimates use the provider's
  credit conversion for that login. Voice/image/Chat credits can have no text-token
  counterpart; text-model totals are not a complete billing total. The date picker
  defaults to the latest completed day and is independent of the chart range.
  Inspecting a day performs a focused query to preserve model names the provider
  may group as Other in longer windows. Provider dates are UTC days reported through a
  freshness time. Each reading replaces overlapping local estimates only in the hours
  it covers, is shared across the local days those hours fall on in proportion to the
  local usage it replaces, and leaves later hours on live local estimates. This applies to summaries, charts, model drill-downs, menu-bar
  totals, desktop widgets, and companion reports. Other accounts and missing dates
  retain local usage. Ambiguous same-plan logins cannot replace a local account.
  Lifetime thread readings never enter these totals. Missing routes remain unavailable, and
  stale readings are labelled. Requests use a fixed HTTPS host, refuse redirects,
  and keep credentials and raw error bodies out of reports and disk caches.
  These analytics routes are used by the installed Codex app and are not a public
  API contract; changed routes or access requirements may make readings unavailable.
- The account-wide panel shows reported daily tokens alongside known thread tokens
  and their dated local/cloud cost. Account tokens are never added to the existing spend
  chart or priced: the feed lacks the model and input/output breakdown needed for
  pricing. When no measured threads match, their cost is unavailable rather than $0.00.
  API date labels are compared with UTC transcript days, independently
  of the chart's local or rolling range. Missing days suppress the difference rather
  than becoming zero. Negative differences remain visible; reporting scope and delays
  may differ.
- Detailed thread usage uses `account/usage/read` with a `threadId`. The Mac app's
  account-scoped cloud cache provides known dots and spawned task IDs; modern local
  thread metadata provides IDs with an exact account match. Up to 100 cached/recent
  threads are queried within the bounded refresh, prioritizing cloud threads.
  Available readings include model, reasoning effort, speed, input/cached/output
  tokens, credits, and the service's optional USD estimate. These are lifetime
  readings, independent of the selected date range; they never enter daily spend.
  Standard token-rate estimates are separate from service estimates and exclude
  speed premiums. The service may report zero billable usage for a dot with many
  tokens. Unsupported plans or incomplete billing routes may return no details.
  The desktop cache is a partial inventory, so this does not account for every
  cloud chat or attribute the dated workspace bill to individual threads.
- Dated cloud turns use the desktop app's read-only WebSocket transport with the
  existing CLI login, then join exact thread/turn IDs to per-turn usage estimates.
  Available model/input/cache/output tokens and service USD estimates enter charts,
  thread comparisons, CLI/MCP reports, widgets, and companion reports. Each turn is
  placed at its completion time (start time if incomplete); this is a turn aggregate,
  not a response-by-response hourly ledger. A matching local rollout takes precedence
  for the entire thread, and workspace daily totals replace overlapping estimates
  in the hours they cover. Cloud discovery and pagination are bounded, so coverage may be incomplete.
  This path requires no admin API key or browser session. Personal Pro login can read
  cloud thread/turn history, but the tested per-turn dollar/token endpoint returned
  forbidden: those fields remain unavailable, while local per-response I/O and daily
  account totals continue to work. Consumer thread allowance percentages and purchased
  credit usage are shown separately when available; neither is a token count or dollar
  charge. The transport and estimate routes are internal desktop contracts
  and can change; unavailable or stale readings remain explicit.
- Modern Codex rollouts contain exact per-response `token_usage_record` events.
  PlanMeter reads their noncumulative usage and suppresses duplicate legacy counters,
  inherited fork responses, and repeated response IDs. Legacy-only history remains
  supported. Separate login homes sharing transcript symlinks are scanned once.
- Distinct configured Codex logins on the same plan retain separate account-wide
  readings, but their shared transcript attribution cannot be reconciled to one login.
  Historical switches between same-plan logins are also indistinguishable locally.
- Known threads across Codex, Claude Code, Antigravity, Grok Build, and OpenCode retain their
  provider session IDs and spend. Codex/Antigravity titles and explicit T3 provider/session mappings
  add chat names and T3 chat IDs when available; matching titles never merge sessions.
  Open chat links target the Codex app's thread IDs. This is not a complete dots task inventory.

Use `planmeter-cli --days 7 --account-usage` for the separate comparison and dated
workspace credits/model I/O (`dailyUsage`), or
`planmeter-cli --account-usage --date 2026-10-01` for an exact provider day, or
`planmeter-cli --days 7 --threads --utc` for known sessions and spend in matching UTC
days (both emit JSON; omit `--utc` for local calendar days).
The MCP tools `account_usage` and `usage_threads` expose the same data, and
`usage_summary` includes an additive `accountWide` field and a `localTotal`
comparison. Summary, model, and timeline totals prefer dated workspace readings;
`usage_threads` retains local per-session spend. `account_usage` accepts an optional
`date` for exact daily readings. Workspace costs include Work/Codex/Chat; text tokens
cover Work/Codex, with product, model, reasoning effort, speed, and surface where
the provider supplies matching detail. Provider model credit groups may differ
from text-model groups.
Charts use daily bars when workspace readings are present. The Mac's rolling 24h
range remains local because the connected CLI analytics routes return daily rows; choose Today
or a longer range for workspace usage. Companion one-day reports use Today when
workspace data is present. Provider dates are displayed as calendar date labels;
provider readings may lag live local activity.

OpenAI also documents [hourly Costs logs](https://chatgpt.com/public/admin/api-reference#tag/Costs)
and [individual Codex turn logs](https://chatgpt.com/public/admin/api-reference#tag/Codex%20Turns)
with model I/O and billing detail. These require an Admin API key and are not
connected by the current CLI-login integration. Costs logs need only Costs Read
permission and report through the API Platform organization route, with a 3–5 hour
delay. Codex turn logs use the workspace route and appear approximately two hours
after their source hour.

See the [Codex CLI usage commands](https://learn.chatgpt.com/docs/developer-commands)
and [app-server protocol](https://learn.chatgpt.com/docs/app-server).

## Limitations

- Two Codex logins on the same plan type (for example two Business seats) cannot be told apart in
  the transcripts and are shown as one account.
- Claude Code does not write subscription-window readings locally, so the Limits panel only covers
  Codex.
- Cursor usage needs network access to cursor.com and an unexpired saved login; Cursor's
  per-request cost is an API-rate estimate, not the amount Cursor bills under the plan.
- Dated workspace chart costs use the provider's credit conversion; local transcript
  costs use API-equivalent token prices. Detailed Codex thread views label service
  billing estimates separately from standard token-rate estimates.

## Usage drill-down

Click a colored bar segment or a legend name in the main chart to open focused usage details.
Switch between **By account**, **By provider**, and **Personal vs Work** to explore different
slices. Details show a time chart, cost and token totals, and a model breakdown for the selected
range. Click **Done** to return to the overview.

**Granularity.** Ranges run from the last hour to 90 days, and the chart's bucket menu goes down
to one minute (1 min, 5 min, 15 min, 1 hour, 1 day, limited per range to about 1,500 bars).
Usage is stored per minute. Workspace credits that have local activity follow it minute by
minute; credits without timing (Chat, voice, image, or a day with no local trace) appear as a
lighter, even baseline across the hours the provider reported.

**Diagnostics** (stethoscope in the toolbar) opens a separate window with account readings,
workspace and cloud-turn detail, transcript sources, and pricing. Explanations throughout the
app are behind ⓘ buttons.

In the menu bar popover, click an account or group name to see a compact chart and model
breakdown. **All usage** goes back; **Open PlanMeter** opens the same details in the main app.
Drilling down does not change which groups count toward your spending limit.

## Menu bar

The app also installs a menu bar item showing spend. All Mac usage views start at **Today** (since local
midnight) on launch. The range dropdown changes the menu bar total, spending-limit card, account and
group breakdowns, detail charts, main dashboard, and desktop widgets together. Choose **24h**, **7 days**,
**30 days**, or **90 days** to explore another period. The settings menu chooses which plan groups
count toward the menu bar total and spending limit. Its popover lists Personal and Work
totals for the selected range, each account underneath, and the provider's Codex weekly window per account,
with buttons to open the main window or quit. Data refreshes every 30 seconds while the Mac is awake and the app runs,
and the app keeps running in the menu bar after the main window is closed.

Choose **Set limit** in the popover to set a personal USD target for the menu bar total,
with a warning threshold (80% by default). Each menu bar period remembers its own limit;
the target follows whichever plan groups you select. The menu bar shows percent used with a slim progress underline beneath the amount: teal
under the warning threshold, amber when approaching the limit, and coral at or above it. The popover shows progress, dollars remaining or over, and controls
to edit or remove the limit. Limits are optional and persist across launches. They compare
API-equivalent usage costs, not subscription bills, and do not block spending or send notifications.

## Desktop widgets (macOS 14+)

Open PlanMeter once, then right-click the desktop, choose **Edit Widgets**, and find
**PlanMeter → AI Spend**. Small widgets show estimated spend and personal-limit progress;
medium widgets add the top providers. Large widgets add an hourly/daily spending chart,
token totals, cached-input percentage, cache savings, and all providers. Extra-large widgets
also show the six highest-spending accounts with token counts. Click a widget to open the dashboard.
Trend periods without usage remain visible, and every total follows the same selected groups and period.

Widgets follow the menu bar's selected plan groups, period, and limit. Keep PlanMeter running
in the menu bar for fresh data: it publishes after each scan (normally every five minutes) and
when those settings change. macOS controls when widgets redraw. If the app stops, the widget
shows its last snapshot and a refresh prompt after 15 minutes, or at midnight for Today.
Only aggregate costs and counts are shared with the sandboxed extension; it never reads
transcripts or credentials.

`make app` compiles and embeds the extension, including in CI. Live app-to-widget sharing
requires an Apple Development or Developer ID signature; ad-hoc builds compile the widget
but do not have an authorized app-group container. The bundle script derives a team-prefixed
app group from the actual signature and signs both app and extension with matching entitlements.
No provisioning profile is needed for this macOS app-group naming scheme.

For a separately registered local test app (without making a release):

```bash
CONFIG=debug APP_BUNDLE_ID=com.neilgoldader.planmeter.widget-test \
  APP_DISPLAY_NAME="PlanMeter Widget Test" \
  SIGNING_IDENTITY="Developer ID Application: Name (TEAMID)" make app
open dist/PlanMeter.app
```

The test app shares menu bar preferences but has its own widget snapshot container. To render
widget layouts without adding them to the desktop, run the bundled executable with
`--snapshot-desktop /tmp/planmeter-widget --widget-preview` (omit `--widget-preview` for actual usage).

## MCP server

`planmeter-mcp` (bundled at `PlanMeter.app/Contents/MacOS/planmeter-mcp`) is a stdio MCP server
over the same data, so an agent can answer "how much have I spent on my personal plan this week?"
without leaving the terminal. Tools:

| Tool             | Arguments                       | Returns                                                     |
| ---------------- | ------------------------------- | ----------------------------------------------------------- |
| `usage_summary`  | `days` (default 30)             | Totals by group (personal/work/other) and by account        |
| `usage_by_model` | `days`, `account` filter        | Per account × model rows sorted by cost                     |
| `usage_timeline` | `days`, `resolution` day/hour   | Cost and tokens per period with per-account breakdown       |
| `plan_limits`    | none                            | Codex, Claude Code, and Cursor limit windows per account |
| `accounts`       | none                            | Discovered accounts, scanned sources, and their status      |

`make install-mcp` registers it with Claude Code (user scope, both the default home and
`~/.claude_personal_home`), Codex (`~/.codex/config.toml`), and OpenCode
(`~/.config/opencode/opencode.json`) when those tools are present. Run `make install` first so the
bundled server exists at the path being registered. Results are JSON in both `content` text and
`structuredContent`. Python 3 is only needed when the script updates OpenCode's JSON configuration.

## iCloud sync

Enable **Sync usage through iCloud** in the Mac app’s **Remote** sheet, then choose
**Use iCloud** on the iPhone’s connection screen (or in Settings). Both devices must use
the same Apple Account for iCloud. No pairing code, Tailscale, or incoming connection is needed.
If multiple Macs publish, choose one in iPhone Settings; totals are not merged across Macs.

The Mac uploads aggregate reports for 24h, 7d, 30d, and 90d every 30 seconds while awake.
The phone fetches on launch, foregrounding, pull-to-refresh, and every 30 seconds while active.
The watch app fetches iCloud directly on launch, foregrounding, and manual refresh; complications
fetch during system-scheduled timeline refreshes. The iPhone also relays updates as a fallback.
The Mac must run to collect new data, but the watch can download its last upload over its own
Wi-Fi or cellular connection without a nearby phone. The original scan time remains visible.

Uploads go to the current user’s **private CloudKit database**. They contain account display names,
provider/plan labels, usage totals, charts, model breakdowns, and limit readings. Explicit email
fields are removed and attribution IDs are hashed because they can contain paths. Display names
may themselves contain identifying information. Prompts, transcripts, credentials, and source
reports are excluded. Disabling sync stops uploads but retains the cloud snapshot; **Delete iCloud
snapshot…** removes this Mac’s record and disables uploading. Other devices clear it on their next
successful refresh. Changing the iCloud account pauses Mac uploads until explicitly re-enabled.

### iCloud release configuration

CloudKit needs Apple provisioning; ad-hoc Mac builds continue to work with local data and direct
access but show an actionable error when iCloud is requested.

1. Under team **Charles Goldader (R668T822R7)**, register the shared container
   `iCloud.com.neilgoldader.planmeter`. Enable CloudKit for both `com.neilgoldader.planmeter`
   and `com.neilgoldader.planmeter.mobile`, associating that same container with each App ID.
2. Enable the same CloudKit container for `com.neilgoldader.planmeter.mobile.watchkitapp`
   and `com.neilgoldader.planmeter.mobile.watchkitapp.widget`. Refresh the phone, watch app,
   and watch widget provisioning profiles in Xcode; all three require CloudKit.
3. Generate a Mac provisioning profile authorizing the container for the signing identity.
   For a distributed Mac build use a **Developer ID** profile with the **Production** environment.
   Pass its absolute path as `ICLOUD_PROVISIONING_PROFILE` alongside `SIGNING_IDENTITY` to
   `make app` or `scripts/release-macos.sh`. The bundler validates and embeds the profile, then
   merges the CloudKit entitlements with the existing desktop-widget entitlements before signing.
   The release script requires this profile and selects Production. For local development, pass
   `ICLOUD_ENVIRONMENT=Development` to `make app`. Do not commit profiles. Development builds on both devices must use Development; TestFlight
   and distributed Mac builds must both use Production.
4. In the container’s Development schema, create record type **UsageSnapshot** with field
   **payload** of type **Asset**. Make the system **recordName** field queryable (the client lists
   all snapshots). Publish a development snapshot and verify fetching it from an iPhone signed
   into the same iCloud account. Deploy the schema and indexes to Production before TestFlight.
5. Verify a production-signed Mac upload and TestFlight phone download with Tailscale off, then
   check range switching, multiple-Mac selection, airplane-mode errors, deletion, iCloud sign-out,
   and Watch refresh. CI checks compilation and report serialization; it cannot verify private
   iCloud access or production provisioning.

See Apple’s [iCloud configuration](https://developer.apple.com/documentation/xcode/configuring-icloud-services)
and [schema deployment](https://developer.apple.com/documentation/cloudkit/deploying-an-icloud-container-s-schema)
guides for the Apple account setup.

## iOS companion over Tailscale

`ios/PlanMeterMobile` is a SwiftUI iPhone/iPad app that shows the same dashboard by talking to the
Mac over your tailnet. It uses QR pairing with a single-use token, proof-of-possession on every
request, a replay cache, and Tailscale as the network layer.

**Mac side** (PlanMeter → Remote, the cloud button in the toolbar): turn on remote access, create a pairing code,
scan it from the phone. The Mac listens only on its Tailscale address (plus loopback for
same-machine clients such as the simulator) and refuses connections from any other source address.
Paired devices are listed with last-seen time and can be revoked.

**Security model**, layered on top of Tailscale's WireGuard tunnel:

- Identity keys live in the Secure Enclave on both ends: a P-256 key-agreement key on the Mac, a
  P-256 signing key on each phone. Only wrapped blobs touch disk.
- The QR code carries the Mac's public key, so the phone pins it; the pairing request carries the
  phone's public key encrypted to that pin, so the Mac pins the phone. Tokens are 256-bit,
  single use, expire in 5 minutes, and are compared in constant time. Five bad attempts cancel
  the code.
- Every request uses a fresh ephemeral ECDH key against the Mac's static key, HKDF-derived request
  and response keys, ChaCha20-Poly1305 with the request header as additional data, and an ECDSA
  signature over method, path, device id, timestamp, nonce, ephemeral key, and ciphertext hash.
  Timestamps must be within two minutes; nonces are remembered for the window. A captured request
  cannot be replayed or decrypted later.
- Responses are encrypted under the per-request response key, so only the requester can read them
  and only the Mac could have produced them.
- Optional Face ID / passcode lock on the phone; server records only public keys.

### Web client (no install)

The Mac also serves a mobile-first web version of the same dashboard from `Sources/PlanMeter/Web`
(plain HTML/CSS/JS, no dependencies, strict Content Security Policy). Browsers only expose WebCrypto
on secure origins, so turn on **Tailscale HTTPS** in the Remote sheet: PlanMeter runs
`tailscale serve --bg --https=443 http://127.0.0.1:<port>`, and the page is published at
`https://<machine>.<tailnet>.ts.net/`, tailnet-only, with a certificate Tailscale issues. Pick
**Web** above the QR code and scan it with the phone's camera; the pairing data rides in the URL
fragment, so it never reaches server logs. To install it on iPhone, open that HTTPS page in Safari,
tap Share → **Add to Home Screen**, leave **Open as Web App** enabled, and tap **Add**.

If the Home Screen app is already open and unpaired, create a web pairing code on the Mac and enter
the eight digits shown below the QR into the app, or use the in-app scanner. The scanner decodes
camera frames locally; it also accepts a photo or pasted pairing link. The short code is random,
expires in five minutes, is cancelled after five incorrect attempts, and is accepted only over the
tailnet. It releases the same single-use invite over Tailscale HTTPS; the signed, encrypted pairing
exchange is unchanged.

The browser uses the same protocol as the iOS app with AES-256-GCM instead of ChaCha20-Poly1305
(WebCrypto has no ChaCha), and keeps a non-extractable ECDSA key in IndexedDB. Each browser pairs
separately, and adding the page to the Home Screen creates a new storage container, so pair again
from there if you want it as a standalone app. The web version trusts the tailnet for code delivery
in a way the native app does not, which is why Tailscale Serve's TLS matters.

### iPhone and iPad widgets

Add **PlanMeter → AI Spend** from the Home Screen widget gallery. Small widgets show today's
API-equivalent spend; medium widgets add Personal/Work totals for the phone's selected range;
large widgets add top accounts and the first active Codex limit. **AI Usage** offers circular,
rectangular, and inline Lock Screen widgets. Tap a widget to open PlanMeter.

Widgets use the last summary fetched by the iPhone, including when no Watch is paired. Open the
phone app to refresh; widgets do not independently connect to your Mac or iCloud. After 15 minutes
or midnight they show a refresh prompt. Switching connections, removing a pairing, or losing the
selected iCloud snapshot clears the shared summary. Only aggregate usage is shared with the widget
extension; pairing credentials stay in the phone app.

### Apple Watch

`ios/PlanMeterMobile/PlanMeterWatch` is an independent watchOS app embedded in the iPhone app.
The app and its WidgetKit complications fetch the Mac's private iCloud snapshots directly using
the same Apple Account. If multiple Macs publish, select one in the watch app's information page;
an iPhone-selected iCloud Mac is also relayed to the watch. Totals are never combined across Macs.
Network failures retain the last snapshot; missing/deleted snapshots and iCloud sign-out clear it.
The phone relay remains a fallback for direct Mac connections. The watch holds no pairing keys.

Choose plans and a daily target in **iPhone → PlanMeter → Settings → Watch complications**.
These settings sync to the watch when the devices can communicate and persist during independent
iCloud refreshes. The rectangular complication emphasizes today's selected-plan spend, with a
plan breakdown or progress toward the daily target. The circular complication shows a readable
currency amount and an optional target gauge. Settings apply to complications using the default
**Use iPhone watch settings** option. iPhone widgets retain their own Edit Widget settings.

The watch app shows today, 30-day totals after an iCloud fetch, plan limits, accounts, and sync
status. All targets use `group.com.neilgoldader.planmeter` for their local widget caches. Apple
controls background and timeline refresh timing; a 15-minute refresh request is not a guarantee.
Stale complications prompt a refresh, and watchOS privacy settings remain respected.

**Installing on your phone**: internal testers can install PlanMeter through TestFlight after
accepting their invitation. The Personal Testing group automatically receives uploaded builds;
each TestFlight build expires after 90 days. Manage builds and testers in
[App Store Connect](https://appstoreconnect.apple.com/apps/6816224535/testflight).

For a direct device install, open `ios/PlanMeterMobile/PlanMeterMobile.xcodeproj` in Xcode and run
on the device. Signing defaults to Charles Goldader (`R668T822R7`); contributors should select
their own team under Signing & Capabilities. The phone needs the Tailscale app
connected to the same tailnet. Simulator builds work without a team. For a signed device build you
may need to replace the `com.neilgoldader.planmeter` bundle-ID and App Group prefixes with identifiers
owned by your Apple Developer team; keep the App Group value consistent across the watch targets and
`PlanMeterWatchShared.WatchPayload`.

**Simulator testing**: macOS cannot connect to its own Tailscale address, so the Mac also binds
loopback. `PlanMeter --pairing-link` prints a tailnet pairing URL and a loopback variant with the
same token; a debug build of the iOS app accepts `--pair-url <url>` at launch so
`xcrun simctl launch booted com.neilgoldader.planmeter.mobile --pair-url "<loopback url>"` pairs
without the system's "Open in PlanMeter?" prompt. If codesign complains about "detritus", run
`xattr -cr .` to strip extended attributes from source files.

## Linux

`planmeterd` is the Linux host: the same Swift core as the Mac app, without a UI. It scans
transcripts every 30 seconds, serves a control API on a Unix socket for desktop apps, and, when
remote access is on, the same end-to-end encrypted API the iPhone, Android, and web clients use
over Tailscale. It also runs on headless dev boxes and servers, so a phone can see usage from
agents running there.

```sh
swift build -c release   # planmeterd, planmeter-cli, planmeter-mcp
install -Dm755 .build/release/planmeterd ~/.local/bin/planmeterd
install -Dm644 packaging/linux/planmeterd.service ~/.config/systemd/user/planmeterd.service
systemctl --user enable --now planmeterd
```

Building needs the Swift 6 toolchain and `libsqlite3-dev`. Settings live in
`~/.config/planmeter`, state (caches, the server key, paired devices) in
`~/.local/state/planmeter`. See [packaging/linux](packaging/linux/README.md) for remote access,
files, and flags.

The desktop app in [`linux/`](linux/README.md) is written in Rust with GTK 4 and libadwaita. It
shows the dashboard, accounts, plan limits, spend limits with desktop notifications, and the
Remote page for pairing phones. It reads everything from `planmeterd`. Build it with `cargo build
--release` in `linux/` (needs `libgtk-4-dev` and `libadwaita-1-dev`).

On Linux:

- Codex account-wide readings use the Codex CLI from `PATH` or common install locations.
  Dated cloud turns need libcurl WebSocket support, which Ubuntu's libcurl lacks, so that
  reading is shown as unavailable there.
- iCloud sync is Apple-only. Remote access uses Tailscale; the web client over HTTPS also needs
  `sudo tailscale set --operator=$USER` so the daemon can run `tailscale serve`.
- There is no tray icon or desktop widget yet.

## Android companion over Tailscale

[`android/`](android/README.md) is a native Kotlin and Jetpack Compose app with the iPhone app's
Tailscale mode: QR or link pairing, the dashboard with ranges, group and account totals, a
per-account chart, models, plan limits, and accounts, plus a home-screen widget and an optional
biometric lock. It uses the same protocol and security model as the iPhone. The device key is a
P-256 key in the Android Keystore (StrongBox when available), and requests go only to Tailscale
addresses. It pairs with the Mac app or `planmeterd`. There is no iCloud mode.

Build the APKs in Docker with `android/scripts/docker-gradle.sh`; no local JDK or Android SDK is
needed. There is no Play Store listing; sideload the APK (see the Android README).

## Build and development

```sh
make test         # unit tests for the parsers, pricing, aggregation, and the secure channel
make app          # release build wrapped in dist/PlanMeter.app (ad-hoc signed)
make signed-app SIGNING_IDENTITY='Developer ID Application: Name (TEAMID)'
ICLOUD_PROVISIONING_PROFILE='/path/to/PlanMeter.provisionprofile' make release-macos SIGNING_IDENTITY='Developer ID Application: Name (TEAMID)'
make run          # build and open
make install      # copy to /Applications (quits a running copy first)
make install-mcp  # register the bundled MCP server with Claude Code, Codex, OpenCode
make linux-test   # the portable Swift targets and planmeterd on Linux, in Docker
make linux-smoke  # run planmeterd in Docker and exercise its control and remote APIs
linux/docker/dev.sh cargo test        # the Linux desktop app, in Docker
android/scripts/docker-gradle.sh      # Android tests, lint, and APK, in Docker
```

The remote protocol is specified in [protocol/README.md](protocol/README.md). Its golden fixtures
in `protocol/fixtures/` are generated by the Swift tests and checked by the Kotlin and Rust
suites, so every implementation stays byte-compatible.

Release ZIPs keep AppleDouble metadata outside the signed app and must pass signature,
notarization, and Gatekeeper checks after both `ditto` and `unzip` extraction.

Handy flags on the app binary: `--snapshot out.png [--size WxH]` renders the main window and
exits; `--snapshot-menu out.png` renders the menu bar popover. `planmeter-cli --days N [--json]`
prints the same numbers in the terminal.

CI runs the Swift test suite, produces the macOS app bundle, and compiles the iOS/watchOS project for
the simulator. Separate jobs build and test the Swift targets on Linux, the Linux desktop app on
Ubuntu 24.04 (its GTK and libadwaita floor), and the Android app. Tests can read locally installed provider data only when explicitly exercised; the
unit suite does not require provider credentials or T3 Code.

## Layout

- `Sources/PlanMeterCore` – account discovery, transcript parsers, pricing, scan cache, aggregation.
- `Sources/PlanMeter` – SwiftUI app: summary cards, Swift Charts timeline, model breakdown table,
  plan limits, sources panel, account grouping sheet, menu bar popover.
- `Sources/PlanMeterRemote` – platform-neutral wire models, pairing, Secure Enclave key wrappers,
  and the encrypted request/response channel shared by the Mac server and the iOS app.
- `Sources/PlanMeter/Remote` – the Mac's tailnet-bound HTTP server, pairing state, and Remote sheet.
- `ios/PlanMeterMobile` – the iOS companion, watchOS app, and watch complication (one Xcode
  project referencing this package). `Sources/PlanMeterWatchShared` – the phone-to-watch payload.
- `Sources/PlanMeterMCP` – stdio MCP server. `Sources/PlanMeterCLI` – terminal report.
- `Sources/PlanMeterHost` – the host side shared by the Mac app and `planmeterd`: report building,
  pairing and RPC handling, the portable HTTP listener, the control API, and the daemon's engine.
- `Sources/planmeterd` – the headless Linux host. `packaging/linux` – its systemd user unit.
- `linux/` – the GTK 4 / libadwaita desktop app (Rust). `android/` – the Android companion (Kotlin).
- `protocol/` – the remote protocol specification and golden fixtures shared by every client.
- `docs/cross-platform.md` – the cross-platform design.
- `Tests/PlanMeterCoreTests` – parser and pricing fixtures.
- `scripts/bundle.sh` – wraps the three binaries in an `.app`; `scripts/install-mcp.sh` registers
  the MCP server with each agent; `scripts/release-macos.sh` signs, notarizes, and packages an
  Apple Silicon GitHub Release artifact.

## Privacy and security

PlanMeter reads local transcript and identity files to attribute usage. For Cursor it also sends the
saved Cursor login to cursor.com to read that login's own usage log and billing cycle. It stores its scan cache,
pricing cache, group choices, and remote-pairing state under the current user's Application Support
directory (on Linux, `~/.local/state/planmeter` and `~/.config/planmeter`). Do not publish those local files or pairing links. Remote access is opt-in and restricted
to Tailscale or loopback peers. Optional iCloud sync uploads aggregate snapshots to your private
CloudKit database; see the separate data scope and deletion controls above.

Please report suspected vulnerabilities through GitHub's private vulnerability reporting. If it is
not available, open an issue requesting a private contact channel without including vulnerability
details.

## License

PlanMeter is available under the MIT License; see [LICENSE](LICENSE). The vendored jsQR copy is
licensed under Apache License 2.0; see
[Sources/PlanMeter/Web/jsqr.LICENSE](Sources/PlanMeter/Web/jsqr.LICENSE).

### Automatic companion sync

With iCloud sync enabled in the Mac app, PlanMeter scans and uploads every 30 seconds while the Mac is awake. The iPhone refreshes every 30 seconds while open, subscribes to silent iCloud change notifications, and schedules background refresh as a fallback. Each successful fetch updates the shared widget cache and relays the latest summary to Apple Watch; a reachable watch app also receives it immediately.

Open the iPhone app once after installing to register background notifications and enable **Use iCloud**. Keep Background App Refresh enabled in iOS Settings. Apple controls background notification delivery, scheduled refresh, Watch Connectivity, and widget refresh budgets; the requested 15-minute fallback is not a guaranteed interval. Low Power Mode, force-quitting, network conditions, and a sleeping Mac can delay updates. Face ID/passcode protection pauses background fetching until you open and unlock the app. Connection settings show push registration and subscription status.
