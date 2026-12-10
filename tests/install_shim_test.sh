#!/usr/bin/env bash
# install.sh shim + PATH setup, in a fake HOME with fake native claude, cswap,
# systemctl and aws — never touches real config, services or AWS.
# Run: ./tests/install_shim_test.sh
set -euo pipefail
cd "$(dirname "$0")/.."
REPO=$PWD

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
H="$T/home"; F="$T/fake"; mkdir -p "$H/.local/bin" "$H/.claude" "$F" "$T/dot"

# Native claude records every call; cswap reports a dead default login.
cat > "$H/.local/bin/claude" <<'EOF'
#!/usr/bin/env bash
echo "VIA=native ROUTED=${CCFLIP_ROUTED:-unset} BEDROCK=${CLAUDE_CODE_USE_BEDROCK:-unset} ARGS=$*" >> "$OUT"
EOF
cat > "$F/cswap" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  list) echo '{"schemaVersion":1,"activeAccountNumber":1,"accounts":[{"number":1,"email":"sia@x.com","active":true,"usageStatus":"token_expired","usage":null}]}' ;;
  *)    echo "VIA=cswap $*" >> "$OUT" ;;
esac
EOF
printf '#!/bin/sh\necho "systemctl $*" >> "$CALLS"\n' > "$F/systemctl"
printf '#!/bin/sh\nexit 0\n' > "$F/aws"
chmod +x "$H/.local/bin/claude" "$F"/*
printf 'export CLAUDE_CODE_USE_BEDROCK=1\n' > "$H/.claude/bedrock.env"

# rc files: zshrc is a symlink (dotfile-manager style), no final newline;
# bashrc is mode 600.
printf '# mine\nexport PATH="$HOME/.local/bin:$PATH"' > "$T/dot/zshrc"
ln -s "$T/dot/zshrc" "$H/.zshrc"
printf '# mine\nexport PATH="$HOME/.local/bin:$PATH"\n' > "$H/.bashrc"; chmod 600 "$H/.bashrc"

export OUT="$T/out" CALLS="$T/calls"
BASE="$H/.local/bin:$F:/usr/bin:/bin" # native-first original PATH
export TMPDIR="$T/tmp"; mkdir -p "$TMPDIR" # installer scratch must not leak
install() { env -i HOME="$H" PATH="$BASE" OUT="$OUT" CALLS="$CALLS" TMPDIR="$TMPDIR" bash "$REPO/install.sh" >/dev/null; }
fail() { echo "FAIL($1)"; shift; [[ $# -gt 0 ]] && cat "$@"; exit 1; }
blocks() { grep -c '^# >>> ccflip shim >>>$' "$1"; }

install; install
# A later tool prepends ~/.local/bin again; reinstall must move the block last.
echo 'export PATH="$HOME/.local/bin:$PATH" # later tool' >> "$H/.bashrc"
install

for rc in "$H/.zshrc" "$H/.bashrc"; do
    [[ $(blocks "$rc") == 1 ]] || fail "one-block $rc" "$rc"
    [[ $(tail -1 "$rc") == '# <<< ccflip shim <<<' ]] || fail "block-last $rc" "$rc"
    grep -qxF '# mine' "$rc" || fail "content-kept $rc" "$rc"
done
grep -qxF 'export PATH="$HOME/.local/bin:$PATH"' "$T/dot/zshrc" || fail no-newline-merge "$T/dot/zshrc"
grep -qF '# later tool' "$H/.bashrc" || fail later-line-kept "$H/.bashrc"
[[ -L "$H/.zshrc" ]] || fail symlink-kept
[[ $(stat -c %a "$H/.bashrc") == 600 ]] || fail mode-kept
[[ $(readlink "$H/.local/lib/ccflip-shim/claude") == "$REPO/bin/claude-shim" ]] || fail shim-link
[[ ! -L "$H/.local/bin/claude" ]] || fail native-untouched
grep -q 'systemctl --user enable' "$CALLS" || fail fake-systemctl "$CALLS"

# Fresh shells resolve plain `claude` to the shim despite the native-first PATH.
for sh in zsh bash; do
    command -v "$sh" >/dev/null || continue
    rc=.${sh}rc
    got=$(env -i HOME="$H" PATH="$BASE" "$sh" -c ". ~/$rc; command -v claude")
    [[ "$got" == "$H/.local/lib/ccflip-shim/claude" ]] || fail "resolve-$sh got $got"
done

run() { # $@ = env assignments; runs plain `claude -p hi` from a configured shell
    : > "$OUT"
    env -i HOME="$H" PATH="$BASE" OUT="$OUT" "$@" bash -c ". ~/.bashrc; cd /; claude -p hi" 2>/dev/null
}

# Dead default login -> ccflip -> Bedrock, native reached exactly once.
run
[[ $(wc -l < "$OUT") == 1 ]] || fail bedrock-once "$OUT"
grep -qxF 'VIA=native ROUTED=1 BEDROCK=1 ARGS=-p hi' "$OUT" || fail bedrock "$OUT"

# Bypass: the caller already chose -> straight to native, no ccflip, once.
for v in CCFLIP_ROUTED=1 CLAUDE_CONFIG_DIR=/x CLAUDE_CODE_USE_BEDROCK=1; do
    run "$v"
    [[ $(wc -l < "$OUT") == 1 ]] || fail "bypass-once $v" "$OUT"
    grep -q '^VIA=native ' "$OUT" || fail "bypass $v" "$OUT"
    [[ $v == CCFLIP_ROUTED=1 ]] || grep -q 'ROUTED=unset' "$OUT" || fail "bypass-unrouted $v" "$OUT"
done
[[ -z $(ls -A "$TMPDIR") ]] || fail tmp-cleaned-ok

# Start marker without end marker: rc left byte-for-byte, install continues.
printf '# mine\n# >>> ccflip shim >>>\nexport KEEP=1\nalias ll="ls -l"\n' > "$H/.bashrc"
cp "$H/.bashrc" "$T/bashrc.want"
install 2>"$T/err"
cmp -s "$H/.bashrc" "$T/bashrc.want" || fail unmatched-kept "$H/.bashrc"
grep -q 'unterminated ccflip shim block' "$T/err" || fail unmatched-warn "$T/err"
[[ $(blocks "$H/.zshrc") == 1 ]] || fail unmatched-other-rc "$H/.zshrc"

# A failing rc write aborts install; its mktemp file is still removed.
chmod 400 "$T/dot/zshrc"
! install 2>/dev/null || fail readonly-should-fail
[[ -z $(ls -A "$TMPDIR") ]] || fail tmp-cleaned-on-failure
echo OK
