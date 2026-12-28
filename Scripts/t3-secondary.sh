#!/bin/sh
set -eu

t3_home="$HOME/.t3-secondary"
codex_home="$HOME/.codex_secondary"
# Share setup paths explicitly. Other paths may contain credentials or live state.
share_setup() (
    umask 077
    primary="$HOME/.codex"
    mkdir -p "$codex_home" "$primary/skills" "$primary/rules"

    lock="$codex_home/.share-setup.lock"
    mkdir "$lock" || exit 1
    trap 'rmdir "$lock"' EXIT
    trap 'exit 1' HUP INT TERM

    backup=
    for source in "$primary/skills" "$primary/rules" "$primary/config.toml" \
        "$primary/hooks.json" "$primary/keybindings.json" "$primary"/*.md "$primary"/.AGENTS.md; do
        [ -e "$source" ] || continue
        destination="$codex_home/${source##*/}"
        if [ -L "$destination" ] && [ "$destination" -ef "$source" ]; then
            continue
        fi
        if [ -L "$destination" ] || [ "$source" -ef "$destination" ]; then
            printf 'Unexpected shared setup path: %s\n' "$destination" >&2
            exit 1
        fi
        if [ -e "$destination" ]; then
            if [ -z "$backup" ]; then
                backup=$(mktemp -d "$codex_home/setup-backup.XXXXXXXX")
                printf 'Previous secondary setup saved at %s\n' "$backup" >&2
            fi
            mv "$destination" "$backup/"
        fi
        ln -s "$source" "$codex_home/"
    done
)

case "${1:-serve}" in
    share-setup|share-skills)
        share_setup
        exit
        ;;
esac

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
        share_setup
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
        printf '%s\n' 'Usage: t3-secondary.sh [serve|pair|share-setup]' >&2
        exit 2
        ;;
esac
