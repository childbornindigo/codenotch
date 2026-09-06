# SubStation provider fork — design scope

Goal: Codenotch becomes a glanceable frontend for the fleet — the two
Anthropic pool accounts' quota, and whether each tmux Right-Hand lane is
working, waiting, or stuck. No code in this pass; this is the shape the fork
takes and exactly which files change.

Codenotch already has two independent primitives that map cleanly onto the
two asks, so this is mostly new implementations of existing protocols, not
new UI:

- **`UsageProvider`** → a ring with a percentage. This is the natural fit for
  "the two pool bars' usage."
- **`AgentActivityMonitor`** → the thin arc *inside* a ring (working/waiting/
  idle), fed by `AgentSession` values, aggregated by `ActivitySummary`. This
  is the natural fit for "the rh tmux lane states" — it already knows how to
  reduce several concurrent things to one glance (see `ClaudeSessionMonitor`,
  which does exactly this across multiple Claude Code sessions).

Both are wired together in one place: `Sources/App/AppDelegate.swift`
(`providers:` array around line 71, `monitors` dict around line 188).

## (a) The two Anthropic pool bars — `SubStationPoolProvider`

**New file:** `Sources/Providers/SubStationPoolProvider.swift`

Modeled directly on `ClaudeOAuthProvider` (`Sources/Providers/ClaudeOAuthProvider.swift`),
which already does "read an Anthropic OAuth bearer token, hit
`GET https://api.anthropic.com/api/oauth/usage`, decode the same
`UsageResponse`/`limitWindows()` shape." The only thing that changes is where
the bearer token comes from.

- **Source of tokens:** `~/.substation/token-pool.json`. Confirmed shape (this
  file also carries live secrets for other providers — e.g. an OpenAI
  refresh token — so the fork must filter to `provider == "anthropic"` and
  never log or archive the raw token field):
  ```json
  {"tokens": [
    {"id": "acct2-dsskerritt11", "provider": "anthropic", "dead": false,
     "errorCount": 0, "expiresAt": 1815321115898, "tokenType": "setup-token-long-lived"},
    {"id": "acct-main-oauth", "provider": "anthropic", "dead": false,
     "errorCount": 0, "updated_at": 1784411697}
  ]}
  ```
  One `SubStationPoolProvider` instance per `anthropic` entry — same pattern
  `ClaudeOAuthProvider` uses for multiple `ClaudeProfile`s (one instance per
  profile, each with its own `id`/`displayName`/ring). `id` becomes
  `"substation-\(entry.id)"` so it can never collide with the keychain-backed
  `"claude"` provider if both are ever shown at once.

- **Live fetch:** identical request Claude's own provider makes — same
  endpoint, same `anthropic-beta: oauth-2025-04-20` header, same
  `UsageResponse` decode, same `.official` fidelity (the numbers are still
  Anthropic's, just reached with a different token). This can share
  `UsageResponse` and its `limitWindows()` verbatim rather than duplicating
  it — only `currentToken()`'s source changes.

- **Health fallback:** `~/.substation/pool-state.json` carries no usage
  percentage — only rotation health bookkeeping (`dead`, `cooldownUntil`,
  `errorCount`, `lastSuccess`, `requestCount`). It's not a usage source, it's
  what backs the status message when the live fetch itself can't run:
  - `dead: true` → surface as `.unsupported("Marked dead in the pool")`
    rather than retrying a token SubStation has already given up on.
  - `cooldownUntil` in the future → `.rateLimited(retryAfter:)`, same as a
    live 429 — reuse `ClaudeOAuthProvider`'s existing backoff math instead of
    inventing a second one.
  - Otherwise, fetch live and let the real endpoint answer.

  This mirrors `GLMProvider`'s "no keychain, re-read on every fetch" shape
  more than `ClaudeOAuthProvider`'s keychain-caching shape, since the token
  pool is an ordinary file, not a keychain item — no `Always Allow` prompt to
  manage, no `forgetCachedCredential()` beyond dropping the in-memory copy.

- **Glyph:** reuses `ProviderGlyph.claude` (same vendor, same mark) — adding
  a new case isn't warranted for what is still an Anthropic account.

- **Wiring:** `AppDelegate.swift` line ~71-73, alongside the
  `claudeProfiles.map { ClaudeOAuthProvider(...) }` line:
  ```swift
  + SubStationPoolProvider.loadAll()  // one per anthropic entry in token-pool.json
  ```

## (b) The rh tmux lane states — `RightHandLaneMonitor`

**New file:** `Sources/Sessions/RightHandLaneMonitor.swift`

Modeled on `AgentActivityMonitor` (protocol at
`Sources/Sessions/AgentActivityMonitor.swift`) — same shape
`ClaudeSessionMonitor`/`CursorActivityMonitor`/`CodexActivityMonitor` already
implement: publish `[AgentSession]`, and `ActivitySummary` reduces however
many there are down to one working/waiting/idle arc.

- **Source:** `~/.hermes/workspace/memory/rh-watch-state.json` — confirmed
  shape is a dict keyed by lane name (`mypeptide`, `lux`, `collective`,
  `flex`, `brain`, ...), each with at least `state` (`"WORKING"` /
  `"WAITING"` seen so far — treat unrecognized values conservatively as
  `.idle` rather than crash-worthy), `stall_label` / `busy_label` (what it's
  doing), and `last_progress` / `busy_since` (epoch seconds, → `since`).

- **Mapping to `AgentSession`:**
  | rh-watch-state field | `AgentSession` field |
  |---|---|
  | lane key (`"flex"`) | `id`, and title-cased for `name` |
  | `busy_label` when state is `WORKING`, else `stall_label` | `detail` |
  | `"WORKING"` → `.busy`; `"WAITING"` → `.waiting`; anything else → `.idle` | `state` |
  | `stall_label` when `.waiting` | `waitingFor` |
  | `busy_since` (if working) else `last_progress`, as a `Date` | `since` |

- **One ring, not five.** These lanes aren't independent providers with their
  own quota — they're one fleet. So this monitor is registered under a single
  synthetic provider id (e.g. `"rh-fleet"`), the same way `ClaudeSessionMonitor`
  contributes several concurrent Claude Code sessions to one profile's ring.
  `ActivitySummary`'s existing reduction (any lane waiting → whole ring shows
  waiting/amber; else any lane busy → working; else idle) is exactly the
  "one thing worth knowing at a glance" this file's docstring already
  promises, with zero changes needed to `ActivitySummary.swift` or
  `ProviderRing.swift`.

  That ring needs *something* to draw as its base glyph/percentage even
  though it has no quota of its own — simplest option, and the one that
  needs no new `Fidelity` case: a `UsageProvider` that always returns an
  empty `windows: []` (so `hasReading` is `false`, ring shows a dash, and the
  activity arc is the only thing that ever lights up). A `ProviderGlyph` case
  for the fleet mark (e.g. `.third`, already generic, or a new
  `.rightHand` case) covers the ring's icon.

