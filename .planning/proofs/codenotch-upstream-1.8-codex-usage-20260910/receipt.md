# CodeNotch upstream 1.8 + Codex usage receipt

Date: 2026-09-10

Snapshot:
- `/Users/indigochild/codenotch-src/.planning/snapshots/codenotch-upstream-1.8-20260910/substation-fork-premerge-0720b16.bundle`
- tag: `snapshot/codenotch-upstream-1.8-premerge-20260910`

Final commits:
- CodeNotch: `6ec1137` before receipt SHA amend; final amended commit recorded in the session receipt.
- Hermes status shim: `ac625583` in `/Users/indigochild/.hermes/workspace`

Rows changed:
- CodeNotch staged merge: 244 files, 66,083 insertions, 1,991 deletions
- RH status shim: 1 file, 118 insertions, 8 deletions

What changed:
- Merged upstream `origin/main` / `8406a27` into `substation-fork`.
- Preserved dynamic SubStation inventory, Right Hand aggregate lane, benched account semantics, tunnel token handling, retry/backoff, no local credential fallback, and no duplicate local Claude/Codex rings.
- Restored dynamic provider reconciliation inside upstream 1.8 `UsageStore`.
- Rebased launch onto upstream `NotchFleet`/settings/runtime while fetching the initial SubStation pool before first real provider layout.
- Updated SubStation OpenAI/Codex decoding for upstream Codex usage vocabulary and removed the stale `CodexBridge` dependency.
- Added safe `Codex` fallback display label for OpenAI pool entries instead of raw `chatgpt-pro-2`.
- Extended the mini-side RH status shim to fetch Codex WHAM usage with SubStation-held OpenAI credentials and expose only safe normalized window fields.

Verification:
- Local status shim py_compile: passed.
- Local status shim after launchd restart: HTTP 200, `chatgpt-pro-2` -> `displayLabel: Codex`, `status: ok`, `usageSupported: true`, one sanitized usage window.
- MacBook public endpoint check with existing `~/.rh-status-token`: HTTP 200, same safe Codex row and one usage window.
- MacBook full XCTest: passed, 1126 tests, 1 opt-in live Ollama test skipped, 0 failures.
- MacBook Release build: succeeded with Xcode 26.6.
- Installed atomically to `/Users/deemarcel/Applications/Codenotch.app`.
- Installed app re-signed ad-hoc without hardened runtime for local Sparkle compatibility.
- Finder-style `open /Users/deemarcel/Applications/Codenotch.app`: running PID 17083 from the installed path.

Visual gate:
- READY FOR DEE EYE-GATE. Inspect the installed app on the MacBook and confirm the upstream 1.8 UI is present and the pool-backed Codex ring shows as `Codex` with real usage, not `chatgpt-pro-2` / unsupported.

Decisions needed:
- Dee visual acceptance only. No merge/push/deploy was performed.
