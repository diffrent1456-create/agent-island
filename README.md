# Agent Island

Free, self-hosted status for Claude Code in the iPhone **Dynamic Island** and on the **Lock Screen**:
a timer while Claude works, "Needs you" when it wants permission, "Done" when it finishes.

```
Claude Code hook (PC) ──encrypted──▶ ntfy.sh topic ──stream──▶ Agent Island app ──▶ Live Activity
```

- **No Apple push / no developer account needed.** The app keeps a connection open
  (background audio keep-alive) and updates the Live Activity itself — made for sideloading (Feather).
- **End-to-end encrypted.** Events are AES-256-GCM encrypted on the PC; ntfy only sees ciphertext.
- **No server to run.** Uses the free public ntfy.sh relay (or your own ntfy server).

## What gets sent

Per event: session id, event type, project folder name, a short detail
(e.g. `Bash: npm test`, `Edit foo.ts`), and optionally the first 30 characters of your prompt.
Never file contents or full prompts.

## Setup

### 1. PC (Claude Code plugin)

```powershell
claude plugin marketplace add <path-to>\agent-island\pc
claude plugin install agent-island@agent-island-local
node <path-to>\agent-island\pc\pair.js
```

`pair.js` creates `~/.agent-island/config.json` (topic + key) and prints an `agentisland://pair?…` link.

### 2. iPhone

1. GitHub Actions builds `AgentIsland.ipa` on every push to `main` (Actions tab → artifact, or the Releases page).
2. In **Feather** → Sources → Add Source: `https://github.com/diffrent1456-create/agent-island/releases/latest/download/source.json` (or Library → + → Import from URL with the `.ipa` link). Sign and install.
3. Open the pairing link on the phone (scan the QR code with the Camera app, or paste it into the app).
4. Keep **Keep running in background** on.

### 3. Test

```powershell
node <path-to>\agent-island\pc\pair.js --test
```

## Notes & limits

- iOS only lets an app **start** a Live Activity while it's open, so the app keeps one "hub" activity
  running and updates it from the background. iOS ends Live Activities after ~8 hours — just open the app
  to start a new one.
- If iOS kills the app (low memory, force-quit), updates stop until you open it again.
- ntfy.sh's free tier allows ~250 messages/day per IP. The hook sends one message per prompt, one when
  Claude finishes or needs you, and tool updates at most once a minute per session; past 200 messages in a
  day it drops tool updates. Tune in `~/.agent-island/config.json`:
  `toolDetail`, `toolThrottleSeconds`, `promptPreview`, `dailySoftLimit`, `server`.
- `node pair.js --new` rotates the topic and key (re-pair the phone afterwards).
