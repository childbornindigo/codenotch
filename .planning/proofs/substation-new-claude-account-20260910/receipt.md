# SubStation New Claude Account Receipt — 2026-09-10

## Secret Handling
- Staging file: `/Users/indigochild/.hermes/secrets/substation-new-claude-oauth-20260910.token`
- Final staging disposition: removed after successful SubStation import and live validation.
- Pool backup: `/Users/indigochild/.hermes/secrets/substation-pool-backups/token-pool.pre-new-claude-oauth.20260910T174921.json`
- Backup mode: `0600`
- Pool path: `/Users/indigochild/.substation/token-pool.json`
- Pool mode after write: `0600`
- Credential SHA-256 prefix: `0e6c421f017a`
- Secrets printed/committed: no.

## SubStation Import
- New account ID: `acct3-claude-oauth-0e6c421f`
- Display label: `Claude (new account)`
- Provider: `anthropic`
- Token type: `oauth`
- Duplicate check: no existing pool entry matched the staged credential hash.
- Prior active token rows: 2 total (`anthropic`, `openai`)
- Current active token rows: 3 total (`anthropic` x2, `openai` x1)

## Live Validation
- Direct Anthropic validation:
  - `claude-haiku-4-5-20251001`: HTTP 200, real generation returned.
  - Usage headers: 5h utilization `0.0`, 7d utilization `0.0`, status `allowed`.
  - `claude-sonnet-4-5-20250929`: HTTP 429 for this credential, so Sonnet is capped while Haiku is live.
- SubStation restart:
  - Hot reload did not pick up the new row after debounce.
  - Verified exactly one owner of `127.0.0.1:8403`, then restarted `com.indigochild.substation` once.
  - Post-restart process: one launchd-owned `node .../dist/index.js`.
- SubStation pool health after restart:
  - `/health`: `status=ok`
  - `/pool`: total `3`, available `2`, anthropic `2`, openai `1`
- Account-specific generation through SubStation:
  - `fable-5:acct3-claude-oauth-0e6c421f`: HTTP 200, `OK`, served model header `claude-sonnet-4-6`
  - `sonnet-4-6:acct3-claude-oauth-0e6c421f`: HTTP 200, `OK`, served model header `claude-sonnet-4-6`
  - Both requests used `X-SubStation-Token: acct3-claude-oauth-0e6c421f` and `X-SubStation-No-Failover: 1`.
- Persisted usage state for the new account:
  - `fiveHourPct`: `0`
  - `fiveHourReset`: `2026-09-11T02:40:00.000Z`
  - `sevenDayPct`: `0`
  - `sevenDayReset`: `2026-09-12T15:00:00.000Z`
  - `status`: `allowed`

## CodeNotch Changes
- Changed files:
  - `Sources/Providers/RHStatusEndpoint.swift`
  - `Sources/Providers/SubStationPoolProvider.swift`
  - `Tests/SubStationPoolProviderTests.swift`
- Behavior:
  - `RHStatusEndpoint.PoolEntry` now decodes optional `provider`.
  - `SubStationPoolProvider` filters out non-Anthropic pool entries when provider metadata is present.
  - Legacy status payloads with no provider field still work.
  - New account label maps to `Claude (new account)`.
  - Focused tests cover the new label, hidden `acct-cc-oauth`, OpenAI filtering, and legacy nil-provider fallback.

## Status Endpoint / Widget Runtime
- Local mini status server (`http://127.0.0.1:8791/status.json`) includes the new account:
  - `acct3-claude-oauth-0e6c421f`, `status=ok`, usage windows `session=0`, `weekly_all=0`.
- Remote tunnel check:
  - No `~/.rh-status-token` exists on this Mac mini.
  - The protected mini mirror token at `~/.hermes/workspace/.rh-status-token-mini` received HTTP 403 from `https://rh-status.childbornindigo.com/status.json`.
- Real widget install/runtime proof:
  - Blocked on this host because it is `Indigo’s Mac mini`; `INSTALL-MACBOOK.md` says the visible target is Dee's MacBook.
  - Full Xcode is absent on the mini, so `xcodebuild`, `make test`, `make build`, and `make build-local` fail before compilation.
  - No running MacBook widget screenshot/provider inventory was possible from this machine.

## Verification
- Focused CodeNotch test command attempted by delegate:
  - Blocked before build/test execution by missing `/Applications/Xcode.app/Contents/Developer`.
- Full CodeNotch gate attempted by delegate:
  - `make test`: blocked by missing full Xcode.
  - `make build-local`: blocked by missing full Xcode.
- Environment:
  - `xcode-select -p`: `/Library/Developer/CommandLineTools`
  - `/Applications/Xcode.app`: missing.

## Secret-Leak Scan
- Candidate committed files were scanned for Anthropic credential markers and the full token hash pattern.
- No credential material was found in CodeNotch source/tests/proof.

## Decisions / Human Action Needed
- To finish acceptance on the real target, run/install the committed CodeNotch build on Dee's MacBook with a valid `~/.rh-status-token`, then verify the running widget shows `Claude (new account)` with the actual SubStation usage windows.
- If the remote status tunnel should work from this mini, refresh the bearer token used by `~/.hermes/workspace/.rh-status-token-mini` or the Cloudflare worker/server-side auth expectation; the current mirror received HTTP 403 remotely even though the local server accepted it.
