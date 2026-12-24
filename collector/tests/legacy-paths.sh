#!/bin/sh
# Isolate both homes. Only direct, installer-generated registrations migrate.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp" PITWALL_HOME="$tmp/.pitwall"
mkdir -p "$HOME/.claude" "$HOME/.codex" "$HOME/.cursor" "$HOME/.config/devin" "$HOME/.zcode/cli"
set -- claude-code codex cursor devin zcode
wrapper="echo $HOME/old/bin/pitwall-hook claude-code Stop"
printf '{"hooks":{"Stop":[{"hooks":[{"command":"%s","type":"command","timeout":10,"async":true}]}]}}\n' "$wrapper" > "$HOME/.claude/settings.json"
check_count() {
  /usr/bin/jq -e --arg bin "$1/bin/" --argjson count "$2" '
    [.. | objects | .command? // empty | select(startswith("/"))] |
    length == $count and all(startswith($bin))' "$HOME/$3" >/dev/null
}
for mode in direct repair; do
  PITWALL_HOME="$tmp/old" sh "$root/install.sh" install "$@" >/dev/null
  if [ "$mode" = repair ]; then
    sh "$root/install.sh" install "$@" >/dev/null
    check_count "$PITWALL_HOME" 13 .claude/settings.json
    check_count "$PITWALL_HOME" 10 .codex/hooks.json
    check_count "$PITWALL_HOME" 6 .cursor/hooks.json
    check_count "$PITWALL_HOME" 10 .config/devin/config.json
    check_count "$PITWALL_HOME" 4 .zcode/cli/config.json
  fi
  sh "$root/install.sh" uninstall "$@" >/dev/null
  /usr/bin/jq -se --arg wrapper "$wrapper" '[.. | objects | .command? // empty] == [$wrapper]' \
    "$HOME/.claude/settings.json" "$HOME/.codex/hooks.json" "$HOME/.cursor/hooks.json" \
    "$HOME/.config/devin/config.json" "$HOME/.zcode/cli/config.json" >/dev/null
done
echo '旧目录登记迁移、直接卸载与第三方命令保留通过'
