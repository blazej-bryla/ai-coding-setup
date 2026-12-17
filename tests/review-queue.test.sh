#!/usr/bin/env bash
# tests/review-queue.test.sh — bin/review-queue: status heartbeat file (start, reviewing, done upsert incl. HOLD, done after triage, dismiss, end, .tmp, 7-day prune,
# malformed, paused fields, session, updated, runner); repos list/add/remove/set (v4.19.0); pause / resume / paused (v4.16.0); queue states (new, delta, ready, held, skip, later, busy, stale lock, malformed → new), review dir per PR + legacy migration, slug fallback, stack ordering, the max cap; verdict rules 1–5, the --rereview rules 1–6 (HOLD, accepted), first-match order. No network:
# the PR list comes from REVIEW_QUEUE_JSON, findings files from a temp REVIEW_QUEUE_SCRATCH. Needs jq.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RQ="$ROOT/bin/review-queue"
T=$(mktemp -d)
FAILS=0
ok() { echo "PASS  $1"; }
ko() { echo "FAIL  $1 — $2"; FAILS=$((FAILS + 1)); }

command -v jq >/dev/null || { echo "SKIP  jq missing"; exit 0; }

A=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
B=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
C=cccccccccccccccccccccccccccccccccccccccc
D=dddddddddddddddddddddddddddddddddddddddd
E=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee
O=0000000000000000000000000000000000000000

# fbody <pr> <head> <status> — a findings.md body with a summary block; status "-" omits the line
fbody() { echo "<!-- summary -->"; echo "head: $2 pr: #$1"; [ "$3" = - ] || echo "status: $3"
  echo "findings: 0"; echo "actionable: none"; echo "<!-- /summary -->"; }
# findings <slug> <pr> <head> <status> — review/pr-<N>/findings.md (v4.15.2 layout)
findings() { mkdir -p "$T/scratch/$1/review/pr-$2"; fbody "$2" "$3" "$4" >"$T/scratch/$1/review/pr-$2/findings.md"; }
# legacy <slug> <pr> <head> <status> [<name>] — the pre-v4.15.2 review/findings.md (or review/<name>)
legacy() { mkdir -p "$T/scratch/$1/review"; fbody "$2" "$3" "$4" >"$T/scratch/$1/review/${5:-findings.md}"; }
iso_ago() { date -u -v-"$1"M +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "$1 minutes ago" +%Y-%m-%dT%H:%M:%SZ; }
pr() { printf '{"number":%s,"headRefName":"%s","headRefOid":"%s","baseRefName":"%s","title":"%s"}' "$1" "$2" "$3" "$4" "$5"; }
queue() { REVIEW_QUEUE_SCRATCH="$T/scratch" REVIEW_QUEUE_JSON="$1" "$RQ" acme/widget-app ${2:+"$2"} 2>&1; }

# ---- queue ------------------------------------------------------------------------------------------------
findings abc-11 11 "$A" ready        # same head, ready  → ready
findings abc-12 12 "$O" ready        # head moved        → delta
findings abc-13 13 "$C" submitted    # same head, sent   → skip
findings abc-14 14 "$D" -            # no status line    → new (malformed)
J="[$(pr 11 feat/ABC-11-x "$A" main "Eleven"),$(pr 12 feat/abc-12 "$B" main "Twelve"),$(pr 13 abc-13 "$C" main "Thirteen"),$(pr 14 abc-14 "$D" main "Fourteen"),$(pr 15 no-key-branch "$E" main "Fifteen")]"
out=$(queue "$J" max:5)
echo "$out" | grep -qx "ready #11 slug=abc-11 head=$A base=main Eleven" && ok "same head + ready → ready (slug lowercased)" || ko "ready" "$out"
echo "$out" | grep -qx "delta 0000000..bbbbbbb #12 slug=abc-12 head=$B base=main Twelve" && ok "moved head → delta old..new" || ko "delta" "$out"
echo "$out" | grep -qx "skip #13 slug=abc-13 head=$C base=main Thirteen" && ok "same head + submitted → skip" || ko "skip" "$out"
echo "$out" | grep -qx "new #14 slug=abc-14 head=$D base=main Fourteen" && ok "malformed findings (no status) → new" || ko "malformed" "$out"
echo "$out" | grep -qx "new #15 slug=widget-app-pr-15 head=$E base=main Fifteen" && ok "no key in branch → <repo>-pr-<N>" || ko "slug fallback" "$out"
echo "$out" | tail -1 | grep -qx "queue: new 2 delta 1 ready 1 skip 1 later 0 held 0 busy 0" && ok "summary counts" || ko "summary" "$out"

# held: same head → held (listed, not counted towards max); head moved → delta as usual
findings abc-17 17 "$A" held
findings abc-18 18 "$O" held
J="[$(pr 17 abc-17 "$A" main "Seventeen"),$(pr 18 abc-18 "$B" main "Eighteen"),$(pr 19 abc-19 "$C" main "Nineteen")]"
out=$(queue "$J" max:1)
echo "$out" | grep -qx "held #17 slug=abc-17 head=$A base=main Seventeen" && ok "same head + held → held" || ko "held" "$out"
echo "$out" | grep -qx "delta 0000000..bbbbbbb #18 slug=abc-18 head=$B base=main Eighteen" && ok "held + moved head → delta" || ko "held moved" "$out"
echo "$out" | grep -q "^later #19 " && echo "$out" | tail -1 | grep -qx "queue: new 0 delta 1 ready 0 skip 0 later 1 held 1 busy 0" \
  && ok "held not counted towards max:N" || ko "held max" "$out"

