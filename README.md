# ccflip

Per-project Claude Code account routing with automatic fallback to Bedrock.
Thin glue around [claude-swap](https://github.com/realiti4/claude-swap) —
everything account-shaped is upstream; this repo only adds the Bedrock tier,
a pinned-session watcher, and a statusline chip.

## What it does

| Where | Tier order |
|-------|-----------|
| Mapped dir (`cswap map`, e.g. `~/quiet-mind`) | pinned account → any other enabled usable account → Bedrock |
| Anywhere else | default login → Bedrock |

Account containment: `cswap disable <email>` keeps an account out of
auto-rotation and out of ccflip's "other usable account" pool, while its
own mapped dirs still use it — e.g. a personal account that must never
serve work sessions. Spend-based accounts (enterprise/API billing) expose
no 5h/7d windows; they count as usable until their token dies, and are
never auto-rotated onto by the watcher.

Three moving parts:

- **`ccflip`** — launcher. Routes per the table above by reading
  `cswap list --json` and cswap's directory mappings; scrubs stale Bedrock
  env off subscription launches; drops to Bedrock (`~/.claude/bedrock.env`)
  only when no subscription account is usable for this directory.
- **`cswap auto`** (upstream, systemd unit) — rotates the *default* login
  before it hits a limit. Covers every plain `claude` launch, including
  t3code-spawned sessions — t3code needs no changes and sees nothing.
- **`ccflip-watch`** (systemd unit) — upstream auto deliberately skips
  accounts owned by live pinned sessions, so this watcher rotates *pinned
  session profiles*: when a session's account exhausts a window, the best
  remaining account's credentials are written into that session's
  `CLAUDE_CONFIG_DIR`; Claude Code picks them up on its next token refresh,
  mid-session, no restart.

Bedrock mid-session is not possible by design: it needs env vars that cannot
be injected into a running process. Bedrock engages at (re)launch only.

## Install

```bash
./install.sh
```

Then on each host:

1. `/login` with each account in `claude`, run `cswap add` after each
   (no `/logout` in between — it revokes the token you're leaving).
   Headless host: `cswap export` on the laptop → `cswap import` there,
   or `claude setup-token` → `cswap add-token`.
2. `cswap map clement.bosle@quiet-mind.io ~/quiet-mind` — recursive,
   covers darkfindr and siblings.
3. `cp bedrock.env.example ~/.claude/bedrock.env`, keep the block for this
   host (dellpro: SSO profile; claude-host: instance role, no `AWS_PROFILE`).
4. Optional statusline (shows `[model] account-in-use`), in
   `~/.claude/settings.json`:

   ```json
   { "statusLine": { "type": "command", "command": "~/.local/bin/ccflip-statusline" },
     "awsAuthRefresh": "aws sso login --profile code-assist-admin" }
   ```

Launch with `ccflip` in terminals. t3code keeps launching plain `claude`.

## t3code integration

t3code resolves its claude binary from a per-environment **binary path**
setting (Settings → Claude). Point it at `~/.local/bin/ccflip` on every
machine (the local app and each `npx t3 connect` host are separate
environments with separate settings). t3code spawns per session with the
workspace as cwd, so dir-pinning and the Bedrock tier apply; settings-wise
nothing else changes and running sessions are untouched.

t3code always passes an explicit `--model` flag, which beats every env var
and is not remapped by slot vars (`ANTHROPIC_DEFAULT_FABLE_MODEL` etc.).
On a host whose IAM role lacks that model, set
`CCFLIP_BEDROCK_MODEL_OVERRIDE="claude-opus-5[1m]"` in `bedrock.env` —
ccflip rewrites the flag when dropping to Bedrock.

## Forcing a tier

Policy routing is the default; explicit picks are always available:

- `ccflip bedrock [claude args]` — launch on the Bedrock tier now.
- `cswap run <alias|email> [-- claude args]` — launch pinned to a specific
  account, this terminal only. (From a fresh shell — a stale
  `CLAUDE_CODE_USE_BEDROCK` poisons cswap's validation probe.)

## The claude shim

Some spawners can't be pointed at ccflip (t3code's remote server ignores
the desktop app's binary path). `bin/claude-shim`, installed as `claude`
in a PATH dir that precedes the real binary, routes any bare `claude`
invocation through ccflip.

`install.sh` links it as `~/.local/lib/ccflip-shim/claude` (the native
`~/.local/bin/claude` is left alone) and puts a marked
`# >>> ccflip shim >>>` PATH block at the end of `~/.zshrc` and
`~/.bashrc` (only those that exist). Each re-run moves that block back to
the end, so a tool that later prepends `~/.local/bin` can't put the native
binary first again — re-run `./install.sh` after such a tool edits your rc.
New shells pick it up; in an open shell run `exec zsh` (or
`source ~/.bashrc`). Check with `command -v claude`, which should print
`~/.local/lib/ccflip-shim/claude`. Processes already running (e.g. a
t3code server) keep the PATH they started with until restarted.

It passes straight
through to the real binary when the caller already chose: `CCFLIP_ROUTED`
(ccflip descendants), `CLAUDE_CONFIG_DIR` (a `cswap run` session), or
`CLAUDE_CODE_USE_BEDROCK` (forced Bedrock).

## Seeing which account is in use

- `ccflip budget` — the default account's real dollar meters: the seat's
  included monthly pool (a `limit_dollars` bucket cswap doesn't parse — the
  meter that actually drains) plus the extra-usage overflow budget.
- `ccflip who` — every running claude session: PID, account
  (`bedrock` / pinned-session slug / default email), cwd. This is the way
  to see what a t3code session runs on — t3code's UI never shows the CLI
  statusline. (Reads spawn-time env: sessions that went Bedrock via a
  legacy settings.json env block, not via ccflip, show as subscription.)
- `cswap status` / `cswap list` — active account + every window's usage.
- Statusline chip — `bedrock`, the pinned session slug, or the default email.
- `journalctl --user -u ccflip-watch -u cswap-auto` — every rotation, when, why.

## Account containment policy

`~/.config/ccflip/policy.env` (see `policy.env.example`) declares which
account the default login must be and which accounts are pinned-only.
ccflip-watch enforces it every tick: a pinned-only account found as the
default login is switched away within a minute and re-disabled. This guards
against `cswap import` (token refresh transfers re-activate the replaced
slot and clear its disabled flag), manual slips, and anything else that
drifts the default onto a personal account.

## Spend budget (enterprise accounts)

Spend-based accounts expose `usage.spend.pct` instead of 5h/7d windows;
cswap polls it but never acts on it. ccflip does, at two lines:

- **`CCFLIP_SPEND_ALERT_PCT` (default 90)** — the watcher journals a
  `SPEND ALERT` and fires a desktop notification (when `notify-send`
  exists), once per breach, re-armed if spend drops back.
- **`CCFLIP_SPEND_THRESHOLD` (default 97)** — past this the account stops
  counting as usable: the launcher routes new sessions to the next tier
  (other account, then Bedrock) and the watcher stops rotating onto it,
  before requests start failing at the cap.

Set either in the environment or in `policy.env`.

## SSO freshness (hosts using an AWS profile)

`sso-guard` + its timer keep the SSO session alive so the Bedrock tier never
dies with "Token is expired": every 15 min it silently renews the access
token via the SSO refresh token when under `SSO_GUARD_MIN_MINUTES` (45)
left, and opens the one-click browser login only when the Identity Center
session itself has died. Not needed on instance-role hosts. Claude Code's
own `awsAuthRefresh` setting stays as the in-session belt.

**Session list.** `SSO_GUARD_SESSIONS` (space-separated `[sso-session]`
names, default `*` for all) lists the sessions kept alive for good, browser
login included. Set it in `~/.config/ccflip/policy.env` so the timer, the
shim and your shell all read the same value; the environment still wins.
`SSO_GUARD_BROWSER` is the old name. Sessions are checked in parallel, so one
login waiting ~10 min on the browser never delays the others.
`sso-guard login [session...]` logs in to every listed session at once and
reports `ok`/`FAILED` per session. It works even while `sso-off`. If the
timer already has a login open (a tab you may never have seen, e.g. at boot),
`login` replaces it with a fresh tab instead of waiting on it; Ctrl-C stops
every session's login with it.

**No network is not a dead session.** If the refresh call can't reach AWS
(right after resume, before Wi-Fi is back), the guard opens no browser tab
and retries in 1 min. A tab opened offline loads an error page and sits there
until the login times out.

**On-demand login (`bin/aws` shim).** Sessions outside `SSO_GUARD_SESSIONS`
lapse while unused. With a 1h Identity Center cap, that means after every
break. Link `bin/aws` as `~/.local/bin/aws`, ahead of the real `aws` on PATH.
When a command's profile belongs to an sso-session whose token has expired,
the shim runs `sso-guard ensure <session>` first. That refreshes the token
silently, or runs the click-free browser login, behind one lock so parallel
callers like k9s open a single tab. Then the real `aws` runs. kubectl's
`aws eks get-token`, ssm tunnels and plain `aws` calls stop failing with
"Token has expired" after a break. Tools that read the SSO cache without
spawning `aws` (Terraform, boto3 scripts) don't get this.

**Role creds outlive the session.** The Identity Center cap ends the SSO
token, not the role credentials minted from it: those live out their
permission-set duration (1h), and the CLI serves them from `~/.aws/cli/cache`
without the token until 15 min before they expire. So 2 min before a session
ends, the guard re-mints the role creds of every profile used in the last
hour (`<session>: <profile> creds banked until HH:MM`). `aws`, kubectl and
tunnels then keep working ~45 min past the end, and the re-login lands in
that window instead of after a hard stop. The shim skips the login while a
profile's banked creds still serve the call. AWS documents this ("refresh
your permission set just before the IAM Identity Center session is set to
expire"); nothing changes on the AWS side. Terraform and the Go/JS SDKs don't
read the CLI cache, so they still stop at the session end.

**Headless hosts get pushed tokens (`SSO_GUARD_PUSH`).** A box with no
browser (claude-host) can't log in at all. List it in `policy.env`
(`SSO_GUARD_PUSH="claude-host"`, ssh host names) and enable
`systemd/sso-push.path`: every time this machine's token cache changes, the
guard pipes the access tokens over ssh to `sso-guard receive` on the host
(copy `bin/sso-guard` to its `~/.local/bin`). The host files each token under
its own session with the same start URL, so names may differ (`heka` here,
`heka-aws` there). The refresh token and client secret never leave: the host
can't refresh, so it never rotates ours. The guard pushes again 2 min before a
session ends, and the host banks its own used profiles then, like here. The
host stays logged in exactly while this machine does. When this machine
sleeps through a session end, the host's session lapses until it wakes.

A login writes the cache several times in a few seconds, and each write
starts a push. `sso-push.service` sets `StartLimitIntervalSec=0`, so such a
burst no longer trips systemd's default 5-starts-in-10s limit (which failed
`sso-push.path` and left the host without fresh tokens). The path unit keeps
its own trigger limit (200 per 2 s since systemd 250). A write that lands
while a push is still running can be missed; the next write picks it up.

Upgrading from a unit without that line: install it in your user unit dir
(`$XDG_CONFIG_HOME/systemd/user`, normally `~/.config/systemd/user`), then
clear the failure and push the tokens already on disk. Safe to re-run: the
quoted glob matching nothing is not an error.

```bash
cp systemd/sso-push.service "${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/"
systemctl --user daemon-reload
systemctl --user reset-failed 'sso-push.*'
systemctl --user restart sso-push.path
systemctl --user start sso-push.service   # push the tokens already on disk now
```

## Gotchas

- Never run `cswap run` from a shell still carrying `CLAUDE_CODE_USE_BEDROCK=1`:
  cswap's validity probe answers "bedrock" and it deletes the session profile
  with a misleading "log in and re-add" error. ccflip scrubs those vars; raw
  `cswap run` does not.
- Enterprise/spend accounts have no readable 5h/7d windows; cswap auto
  fails over off them if they're the default login. Keep the other accounts
  `cswap disable`d if the default must stay put.
- One OAuth token family cannot live on two hosts: `cswap export`/`import`
  clones the refresh-token family, and whichever host refreshes first
  rotates it and kills the other copy (`relogin_required` ping-pong). Give
  each host its own `/login` + `cswap add` per account; on headless hosts
  use `claude setup-token` + `cswap add-token` (no rotation). Export/import
  is bootstrap only.
- Bedrock model ids come in four forms (in-region `anthropic.X`, geo
  `eu./us./au.`, `global.`) and IAM grants are per inference-profile ARN.
  Use ALIAS forms (`claude-opus-5[1m]`) in bedrock.env and the override —
  Claude Code resolves the right prefix for `AWS_REGION` and handles the
  `[1m]` context variant. A 403 means the role lacks that profile ARN
  (not a bad name); force a prefix with `ANTHROPIC_BEDROCK_REGION_PREFIX`
  or pin a full id in `CCFLIP_BEDROCK_MODEL_OVERRIDE` if IAM demands it.

## Usage tracking (tokscale)

`bunx tokscale@latest` scans transcripts. Default-profile usage lands in
`~/.claude/projects/…`; each pinned session writes under its own profile in
`~/.local/share/claude-swap/sessions/<n-email>/projects/…` — the path IS the
account, so per-account attribution is a matter of pointing tokscale at each
profile dir.

## ToS note

Two subscription accounts owned by the same person, each used through the
official client talking directly to Anthropic — no request proxying, no
pooling. claude-swap swaps credential files locally. Gray area is smaller
than proxy-based approaches, but Anthropic's consumer terms don't bless
account rotation; use at your own risk.
