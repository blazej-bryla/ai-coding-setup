# ---- worktrees (v4.17: mono or split layout, plans/two-repo.md) -------------
# One identifier for everything: the task key in the branch name (todo-12); one Claude session named <slug>.
# mono: one worktree per task, $WT_ROOT/<slug>, holding both apps ($WT_FE_DIR, $WT_BE_DIR).
# split: $WT_ROOT/<slug>/fe and /be, one per repo (FE_REPO, BE_REPO), same branch; server state in $WT_ROOT/<slug>/.shots.
# Creation happens in the WorktreeCreate hook; these helpers only get you there.
# Repo, app dirs, ports, commands, DB: hooks/lib/config.sh (values in ~/.agents/config.local.zsh; `wtconf` lists them).
WF_USE_DEFAULT_PROFILE=1   # not exported: outside a profiled repo the helpers use $WF_DEFAULT_PROFILE (config.local.zsh)
source "${${(%):-%x}:A:h}/../hooks/lib/config.sh"
unset WF_USE_DEFAULT_PROFILE
_WTCFG=${${(%):-%x}:A:h}/../hooks/lib/config.sh
_wtcfg() { WF_USE_DEFAULT_PROFILE=1; source "$_WTCFG"; unset WF_USE_DEFAULT_PROFILE; }   # re-resolve from $PWD (wt)
# v4.17.4: the helpers that take a slug load the profile whose WT_ROOT holds that task (any cwd, any
# WF_DEFAULT_PROFILE): one root → that profile, as `wt` loads one (_wtcfg, from its MONO_REPO; split: either side
# names the pair); two roots → one line, stop; none → the values already loaded, as before
_wtfind() {  # <slug|branch>
  local key p root repo; key=$(_slug "$1")
  local -a roots repos
  for p in ${WF_PROFILES_DIR:-$HOME/.agents/profiles}/*.json(N); do
    { read -r root; read -r repo; } < <(jq -r '.slots.env.values // {} | (.WT_ROOT // ""), (.MONO_REPO // "")' "$p" 2>/dev/null)
    root=${root/#\~/$HOME} repo=${repo/#\~/$HOME}
    [ -n "$root" ] && [ -d "$repo" ] && [ -d "$root/$key" ] || continue
    (( ${roots[(Ie)$root]} )) || { roots+=("$root"); repos+=("$repo"); }
  done
  (( ${#roots} > 1 )) && { echo "$key is in more than one worktree root (${(j:, :)roots}) — run this from its repo"; return 1; }
  (( ${#roots} == 1 )) && [ "${roots[1]}" != "$WT_ROOT" ] && CLAUDE_PROJECT_DIR=${repos[1]} _wtcfg
  return 0
}
# helpers loaded into a long-lived shell go stale when these files change: say so once, never block
zmodload -F zsh/stat b:zstat 2>/dev/null
_WTSRCS=("${${(%):-%x}:A}" "${${(%):-%x}:A:h:h}/hooks/lib/config.sh" "${${(%):-%x}:A:h:h}/hooks/lib/node.sh")
_wtmt() { local f; for f in $_WTSRCS; do zstat +mtime "$f" 2>/dev/null; done; }
_WTMT=$(_wtmt) _WTSTALE=""
_wtstale() { [ -n "$_WTSTALE" ] || [ "$(_wtmt)" = "$_WTMT" ] || { _WTSTALE=1; echo "helpers changed since this shell started — run exec zsh" >&2; }; return 0; }
_WTDB=${${(%):-%x}:A:h}/../hooks/lib/db.sh
_wtdbx() { CLAUDE_PROJECT_DIR=$MONO_REPO bash $_WTDB "$@"; }   # db.sh with the loaded profile, not the cwd's
source "${${(%):-%x}:A:h}/../hooks/lib/node.sh"   # wt_node_use: the repo's Node before any npm call; wt_deps_check
case ":$PATH:" in *":$HOME/.agents/bin:"*) ;; *) export PATH="$HOME/.agents/bin:$PATH" ;; esac   # settings-sync
# Browser: agent-browser CLI. One session per task, `--session <slug> --restore`, seeded with
# `--state $AB_STATE` (the login `ablogin` saves; --state wins over the restored state, so re-running ablogin
# refreshes every task session on its next open). Headless by default (~/.agent-browser/config.json); only ablogin opens a window (--headed); the viewport isn't a
# config key, so every session starts with `set viewport 1440 900`. State is encrypted with
# AGENT_BROWSER_ENCRYPTION_KEY (exported in ~/.zshrc, never in ~/.agents).
# MCP instead of the CLI, should a skill ever need it:
# claude mcp add --scope user agent-browser -- agent-browser mcp
export AB_STATE=~/.agent-browser/auth-base.json

_slug() {  # TODO-12-add-due-dates | dev/todo-7-1-x | todo-12  →  todo-12 | todo-7-1
  local k; k=$(printf %s "$1" | grep -oiE '[a-z]+-[0-9]+(-[0-9]+)?' | head -1 | tr A-Z a-z)
  [ -n "$k" ] && printf %s "$k" || printf %s "${1#*/}"
}
_app() { [ "$1" = fe ] && echo "$WT_FE_DIR" || echo "$WT_BE_DIR"; }
_port() { grep -h '^PORT=' "$1/.env.local" "$1/.env" 2>/dev/null | head -1 | cut -d= -f2; }
_beport() {  # <worktree> <slug> — the BE port: split, or one app dir for both sides → the slug formula (no file:
  # with WT_FE_DIR = WT_BE_DIR the first PORT= is the FE's); mono → $WT_BE_DIR's PORT= (may be empty, as before)
  if [ "$WT_LAYOUT" = split ] || [ "$WT_FE_DIR" = "$WT_BE_DIR" ]; then wt_port "$2" be; else _port "$1/$WT_BE_DIR"; fi
}