# review dir per PR: two PRs of one ticket (a stack on one slug) keep separate states
findings ta-18 2971 "$A" ready
J="[$(pr 2971 ta-18-api "$A" main "Api"),$(pr 2973 ta-18-ui "$B" ta-18-api "Ui")]"
out=$(queue "$J")
echo "$out" | grep -qx "ready #2971 slug=ta-18 head=$A base=main Api" && echo "$out" | grep -qx "new #2973 slug=ta-18 head=$B base=ta-18-api Ui" \
  && ok "two PRs sharing a slug: separate states (review/pr-<N>/)" || ko "shared slug" "$out"
findings ta-18 2973 "$B" submitted
out=$(queue "$J")
echo "$out" | grep -q "^ready #2971 " && echo "$out" | grep -q "^skip #2973 " && ok "two PRs sharing a slug: each its own findings.md" || ko "shared slug 2" "$out"

# legacy migration: review/findings.md of #61 → review/pr-61/ with its findings-*.md; #62's legacy file stays
legacy abc-61 61 "$A" ready
legacy abc-61 61 "$O" submitted findings-0000000.md
legacy abc-61 62 "$O" submitted findings-1111111.md
J="[$(pr 61 abc-61-x "$A" main "Sixty-one"),$(pr 62 abc-61-y "$B" abc-61-x "Sixty-two")]"
out=$(queue "$J" max:5)
R="$T/scratch/abc-61/review"
echo "$out" | grep -qx "ready #61 slug=abc-61 head=$A base=main Sixty-one" && echo "$out" | grep -q "^new #62 " \
  && [ -f "$R/pr-61/findings.md" ] && [ -f "$R/pr-61/findings-0000000.md" ] && [ ! -e "$R/findings.md" ] \
  && [ -f "$R/findings-1111111.md" ] && [ ! -e "$R/pr-62" ] && [ "$(echo "$out" | grep -c 'moved legacy')" = 1 ] \
  && ok "migration moves only the matching PR's files, one line" || ko "migration" "$out $(find "$R")"
out=$(queue "$J" max:5)
echo "$out" | grep -q "moved legacy" && ko "second run" "$out" || { echo "$out" | grep -q "^ready #61 " && ok "second run moves nothing, state kept"; } || ko "second run state" "$out"
legacy abc-63 99 "$A" ready
out=$(queue "[$(pr 63 abc-63 "$A" main "Sixty-three")]")
echo "$out" | grep -qx "new #63 slug=abc-63 head=$A base=main Sixty-three" && [ -f "$T/scratch/abc-63/review/findings.md" ] \
  && ok "legacy file of another PR stays where it is; this PR → new" || ko "other PR legacy" "$out"

