#!/usr/bin/env bash
# tests/pr-guard.test.sh — bin/pr-guard: AI traces stripped from a PR body for every profile, checkboxes only for a
# pr.body `style=plain` profile, the user's email flagged, a clean body left byte-for-byte; images attached only
# with a `checked: clean` record. Fake repos and profiles under mktemp. One line per case; exit 1 on any failure.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
G="$ROOT/bin/pr-guard"
T=$(mktemp -d)
FAILS=0
ok() { echo "PASS  $1"; }
ko() { echo "FAIL  $1 — $2"; FAILS=$((FAILS + 1)); }
command -v jq >/dev/null || { echo "SKIP  jq missing"; exit 0; }
AT=@   # emails built at runtime: the export denylist rejects literal addresses
ME=me${AT}example.test BOT=noreply${AT}anthropic.com HUMAN=human${AT}example.test

# two fake repos with an origin; profiles: one plain, one default
export WF_PROFILES_DIR=$T/profiles; mkdir -p "$WF_PROFILES_DIR"
mkrepo() {  # mkrepo <dir> <owner/name>
  git init -q "$1" && git -C "$1" config user.email "$ME" && git -C "$1" config user.name "Me Tester" \
    && git -C "$1" commit -q --allow-empty -m init && git -C "$1" remote add origin "https://github.com/$2.git"
}
mkrepo "$T/plain" example/plain-repo
mkrepo "$T/dflt" example/default-repo
printf '{"slots":{"pr.body":{"use":"mine","style":"plain"}}}\n' > "$WF_PROFILES_DIR/github.com-example-plain-repo.json"
printf '{"slots":{"pr.body":{"use":"mine"}}}\n' > "$WF_PROFILES_DIR/github.com-example-default-repo.json"

fixture() {
cat <<EOF
## Description of Changes

The invite page shows the sign-in form. See [the session](https://claude.ai/code/session_0123abc) for nothing.

- [ ] /join/ signed out — the form shows
- [x] done item

## Launch plan

Behind the flag.

🤖 Generated with [Claude Code](https://claude.com/claude-code)

Co-Authored-By: Claude <$BOT>
Co-Authored-By: A Human <$HUMAN>
https://claude.ai/code/session_0123abc
EOF
}
# guard <repo> <name> → exit code; body in $T/<name>.md, messages in $T/<name>.err
guard() { fixture > "$T/$2.md"; (cd "$T/$1" && CLAUDE_PROJECT_DIR="$T/$1" "$G" body "$T/$2.md") 2>"$T/$2.err"; echo $?; }

for r in plain dflt; do
  rc=$(guard $r $r)
  b=$T/$r.md
  if [ "$rc" = 0 ] && ! grep -q 'claude\.ai' "$b" && ! grep -q 'Generated with' "$b" && ! grep -qF "$BOT" "$b" \
     && grep -q 'A Human' "$b" && grep -q 'The invite page shows the sign-in form. See the session for nothing.' "$b" \
     && grep -q 'stripped: AI co-author line 14' "$T/$r.err"; then ok "$r: session link, generated-with and AI co-author stripped, human co-author kept"
  else ko "$r traces" "rc=$rc $(cat "$T/$r.err") :: $(cat "$b")"; fi
done
if ! grep -q '\[[ x]\]' "$T/plain.md" && grep -q 'stripped: checkbox' "$T/plain.err"; then ok "plain: checkboxes stripped"; else ko "plain checkboxes" "$(cat "$T/plain.md")"; fi
if grep -q '^- \[ \] /join/' "$T/dflt.md" && grep -q '^- \[x\] done' "$T/dflt.md"; then ok "default profile: checkboxes kept"; else ko "default checkboxes" "$(cat "$T/dflt.md")"; fi
[ "$(tail -c1 "$T/plain.md" | od -An -c | tr -d ' ')" = '\n' ] && [ -n "$(tail -n1 "$T/plain.md")" ] \
  && ok "trailing blank lines trimmed" || ko "trailing" "$(tail -3 "$T/plain.md" | od -c | tail -3)"

# a clean body stays byte-for-byte (an update must not reformat it)
printf '## A\n\n\n\ntext\n\n' > "$T/clean.md"; cp "$T/clean.md" "$T/clean.orig"
(cd "$T/plain" && CLAUDE_PROJECT_DIR="$T/plain" "$G" body "$T/clean.md") 2>"$T/clean.err"; rc=$?
if [ "$rc" = 0 ] && cmp -s "$T/clean.md" "$T/clean.orig" && grep -q 'clean: no AI traces (style=plain)' "$T/clean.err"; then ok "clean body untouched"; else ko "clean" "rc=$rc $(cat "$T/clean.err")"; fi

# the user's own email in the body → exit 4, named, not stripped
printf 'Signed in as %s.\n' "$ME" > "$T/pii.md"
(cd "$T/dflt" && CLAUDE_PROJECT_DIR="$T/dflt" "$G" body "$T/pii.md") 2>"$T/pii.err"; rc=$?
if [ "$rc" = 4 ] && grep -qF "personal-data: \"$ME\" line 1" "$T/pii.err" && grep -qF "$ME" "$T/pii.md"; then ok "own email → exit 4"; else ko "pii" "rc=$rc $(cat "$T/pii.err")"; fi

# images: a shot from the ablogin session with no check is never attached
S=$T/shots; mkdir -p "$S"; for n in a b c d; do printf 'png' > "$S/$n.png"; done
printf 'session: ablogin\n' > "$S/a.png.rec"                                   # signed-in, not checked
printf 'session: ablogin\nchecked: clean\n' > "$S/b.png.rec"                    # signed-in, checked
printf 'session: ablogin\nchecked: personal-data email in header\n' > "$S/c.png.rec"
out=$(cd "$T/dflt" && "$G" shots "$S/a.png" "$S/b.png" "$S/c.png" "$S/d.png")
if printf '%s\n' "$out" | grep -qx "blocked $S/a.png: not checked (session: ablogin) — open it, then write checked: in $S/a.png.rec" \
   && printf '%s\n' "$out" | grep -qx "attach $S/b.png" \
   && printf '%s\n' "$out" | grep -qx "blocked $S/c.png: personal-data email in header (session: ablogin)" \
   && printf '%s\n' "$out" | grep -q "^blocked $S/d.png: not checked (taken in the signed-in session)" \
   && printf '%s\n' "$out" | grep -qF "check for: $ME, Me Tester" \
   && [ "$(printf '%s\n' "$out" | grep -c '^attach ')" = 1 ]; then ok "shots: only the checked-clean image is attached"
else ko "shots" "$out"; fi

rm -rf "$T"
[ "$FAILS" = 0 ] && echo "all passed" || { echo "$FAILS failed"; exit 1; }
