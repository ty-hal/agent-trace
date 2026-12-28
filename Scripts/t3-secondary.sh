#!/bin/sh
set -eu

t3_home="$HOME/.t3-secondary"
codex_home="$HOME/.codex_secondary"
# Both accounts discover user-installed skills through the same directory.
share_skills() (
    umask 077
    primary_skills="$HOME/.codex/skills"
    secondary_skills="$codex_home/skills"
    mkdir -p "$codex_home" "$primary_skills"

    if [ -L "$secondary_skills" ] && [ "$secondary_skills" -ef "$primary_skills" ]; then
        exit 0
    fi

    lock="$codex_home/.share-skills.lock"
    mkdir "$lock" || exit 1
    trap 'rmdir "$lock"' EXIT
    trap 'exit 1' HUP INT TERM

    if [ -L "$secondary_skills" ] && [ "$secondary_skills" -ef "$primary_skills" ]; then
        exit 0
    fi
    if [ -L "$secondary_skills" ] || { [ -e "$secondary_skills" ] && [ ! -d "$secondary_skills" ]; }; then
        printf 'Unexpected skills path: %s\n' "$secondary_skills" >&2
        exit 1
    fi
    if [ "$primary_skills" -ef "$secondary_skills" ]; then
        printf 'Primary skills resolve to the secondary directory: %s\n' "$secondary_skills" >&2
        exit 1
    fi

    if [ -d "$secondary_skills" ]; then
        backup=$(mktemp -d "$codex_home/skills-backup.XXXXXXXX")
        mv "$secondary_skills" "$backup/"
        printf 'Previous secondary skills saved at %s/skills\n' "$backup" >&2
    fi
    ln -s "$primary_skills" "$codex_home/"
)

if [ "${1:-serve}" = share-skills ]; then
    share_skills
    exit
fi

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
        share_skills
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
        printf '%s\n' 'Usage: t3-secondary.sh [serve|pair|share-skills]' >&2
        exit 2
        ;;
esac