# triage lock: younger than 3 h → busy (listed, not counted towards max); older or unreadable → ignored, ' · stale lock'
findings abc-71 71 "$A" held
iso_ago 5 >"$T/scratch/abc-71/review/pr-71/.triage.lock"
mkdir -p "$T/scratch/abc-72/review/pr-72"; iso_ago 240 >"$T/scratch/abc-72/review/pr-72/.triage.lock"
mkdir -p "$T/scratch/abc-74/review/pr-74"; echo garbage >"$T/scratch/abc-74/review/pr-74/.triage.lock"
J="[$(pr 71 abc-71 "$A" main "Locked"),$(pr 72 abc-72 "$B" main "Stale"),$(pr 73 abc-73 "$C" main "Free"),$(pr 74 abc-74 "$D" main "Bad")]"
out=$(queue "$J" max:2)
echo "$out" | grep -qx "busy #71 slug=abc-71 head=$A base=main Locked" && ok "fresh lock → busy" || ko "busy" "$out"
echo "$out" | grep -qx "new #72 slug=abc-72 head=$B base=main Stale · stale lock" && ok "4-hour-old lock → processed, ' · stale lock'" || ko "stale lock" "$out"
echo "$out" | grep -qx "later #74 slug=abc-74 head=$D base=main Bad · stale lock" && ok "unreadable lock → stale" || ko "bad lock" "$out"
echo "$out" | tail -1 | grep -qx "queue: new 2 delta 0 ready 0 skip 0 later 1 held 0 busy 1" && ok "busy not counted towards max:N" || ko "busy count" "$out"
# v4.19.0: a lock names its repo; the same slug and PR number in another repo is not busy here
findings abc-75 75 "$A" held; { iso_ago 5; echo "repo: acme/other-app"; } >"$T/scratch/abc-75/review/pr-75/.triage.lock"
findings abc-76 76 "$A" held; { iso_ago 5; echo "repo: Acme/Widget-App"; } >"$T/scratch/abc-76/review/pr-76/.triage.lock"
out=$(queue "[$(pr 75 abc-75 "$A" main "Other repo's lock"),$(pr 76 abc-76 "$A" main "Our lock")]" max:2)
echo "$out" | grep -qx "held #75 slug=abc-75 head=$A base=main Other repo's lock" && ok "lock of another repo, same PR number → not busy, no stale note" || ko "lock other repo" "$out"
echo "$out" | grep -qx "busy #76 slug=abc-76 head=$A base=main Our lock" && ok "lock naming this repo (any case) → busy" || ko "lock this repo" "$out"
out=$(REVIEW_QUEUE_SCRATCH="$T/scratch" REVIEW_QUEUE_JSON="[$(pr 75 abc-75 "$A" main "Theirs")]" "$RQ" acme/other-app 2>&1)
echo "$out" | grep -q "^busy #75 " && ok "the same lock is busy in the repo it names" || ko "lock named repo" "$out"

# stack ordering: 10 on 20 on 30 (base = the other's head), 25 independent → each after its base, then by number
J="[$(pr 20 abc-20 "$A" abc-30 "Top"),$(pr 30 abc-30 "$B" main "Bottom"),$(pr 25 abc-25 "$C" main "Other"),$(pr 10 abc-10 "$D" abc-20 "Very top")]"
out=$(queue "$J" max:9 | sed -n 's/^new #\([0-9]*\).*/\1/p' | tr '\n' ' ')
[ "$out" = "25 30 20 10 " ] && ok "stack order: bottom before stacked, then by number ($out)" || ko "stack order" "$out"

# max cap: new/delta beyond N → later; ready/skip are not counted against N; default N=2
findings abc-41 41 "$A" ready
J="[$(pr 40 abc-40 "$A" main "a"),$(pr 41 abc-41 "$A" main "b"),$(pr 42 abc-42 "$A" main "c"),$(pr 43 abc-43 "$A" main "d")]"
out=$(queue "$J")
st=$(echo "$out" | awk '{print $1 $2}' | tr '\n' ' ')
[ "$st" = "new#40 ready#41 new#42 later#43 queue:new " ] && echo "$out" | tail -1 | grep -qx "queue: new 2 delta 0 ready 1 skip 0 later 1 held 0 busy 0" \
  && ok "default max 2: third new → later" || ko "max cap" "$out"
out=$(queue "$J" max:1)
echo "$out" | grep -q "^later #42 " && ok "max:1 → second new is later" || ko "max:1" "$out"

# gh failure → exit 2 with its lines (stub gh on PATH, no REVIEW_QUEUE_JSON)
mkdir -p "$T/bin"; printf '#!/bin/sh\necho "gh: boom" >&2\nexit 1\n' >"$T/bin/gh"; chmod +x "$T/bin/gh"
out=$(PATH="$T/bin:$PATH" REVIEW_QUEUE_SCRATCH="$T/scratch" "$RQ" acme/widget-app 2>&1); rc=$?
[ "$rc" = 2 ] && echo "$out" | grep -q "gh: boom" && ok "gh failure → exit 2 with its output" || ko "gh failure" "rc=$rc $out"

# ---- verdict ----------------------------------------------------------------------------------------------
# vf <name> <actionable lines…> — a findings file with those actionable lines
vf() {
  local f="$T/$1.md"; shift
  { echo "<!-- summary -->"; echo "head: $A pr: #1"; echo "status: ready"; echo "findings: $#"; echo "actionable:"
    for l in "$@"; do echo "$l"; done; echo "<!-- /summary -->"; echo; echo "## #1 x"; } >"$f"
  echo "$f"
}
V() { local f=$1; shift; "$RQ" verdict "$f" "$@" 2>&1; }
base() { echo --lines 100 --draft n --checks green --auth n --shared n; }

BLK=$(vf blk "- #1 issue (blocking, proven) src/a.ts:1 — breaks AC" "- #2 issue (proven) src/b.ts:2 — bug" \
  "- #3 suggestion (proven) src/c.ts:3 — tidy" "- #4 issue (plausible) src/d.ts:4 — maybe")
out=$(V "$BLK" $(base))
[ "$out" = "verdict: REQUEST_CHANGES — blocking finding #1
post: 1,2" ] && ok "rule 1: blocking → REQUEST_CHANGES, post proven blocking + issue" || ko "rule 1" "$out"
out=$(V "$BLK" --lines 100 --draft y --checks pending --auth n --shared n)
echo "$out" | head -1 | grep -q "^verdict: REQUEST_CHANGES" && ok "first match: blocking beats pending" || ko "blocking vs pending" "$out"

ISS=$(vf iss "- #1 issue (proven) src/a.ts:1 — bug" "- #2 suggestion (proven) src/b.ts:2 — tidy" \
  "- #3 nitpick (proven) src/c.ts:3 — name" "- #4 question (proven) src/d.ts:4 — why" "- #5 suggestion (unverified) src/e.ts:5 — maybe")
out=$(V "$ISS" --lines 100 --draft n --checks pending --auth n --shared n)
[ "$out" = "verdict: DEFER — CI checks pending
post: none" ] && ok "rule 2: pending → DEFER, post none" || ko "rule 2" "$out"
out=$(V "$ISS" --lines 100 --draft y --checks pending --auth n --shared n)
echo "$out" | head -1 | grep -q "^verdict: DEFER" && ok "first match: pending beats draft" || ko "pending vs draft" "$out"
out=$(V "$ISS" $(base))
[ "$out" = "verdict: COMMENT — proven issue #1
post: 1,2" ] && ok "rule 3: proven issue → COMMENT, post issue + suggestion (no nitpick/question/unverified)" || ko "rule 3" "$out"

SUG=$(vf sug "- #1 suggestion (proven) src/a.ts:1 — tidy" "- #2 nitpick (proven) src/b.ts:2 — name")
for c in "draft y:draft PR" "checks red:CI red" "lines 900:900 changed lines > 500" "auth y:touches auth" "shared y:touches a shared module"; do
  flag=${c%%:*}; why=${c#*:}
  args=$(base | sed "s/--${flag%% *} [^ ]*/--$flag/")
  out=$(V "$SUG" $args)
  [ "$out" = "verdict: COMMENT — no approve: $why
post: 1" ] && ok "rule 4: --$flag → COMMENT naming '$why'" || ko "rule 4 $flag" "$out"
done
out=$(V "$SUG" $(base))
[ "$out" = "verdict: APPROVE — no blocking or proven issue, no approve blocker
post: 1" ] && ok "rule 5: clean → APPROVE, post proven suggestions" || ko "rule 5" "$out"

PLA=$(vf pla "- #1 issue (plausible) src/a.ts:1 — maybe" "- #2 issue (unverified) src/b.ts:2 — maybe" "- #3 thought (proven) src/c.ts:3 — idea")
out=$(V "$PLA" $(base))
[ "$out" = "verdict: APPROVE — no blocking or proven issue, no approve blocker
post: none" ] && ok "only plausible/unverified issues → APPROVE, post none" || ko "only plausible" "$out"

NONE=$(vf none); sed -i.bak 's/^actionable:$/actionable: none/' "$NONE"
out=$(V "$NONE" $(base))
echo "$out" | head -1 | grep -q "^verdict: APPROVE" && echo "$out" | grep -qx "post: none" && ok "actionable: none → APPROVE" || ko "none" "$out"

# ---- verdict --rereview y (REREVIEW_RULE4=drop in bin/review-queue) ----------------------------------------
# vr <name> <carried line | -> <actionable lines…> — a re-review findings file; "-" omits the carried line
vr() {
  local f="$T/$1.md" c=$2; shift 2
  { echo "<!-- summary -->"; echo "head: $A pr: #1"; echo "status: ready"; [ "$c" = - ] || echo "$c"
    echo "findings: $#"; echo "actionable:"; for l in "$@"; do echo "$l"; done; echo "<!-- /summary -->"; } >"$f"
  echo "$f"
}
RR() { local f=$1; shift; V "$f" "$@" --rereview y; }

RFIX=$(vr rfix "carried: fixed 3 · not fixed 0 · obsolete 1 · disputed 0" "- #1 suggestion (proven) src/a.ts:1 — tidy")
out=$(RR "$RFIX" $(base))
[ "$out" = "verdict: APPROVE — previous points fixed, no blocking or proven issue
post: 1" ] && ok "rereview 6: all fixed → APPROVE, post new proven suggestion" || ko "rereview approve" "$out"
for fl in "--shared y" "--auth y" "--lines 900"; do
  args=$(base | sed "s/${fl%% *} [^ ]*/$fl/")
  out=$(RR "$RFIX" $args)
  echo "$out" | head -1 | grep -q "^verdict: APPROVE" && ok "rereview 5 (drop): $fl does not block APPROVE" || ko "rereview drop $fl" "$out"
done
out=$(V "$RFIX" --lines 100 --draft n --checks green --auth n --shared y)
echo "$out" | head -1 | grep -qx "verdict: COMMENT — no approve: touches a shared module" && ok "same file without --rereview: --shared y still blocks" || ko "rereview n shared" "$out"
for c in "draft y:draft PR" "checks red:CI red"; do
  flag=${c%%:*}; why=${c#*:}
  out=$(RR "$RFIX" $(base | sed "s/--${flag%% *} [^ ]*/--$flag/"))
  [ "$out" = "verdict: COMMENT — no approve: $why
post: 1" ] && ok "rereview 5: --$flag still blocks → COMMENT" || ko "rereview 5 $flag" "$out"
done

RNF=$(vr rnf "carried: fixed 1 · not fixed 1 · obsolete 0 · disputed 0" \
  "- #1 issue (proven) src/a.ts:1 — bug [carried: not fixed]" "- #2 suggestion (proven) src/b.ts:2 — tidy")
out=$(RR "$RNF" $(base))
[ "$out" = "verdict: COMMENT — proven issue #1
post: 2" ] && ok "rereview 4: carried not-fixed issue → COMMENT, carried not posted" || ko "rereview 4" "$out"

RDIS=$(vr rdis "carried: fixed 1 · not fixed 0 · obsolete 0 · disputed 1" \
  "- #1 issue (proven) src/a.ts:1 — bug [carried: disputed]" "- #2 issue (proven) src/b.ts:2 — new bug")
out=$(RR "$RDIS" $(base))
[ "$out" = "verdict: HOLD — disputed point, needs the reviewer
post: none" ] && ok "rereview 3: disputed → HOLD, post none (beats proven issue)" || ko "rereview 3" "$out"
out=$(RR "$RDIS" --lines 100 --draft y --checks red --auth n --shared n)
echo "$out" | head -1 | grep -qx "verdict: HOLD — disputed point, needs the reviewer" && ok "rereview first match: HOLD beats draft / red CI" || ko "HOLD vs rule 5" "$out"
out=$(RR "$RDIS" --lines 100 --draft n --checks pending --auth n --shared n)
[ "$out" = "verdict: DEFER — CI checks pending
post: none" ] && ok "rereview first match: pending beats disputed" || ko "pending vs disputed" "$out"
RDM=$(vr rdm - "- #1 question (plausible) src/a.ts:1 — why [carried: disputed]")
out=$(RR "$RDM" $(base))
echo "$out" | head -1 | grep -qx "verdict: HOLD — disputed point, needs the reviewer" && ok "rereview: disputed marker without carried line → HOLD" || ko "disputed marker" "$out"

RACC=$(vr racc "carried: fixed 3 · not fixed 0 · obsolete 0 · disputed 0 · accepted 1" "- #1 suggestion (proven) src/a.ts:1 — tidy")
out=$(RR "$RACC" $(base))
[ "$out" = "verdict: APPROVE — previous points fixed or accepted, no blocking or proven issue
post: 1" ] && ok "rereview 6: all fixed + accepted → APPROVE" || ko "accepted approve" "$out"
RACM=$(vr racm "carried: fixed 3 · not fixed 0 · obsolete 0 · disputed 0 · accepted 1" "- #1 issue (proven) src/a.ts:1 — gateway [carried: accepted]")
out=$(RR "$RACM" $(base))
echo "$out" | head -1 | grep -q "^verdict: APPROVE" && ok "rereview: a [carried: accepted] line counts as resolved" || ko "accepted marker" "$out"
RDBL=$(vr rdbl "carried: fixed 0 · not fixed 0 · obsolete 0 · disputed 1 · accepted 0" "- #1 issue (blocking, proven) src/a.ts:1 — breaks AC [carried: disputed]")
out=$(RR "$RDBL" $(base))
[ "$out" = "verdict: HOLD — disputed blocking point, needs the reviewer
post: none" ] && ok "rereview: disputed blocking alone → HOLD, never REQUEST_CHANGES" || ko "blocking disputed" "$out"
out=$(RR "$RDBL" --lines 100 --draft n --checks pending --auth n --shared n)
echo "$out" | head -1 | grep -qx "verdict: DEFER — CI checks pending" && ok "rereview: pending beats a disputed blocking HOLD" || ko "pending vs disputed blocking" "$out"
RDBN=$(vr rdbn "carried: fixed 0 · not fixed 0 · obsolete 0 · disputed 1 · accepted 0" \
  "- #1 issue (blocking, proven) src/a.ts:1 — breaks AC [carried: disputed]" "- #2 issue (blocking, proven) src/b.ts:2 — new break")
out=$(RR "$RDBN" --lines 100 --draft n --checks pending --auth n --shared n)
[ "$out" = "verdict: REQUEST_CHANGES — blocking finding #2
post: 2" ] && ok "rereview: disputed blocking + new blocking → REQUEST_CHANGES on the new one, post it only" || ko "disputed + new blocking" "$out"

RBLK=$(vr rblk "carried: fixed 0 · not fixed 1 · obsolete 0 · disputed 1" \
  "- #1 issue (blocking, proven) src/a.ts:1 — breaks AC [carried: not fixed]" "- #2 issue (proven) src/b.ts:2 — new bug")
out=$(RR "$RBLK" --lines 100 --draft n --checks pending --auth n --shared n)
[ "$out" = "verdict: REQUEST_CHANGES — blocking finding #1
post: 2" ] && ok "rereview 1: carried blocking → REQUEST_CHANGES (beats pending, disputed), carried not posted" || ko "rereview 1" "$out"

out=$(RR "$SUG" --lines 100 --draft n --checks green --auth n --shared y)
echo "$out" | head -1 | grep -q "^verdict: APPROVE" && ok "rereview: no carried line → counts zero" || ko "no carried line" "$out"
for f in "$BLK" "$ISS" "$SUG" "$PLA"; do
  [ "$(V "$f" $(base))" = "$(V "$f" $(base) --rereview n)" ] || ko "--rereview n differs" "$f"
done; ok "--rereview n = no flag on the existing fixtures"
V "$SUG" $(base) --rereview x >/dev/null; [ $? = 2 ] && ok "--rereview x → usage, exit 2" || ko "rereview usage" "exit not 2"

printf 'no summary here\n' >"$T/bad.md"
V "$T/bad.md" $(base) >/dev/null; [ $? = 2 ] && ok "no summary block → exit 2" || ko "bad file" "exit not 2"
V "$SUG" --lines 100 --draft n >/dev/null; [ $? = 2 ] && ok "missing flags → usage, exit 2" || ko "usage" "exit not 2"

# ---- status (heartbeat file) -------------------------------------------------------------------------------
RUN="$T/run"
ST() { env -u HC_TERMINAL_ID -u REVIEW_LOOP_SESSION REVIEW_LOOP_RUN="$RUN" "$RQ" status acme/widget-app "$@"; }
SF="$RUN/acme__widget-app.json"
J() { jq -c "$1" "$SF"; }
ISO='^"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z"$'

printf 'new #5 slug=abc-5 head=x base=main T\nqueue: new 1 delta 2 ready 3 skip 4 later 5 held 6 busy 7\n' >"$T/q.out"
ST start "$T/q.out" && [ -f "$SF" ] && [ "$(J .repo)" = '"acme/widget-app"' ] \
  && [ "$(J .queue)" = '{"new":1,"delta":2,"ready":3,"skip":4,"later":5,"held":6,"busy":7}' ] \
  && [ "$(J '[.sweep_ended, .running]')" = '[null,null]' ] && J .sweep_started | grep -Eq "$ISO" \
  && ok "status start: repo, queue counts, sweep_started, ended/running null" || ko "status start" "$(cat "$SF" 2>&1)"
# v4.19.0: updated on every write; runner from REVIEW_LOOP_RUNNER on start, dropped by a start without it
J .updated | grep -Eq "$ISO" && [ "$(J 'has("runner")')" = false ] && ok "status: updated set; no runner without REVIEW_LOOP_RUNNER" || ko "updated" "$(cat "$SF")"
REVIEW_LOOP_RUNNER=launchd ST start "$T/q.out" && [ "$(J .runner)" = '"launchd"' ] && ST end && [ "$(J .runner)" = '"launchd"' ] \
  && ok "status start: runner launchd, kept by end" || ko "runner" "$(cat "$SF")"
REVIEW_LOOP_RUNNER='x;y' ST start "$T/q.out" 2>/dev/null && [ "$(J 'has("runner")')" = false ] && ok "status start: an unsafe runner is not written" || ko "runner unsafe" "$(cat "$SF")"
ST pr 12 reviewing 2/3 && [ "$(J '.running | [.pr, .i, .n]')" = '[12,2,3]' ] && J .running.since | grep -Eq "$ISO" \
  && ok "status pr reviewing: running {pr, i, n, since}" || ko "status reviewing" "$(cat "$SF")"
ST pr 12 done COMMENT "no approve: touches auth" https://example.test/r/1 needs-you \
  && [ "$(J '.results["12"] | [.event, .reason, .url, .fixed, .needs_you]')" = '["COMMENT","no approve: touches auth","https://example.test/r/1",null,true]' ] \
  && [ "$(J .running)" = null ] && ok "status pr done: result recorded, needs-you, running cleared" || ko "status done" "$(cat "$SF")"
ST pr 12 done APPROVE "previous points fixed" - fixed 2/3 \
  && [ "$(J '.results["12"] | [.event, .url, .fixed, .needs_you]')" = '["APPROVE",null,"2/3",false]' ] \
  && [ "$(J '.results | length')" = 1 ] && ok "status pr done again: upsert replaces, '-' → null url, fixed a/b" || ko "status upsert" "$(cat "$SF")"
ST pr 14 done HOLD "disputed point, needs the reviewer" - needs-you \
  && [ "$(J '.results["14"] | [.event, .reason, .url, .needs_you]')" = '["HOLD","disputed point, needs the reviewer",null,true]' ] \
  && ok "status pr done HOLD … - needs-you accepted" || ko "status HOLD" "$(cat "$SF")"
ST pr 14 done COMMENT "submitted after triage" https://example.test/r/14 \
  && [ "$(J '.results["14"] | [.event, .reason, .url, .needs_you]')" = '["COMMENT","submitted after triage","https://example.test/r/14",false]' ] \
  && ok "status done after triage replaces a HOLD, needs_you false" || ko "status after triage" "$(cat "$SF")"
ST pr 15 done HOLD "disputed point, needs the reviewer" - needs-you
at15=$(J '.results["15"].at')
ST dismiss 15 && [ "$(J '.results["15"] | [.event, .reason, .url, .needs_you]')" = '["HOLD","disputed point, needs the reviewer · dismissed",null,false]' ] \
  && [ "$(J '.results["15"].at')" = "$at15" ] && ok "status dismiss: result kept, needs_you false, reason · dismissed" || ko "dismiss" "$(cat "$SF")"
ST dismiss 15 && [ "$(J '.results["15"].reason')" = '"disputed point, needs the reviewer · dismissed"' ] && ok "status dismiss twice: suffix once" || ko "dismiss twice" "$(J .results)"
ST dismiss 404 2>/dev/null; [ $? = 2 ] && ok "status dismiss without a result → exit 2" || ko "dismiss missing" "exit not 2"
ST dismiss x 2>/dev/null; [ $? = 2 ] && ok "status dismiss x → usage" || ko "dismiss usage" "exit not 2"
jq 'del(.results["14"]) | del(.results["15"])' "$SF" >"$T/h.json" && mv "$T/h.json" "$SF"
ST end && J .sweep_ended | grep -Eq "$ISO" && ok "status end: sweep_ended set" || ko "status end" "$(cat "$SF")"
ls -a "$RUN" | grep -q tmp && ko "status atomic" "a .tmp file is left" || ok "status: written via .tmp + mv, nothing left behind"
ST start "$T/q.out" && [ "$(J '.results | keys')" = '["12"]' ] && [ "$(J .sweep_ended)" = null ] \
  && ok "status start: results kept from the previous file" || ko "status keep" "$(cat "$SF")"

# 7-day pruning: an 8-day-old result and one without a readable time go; a 6-day-old one stays
old=$(date -u -v-8d +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d '8 days ago' +%Y-%m-%dT%H:%M:%SZ)
recent=$(date -u -v-6d +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d '6 days ago' +%Y-%m-%dT%H:%M:%SZ)
jq --arg o "$old" --arg r "$recent" '.results += {"1": {event: "APPROVE", at: $o}, "2": {event: "APPROVE", at: $r}, "3": {event: "APPROVE", at: "yesterday"}}' \
  "$SF" >"$T/p.json" && mv "$T/p.json" "$SF"
ST end && [ "$(J '.results | keys')" = '["12","2"]' ] && ok "status: results older than 7 days (or undated) dropped on write" || ko "status prune" "$(J .results)"

printf '{not json' >"$SF"
err=$(ST pr 9 done DEFER "CI checks pending" - 2>&1 >/dev/null); rc=$?
[ $rc = 0 ] && echo "$err" | grep -q "malformed" && [ "$(J '.results | keys')" = '["9"]' ] && [ "$(J .repo)" = '"acme/widget-app"' ] \
  && ok "status: malformed file → fresh start, said on stderr" || ko "status malformed" "rc=$rc err=$err"
ST start "$T/missing.out" 2>/dev/null && [ "$(J .queue)" = '{"new":0,"delta":0,"ready":0,"skip":0,"later":0,"held":0,"busy":0}' ] \
  && ok "status start without a queue line: counts 0, still a heartbeat" || ko "status no queue" "$(cat "$SF")"
ST pr x reviewing 1/2 2>/dev/null; [ $? = 2 ] && ok "status pr x → usage, exit 2" || ko "status usage" "exit not 2"
ST pr 3 done APPROVE "r" - bogus 2>/dev/null; [ $? = 2 ] && ok "status done with an unknown flag → usage, exit 2" || ko "status flag usage" "exit not 2"


# ---- pause / resume / paused (v4.16.0) ----------------------------------------------------------------------
RQP() { env -u HC_TERMINAL_ID -u REVIEW_LOOP_SESSION REVIEW_LOOP_RUN="$RUN" "$RQ" "$@"; }
PF="$RUN/acme__widget-app.pause"
ST start "$T/q.out" && [ "$(J '[.paused, .paused_since]')" = '[false,null]' ] && [ "$(J 'has("session")')" = false ] \
  && ok "status start: paused false, paused_since null, no session field without an id" || ko "status paused fields" "$(cat "$SF")"
RQP paused acme/widget-app >/dev/null; [ $? = 1 ] && ok "paused: not paused → exit 1" || ko "paused exit" "not 1"
out=$(RQP pause acme/widget-app) && [ -f "$PF" ] && head -1 "$PF" | grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$' \
  && echo "$out" | grep -q '^paused since ' && ok "pause: creates <owner>__<repo>.pause with one ISO time" || ko "pause file" "$out"
ls -a "$RUN" | grep -q 'pause.tmp' && ko "pause atomic" "a .tmp file is left" || ok "pause: no .tmp left"
[ "$(J .paused)" = true ] && [ "$(J .paused_since)" = "\"$(head -1 "$PF")\"" ] \
  && ok "pause: re-stamps the heartbeat (paused true, paused_since = the file's time)" || ko "pause restamp" "$(cat "$SF")"
t0=$(head -1 "$PF"); printf '2026-01-01T00:00:00Z\n' >"$PF"; RQP pause acme/widget-app >/dev/null
[ "$(head -1 "$PF")" = 2026-01-01T00:00:00Z ] && ok "pause again: keeps the first time" || ko "pause twice" "$(cat "$PF")"
ST end && [ "$(J .paused_since)" = '"2026-01-01T00:00:00Z"' ] && ok "status end: paused fields from the file" || ko "end paused" "$(cat "$SF")"
RQP paused acme/widget-app | grep -qx 'paused since 2026-01-01T00:00:00Z' && ok "paused: prints the time, exit 0" || ko "paused print" "-"
RQP resume acme/widget-app >/dev/null && [ ! -f "$PF" ] && [ "$(J '[.paused, .paused_since]')" = '[false,null]' ] \
  && ok "resume: removes the file, heartbeat paused false" || ko "resume" "$(cat "$SF")"
RQP resume acme/widget-app >/dev/null && ok "resume when not paused: exit 0" || ko "resume idempotent" "exit not 0"
for bad in -acme/widget-app acme/-widget-app .acme/x acme 'acme/a b' acme/x/y; do
  RQP pause "$bad" >/dev/null 2>&1; rc=$?
  [ $rc = 2 ] && [ ! -e "$RUN/${bad%%/*}__${bad#*/}.pause" ] || ko "pause refuses '$bad'" "rc=$rc"
done; ok "pause / resume / status refuse a repo starting with - or ., without owner/name, or with a space"
env -u HC_TERMINAL_ID REVIEW_LOOP_RUN="$RUN" "$RQ" status -x/y end >/dev/null 2>&1; [ $? = 2 ] && ok "status -x/y → usage" || ko "status -x" "not 2"
# session: REVIEW_LOOP_SESSION wins, else HC_TERMINAL_ID; kept by other writes; dropped by a start without one
env -u REVIEW_LOOP_SESSION HC_TERMINAL_ID=t8k REVIEW_LOOP_RUN="$RUN" "$RQ" status acme/widget-app start "$T/q.out" \
  && [ "$(J .session)" = '"t8k"' ] && ok "status start: session from HC_TERMINAL_ID" || ko "session hc" "$(cat "$SF")"
ST pr 3 reviewing 1/1 && [ "$(J .session)" = '"t8k"' ] && ok "status pr: session kept" || ko "session kept" "$(cat "$SF")"
REVIEW_LOOP_SESSION=t9a HC_TERMINAL_ID=t8k REVIEW_LOOP_RUN="$RUN" "$RQ" status acme/widget-app start - 2>"$T/e" \
  && [ "$(J .session)" = '"t9a"' ] && [ ! -s "$T/e" ] && [ "$(J .queue.new)" = 0 ] \
  && ok "status start -: empty queue, no stderr; REVIEW_LOOP_SESSION wins" || ko "start -" "$(cat "$SF") $(cat "$T/e")"
REVIEW_LOOP_SESSION='t1;rm' REVIEW_LOOP_RUN="$RUN" "$RQ" status acme/widget-app start - 2>/dev/null && [ "$(J 'has("session")')" = false ] \
  && ok "status start: an unsafe session id is not written" || ko "session unsafe" "$(cat "$SF")"
ST start - && [ "$(J 'has("session")')" = false ] && ok "status start without an id: session dropped" || ko "session drop" "$(cat "$SF")"

# ---- repos (v4.19.0) --------------------------------------------------------------------------------------------
RR="$T/rrun"
R() { REVIEW_LOOP_RUN="$RR" "$RQ" repos "$@"; }
RJ() { jq -c "$1" "$RR/repos.json"; }
[ -z "$(R list)" ] && ok "repos list: no file → nothing" || ko "repos list empty" "$(R list)"
R add acme/widget-app >/dev/null && [ "$(RJ '.repos | map([.repo, .auto, .max])')" = '[["acme/widget-app",false,3]]' ] \
  && RJ '.repos[0].added' | grep -Eq "$ISO" && [ -f "$RR/acme__widget-app.pause" ] \
  && ok "repos add: noauto, max:3, added time, starts paused" || ko "repos add" "$(cat "$RR/repos.json" 2>&1)"
R add acme/api auto max:5 >/dev/null && [ "$(RJ '.repos[1] | [.repo, .auto, .max]')" = '["acme/api",true,5]' ] \
  && ok "repos add auto max:5" || ko "repos add opts" "$(cat "$RR/repos.json")"
REVIEW_LOOP_RUN="$RR" "$RQ" resume acme/widget-app >/dev/null
out=$(R add acme/widget-app auto); [ "$out" = "already listed: acme/widget-app" ] && [ "$(RJ '.repos | length')" = 2 ] \
  && [ "$(RJ '.repos[0].auto')" = false ] && [ ! -f "$RR/acme__widget-app.pause" ] \
  && ok "repos add again: idempotent (unchanged, not re-paused)" || ko "repos add idempotent" "$out $(cat "$RR/repos.json")"
R set acme/widget-app auto >/dev/null && R set acme/widget-app max:7 >/dev/null \
  && [ "$(RJ '.repos[0] | [.auto, .max]')" = '[true,7]' ] && ok "repos set auto, max:7" || ko "repos set" "$(cat "$RR/repos.json")"
R set acme/widget-app noauto >/dev/null && [ "$(RJ '.repos[0].auto')" = false ] && ok "repos set noauto" || ko "repos noauto" "$(cat "$RR/repos.json")"
[ "$(R list | cut -f1-3 | tr '\t' ' ')" = "acme/widget-app noauto max:7
acme/api auto max:5" ] && ok "repos list: repo, auto|noauto, max:N" || ko "repos list" "$(R list)"
for bad in "set acme/widget-app max:0" "set acme/widget-app max:21" "set acme/widget-app sometimes" "set acme/nope auto" \
           "add acme/x max:abc" "add acme/x maybe" "remove acme/nope" "add -x/y" "add acme/-y" "add .x/y" "add acme" "frob"; do
  R $bad >/dev/null 2>&1; [ $? = 2 ] || ko "repos refuse '$bad'" "exit not 2"
done; ok "repos: bad max, unknown option, unlisted repo, a repo starting with - or ., no owner → exit 2"
[ ! -f "$RR/-x__y.pause" ] && [ "$(RJ '.repos | length')" = 2 ] && ok "repos: a refused add writes nothing" || ko "refused add wrote" "$(ls "$RR")"
R remove acme/api >/dev/null && [ "$(RJ '.repos | map(.repo)')" = '["acme/widget-app"]' ] && ok "repos remove" || ko "repos remove" "$(cat "$RR/repos.json")"
ls -a "$RR" | grep -q tmp && ko "repos atomic" "a .tmp file is left" || ok "repos: written via .tmp + mv, nothing left behind"
echo '{"repos": "nope"}' >"$RR/repos.json"
R add acme/z >/dev/null 2>&1; rc=$?; R list >/dev/null 2>&1; rc2=$?
[ "$rc" = 2 ] && [ "$rc2" = 2 ] && [ "$(cat "$RR/repos.json")" = '{"repos": "nope"}' ] \
  && ok "repos: malformed file → exit 2, never overwritten" || ko "repos malformed" "$rc $rc2 $(cat "$RR/repos.json")"

rm -rf "$T"
[ "$FAILS" = 0 ]
