#!/usr/bin/env bash
# tests/review-loop-tick.test.sh — bin/review-loop-tick (v4.19.1): paused skip (touch), no checkout (ERROR once an
# hour), empty queue (no Claude, heartbeat with runner launchd), work (one background Claude call: args incl.
# --add-dir, cwd, log, running heartbeat first), held lock skip (touch), stale lock takeover, Claude failing / timing
# out / exiting 0 without a sweep (ERROR + end, lock released), sign-in failure reason, two repos started together
# (the tick exits first), keychain token (exported to claude only, never logged), --dry-run writes nothing.
# Stubs: claude (records argv + cwd; as a sweep writes status start/end), wfprofile (paths from a file), security
# (prints $STUB_TOKEN), review-queue (queue mode prints a canned file; everything else is the real
# bin/review-queue). Needs jq.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TICK="$ROOT/bin/review-loop-tick"
T=$(mktemp -d)
FAILS=0
ok() { echo "PASS  $1"; }
ko() { echo "FAIL  $1 — $2"; FAILS=$((FAILS + 1)); }
command -v jq >/dev/null || { echo "SKIP  jq missing"; exit 0; }

S="$T/stub"; mkdir -p "$S" "$T/co/app" "$T/co/api"
cat >"$S/claude" <<'EOF'
#!/usr/bin/env bash
{ printf 'cwd=%s\n' "$PWD"; for a in "$@"; do printf 'arg=%s\n' "$a"; done; printf 'runner=%s\n' "${REVIEW_LOOP_RUNNER:-}"; } >>"$STUB/claude.calls"
printf '%s\n' "${CLAUDE_CODE_OAUTH_TOKEN:-<none>}" >>"$STUB/claude.token"
repo=$(printf '%s' "$2" | sed -n 's|.*loop https://github.com/\([^ ]*\) .*|\1|p')
echo "claude stub output"
case "${STUB_CLAUDE:-ok}" in
  fail) echo "Error: something broke in the review" >&2; exit 1 ;;
  sleep) sleep 30 ;;
  slow) sleep 3 ;;
  noop) echo "I need permission to read ~/.agents/skills/deep-review/SKILL.md"; exit 0 ;;
  auth) echo "Invalid API key · Please run /login"; exit 1 ;;
esac
"$REVIEW_LOOP_RQ" status "$repo" start - >/dev/null; "$REVIEW_LOOP_RQ" status "$repo" end >/dev/null
exit 0
EOF
cat >"$S/security" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$STUB/security.calls"
[ -n "${STUB_TOKEN:-}" ] || { echo "security: The specified item could not be found in the keychain." >&2; exit 44; }
echo "$STUB_TOKEN"
EOF
cat >"$S/wfprofile" <<'EOF'
#!/usr/bin/env bash
[ "$1" = --repo-path ] || exit 2
p=$(awk -v r="$2" '$1 == r { print $2 }' "$STUB/paths")
[ -n "$p" ] && { echo "$p"; exit 0; }
echo "wfprofile: no profile knows $2" >&2; exit 1
EOF
cat >"$S/review-queue" <<EOF
#!/usr/bin/env bash
case "\$1" in
  */*) echo "\$1 \$2" >>"\$STUB/rq.calls"; f="\$STUB/\${1%%/*}__\${1#*/}.q"; [ -f "\$f" ] || { echo "gh: boom" >&2; exit 2; }; cat "\$f" ;;
  *) exec "$ROOT/bin/review-queue" "\$@" ;;
