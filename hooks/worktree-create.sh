#!/bin/bash
# WorktreeCreate hook (v3.8, monorepo) — replaces Claude Code's default `git worktree add`.
# Fired by `claude --worktree <name>` and by subagents with `isolation: worktree`.
# `wt` passes the task slug as <name> (--worktree rejects names over 64 chars) and the
# full branch in $WT_BRANCH; the hook uses WT_BRANCH only when its slug matches <name>.
# Input on stdin: JSON with "name" (what was passed to --worktree). Prints the
# worktree path on stdout; everything else goes to stderr.
#
#   name = TODO-12-add-due-dates (with or without a user/ prefix)
#          → slug todo-12, worktree $WT_ROOT/todo-12 (both apps), branch exactly as given
#   name = #1234 → slug pr-1234, $WT_ROOT/pr-1234, branch pr-1234 from the PR head
#   new branches start from $WT_BASE, else the branch origin/HEAD points to ($WT_BASE_BRANCH);
#          an explicit WT_BASE that exists as a LOCAL branch wins over origin/<base>
#          (a stacked ticket's blocker may not be pushed yet), e.g. wt <ticket> --base <blocker>
#   name with no issue key → a subagent worktree (isolation: worktree): branch wip/<name>
#          from the CURRENT HEAD of $CLAUDE_PROJECT_DIR, never from origin/<base>; dir $WT_ROOT/<name>
#
# One worktree per task holds both apps: the env files of BOTH app dirs are copied, the FE PORT goes into
# $WT_FE_DIR/.env.local and the BE PORT into $WT_BE_DIR/.env (one offset from the slug: FE
# $WT_FE_PORT_BASE+off, BE $WT_BE_PORT_BASE+off), the BE's DB name is written, then ONE install:
# `nvm use` the repo's .nvmrc (else engines.node), $WT_SETUP_CMD — all output in
# <worktree>/.shots/setup.log. Then the dev binaries ($WT_FE_DEV_BIN, $WT_BE_DEV_BIN) must be in node_modules,
# else the hook fails (no worktree reported ready without deps) and logs to ~/.agents/friction.log.
# A worktree whose deps are missing is set up again on the next run (e.g. after `nvm install <v>`).
# No database and no app extras here: `wts <slug> be` creates the db (lib/db.sh) and runs $WT_BE_SETUP_CMD,
# `wts <slug> fe` runs $WT_FE_SETUP_CMD (e.g. e2e browsers) — each once per worktree, lazily. Idempotent.
# Repo, app dirs, ports, env var names, setup commands, DB: lib/config.sh (+ ~/.agents/config.local.zsh).
#
# v4.17 split layout (WT_LAYOUT=split, plans/two-repo.md §7): a task name creates $WT_ROOT/<slug>/<side> for
# the session's side (the repo of $CLAUDE_PROJECT_DIR) and then the other side (its own repo, same branch,
# its own profile via wt_side_cfg), each with its own env files, linked local files (WT_<SIDE>_LINK_FILES),
# ports, db name and setup (Node steps only for a Node side). Prints the session side's path. A PR number or
# a subagent name → the session side only. The other side failing is a warning (the next `wt` retries).
set -eu

. "$(dirname "$0")/lib/config.sh"
. "$(dirname "$0")/lib/node.sh"
base=${WT_BASE:-$(git -C "${CLAUDE_PROJECT_DIR:-.}" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##')}
base=${base:-$WT_BASE_BRANCH}
repo=${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel)}
name=$(jq -r '.name // empty')
[ -n "$name" ] || { echo "worktree-create: no name in hook input" >&2; exit 1; }

slugof() {  # issue key, uppercased; fallback: strip user/ prefix
  local k; k=$(printf %s "$1" | grep -oiE '[a-z]+-[0-9]+(-[0-9]+)?' | head -1 | tr A-Z a-z)
  [ -n "$k" ] && printf %s "$k" || printf %s "${1#*/}"
}

case "$name" in
  \#*) num=${name#\#}; branch="pr-$num"; slug="pr-$num"
       git -C "$repo" fetch origin "pull/$num/head:$branch" >&2 ;;
  *)   if printf %s "$name" | grep -qiE '(^|[^a-z0-9])[a-z]+-[0-9]+(-[0-9]+)?([-_/.]|$)'; then   # key must end at a boundary: agent-4f2a is not a key
         slug=$(slugof "$name"); branch=$name
         # full branch name comes from `wt` via env; honour it only for THIS task's name,
         # never for subagent worktrees (they inherit the env but must branch from HEAD)
         if [ -n "${WT_BRANCH:-}" ] && [ "$(slugof "$WT_BRANCH")" = "$slug" ]; then branch=$WT_BRANCH; fi
       else                                                      # subagent: build on top of the caller
         branch="wip/$name"; slug=$name; from_head=1
       fi ;;