- **Polling:** the source file is written by an existing watcher process, not
  by this app, so this monitor just needs to re-read it on an interval (or a
  `DispatchSource` file-watch — `ClaudeSessionMonitor` likely already shows
  which of the two this codebase prefers; match it) rather than compute
  anything itself.

- **Wiring:** `AppDelegate.swift` line ~188, alongside the existing
  `monitors` dict literal:
  ```swift
  monitors["rh-fleet"] = RightHandLaneMonitor(
      path: "~/.hermes/workspace/memory/rh-watch-state.json"
  )
  ```

## Files to add/modify, summarized

| File | Change |
|---|---|
| `Sources/Providers/SubStationPoolProvider.swift` | **new** — pool-token Anthropic usage provider |
| `Sources/Providers/ProviderGlyph.swift` | maybe — add `.rightHand` case if `.third` isn't distinctive enough |
| `Sources/Sessions/RightHandLaneMonitor.swift` | **new** — tmux lane → `AgentSession` monitor |
| `Sources/App/AppDelegate.swift` | wire both into the existing `providers:`/`monitors` construction |

Nothing in `Sources/Model/`, `Sources/Features/ProviderRing.swift`, or
`Sources/Notch/NotchViewModel.swift` needs to change — both additions are
new implementations of protocols those files already consume generically.

## Layer 2 — built

Both providers landed on `substation-fork`, on this machine (the Mac mini),
reading the local JSON files directly rather than over the network — see the
one remaining integration piece below.

- `Sources/Providers/SubStationPoolProvider.swift` — one instance per
  `anthropic` entry in `~/.substation/token-pool.json` (`loadAll()`), same
  live-fetch/backoff shape as `ClaudeOAuthProvider`. `dead: true` in
  `~/.substation/pool-state.json` degrades to `.unsupported` (via
  `UsageProviderError.nothingMetered`, the existing case that already maps
  there — no new `UsageProviderError` case was needed); a live
  `cooldownUntil` degrades to `.rateLimited`. Token is read fresh from disk on
  every fetch, never cached in memory or logged.
- `Sources/Sessions/RightHandLaneMonitor.swift` — polls
  `~/.hermes/workspace/memory/rh-watch-state.json` (5s interval, matching
  `CodexActivityMonitor`/`AntigravityActivityMonitor`'s polling shape rather
  than `ClaudeSessionMonitor`'s `DispatchSource` watch — this file is
  rewritten wholesale by an external process on its own cadence, not appended
  to the instant state changes the way Claude Code's session files are, so a
  directory watch buys nothing extra here). Maps every lane key to one
  `AgentSession` per the table above; unrecognized `state` values fall back to
  `.idle`. Also carries `RightHandFleetProvider`, the always-empty-`windows`
  base provider the `"rh-fleet"` ring needs to exist — kept in the same file
  since the two are only ever wired together. Reused `ProviderGlyph.third`
  for the ring's mark rather than adding a `.rightHand` case, since drawing a
  new traced outline was out of scope for this pass and `.third` is already
  generic.
- `Sources/App/AppDelegate.swift` — wired both in: `SubStationPoolProvider.loadAll()`
  and `RightHandFleetProvider()` added to the `providers:` array (~line 71),
  `"rh-fleet": RightHandLaneMonitor()` added to the `monitors` dict (~line 188).

**Verification:** built and typechecked on the mini against the real SDK
(`swiftc -typecheck`) with the project's non-SPM files included directly,
since this machine has Command Line Tools only, not full Xcode.app, and the
project depends on Sparkle via SPM which CLT cannot resolve. Zero errors or
warnings trace to the new files or the `AppDelegate` edits; the only errors
seen are pre-existing scope gaps introduced by excluding the
Sparkle-dependent files from that ad-hoc compile, not real code faults. A
real `xcodebuild build`/run — and eyeballing the two new rings — is a
MacBook-only step, same caveat as Layer 1.

**One remaining integration piece (not solved in this pass, by design):** the
JSON these two providers read lives on the mini; the notch app itself runs on
Dee's MacBook. So as shipped here, both providers only work when built and
run *on the mini*. Getting them onto the MacBook's notch needs a tiny
read-only status endpoint on the mini (serving the same JSON, or a reduced
view of it) that the MacBook app reads over the existing Cloudflare tunnel,
plus swapping these providers' local-file reads for HTTP reads when running
on the MacBook. That endpoint was intentionally not stood up in this pass.
