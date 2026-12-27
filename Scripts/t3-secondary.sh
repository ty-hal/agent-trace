#!/bin/sh
set -eu

t3_home="$HOME/.t3-secondary"
codex_home="$HOME/.codex_secondary"
t3_cli=${AGENT_TRACE_T3_CLI:-$(command -v t3 || true)}
if [ -z "$t3_cli" ]; then
    t3_cli="$HOME/.local/bin/t3"
fi
if [ ! -x "$t3_cli" ]; then
    printf '%s\n' 'Install the T3 Code CLI before starting the secondary environment.' >&2
    exit 1
fi

case "${1:-serve}" in
    pair)
        exec "$t3_cli" pair --base-dir "$t3_home"
        ;;
    serve)
        if [ ! -s "$codex_home/auth.json" ]; then
            printf '%s\n' 'Sign in to the secondary Codex home with file-based credential storage first.' >&2
            exit 1
        fi
        umask 077
        mkdir -p "$t3_home/userdata"
        settings="$t3_home/userdata/settings.json"
        if [ ! -e "$settings" ]; then
            (set -C; cat > "$settings" <<'JSON'
{
  "environmentName": "Codex Secondary",
  "providerInstances": {
    "codex": {
      "driver": "codex",
      "displayName": "Codex",
      "enabled": true,
      "config": { "homePath": "~/.codex_secondary" }
    }
  }
}
JSON
            )
        fi
        exec env CODEX_HOME="$codex_home" "$t3_cli" serve --base-dir "$t3_home" \
            --host 127.0.0.1 --port 38471 --no-browser
        ;;
    *)
        printf '%s\n' 'Usage: t3-secondary.sh [serve|pair]' >&2
        exit 2
        ;;
esac
