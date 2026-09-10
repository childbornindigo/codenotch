# CodeNotch Dynamic SubStation Frontend Receipt — 2026-09-10

## Commits
- CodeNotch local commit: `3681200` (`substation-fork`)
- CodeNotch MacBook checkout commit: `efce4bb` (same patch content applied on MacBook; commit hash differs because it was applied by patch over SSH)
- RH status server commit: `447006f9` (`/Users/indigochild/.hermes/workspace`, branch `feat/lane-history-ledger`)

## Architecture Summary
- `RHStatusEndpoint` decodes sanitized pool metadata: `provider`, `displayLabel`, `label`, `name`, status, benched state, and normalized usage.
- `SubStationPoolProvider` now creates one ring for every pool entry exposed by the endpoint.
- No pool IDs, account counts, or one-off display names are hardcoded in CodeNotch.
- Display label order is `displayLabel`, `label`, `name`, then pool ID fallback.
- Anthropic, OpenAI, and unknown future provider types are represented with distinct glyph handling.
- `UsageStore` now reconciles provider inventory on refresh via an async provider inventory closure, so additions/removals/type/label/status changes can update without relaunch.
- `SubStationFrontendInventory` suppresses duplicate local Claude/Codex credential rings when equivalent SubStation pool capacity exists, while preserving Cursor, GLM, Antigravity, web providers, and the Right Hand fleet aggregate.

## Mini Status Endpoint
- Changed file: `/Users/indigochild/.hermes/workspace/scripts/rh-status-server.py`
- Payload now includes all active and benched SubStation pool entries, not only Anthropic entries.
- Payload exposes only safe metadata: `id`, `provider`, `label`, `displayLabel`.
- Non-Anthropic entries remain represented with `usageSupported=false` when the mini has no meter for them.
- Anthropic entries fall back to persisted SubStation `pool-state.json` usage when the live usage endpoint is rate-limited.
- Local endpoint proof had no secret-shaped keys (`token`, `fingerprint`, `email`, `path`) in the response tree.

## Sanitized Runtime Inventory
Captured from the MacBook with Swift/URLSession against `https://rh-status.childbornindigo.com/status.json` using the same endpoint path CodeNotch uses:

| Pool ID | Provider | Label | Status | Windows |
| --- | --- | --- | --- | --- |
| `acct2-dsskerritt11` | `anthropic` | `acct2-dsskerritt11` | `ok` | `session=39`, `weekly_all=99` |
| `chatgpt-pro-2` | `openai` | `chatgpt-pro-2` | `unsupported` | none, `usageSupported=false` |
| `acct3-claude-oauth-0e6c421f` | `anthropic` | `Claude (new account)` | `ok` | `session=0`, `weekly_all=0` |
| `acct-cc-oauth` | `anthropic` | `acct-cc-oauth` | `rateLimited`, benched | none |
| `acct-main-oauth` | `anthropic` | `acct-main-oauth` | `rateLimited`, benched | none |

## Tests And Build
- Mini local:
  - `xcodegen generate`: passed.
  - `swiftc -parse` over changed Swift/test files: passed.
  - `swiftc -typecheck` over app model/provider/session/design slices: passed with pre-existing warnings.
  - `make test` / `make build-local`: blocked on the mini because full Xcode is absent.
- MacBook:
  - Full Xcode path: `/Applications/Xcode-26.6.0.app/Contents/Developer`.
  - `xcodegen` was not installed; the generated `Codenotch.xcodeproj` from the mini was copied over after local generation.
  - Focused test command with ad-hoc signing: passed.
  - `SubStationPoolProviderTests`: 8 tests, 0 failures.
  - Full Debug build with ad-hoc signing: passed.

## MacBook Install / Runtime
- Target: `deemarcel@darriuss-macbook-air.local`
- SSH key used: `~/.ssh/id_ed25519_darriuss_macbook`
- MacBook checkout: `~/codenotch-src`, branch `substation-fork`, ahead of origin by 2 local patch-applied commits.
- Build product launched:
  `/Users/deemarcel/Library/Developer/Xcode/DerivedData/Codenotch-bannsadnqfrlqteqgcxoilivlohz/Build/Products/Debug/Codenotch.app`
- Previous `Codenotch` process was terminated before launch.
- Running process proof:
  `14494 /Users/deemarcel/Library/Developer/Xcode/DerivedData/Codenotch-bannsadnqfrlqteqgcxoilivlohz/Build/Products/Debug/Codenotch.app/Contents/MacOS/Codenotch`
- Build identity:
  - Bundle ID: `com.vinz.codenotch`
  - Bundle version: `5`
  - Signature: ad-hoc

## Screenshot / Visual Proof
- Screenshot path: none.
- Blocker: macOS refused display capture from the SSH session.
  - `screencapture -x`: `could not create image from display`
  - `screencapture -D 1`: `could not create image from display`
  - `launchctl asuser`: `Could not switch to audit session ... Operation not permitted`
  - `launchctl bsexec ... screencapture`: `could not create image from display`
- Because the running MacBook app could not be visually captured from SSH, visual verification of the visible notch ring remains the only incomplete acceptance item.

## Secret-Leak Scan
- Changed CodeNotch files and `rh-status-server.py` were scanned for Anthropic credential markers, token JSON fields, fingerprints, and refresh-token strings.
- No secret material was found in changed files.

## Decisions / Remaining Gate
- Need one local visual check on the MacBook console, or grant a capture path that can access the active GUI session, to confirm the visible notch shows `Claude (new account)` and the dynamic pool-derived ring set.
