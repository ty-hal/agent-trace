#!/bin/sh
set -eu

launcher=$(cd "$(dirname "$0")" && pwd)/t3-secondary.sh
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
export HOME="$fixture/home with spaces"
mkdir -p "$HOME/.codex/skills/existing" "$HOME/.codex_secondary/skills/local"
printf 'primary\n' > "$HOME/.codex/skills/existing/SKILL.md"
printf 'secondary\n' > "$HOME/.codex_secondary/skills/local/SKILL.md"
printf 'auth fixture\n' > "$HOME/.codex_secondary/auth.json"

# Exercise the normal startup path with a fake T3 CLI.
export AGENT_TRACE_T3_CLI="$fixture/t3"
cat > "$AGENT_TRACE_T3_CLI" <<'T3'
#!/bin/sh
set -eu
[ "$1" = serve ]
[ "$CODEX_HOME" = "$HOME/.codex_secondary" ]
[ -f "$CODEX_HOME/skills/existing/SKILL.md" ]
T3
chmod +x "$AGENT_TRACE_T3_CLI"
"$launcher" serve

primary="$HOME/.codex/skills"
secondary="$HOME/.codex_secondary/skills"
[ "$(readlink "$secondary")" = "$primary" ]
mkdir "$primary/added later"
printf 'new skill\n' > "$primary/added later/SKILL.md"
cmp "$primary/added later/SKILL.md" "$secondary/added later/SKILL.md"
"$launcher" share-skills
set -- "$HOME"/.codex_secondary/skills-backup.*
[ "$#" -eq 1 ]
[ "$(cat "$1/skills/local/SKILL.md")" = secondary ]
[ "$(cat "$HOME/.codex_secondary/auth.json")" = 'auth fixture' ]

# A pre-existing custom link is preserved and reported.
rm "$secondary"
ln -s "$fixture/custom" "$secondary"
if "$launcher" share-skills 2>"$fixture/error"; then
    exit 1
fi
[ "$(readlink "$secondary")" = "$fixture/custom" ]
grep -q 'Unexpected skills path' "$fixture/error"