esac

add_worktree() {  # add_worktree <repo> <dir> <base> — the branch rules above, from <repo>
  local repo=$1 dir=$2 base=$3
  mkdir -p "$(dirname "$dir")"
  # explicit `|| return 1`: set -e does not apply where the caller runs this in a `||` list (split)
  if git -C "$repo" show-ref --verify --quiet "refs/heads/$branch"; then
    git -C "$repo" worktree add "$dir" "$branch" >&2 || return 1
  elif [ -n "${from_head:-}" ]; then
    git -C "$repo" worktree add "$dir" -b "$branch" HEAD >&2 || return 1
  elif git -C "$repo" ls-remote --exit-code --heads origin "$branch" >/dev/null 2>&1; then
    git -C "$repo" fetch origin "$branch" >&2 || return 1
    git -C "$repo" worktree add "$dir" -b "$branch" "origin/$branch" >&2 || return 1
  elif [ -n "${WT_BASE:-}" ] && git -C "$repo" show-ref --verify --quiet "refs/heads/$WT_BASE"; then
    git -C "$repo" worktree add "$dir" -b "$branch" "$WT_BASE" >&2 || return 1
  else
    git -C "$repo" fetch origin "$base" >&2 || return 1
    git -C "$repo" worktree add "$dir" -b "$branch" "origin/$base" >&2 || return 1
  fi

  ex="$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir)/info/exclude"
  mkdir -p "$(dirname "$ex")"
  for p in .shots/ CLAUDE.local.md; do   # screenshots (agent-browser writes them to <worktree>/.shots/); the private worker-contract import
    grep -qx "$p" "$ex" 2>/dev/null || echo "$p" >> "$ex"
  done
  cp "$repo"/CLAUDE.local.md "$dir"/ 2>/dev/null || true   # imports the private worker contract (~/.agents/projects/<repo>.md)
}

setvar() {  # setvar <file> <KEY> <value> — replace the KEY= line or append it; never a duplicate; never through a symlink
  local f=$1 k=$2 v=$3
  if [ -L "$f" ]; then cp "$f" "$f.wt$$" && mv -f "$f.wt$$" "$f"; fi   # a linked file becomes this worktree's copy
  local e; e=$(printf %s "$v" | sed 's/[\\&|]/\\&/g')                   # v literal in sed's replacement (URLs: & and |)
  if grep -q "^$k=" "$f" 2>/dev/null; then sed -i '' "s|^$k=.*|$k=$e|" "$f"; else printf '%s=%s\n' "$k" "$v" >> "$f"; fi
}

set_db_names() {  # set_db_names <env file> — the per-worktree db name (only the name; `wts <slug> be` creates the db)
  local envf=$1 v cur db
  [ -n "$WT_DB_CONTAINER" ] || return 0
  db=$(printf %s "$slug" | tr -c 'a-zA-Z0-9' _ | tr A-Z a-z)
  if [ -n "$WT_DB_URL_VAR" ]; then   # v4.17.1: a DB URL — rewrite only its db name (the path), from this .env or the source env
    cur=$(grep -h "^$WT_DB_URL_VAR=" "$envf" 2>/dev/null | tail -1 | cut -d= -f2- | sed -e 's/^["'\'']//' -e 's/["'\'']$//')
    [ -n "$cur" ] || cur=$(grep -h "^$WT_DB_URL_VAR=" "$WT_DB_SOURCE_ENV" 2>/dev/null | tail -1 | cut -d= -f2- | sed -e 's/^["'\'']//' -e 's/["'\'']$//')
    [ -n "$cur" ] || { echo "worktree-create: add $WT_DB_URL_VAR to $WT_DB_SOURCE_ENV — no per-worktree db until then (wts <slug> be fills it in later)" >&2; return 0; }
    v=$(printf %s "$cur" | sed -e 's#^[A-Za-z0-9+.-]*://[^/]*/##' -e 's#[?].*##')
    if [ -n "${from_head:-}" ] && case "$v" in "$WT_DB_PREFIX"*) true ;; *) false ;; esac; then return 0; fi
    setvar "$envf" "$WT_DB_URL_VAR" "$(printf %s "$cur" | sed "s#^\([A-Za-z0-9+.-]*://[^/]*/\)[^?]*#\1$WT_DB_PREFIX$db#")"
    return 0
  fi
  for v in $DB_NAME_VARS; do
    cur=$(grep -h "^$v=" "$envf" 2>/dev/null | tail -1 | cut -d= -f2-)
    # subagent: keep the task's $WT_DB_PREFIX* db name copied from the caller's .env; never the main db
    if [ -n "${from_head:-}" ] && case "$cur" in "$WT_DB_PREFIX"*) true ;; *) false ;; esac; then continue; fi
    setvar "$envf" "$v" "$WT_DB_PREFIX$db"
  done
}

