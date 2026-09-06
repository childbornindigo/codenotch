# Hover-panel UX note — what nootch does differently

Source studied: `github.com/DeepanshuMishraa/nootch` (cloned to
`~/nootch-src` for this review, not vendored). **Correction to the work
order:** this repo carries no `LICENSE` file and GitHub's own repo metadata
reports `license: null` — it is not MIT, contrary to how it was described.
Nothing below copies any of its source; this is an independent description
of interaction patterns (not copyrightable the way source expression is),
written from scratch for CodeNotch's own codebase.

CodeNotch's hover system (`Sources/Notch/NotchWindowController.swift`) is
already close to nootch's in the load-bearing ways: both drive expand/
collapse/hover from a global+local `NSEvent` `.mouseMoved` monitor rather
than SwiftUI's `.onHover` (CodeNotch's own comment explains why: the panel
ignores mouse events until the cursor is over it, so `.onHover` can't see
the crossing that turns event handling on), both already have open-on-
contact / fold-after-a-pause-unless-pinned, and both already support a
click-to-pin. None of that needs lifting — it's already there. Two things
nootch does that CodeNotch genuinely doesn't:

## 1. A distance/time pre-filter before any hit-testing runs

`Sources/Nootch/NotchPanel.swift:556-580` — `MouseMoveThrottle`. The global
monitor's callback checks a lock-protected "has ≥50ms passed AND has the
cursor moved ≥2pt" test and bails immediately if not, *before* touching
MainActor or the view model at all. Its own comment says why: `mouseMoved`
fires system-wide at 60-120Hz, and hopping to MainActor per event was
allocating a `Task` per event.

CodeNotch's `cursorMoved()` (`NotchWindowController.swift:296-342`) doesn't
hop through a `Task` — it uses `MainActor.assumeIsolated` directly in the
monitor callback, which sidesteps nootch's specific allocation problem. But
it still runs the *entire* hit-test on every single raw event: rect
containment for the notch and tooltip, `cellIndex(along:)`, the settings-
handle check, and up to two `withAnimation` calls — all at whatever rate
AppKit delivers `mouseMoved`, with no floor. Nootch's numbers suggest most
of that is unnecessary: sub-2pt jitter between frames doesn't change which
cell is under the cursor, so re-deriving `target` for it is pure overhead.

**Worth doing:** add the same kind of cheap pre-filter — time-since-last ≥
some threshold (nootch's 50ms/~20Hz is a reasonable starting point; hover
target selection doesn't need to track the cursor faster than that) OR
distance ≥ a couple points — right at the top of `cursorMoved()`, before the
rect math. Track `lastLocation`/`lastHandled` the same way
`MouseMoveThrottle` does. This is a pure perf/battery win with no visible UX
change, and it's a small, self-contained edit — no new files needed, just a
guard clause at the top of the existing method.

## 2. A distinct visual signal for "needs your input" vs. "working"

`Sources/Nootch/NotchPanel.swift:1464-1520` (`AgentNeedsAttentionBeacon`) —
when a provider is waiting on approval, nootch draws a 3-layer amber badge
in the icon's corner rather than reusing the "working" treatment with a
different color: an expanding-and-fading stroke ring (the "sonar ping"),
a steady inner glow at lower opacity, and a small jewel-style badge (dark
base + pulsing amber core + a white highlight dot) offset to the
top-right — i.e., it reads like a notification badge sitting on the icon,
not like the ring itself changing meaning.

CodeNotch's equivalent today is `ActivityArc`/`ActivitySummary`
(`Sources/Features/ProviderRing.swift:97-155`, `Sources/Sessions/
ActivitySummary.swift`): `.waiting` renders as the *same* thin inner arc
used for `.working`, just pulsing instead of spinning, in `Palette.watch`
(amber) instead of `Palette.textPrimary`. It's a real, deliberate design
already — the code comment says amber is chosen because "it is the one
state that wants something from you" — but it's a variation on one shape
along one track, not a distinct badge. Someone glancing at the notch has to
notice *which animation* an arc is doing (spin vs. pulse) rather than
recognizing a corner-badge shape that only ever means one thing.

**Worth doing** (further scoping, not an immediate change): a
`.waiting`-only badge — small, corner-anchored, distinct silhouette from the
ring — layered on top of `ProviderRing` alongside the existing
`ActivityArc`, reserved for the one state the code already singles out as
"wants something from you." Nootch's exact geometry (dark base + colored
core + highlight dot) is one option; CodeNotch's own visual language
(`Palette`, `Design.px` sizing) should drive the actual shape rather than
copying nootch's literal layout. This would need its own pass through
`ProviderRing.swift` and probably a new small view type — out of scope for
this note, which is deliberately design-only.

## What NOT to lift

Nootch's own activity *detection* (`Sources/Nootch/
AgentActivityDetector.swift`) — one shared detector that shells out to `ps`,
classifies by CPU% and process state, and greps recent session files for
strings like `"waiting for input"` — is a generic heuristic across every
provider. CodeNotch's current approach (a dedicated `AgentActivityMonitor`
per tool — `ClaudeSessionMonitor`, `CursorActivityMonitor`, etc. — each
reading that tool's own real session/registry format) is more accurate and
already fits the codebase's per-provider protocol shape. Nothing here argues
for replacing that with `ps`-scraping.