esac
EOF
chmod +x "$S"/*

RUN="$T/run"
reset() { rm -rf "$RUN" "$S"/*.q "$S"/*.calls "$S"/claude.token; mkdir -p "$RUN"; : >"$S/paths"; }
repos() { REVIEW_LOOP_RUN="$RUN" "$ROOT/bin/review-queue" repos "$@" >/dev/null; }
tick() { STUB="$S" REVIEW_LOOP_RUN="$RUN" REVIEW_LOOP_CLAUDE="$S/claude" REVIEW_LOOP_RQ="$S/review-queue" \
  REVIEW_LOOP_WFPROFILE="$S/wfprofile" REVIEW_LOOP_SECURITY="$S/security" REVIEW_LOOP_TIMEOUT="${TO:-60}" "$TICK" "$@" 2>&1; }
# settle: wait (≤ 30 s) until every background run released its lock
settle() { local i=0; while ls -d "$RUN"/*.lock >/dev/null 2>&1; do i=$((i + 1)); [ "$i" -gt 300 ] && return 1; sleep 0.1; done; sleep 0.2; }
tickw() { tick "$@"; settle; }
H() { jq -c "$2" "$RUN/$1.json"; }
EMPTY="queue: new 0 delta 0 ready 0 skip 2 later 0 held 0 busy 0"
DELTA="delta 1111111..2222222 #9 slug=abc-9 head=x base=main T
queue: new 0 delta 1 ready 0 skip 0 later 0 held 0 busy 0"

# paused → touch only
reset; repos add acme/app
out=$(tick); [ ! -f "$S/claude.calls" ] && [ ! -f "$S/rq.calls" ] && [ "$(H acme__app .paused)" = true ] \
  && echo "$out" | grep -q "acme/app: paused" && ok "paused: no queue, no Claude; heartbeat touched (paused true)" || ko "paused" "$out"

# no checkout → ERROR once an hour
reset; repos add acme/app; REVIEW_LOOP_RUN="$RUN" "$ROOT/bin/review-queue" resume acme/app >/dev/null
out=$(tick); [ "$(H acme__app '.results["0"] | [.event, .reason]')" = '["ERROR","no local checkout"]' ] && [ ! -f "$S/rq.calls" ] \
  && ok "no checkout: ERROR \"no local checkout\" as PR 0, queue not read" || ko "no checkout" "$out"
at=$(H acme__app '.results["0"].at'); sleep 1
out=$(tick); [ "$(H acme__app '.results["0"].at')" = "$at" ] && echo "$out" | grep -q "within the hour" \
  && ok "no checkout: not written again within the hour" || ko "no checkout hourly" "$out"

# empty queue → no Claude, start + end with runner launchd
reset; repos add acme/app; REVIEW_LOOP_RUN="$RUN" "$ROOT/bin/review-queue" resume acme/app >/dev/null
echo "acme/app $T/co/app" >"$S/paths"; echo "$EMPTY" >"$S/acme__app.q"
out=$(tick); [ ! -f "$S/claude.calls" ] && [ "$(H acme__app '[.runner, .queue.skip, (.sweep_ended != null), .paused]')" = '["launchd",2,true,false]' ] \
  && [ "$(cat "$S/rq.calls")" = "acme/app max:3" ] && [ ! -d "$RUN/acme__app.lock" ] \
  && ok "empty queue: no Claude; heartbeat start + end, runner launchd; lock released" || ko "empty" "$out $(cat "$RUN/acme__app.json" 2>&1)"
# ready without auto is not work; with auto it is
printf 'ready #3 slug=abc-3 head=x base=main T\nqueue: new 0 delta 0 ready 1 skip 0 later 0 held 0 busy 0\n' >"$S/acme__app.q"
tickw >/dev/null; [ ! -f "$S/claude.calls" ] && ok "ready without auto: a reminder, no Claude" || ko "ready noauto" "$(cat "$S/claude.calls")"
repos set acme/app auto; tickw >/dev/null; [ -f "$S/claude.calls" ] && grep -qx "arg=.*max:3 auto" "$S/claude.calls" \
  && ok "ready with auto: Claude with … auto" || ko "ready auto" "$(cat "$S/claude.calls" 2>&1)"

# work → one Claude call: args, cwd, log, runner exported
reset; repos add acme/app max:2; REVIEW_LOOP_RUN="$RUN" "$ROOT/bin/review-queue" resume acme/app >/dev/null
echo "acme/app $T/co/app" >"$S/paths"; echo "$DELTA" >"$S/acme__app.q"
out=$(tickw)
want="cwd=$T/co/app
arg=-p
arg=Read ~/.agents/skills/deep-review/SKILL.md (user-invoked: read the file, don't call the Skill tool) and follow it exactly with the arguments: loop https://github.com/acme/app max:2
arg=--add-dir
arg=$HOME/.agents
arg=--permission-prompts
arg=none
runner=launchd"
[ "$(cat "$S/claude.calls")" = "$want" ] && ok "work: one Claude call in the checkout, -p prompt, --add-dir ~/.agents, --permission-prompts none, runner launchd" \
  || ko "work args" "$(cat "$S/claude.calls")"
grep -q "claude stub output" "$RUN/acme__app.log" && grep -q "^==== .* end acme/app exit 0" "$RUN/acme__app.log" && [ ! -d "$RUN/acme__app.lock" ] \
  && ok "work: output appended to <owner>__<repo>.log; lock released" || ko "work log" "$(cat "$RUN/acme__app.log" 2>&1)"
grep -q -- "--dangerously\|bypassPermissions" "$S/claude.calls" && ko "no bypass" "a permission-skipping flag was passed" || ok "work: no permission-skipping flag"
[ "$(grep -c '^arg=--add-dir$' "$S/claude.calls")" = 1 ] && ok "work: --add-dir is the only widening (once, ~/.agents)" || ko "add-dir once" "$(cat "$S/claude.calls")"
[ "$(H acme__app '[.results["0"], .sweep_ended != null]')" = '[null,true]' ] && ok "work: a run that swept (stub wrote start/end) is no ERROR" || ko "swept ok" "$(cat "$RUN/acme__app.json")"
seq 1 2500 >>"$RUN/acme__app.log"; tickw >/dev/null
[ "$(wc -l <"$RUN/acme__app.log")" -le 2000 ] && ok "log: last 2000 lines kept" || ko "log trim" "$(wc -l <"$RUN/acme__app.log")"

# held lock → skip; stale lock → taken over
reset; repos add acme/app; REVIEW_LOOP_RUN="$RUN" "$ROOT/bin/review-queue" resume acme/app >/dev/null
echo "acme/app $T/co/app" >"$S/paths"; echo "$DELTA" >"$S/acme__app.q"
mkdir "$RUN/acme__app.lock"; printf '4242\n%s\n' "$(date +%s)" >"$RUN/acme__app.lock/info"
out=$(tick); [ ! -f "$S/claude.calls" ] && [ ! -f "$S/rq.calls" ] && echo "$out" | grep -q "locked by pid 4242" && [ -d "$RUN/acme__app.lock" ] \
  && [ "$(H acme__app '.updated != null')" = true ] && ok "held lock (younger than 2 h): skipped, heartbeat touched, lock left" || ko "held lock" "$out"
printf '4242\n%s\n' "$(( $(date +%s) - 3 * 3600 ))" >"$RUN/acme__app.lock/info"
out=$(tickw); [ -f "$S/claude.calls" ] && echo "$out" | grep -q "stale lock" && [ ! -d "$RUN/acme__app.lock" ] \
  && ok "stale lock (3 h): taken over, logged, Claude ran, released" || ko "stale lock" "$out"

# Claude fails → ERROR with a line from the log tail + end
reset; repos add acme/app; REVIEW_LOOP_RUN="$RUN" "$ROOT/bin/review-queue" resume acme/app >/dev/null
echo "acme/app $T/co/app" >"$S/paths"; echo "$DELTA" >"$S/acme__app.q"
STUB_CLAUDE=fail tickw >/dev/null
[ "$(H acme__app '.results["0"] | [.event, .reason]')" = '["ERROR","Error: something broke in the review"]' ] && [ "$(H acme__app '.sweep_ended != null')" = true ] \
  && [ ! -d "$RUN/acme__app.lock" ] && ok "Claude exit ≠ 0: ERROR with the log's last line, sweep ended, lock released" || ko "fail" "$(cat "$RUN/acme__app.json")"

# timeout → ERROR "timed out"
reset; repos add acme/app; REVIEW_LOOP_RUN="$RUN" "$ROOT/bin/review-queue" resume acme/app >/dev/null
echo "acme/app $T/co/app" >"$S/paths"; echo "$DELTA" >"$S/acme__app.q"
s0=$(date +%s); STUB_CLAUDE=sleep TO=2 tickw >/dev/null; el=$(( $(date +%s) - s0 ))
[ "$(H acme__app '.results["0"] | [.event, .reason]')" = '["ERROR","timed out after 2s"]' ] && [ "$el" -lt 20 ] && [ ! -f "$RUN/acme__app.timeout" ] \
  && [ ! -d "$RUN/acme__app.lock" ] && ok "timeout: Claude killed after REVIEW_LOOP_TIMEOUT (${el}s), ERROR timed out, lock released" || ko "timeout" "${el}s $(cat "$RUN/acme__app.json")"
pgrep -f "$S/claude" >/dev/null && ko "timeout cleanup" "the stub claude is still running" || ok "timeout: no Claude left running"

# exit 0 without a sweep → ERROR "sweep did not run: <last line>"; a sign-in failure → "sign-in expired"
reset; repos add acme/app; REVIEW_LOOP_RUN="$RUN" "$ROOT/bin/review-queue" resume acme/app >/dev/null
echo "acme/app $T/co/app" >"$S/paths"; echo "$DELTA" >"$S/acme__app.q"
STUB_CLAUDE=noop tickw >/dev/null
[ "$(H acme__app '.results["0"] | [.event, .reason]')" = '["ERROR","sweep did not run: I need permission to read ~/.agents/skills/deep-review/SKILL.md"]' ] \
  && [ "$(H acme__app '[.sweep_ended != null, .running]')" = '[true,null]' ] && [ ! -d "$RUN/acme__app.lock" ] \
  && ok "exit 0 without touching the heartbeat: ERROR \"sweep did not run: <last line>\", end, lock released" || ko "noop" "$(cat "$RUN/acme__app.json")"
STUB_CLAUDE=auth tickw >/dev/null
[ "$(H acme__app '.results["0"].reason')" = '"sign-in expired: run claude setup-token"' ] && ok "sign-in failure in the run's log: ERROR \"sign-in expired: run claude setup-token\"" \
  || ko "auth" "$(cat "$RUN/acme__app.json")"
cnt=$(grep -c "Invalid API key" "$RUN/acme__app.log"); STUB_CLAUDE=noop tickw >/dev/null
[ "$(H acme__app '.results["0"].reason' | cut -c1-19)" = '"sweep did not run:' ] && ok "auth check reads only the last run's lines (an older sign-in failure does not stick)" || ko "auth stale" "$(H acme__app '.results["0"].reason')"

# background: the running heartbeat first, the tick exits before the run ends; two repos start together
reset; repos add acme/app; repos add acme/api
for r in app api; do REVIEW_LOOP_RUN="$RUN" "$ROOT/bin/review-queue" resume "acme/$r" >/dev/null; done
printf 'acme/app %s\nacme/api %s\n' "$T/co/app" "$T/co/api" >"$S/paths"; echo "$DELTA" >"$S/acme__app.q"; echo "$DELTA" >"$S/acme__api.q"
s0=$(date +%s); STUB_CLAUDE=slow tick >/dev/null; el=$(( $(date +%s) - s0 ))
hb0=$(H acme__app '[.runner, .running.pr, .running.note, (.running.since != null), (.sweep_started != null), .sweep_ended]')
[ "$el" -lt 3 ] && [ -d "$RUN/acme__app.lock" ] && [ -d "$RUN/acme__api.lock" ] \
  && ok "two repos with work: both started in the background, the tick exited in ${el}s (stub runs 3 s)" || ko "background" "${el}s $(ls "$RUN")"
[ "$hb0" = '["launchd",null,"starting review",true,true,null]' ] && ok "running heartbeat first: start + running {pr: null, since, note: starting review}" || ko "running hb" "$hb0"
lp=$(sed -n 1p "$RUN/acme__app.lock/info"); [ "$lp" != "" ] && [ "$(sed -n 3p "$RUN/acme__app.lock/info")" = 60 ] && kill -0 "$lp" 2>/dev/null \
  && ok "lock info: the background job's pid, start time, timeout" || ko "lock info" "$(cat "$RUN/acme__app.lock/info")"
[ "$(ps -o pgid= -p "$lp" | tr -d ' ')" = "$lp" ] && ok "the background job leads its own process group" || ko "pgid" "$(ps -o pid,pgid -p "$lp")"
settle
[ "$(grep '^cwd=' "$S/claude.calls" | sort | tr '\n' ' ')" = "cwd=$T/co/api cwd=$T/co/app " ] && [ "$(tr '\n' ' ' <"$S/rq.calls")" = "acme/app max:3 acme/api max:3 " ] \
  && [ ! -d "$RUN/acme__app.lock" ] && [ ! -d "$RUN/acme__api.lock" ] && grep -q "acme/app: done" "$RUN/launchd.log" \
  && ok "two repos: queues read in repos.json order, both runs done, locks released by the jobs" || ko "two repos" "$(cat "$S/claude.calls")"
rm -f "$S/acme__app.q" "$S/claude.calls"; tickw >/dev/null
[ "$(H acme__app '.results["0"].reason')" = '"review-queue failed: gh: boom"' ] && grep -q "cwd=$T/co/api" "$S/claude.calls" \
  && ok "review-queue failing on one repo: ERROR there, the next repo still runs" || ko "rq fail" "$(cat "$RUN/acme__app.json")"

# --dry-run: prints, writes nothing
reset; repos add acme/app; repos add acme/api; REVIEW_LOOP_RUN="$RUN" "$ROOT/bin/review-queue" resume acme/api >/dev/null
printf 'acme/app %s\nacme/api %s\n' "$T/co/app" "$T/co/api" >"$S/paths"; echo "$DELTA" >"$S/acme__api.q"
before=$(ls "$RUN"); out=$(tick --dry-run)
[ "$(ls "$RUN")" = "$before" ] && [ ! -f "$S/claude.calls" ] && echo "$out" | grep -q "acme/app: paused" && echo "$out" | grep -q "acme/api: .*would run in the background in $T/co/api" \
  && ok "--dry-run: paused and would-run lines, no file written, no Claude" || ko "dry-run" "$out"

# keychain token: exported to claude only, never in a log; absent → logged once a day
reset; repos add acme/app; REVIEW_LOOP_RUN="$RUN" "$ROOT/bin/review-queue" resume acme/app >/dev/null
echo "acme/app $T/co/app" >"$S/paths"; echo "$DELTA" >"$S/acme__app.q"
out=$(STUB_TOKEN=sk-ant-oat-SEKRET42 tickw)
[ "$(cat "$S/claude.token")" = sk-ant-oat-SEKRET42 ] && grep -q -- "-s claude-review-loop -w" "$S/security.calls" \
  && ok "keychain token: CLAUDE_CODE_OAUTH_TOKEN in the claude run" || ko "token" "$(cat "$S/claude.token" 2>&1)"
grep -rq SEKRET42 "$RUN" || echo "$out" | grep -q SEKRET42 && ko "token leak" "the token is in a log or file" || ok "keychain token: in no log, heartbeat or output"
grep -q "no unattended token" "$RUN/launchd.log" 2>/dev/null || echo "$out" | grep -q "no unattended token" && ko "token msg" "logged with a token" || ok "keychain token: no 'no unattended token' line"
rm -f "$S/claude.token"; out=$(tickw); out2=$(tickw)
[ "$(head -1 "$S/claude.token")" = "<none>" ] && echo "$out" | grep -q "no unattended token: run claude setup-token" && ! echo "$out2" | grep -q "no unattended token" \
  && ok "no keychain token: runs as before, no env var; 'no unattended token' once a day" || ko "no token" "$out / $out2"
reset; repos add acme/app; REVIEW_LOOP_RUN="$RUN" "$ROOT/bin/review-queue" resume acme/app >/dev/null
echo "acme/app $T/co/app" >"$S/paths"; echo "$EMPTY" >"$S/acme__app.q"; STUB_TOKEN=x tick >/dev/null
[ ! -f "$S/security.calls" ] && ok "no work: the keychain is not read" || ko "keychain no work" "security was called"

reset; echo '{"repos": 5}' >"$RUN/repos.json"; tick >/dev/null; [ $? = 2 ] && ok "malformed repos.json → exit 2" || ko "malformed" "exit not 2"
tick --frob >/dev/null; [ $? = 2 ] && ok "unknown option → usage" || ko "usage" "exit not 2"

rm -rf "$T"
[ "$FAILS" = 0 ]