fail_setup() {  # fail_setup <dir> <log>
  local why
  why=$(grep -m1 -E '^(node|deps): ' "$2" || tail -1 "$2")
  echo "worktree-create: setup failed — see .shots/setup.log ($2)" >&2
  echo "worktree-create: $why" >&2
  jq -nc --arg d "$(date -u +%FT%TZ)" --arg s "$slug" --arg w "worktree setup failed: $why" --arg l "$2" \
    '{date:$d,session:$s,slug:$s,side:"setup",what:$w,workaround:("see "+$l+", fix, run wt again"),cost:"blocked"}' \
    >> "$HOME/.agents/friction.log" || true
  return 1
}

if [ "$WT_LAYOUT" != split ]; then
dir=$WT_ROOT/$slug

if [ ! -d "$dir" ]; then
  mkdir -p "$WT_ROOT"
  add_worktree "$repo" "$dir" "$base"
  for app in "$WT_FE_DIR" "$WT_BE_DIR"; do                 # env files of BOTH apps
    cp "$repo/$app"/.env "$repo/$app"/.env.local "$dir/$app"/ 2>/dev/null || true
  done

  fe_port=$(wt_port "$slug" fe) be_port=$(wt_port "$slug" be)
  setvar "$dir/$WT_FE_DIR/.env.local" PORT "$fe_port"     # `wts <slug> fe` (local mode) runs the FE on it; remote mode uses $WT_REMOTE_FE_PORT
  # the BE keeps its port in .env; `wts <slug> fe` points the FE at it while it listens. One app dir for both
  # (WT_FE_DIR = WT_BE_DIR): no BE port — it would land in the FE's (possibly tracked) .env
  [ "$WT_FE_DIR" = "$WT_BE_DIR" ] || setvar "$dir/$WT_BE_DIR/.env" PORT "$be_port"
  set_db_names "$dir/$WT_BE_DIR/.env"
  echo "worktree-create: $dir on $branch, FE PORT=$fe_port, BE PORT=$be_port" >&2
fi

if ! wt_deps_check "$dir" >/dev/null 2>&1; then   # new worktree, or an earlier setup that failed
  log=$dir/.shots/setup.log
  mkdir -p "$dir/.shots"
  echo "worktree-create: installing in $dir — log in .shots/setup.log" >&2
  if (cd "$dir" && set +eu \
      && echo "== $(date -u +%FT%TZ) setup in $dir" \
      && wt_node_use "$dir" && echo "node -v: $(node -v), npm -v: $(npm -v)" \
      && echo "== $WT_SETUP_CMD" && eval "$WT_SETUP_CMD" \
      && echo "== deps check" && wt_deps_check "$dir") >"$log" 2>&1 </dev/null; then
    echo "worktree-create: setup ok — $(grep -m1 '^node: ' "$log")" >&2
  else
    fail_setup "$dir" "$log" || exit 1
  fi
fi

echo "$dir"
exit 0
fi