# wt <branch> [--base <branch>|--staging] [prompt…]
#   Claude in the task's worktree for that branch (the hook creates it; base = origin/HEAD unless overridden)
#   `wt <branch> fe|be …` still works: the side is ignored (one session per task)
#   The profile comes from $PWD (the repo you're in), else $WF_DEFAULT_PROFILE. split: the session runs in
#   this repo's side worktree; the hook also creates the other side's, reachable through --add-dir.
wt() {
  local branch=$1 base=""
  [ -z "$branch" ] && { echo "usage: wt <branch> [--base <branch>|--staging] [prompt]"; return 1; }
  shift
  _wtstale; _wtcfg
  case "$1" in fe|be) echo "wt: side '$1' ignored — one session per task"; shift ;; esac
  case "$1" in --staging) base=$WT_STAGING_BRANCH; shift ;; --base) base=$2; shift 2 ;; esac
  local slug r; slug=$(_slug "$branch")
  local -aU rs; rs=("$MONO_REPO" "$FE_REPO" "$BE_REPO")
  local -a add                                            # split: the task dir, for the other side's worktree
  for r in $rs; do
    if [ ! -d "$WT_ROOT/$slug" ] && [ "$(git -C "$r" symbolic-ref -q --short HEAD 2>/dev/null)" = "$branch" ]; then
      echo "the main checkout $r is on this branch — git -C $r switch $WT_BASE_BRANCH, then run wt again"; return 1
    fi
  done
  if [ "$WT_LAYOUT" = split ]; then   # the other side's worktree: --add-dir needs an existing dir
    mkdir -p "$WT_ROOT/$slug" && add+=(--add-dir "$WT_ROOT/$slug")
  fi
  cd "$MONO_REPO" && WT_BRANCH=$branch WT_BASE=$base claude --worktree "$slug" --name "$slug" --permission-mode auto "${add[@]}" --add-dir "$HOME/.agents/scratch" -- "$@"   # scratch: task state (context.md, tickets) lives outside the worktree; `--` ends --add-dir (variadic), else it swallows the prompt
}
# Remote-API mode: the deployed API (and the SSO dev app) may accept only localhost:$WT_REMOTE_FE_PORT,
# so one FE task at a time holds that port (browser sessions are per task and run in parallel). `wtwho` shows who; `wts … --take` swaps.
_listener() { lsof -iTCP:"$1" -sTCP:LISTEN -t 2>/dev/null | head -1; }            # pid listening on port
_pcwd() { lsof -a -p "$1" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p'; }             # cwd of pid
_holder() { local pid; pid=$(_listener "$1") || return 1; [ -n "$pid" ] && _pcwd "$pid"; }
# the FIFO lock on R (hooks/lib/portlock.sh, bash): a human `wts` claims it without waiting; wtsrv queues for it
_WTPL=${${(%):-%x}:A:h}/../hooks/lib/portlock.sh
_wtpl() { PL_PORT=$WT_REMOTE_FE_PORT bash -c '. "$0"; "$@"' "$_WTPL" "$@"; }   # _wtpl pl_<fn> args…
_wtclaim() {  # <key> <take> — claim R for this human run; 0 claimed, 1 refused (message printed)
  local key=$1 take=$2 out h n=0
  out=$(_wtpl pl_claim_human "$key" $$) && return 0
  h=${out#held by }
  if [ -z "$take" ]; then
    echo "port $WT_REMOTE_FE_PORT is reserved by $h — \`wts $key fe --take\` takes it"; return 1
  fi
  ~/.agents/bin/wtsrv down "$h" fe >/dev/null 2>&1   # an agent's server: stopped through wtsrv (no-op for a human holder)
  until out=$(_wtpl pl_claim_human "$key" $$); do
    n=$((n+1)); [ $n -ge 10 ] && { echo "port $WT_REMOTE_FE_PORT still reserved by ${out#held by } after --take"; return 1; }
    sleep 0.5
  done
}

# A server a human started with `wts`: "<pgid> <mode>" (wtsrv's .<side>.pgid format) in the task's .shots/.<side>.wts-pgid,
#   written only when the dev command has its own process group (an interactive terminal, never the caller's group);
#   wts removes it on exit, wtrm stops that group before removing the worktree (_wtsstop)
_wtsrec() { printf %s "$1/.shots/.$2.wts-pgid"; }   # <task dir> <side>
_wtsrun() {  # <task dir> <side> <mode> <cmd> — run a dev cmd in a subshell, recorded as above
  ( zmodload zsh/system 2>/dev/null; _pg=$(ps -o pgid= -p "$sysparams[pid]" 2>/dev/null | tr -d ' ')
    [ -z "$WTSRV" ] && [ -n "$_pg" ] && [ "$_pg" != "$(ps -o pgid= -p $$ | tr -d ' ')" ] && echo "$_pg $3" > "$(_wtsrec "$1" "$2")"
    _c=$4; set --; eval "$_c" )   # the dev cmd sees no positional args, as before
}
_wtsstop() {  # <task dir> — stop the servers wts recorded for it (by recorded pgid only), one line each; stale records go silently
  local s f pg n me; me=$(ps -o pgid= -p $$ | tr -d ' ')
  for s in fe be; do
    f=$(_wtsrec "$1" "$s"); [ -e "$f" ] || continue
    pg=$(awk '{print $1; exit}' "$f" 2>/dev/null)
    if [[ $pg == <-> ]] && (( pg > 1 )) && [ "$pg" != "$me" ] && kill -0 -- "-$pg" 2>/dev/null; then
      kill -TERM -- "-$pg" 2>/dev/null; n=0
      while kill -0 -- "-$pg" 2>/dev/null && [ $n -lt 20 ]; do sleep 0.5; n=$((n+1)); done
      kill -0 -- "-$pg" 2>/dev/null && kill -KILL -- "-$pg" 2>/dev/null
      echo "stopped $s server (wts, pgid $pg)"
    fi
    rm -f "$f"
  done
}

# wts <slug|branch> <fe|be> [--local|--remote] [--port N] [--take]
#   agents start servers through `wtsrv` (bin/wtsrv), humans through `wts`; both respect the FIFO lock on port R
#   both: `nvm use` the repo's .nvmrc / engines.node, deps present (else: fix, `wt <slug>` reinstalls)
#   be: the per-worktree DB first (created lazily, here), the BE extras once, then the BE on its PORT (.shots/.be-url while it runs)
#   fe: the FE extras once (e.g. e2e browsers), then: this worktree's BE listening → local API, else the remote API — decided now; env files untouched
#   split: runs in a subshell with the side's own profile (wt_side_cfg), in $WT_ROOT/<slug>/<side>; Node steps
#   only for a Node side; the BE gets its port as $PORT; WTS_DRY=1 prints the dev command instead of running it
wts() {
  if [ -z "$_WTS_SIDE" ]; then _wtstale; _wtfind "$1" || return 1; fi
  if [ "$WT_LAYOUT" = split ] && [ -z "$_WTS_SIDE" ]; then
    case "$2" in fe|be) ( _WTS_SIDE=1; wt_side_cfg "$2" || exit 1; wts "$@" ); return ;; esac
  fi
  local slug=$1 side=$2 mode="" port="" take=""; shift 2
  while [ $# -gt 0 ]; do case "$1" in --local) mode=local;; --remote) mode=remote;; --port) port=$2; shift;; --take) take=1;; esac; shift; done
  case "$side" in fe|be) ;; *) echo "usage: wts <slug> <fe|be> [--local|--remote] [--port N] [--take]"; return 1 ;; esac
  local key; key=$(_slug "$slug")
  local task="$WT_ROOT/$key"                       # server state (.shots/) lives here in both layouts
  cd "$(wt_side_wt "$key" "$side")" || return 1
  if wt_side_is_node "$side"; then
    wt_node_use "$PWD" || { echo "wts: wrong Node for $key (see above)"; return 1; }
    local lg=.shots/setup.log; [ "$WT_LAYOUT" = split ] && lg=$side/.shots/setup.log   # split: the side's own log
    if [ "$WT_LAYOUT" = split ]; then wt_deps_check "$PWD" "$side"; else wt_deps_check "$PWD"; fi \
      || { echo "wts: deps missing in $key — see $lg; \`wt $key\` runs the setup again"; return 1; }
  fi
  if [ "$side" = be ]; then
    local bport; bport=$(_beport "$PWD" "$key")
    [ -n "$bport" ] || bport=$(wt_port "$key" be)   # worktree made before the hook
    wt_lock_warn be "$PWD" "$BE_REPO"
    if [ -n "$WTS_DRY" ]; then echo "wts: be :$bport in $PWD → $WT_BE_DEV_CMD"; return 0; fi
    if [ -n "$WT_DB_CONTAINER" ]; then
      _wtdbx ensure "$PWD" || { echo "wts: database not ready (see above) — fix it, then run wts $key be again"; return 1; }
    fi
    if [ -n "$WT_BE_SETUP_CMD" ] && [ ! -f "$task/.shots/.be-setup" ]; then   # once per worktree
      eval "$WT_BE_SETUP_CMD" || { echo "wts: BE setup failed — $WT_BE_SETUP_CMD"; return 1; }
      mkdir -p "$task/.shots" && : > "$task/.shots/.be-setup"
    fi
    setopt local_options local_traps
    local burlf="$task/.shots/.be-url"
    mkdir -p "$task/.shots" && echo "http://localhost:$bport" > "$burlf"   # the Herdr board reads it, like .fe-url
    trap "rm -f '$burlf' '$(_wtsrec "$task" be)'" EXIT INT TERM
    if [ "$WT_LAYOUT" = split ]; then local PORT=$bport; fi   # split BE dev cmds take the port as $PORT (no file)
    _wtsrun "$task" be "" "$WT_BE_DEV_CMD"; return
  fi
  if [ -n "$WT_FE_SETUP_CMD" ] && [ -z "$WTS_DRY" ] && [ ! -f "$task/.shots/.fe-setup" ]; then   # once per worktree (never in a dry run)
    eval "$WT_FE_SETUP_CMD" || { echo "wts: FE setup failed — $WT_FE_SETUP_CMD"; return 1; }
    mkdir -p "$task/.shots" && : > "$task/.shots/.fe-setup"
  fi
  local fe="$WT_FE_DIR" bep api claimed=""
  bep=$(_beport "$task" "$key")
  [ -z "$mode" ] && { [ -n "$bep" ] && [ -n "$(_listener "$bep")" ] && mode=local || mode=remote; }
  if [ "$mode" = local ] && { [ -z "$bep" ] || [ -z "$(_listener "$bep")" ]; }; then   # --local asked, no BE: never a silent remote
    echo "BE not running — run: wts $key be"; return 1
  fi
  if [ "$mode" = local ]; then
    port=${port:-$(_port "$fe")}
    [ -n "$port" ] || port=$(wt_port "$key" fe)   # worktree made before the hook
    api="http://localhost:$bep$FE_API_PATH"
    if [ -z "$WTSRV" ] && [ -z "$WTS_DRY" ] && [ "$port" = "$WT_REMOTE_FE_PORT" ]; then
      _wtclaim "$key" "$take" || return 1
      claimed=1
    fi
    echo "FE :$port → local BE ($api)"
    [ -n "$WTSRV" ] || [ "$port" = "$WT_REMOTE_FE_PORT" ] || echo "log in for this FE: ablogin $key"
    echo "local mode on :$port — logging in works only if this origin is allowed by the login (${WT_LOGIN_SCREEN_HINT})"
  else
    port=${port:-$WT_REMOTE_FE_PORT}                     # the remote API may accept this origin only
    api=$WT_REMOTE_API
    if [ -n "$WTS_DRY" ]; then echo "FE :$port → remote API ($api)"; echo "wts: fe :$port in $PWD, $FE_API_VAR=$api → $WT_FE_DEV_CMD"; return 0; fi
    local pid holder
    if [ -z "$WTSRV" ] && [ -z "$take" ] && [ "$port" = "$WT_REMOTE_FE_PORT" ]; then
      _wtclaim "$key" "" || return 1
      claimed=1
    fi
    pid=$(_listener "$port")
    if [ -n "$pid" ]; then
      holder=$(_pcwd "$pid")
      if [ -z "$take" ]; then
        [ -n "$claimed" ] && _wtpl pl_release "$key" >/dev/null 2>&1
        echo "port $port busy — held by ${holder:t} ($holder) — \`wts $key fe --take\` to take it, or --local / --port N"; return 1
      fi
      case "$holder" in "$WT_ROOT"/*|"$MONO_REPO"|"$MONO_REPO"/*) ;; *)
        echo "port $port held by something else ($(ps -o command= -p "$pid" | cut -c1-60), cwd ${holder:-?}) — refusing --take"; return 1 ;; esac
      local p=$pid pp
      while [ -n "$p" ] && [ "$p" != 1 ]; do                  # the listener plus its dev-server parents
        ps -o command= -p "$p" | grep -qE "$WT_FE_PROC_RE" || break
        kill "$p" 2>/dev/null
        p=$(ps -o ppid= -p "$p" | tr -d ' ')
      done
      local hroot=${holder%/$WT_FE_DIR}                       # npm -w runs the FE in the app dir
      [ "$WT_LAYOUT" = split ] && hroot=${hroot%/fe}          # split: state in the task dir
      rm -f "$hroot/.shots/.fe-url"
      local n=0; while [ -n "$(_listener "$port")" ] && [ $n -lt 30 ]; do sleep 0.5; n=$((n+1)); done
      [ -z "$(_listener "$port")" ] || { echo "port $port still busy after --take"; return 1; }
      echo "took :$port from ${hroot:t}"
    fi
    if [ -z "$WTSRV" ] && [ -n "$take" ] && [ "$port" = "$WT_REMOTE_FE_PORT" ]; then
      _wtclaim "$key" 1 || return 1
      claimed=1
    fi
    echo "FE :$port → remote API ($api)"
  fi
  if [ -n "$WTS_DRY" ]; then echo "wts: fe :$port in $PWD, $FE_API_VAR=$api → $WT_FE_DEV_CMD"; return 0; fi
  setopt local_options local_traps
  local urlf="$task/.shots/.fe-url"
  mkdir -p "$task/.shots" && echo "http://localhost:$port" > "$urlf"   # skills read AFTER_URL from here
  trap "rm -f '$urlf' '$(_wtsrec "$task" fe)'${claimed:+; _wtpl pl_release '$key' >/dev/null 2>&1}" EXIT INT TERM
  local PORT=$port
  local -x "$FE_API_VAR=$api"   # exported for every step of WT_FE_DEV_CMD (e.g. a build step before the dev server), not only the first
  _wtsrun "$task" fe "$mode" "$WT_FE_DEV_CMD"
}

# wtwho — who holds the shared remote-API FE port, and which task worktrees run a FE / BE on their own ports
wtwho() {
  _wtstale
  local h d p s r=$WT_REMOTE_FE_PORT; h=$(_holder "$r")
  if [ -n "$h" ]; then h=${h%/$WT_FE_DIR}; [ "$WT_LAYOUT" = split ] && h=${h%/fe}; echo "$r → ${h:t}"; else echo "$r → free"; fi
  for d in "$WT_ROOT"/*(N/); do
    for s in fe be; do
      if [ "$s" = be ]; then p=$(_beport "$d" "${d:t}"); else p=$(_port "$(wt_side_wt "${d:t}" fe)/$WT_FE_DIR"); fi
      [ -n "$p" ] && [ "$p" != "$r" ] && [ -n "$(_listener "$p")" ] && echo "$p → ${d:t} ($s)"
    done
  done
}
# ablogin [slug] — log in once in a headed session (auth-base); task sessions start from its saved state.
#   With a slug: that task's running FE (its .shots/.fe-url, as wts wrote it — e.g. `wts <slug> fe --local` on the
#   worktree's own port), else the shared port R
ablogin() {
  _wtstale; [ -z "$1" ] || _wtfind "$1" || return 1
  local ab=(agent-browser --session auth-base --restore --headed) url="http://localhost:$WT_REMOTE_FE_PORT" f
  [ -n "$1" ] && f="$WT_ROOT/$(_slug "$1")/.shots/.fe-url" && [ -s "$f" ] && url=$(head -1 "$f")
  [ -n "$AGENT_BROWSER_ENCRYPTION_KEY" ] || echo "note: AGENT_BROWSER_ENCRYPTION_KEY not set — the state will be saved unencrypted"
  "${ab[@]}" open "$url" >/dev/null || return 1
  "${ab[@]}" set viewport 1440 900 >/dev/null
  [ -n "$WT_BASELINE_FE_URL" ] && "${ab[@]}" tab new "$WT_BASELINE_FE_URL" >/dev/null
  echo "log in in the agent-browser window (${url#http://}${WT_BASELINE_FE_URL:+ and $WT_BASELINE_FE_URL}; ${WT_LOGIN_SCREEN_HINT}), then press Enter"
  read -r
  "${ab[@]}" state save "$AB_STATE" && "${ab[@]}" close >/dev/null
}
# cdwt <slug|branch> [fe|be] — the task's worktree, or one app's dir in it (split: that side's worktree; no side →
#   this profile's side, as `wt` starts the session there — the task dir only when that side has no worktree)
cdwt() {
  _wtstale; _wtfind "$1" || return 1
  local t="$WT_ROOT/$(_slug "$1")" s=$2
  if [ "$WT_LAYOUT" = split ]; then
    [ -n "$s" ] || { s=$(wt_repo_side); [ -d "$t/$s" ] || s=""; }
    cd "$t${s:+/$s}"
  else cd "$t${2:+/$(_app "$2")}"; fi
}
wtls() { _wtstale; local r; local -aU rs; rs=("$MONO_REPO" "$FE_REPO" "$BE_REPO"); for r in $rs; do git -C "$r" worktree list; done; }

# Per-worktree BE database ($WT_DB_PREFIX<slug>, in container $WT_DB_CONTAINER) — hooks/lib/db.sh
_wtdbname() {  # <worktree> — its BE's db name ($WT_BE_DIR/.env; a pre-v3.8 <slug>-be worktree: .env)
  [ -n "$WT_DB_URL_VAR" ] && { _wtdbx name "$1"; return; }   # a DB URL: db.sh parses it
  local f="$1/$WT_BE_DIR/.env"; [ -f "$f" ] || f="$1/.env"
  grep -h "^${DB_NAME_VARS%% *}=" "$f" 2>/dev/null | tail -1 | cut -d= -f2-
}
_wtdbgone() {  # <BE worktree> <db name> — after the worktree is removed: drop its db (split: with the BE profile)
  if [ "$WT_LAYOUT" = split ]; then ( wt_side_cfg be && _wtdbdrop "$2" ); else _wtdbdrop "$2"; fi
}
_wtdbdrop() {  # ask, drop on y — only $WT_DB_PREFIX* (db.sh refuses anything else, and the source db)
  local n=$1 a
  [[ -n $WT_DB_CONTAINER && -n $n && $n == ${WT_DB_PREFIX}* ]] || return 0
  _wtdbx exists "$n" || return 0
  printf 'drop database %s? [y/N] ' "$n"; read -r a </dev/tty
  [[ $a == [yY] ]] && _wtdbx drop "$n"
  return 0
}
# wtdb <slug|branch> [--fresh] — create this task's BE database now (`wts <slug> be` does it lazily): copy of the source db (--fresh: empty) + this branch's migrations
wtdb() {   # split: the BE worktree, under the BE profile
  _wtstale
  [ -z "$1" ] && { echo "usage: wtdb <slug> [--fresh]"; return 1; }
  _wtfind "$1" || return 1
  local d; d=$(wt_side_wt "$(_slug "$1")" be)
  [ -d "$d" ] || { echo "no worktree $d"; return 1; }
  ( wt_side_cfg be && _wtdbx ensure "$d" $2 )
}

_wtmain() { git -C "$1" worktree list --porcelain 2>/dev/null | head -1 | cut -d' ' -f2-; }   # main checkout of a worktree's repo

# _wtstop <slug> — before removal: the task's servers from wts (recorded pgid) and wtsrv (its pidfiles), one line each
_wtstop() {
  _wtsstop "$WT_ROOT/$1"
  CLAUDE_PROJECT_DIR=$MONO_REPO ~/.agents/bin/wtsrv down "$1" 2>/dev/null | sed -n 's/^down: \(.*\)/stopped \1 server (wtsrv)/p'
}
# wtrm <slug|branch> — remove this task's worktree (pre-v3.8 <slug>-fe / <slug>-be too; split: both sides,
# then the task dir); its servers stop first (_wtstop); branches stay
wtrm() {
  _wtstale; _wtfind "$1" || return 1
  local slug d db main; slug=$(_slug "$1")
  if [ "$WT_LAYOUT" = split ]; then
    [ -d "$WT_ROOT/$slug" ] || { echo "no task dir $WT_ROOT/$slug"; return 1; }
    _wtstop "$slug"
    for d in "$WT_ROOT/$slug/fe" "$WT_ROOT/$slug/be"; do
      [ -d "$d" ] || continue
      db=""; [ "${d:t}" = be ] && db=$( wt_side_cfg be && _wtdbname "$d" )
      main=$(_wtmain "$d")
      git -C "${main:-$MONO_REPO}" worktree remove --force "$d" && echo "removed $d" && [ -n "$db" ] && _wtdbgone "$d" "$db"
    done
    rm -rf "$WT_ROOT/$slug/.shots"; rmdir "$WT_ROOT/$slug" 2>/dev/null && echo "removed $WT_ROOT/$slug"
    return 0
  fi
  _wtstop "$slug"
  for d in "$WT_ROOT/$slug" "$WT_ROOT/$slug-fe" "$WT_ROOT/$slug-be"; do
    [ -d "$d" ] || continue
    db=$(_wtdbname "$d"); main=$(_wtmain "$d")
    git -C "${main:-$MONO_REPO}" worktree remove --force "$d" && echo "removed $d" && _wtdbdrop "$db"
  done
}

# wtclean — remove worktrees whose branch is merged into the base branch or gone from origin
#   (every repo with a worktree under $WT_ROOT: the monorepo and any pre-v3.8 FE/BE repo; split: both repos,
#   side worktrees $WT_ROOT/<slug>/<side>, an emptied task dir goes too)
wtclean() {
  _wtstale
  local repo d br track base db
  local -aU repos; repos=("$MONO_REPO" "$FE_REPO" "$BE_REPO")
  for d in "$WT_ROOT"/*(N/) "$WT_ROOT"/*/(fe|be)(N/); do [ -e "$d/.git" ] && repos+=("$(_wtmain "$d")"); done
  for repo in ${repos:#}; do
    git -C "$repo" fetch --prune origin >/dev/null 2>&1
    base=$(git -C "$repo" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null || echo "origin/$WT_BASE_BRANCH")
    git -C "$repo" worktree list --porcelain | awk '/^worktree /{w=$2} /^branch /{print w, $2}' |
    while read -r d br; do
      case "$d" in "$WT_ROOT"/*) ;; *) continue ;; esac
      br=${br#refs/heads/}
      track=$(git -C "$repo" for-each-ref --format='%(upstream:track)' "refs/heads/$br")
      if [ "$track" = "[gone]" ] || git -C "$repo" merge-base --is-ancestor "$br" "$base" 2>/dev/null; then
        if [ "$WT_LAYOUT" = split ]; then db=""; [ "$repo" = "$BE_REPO" ] && db=$( wt_side_cfg be && _wtdbname "$d" ); else db=$(_wtdbname "$d"); fi
        git -C "$repo" worktree remove --force "$d" && git -C "$repo" branch -D "$br" >/dev/null 2>&1 && echo "cleaned $d ($br)"
        [ -n "$db" ] && [ ! -d "$d" ] && _wtdbgone "$d" "$db"
        [ "$WT_LAYOUT" = split ] && case "${d:t}" in fe|be) [ ! -e "${d:h}/fe" ] && [ ! -e "${d:h}/be" ] && rm -rf "${d:h}/.shots" && rmdir "${d:h}" 2>/dev/null ;; esac
      fi
    done
    git -C "$repo" worktree prune
  done
}

# friction [days] — ~/.agents/friction.log (JSON lines) of the last N days (default 7), grouped by `what`, newest first
friction() {
  local f=~/.agents/friction.log since
  [ -s "$f" ] || { echo "friction.log is empty"; return 0; }
  since=$(date -u -v-"${1:-7}"d +%Y-%m-%dT%H:%M:%SZ)
  jq -rs --arg since "$since" '
    map(select(.date >= $since)) | group_by(.what)
    | map({what: .[0].what, n: length, last: (map(.date) | max), items: (sort_by(.date) | reverse)})
    | sort_by(.last) | reverse | .[]
    | "\(.n)× \(.what)  (last \(.last[0:10]))",
      (.items[] | "    \(.date[0:10]) \(.slug)-\(.side) [\(.cost)] — \(.workaround)")' "$f"
}
