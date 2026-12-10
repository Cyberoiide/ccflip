#!/usr/bin/env bash
# Install ccflip on this host: claude-swap, launcher, watcher, systemd units.
set -euo pipefail
cd "$(dirname "$0")"

command -v cswap >/dev/null 2>&1 || uv tool install claude-swap

mkdir -p "$HOME/.local/bin" "$HOME/.config/systemd/user"
ln -sf "$PWD/bin/ccflip" "$HOME/.local/bin/ccflip"
ln -sf "$PWD/bin/ccflip-watch" "$HOME/.local/bin/ccflip-watch"
# On-demand SSO login; inert for profiles without an sso_session.
command -v aws >/dev/null 2>&1 && ln -sf "$PWD/bin/aws" "$HOME/.local/bin/aws"
ln -sf "$PWD/statusline.sh" "$HOME/.local/bin/ccflip-statusline"
chmod +x bin/ccflip bin/ccflip-watch bin/claude-shim statusline.sh

# Plain `claude` routes through ccflip via the shim; never touches the native
# ~/.local/bin/claude. The rc block is moved to the end on every install so a
# later tool prepending ~/.local/bin cannot put the native binary first again.
mkdir -p "$HOME/.local/lib/ccflip-shim"
ln -sf "$PWD/bin/claude-shim" "$HOME/.local/lib/ccflip-shim/claude"
tmp=""; trap 'rm -f "$tmp"' EXIT
for rc in "$HOME/.zshrc" "$HOME/.bashrc"; do
    [[ -f "$rc" ]] || continue
    tmp=$(mktemp)
    # awk drops the old block and terminates a missing final newline. A start
    # marker with no end marker fails, so the rest of the rc is never dropped.
    if ! awk '/^# >>> ccflip shim >>>$/ {s=1} !s; /^# <<< ccflip shim <<<$/ {s=0} END {exit s}' "$rc" > "$tmp"; then
        echo "install.sh: unterminated ccflip shim block in $rc; left it unchanged" >&2
        rm -f "$tmp"; continue
    fi
    cat >> "$tmp" <<'EOF'
# >>> ccflip shim >>>
export PATH="$HOME/.local/lib/ccflip-shim:$PATH"
# <<< ccflip shim <<<
EOF
    cat "$tmp" > "$rc" # write in place: keeps the rc's mode and any symlink
    rm -f "$tmp"
done

cp systemd/cswap-auto.service systemd/ccflip-watch.service "$HOME/.config/systemd/user/"
systemctl --user daemon-reload
systemctl --user enable --now cswap-auto.service ccflip-watch.service

cat <<'EOF'
ccflip installed. Remaining manual steps:
  1. Log into each Claude account once, then register it:  /login  ->  cswap add
     (do NOT /logout between accounts)
  2. Pin dirs to accounts:   cswap map <email> <dir>     (recursive)
  3. Bedrock tier:           cp bedrock.env.example ~/.claude/bedrock.env  (edit per host)
  4. Launch with `ccflip` in terminals; t3code needs nothing.
EOF