# ---- split layout ---------------------------------------------------------------------------------
# make_side <side> <dir> <repo> — create one side's worktree and set it up; run in a subshell after
# wt_side_cfg <side> (that side's profile values). Idempotent like the mono path.
make_side() {
  local side=$1 dir=$2 repo=$3 app links f sbase log main envd
  if [ "$side" = fe ]; then app=$WT_FE_DIR links=$WT_FE_LINK_FILES; else app=$WT_BE_DIR links=$WT_BE_LINK_FILES; fi
  if [ ! -d "$dir" ]; then
    # base: an explicit WT_BASE this repo has (local or on origin), else this repo's origin/HEAD
    sbase=""
    if [ -n "${WT_BASE:-}" ] && { git -C "$repo" show-ref --verify --quiet "refs/heads/$WT_BASE" \
         || git -C "$repo" ls-remote --exit-code --heads origin "$WT_BASE" >/dev/null 2>&1; }; then sbase=$WT_BASE; fi
    [ -n "$sbase" ] || sbase=$(git -C "$repo" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##')
    [ -n "$sbase" ] || sbase=$WT_BASE_BRANCH
    ( [ "$sbase" = "${WT_BASE:-}" ] || unset WT_BASE; add_worktree "$repo" "$dir" "$sbase" ) || return 1
    cp "$repo/$app"/.env "$repo/$app"/.env.local "$dir/$app"/ 2>/dev/null || true
    main=$(git -C "$repo" worktree list --porcelain | sed -n '1s/^worktree //p')
    for f in $links; do   # ignored local-only files of the main checkout, linked (not copied): one source of truth
      [ -e "$main/$f" ] && [ ! -e "$dir/$f" ] && mkdir -p "$(dirname "$dir/$f")" && ln -s "$main/$f" "$dir/$f"
    done
    envd=$dir; [ "$app" = . ] || envd=$dir/$app
    if [ "$side" = fe ]; then
      setvar "$envd/.env.local" PORT "$(wt_port "$slug" fe)"   # never the BE port, never the tracked .env
    else
      set_db_names "$envd/.env"                                 # the BE port is `wts`' $PORT, not a file
    fi
    wt_lock_warn "$side" "$dir" "$main"
    echo "worktree-create: $dir on $branch ($side)" >&2
  fi
  log=$dir/.shots/setup.log
  if wt_side_is_node "$side"; then
    wt_deps_check "$dir" "$side" >/dev/null 2>&1 && return 0
    mkdir -p "$dir/.shots"
    echo "worktree-create: installing in $dir — log in .shots/setup.log" >&2
    if (cd "$dir" && set +eu \
        && echo "== $(date -u +%FT%TZ) setup in $dir" \
        && wt_node_use "$dir" && echo "node -v: $(node -v), npm -v: $(npm -v)" \
        && echo "== $WT_SETUP_CMD" && eval "$WT_SETUP_CMD" \
        && echo "== deps check" && wt_deps_check "$dir" "$side") >"$log" 2>&1 </dev/null; then
      echo "worktree-create: setup ok ($side) — $(grep -m1 '^node: ' "$log")" >&2
    else
      fail_setup "$dir" "$log"
    fi
  else   # not a Node side: WT_SETUP_CMD once (marker), no node_modules check
    [ -f "$dir/.shots/.setup-ok" ] && return 0
    mkdir -p "$dir/.shots"
    if [ -z "$WT_SETUP_CMD" ] || (cd "$dir" && set +eu && echo "== $(date -u +%FT%TZ) setup in $dir" \
        && echo "== $WT_SETUP_CMD" && eval "$WT_SETUP_CMD") >"$log" 2>&1 </dev/null; then
      : > "$dir/.shots/.setup-ok"; echo "worktree-create: setup ok ($side)" >&2
    else
      fail_setup "$dir" "$log"
    fi
  fi
}

me=$(wt_repo_side) || { echo "worktree-create: split layout, but $MONO_REPO is neither FE_REPO ($FE_REPO) nor BE_REPO ($BE_REPO) — fix the profile" >&2; exit 1; }
case "$me" in fe) other=be ;; *) other=fe ;; esac
if [ -n "${from_head:-}" ]; then          # subagent: this side only, flat dir, from the caller's HEAD
  dir=$WT_ROOT/$slug
  make_side "$me" "$dir" "$repo" || exit 1
  echo "$dir"; exit 0
fi
dir=$WT_ROOT/$slug/$me
make_side "$me" "$dir" "$repo" || exit 1
case "$name" in \#*) ;; *)                  # a PR belongs to one repo; a task gets both sides
  ( wt_side_cfg "$other" && orepo=$(if [ "$other" = fe ]; then echo "$FE_REPO"; else echo "$BE_REPO"; fi) \
      && make_side "$other" "$WT_ROOT/$slug/$other" "$orepo" ) \
    || echo "worktree-create: WARNING — the $other side of $slug is not ready (see above); run wt again after fixing it" >&2 ;;
esac
echo "$dir"
