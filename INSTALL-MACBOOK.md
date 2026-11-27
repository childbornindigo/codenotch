# Installing Codenotch on the MacBook

Verified groundwork was done headless on the Mac mini (Command Line Tools only,
no Xcode.app — see the build note below). These are the steps to actually
build and run it, to be done on the MacBook where full Xcode is installed.

## Prerequisites

1. **Full Xcode.app**, not just Command Line Tools. Check with:
   ```
   xcode-select -p
   ```
   If it prints `/Library/Developer/CommandLineTools` instead of something
   under `/Applications/Xcode.app`, install Xcode from the App Store first,
   then run:
   ```
   sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
   sudo xcodebuild -license accept
   ```
   `xcodebuild` refuses to run at all against a CLT-only developer directory —
   this is the actual failure mode confirmed on the mini, not a guess.

2. **Homebrew** (already assumed present on the MacBook).

3. macOS 26 or later — the project's `deploymentTarget` in `project.yml` is
   pinned to `26.0`.

## Steps

```bash
brew install xcodegen
git clone https://github.com/vinzdg/codenotch.git ~/codenotch-src
cd ~/codenotch-src
make run
```

`make run` chains `gen` (xcodegen) → `build` (xcodebuild, Debug) → launches
the built `Codenotch.app` and kills any previously running instance first.

To replace an existing install (the MacBook has several stale copies), use:

```bash
make install-clean
```

It builds Release, removes every bundle that claims `com.vinz.codenotch`
(Downloads, ~/Applications, /Applications, old DerivedData), installs the
fresh build into the LaunchAgent's own path, re-registers it with
LaunchServices and relaunches. Never run `make install` by hand after that —
duplicate copies are how you end up with several Codenotches.

## First-launch permissions

Codenotch is a normal Dock app (not a menu-bar-only agent), so it shows up in
the Dock and Cmd-Tab. On first launch expect to grant:

- **Keychain access** — the Claude Code / Gemini providers read an OAuth
  token out of the login keychain (`ClaudeOAuthProvider` /
  `ClaudeKeychain`). macOS will prompt "Codenotch wants to use your
  confidential information stored in ... in your keychain" the first time
  each provider fetches. Choose **Always Allow** so it isn't asked again —
  the app is signed with a stable Developer ID identity specifically so the
  keychain ACL remembers this choice across rebuilds.
- **Notification / accessibility permissions** are not required by anything
  in the current provider set — Cursor and Codex are read as plain files on
  disk, no extra TCC prompt.

If a keychain prompt is ever declined by mistake, use the app's own
**Settings → provider row → "Ask again"** rather than resetting keychain
permissions manually — `UsageStore.reauthorize` drops the cached credential
and forces a fresh keychain read.

## What "no GUI on the mini" means in practice

The Mac mini this groundwork was done on is headless and has no way to show
you the running app even if it built. Don't expect a `make run` on the mini
to ever produce something you can see — that has to happen on the MacBook.

## Build status from the mini (for reference)

- `xcodegen generate` — succeeds, no Xcode required.
- `xcodebuild ... build` — **blocked**: `xcode-select: error: tool
  'xcodebuild' requires Xcode, but active developer directory
  '/Library/Developer/CommandLineTools' is a command line tools instance`.
  Only Command Line Tools are installed on the mini, no `/Applications/Xcode.app`.
  This is not a code problem — the source and project generation are both
  fine — it's purely a missing toolchain component. The MacBook needs full
  Xcode installed before `make run` will get past this step.
