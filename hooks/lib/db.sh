#!/bin/bash
# Per-worktree database for the BE (v3.8: created lazily, when the BE is first run; v4.17.1: Postgres or MySQL).
# Run by `wts <slug> be` / `wtdb` / `wtrm` / `wtclean`:
#   db.sh ensure <worktree-dir> [--fresh]   create the DB named in <worktree>/$WT_BE_DIR/.env, copy the source db, migrate
#   db.sh exists <name>                     exit 0 if the db exists (1 no, 2 container down / error)
#   db.sh drop <name>                       drop it — only $WT_DB_PREFIX names, never the source db
#   db.sh name <worktree-dir>               print the worktree's db name
# Config (lib/config.sh): WT_DB_ENGINE (postgres | mysql), WT_DB_CONTAINER, WT_DB_PREFIX, WT_DB_SOURCE_ENV,
# DB_NAME_VARS (first = the DB name) or WT_DB_URL_VAR (a DB URL; the db name is its path), WT_DB_USER_VAR,
# WT_DB_PASSWORD_VAR (postgres only), WT_DB_MIGRATE_CMD. The source db comes from $WT_DB_SOURCE_ENV.
# Everything runs inside the container (`docker exec`), so host/port don't matter. postgres: user and password
# from $WT_DB_SOURCE_ENV; mysql: the image's root (MYSQL_PWD="$MYSQL_ROOT_PASSWORD" inside the container) and a
# GRANT to the URL's user — no secret on the host command line. WT_DB_DRY=1: print every `docker exec …` on
# stdout instead of running it (no container check; `exists` is false). All other output goes to stderr.
# A pre-v3.8 <slug>-be worktree keeps its .env at the root; that still works.

. "$(dirname "${BASH_SOURCE[0]}")/config.sh"
. "$(dirname "${BASH_SOURCE[0]}")/node.sh"
_wtdb_var=${DB_NAME_VARS%% *}
_wtdb_dry=${WT_DB_DRY:-}
_wtdb_out=2; [ -z "$_wtdb_dry" ] || _wtdb_out=1   # where create/drop output goes: stderr (as before); dry: the printed commands on stdout

_wtdb_say() { echo "wtdb: $*" >&2; }
_wtdb_env() { grep -h "^$2=" "$1" 2>/dev/null | tail -1 | cut -d= -f2- | sed -e 's/^["'\'']//' -e 's/["'\'']$//'; }   # _wtdb_env <file> <KEY>

_wtdb_urldb() { printf %s "$1" | sed -e 's#^[A-Za-z0-9+.-]*://[^/]*/##' -e 's#[?].*##'; }       # the db name in a URL
_wtdb_urluser() { printf %s "$1" | sed -e 's#^[A-Za-z0-9+.-]*://##' -e 's#[:@/].*##'; }         # the user in a URL
_wtdb_envf() {  # _wtdb_envf <worktree> — its BE env file, no `/./` (a pre-v3.8 <slug>-be worktree: .env at the root)
  local e
  case "$WT_BE_DIR" in .|'') e="$1/.env" ;; *) e="$1/$WT_BE_DIR/.env" ;; esac
  [ -f "$e" ] || e="$1/.env"
  printf %s "$e"
}
_wtdb_heal() {  # _wtdb_heal <env file> <worktree> — WT_DB_URL_VAR missing there: copy it from the source env with this
  # worktree's db name (the hook's rewrite: <prefix><slug>); the source lacks it too → say which main file to fix
  local env=$1 dir=$2 src slug tmp
  src=$(_wtdb_env "$WT_DB_SOURCE_ENV" "$WT_DB_URL_VAR")
  [ -n "$src" ] || { _wtdb_say "add $WT_DB_URL_VAR to $WT_DB_SOURCE_ENV (the main checkout's), then run this again"; return 1; }
  slug=$(basename "$dir"); case "$slug" in fe|be) [ "$WT_LAYOUT" = split ] && slug=$(basename "$(dirname "$dir")") ;; esac
  slug=$(printf %s "$slug" | tr -c 'a-zA-Z0-9' _ | tr A-Z a-z)
  tmp="$env.wtdb$$"
  { grep -v "^$WT_DB_URL_VAR=" "$env" 2>/dev/null
    printf '%s=%s\n' "$WT_DB_URL_VAR" "$(printf %s "$src" | sed "s#^\([A-Za-z0-9+.-]*://[^/]*/\)[^?]*#\1$WT_DB_PREFIX$slug#")"; } > "$tmp" \
    && mv -f "$tmp" "$env" || { rm -f "$tmp"; return 1; }
  _wtdb_say "$WT_DB_URL_VAR was missing in $env — added from $WT_DB_SOURCE_ENV with db $WT_DB_PREFIX$slug"
}
_wtdb_name() {  # _wtdb_name <env file> — the db name it sets (WT_DB_URL_VAR's path, else the first DB_NAME_VARS)
  if [ -n "$WT_DB_URL_VAR" ]; then _wtdb_urldb "$(_wtdb_env "$1" "$WT_DB_URL_VAR")"; else _wtdb_env "$1" "$_wtdb_var"; fi
}

_wtdb_expected() { [ -n "$WT_DB_URL_VAR" ] || grep -q "^$_wtdb_var=" "$WT_DB_SOURCE_ENV" 2>/dev/null; }   # a DB URL var, or the name var in the source env
_wtdb_init() {  # sets _src _user _pw; checks the container (none: a warning only when a DB is expected)
  [ -n "$WT_DB_CONTAINER" ] || { _wtdb_expected && _wtdb_say "WARNING: WT_DB_CONTAINER not configured — no per-worktree databases"; return 2; }
  case "$WT_DB_PREFIX" in [a-z]*_) ;; *) _wtdb_say "WARNING: WT_DB_PREFIX '$WT_DB_PREFIX' must be lowercase and end in _"; return 2 ;; esac
  case "${WT_DB_ENGINE:-postgres}" in postgres|mysql) ;; *) _wtdb_say "WARNING: WT_DB_ENGINE '$WT_DB_ENGINE' must be postgres or mysql"; return 2 ;; esac
  _src=$(_wtdb_name "$WT_DB_SOURCE_ENV")
  if [ "$WT_DB_ENGINE" = mysql ]; then
    _user=$(_wtdb_urluser "$(_wtdb_env "$WT_DB_SOURCE_ENV" "$WT_DB_URL_VAR")") _pw=""
    [ -n "$_src" ] && [ -n "$_user" ] || { _wtdb_say "WARNING: no ${WT_DB_URL_VAR:-WT_DB_URL_VAR} (a mysql:// URL with a user and a db) in $WT_DB_SOURCE_ENV"; return 2; }
    printf %s "$_src$_user" | grep -qE '^[A-Za-z0-9_]+$' || { _wtdb_say "WARNING: source db or user in $WT_DB_SOURCE_ENV has characters other than [A-Za-z0-9_]"; return 2; }
  else
    _user=$(_wtdb_env "$WT_DB_SOURCE_ENV" "$WT_DB_USER_VAR")
    _pw=$(_wtdb_env "$WT_DB_SOURCE_ENV" "$WT_DB_PASSWORD_VAR")
    [ -n "$_src" ] && [ -n "$_user" ] || { _wtdb_say "WARNING: no $_wtdb_var / $WT_DB_USER_VAR in $WT_DB_SOURCE_ENV"; return 2; }
  fi
  [ -z "$_wtdb_dry" ] || return 0
  command -v docker >/dev/null || { _wtdb_say "WARNING: docker not found — start $WT_DB_CONTAINER in Docker"; return 2; }
  [ "$(docker inspect -f '{{.State.Running}}' "$WT_DB_CONTAINER" 2>/dev/null)" = true ] \
    || { _wtdb_say "WARNING: container $WT_DB_CONTAINER not running — start $WT_DB_CONTAINER in Docker"; return 2; }
}
_wtdb_x() {   # run a pg client inside the container (dry: print it, password masked)
  if [ -n "$_wtdb_dry" ]; then printf 'docker exec -i -e PGPASSWORD=*** %s %s\n' "$WT_DB_CONTAINER" "$*"; return 0; fi
  docker exec -i -e PGPASSWORD="$_pw" "$WT_DB_CONTAINER" "$@"
}
_wtdb_sh() {  # run a shell snippet inside the container (mysql; dry: print it). Snippets hold no single quotes.
  if [ -n "$_wtdb_dry" ]; then printf "docker exec -i %s sh -c '%s'\n" "$WT_DB_CONTAINER" "$1"; return 0; fi
  docker exec -i "$WT_DB_CONTAINER" sh -c "$1"
}
_WTDB_MY='MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysql -uroot'   # expanded inside the container
_wtdb_has() {
  [ -z "$_wtdb_dry" ] || return 1
  if [ "$WT_DB_ENGINE" = mysql ]; then
    _wtdb_sh "$_WTDB_MY -N -e \"SELECT SCHEMA_NAME FROM information_schema.SCHEMATA\"" 2>/dev/null | grep -qx "$1"
  else
    [ "$(_wtdb_x psql -U "$_user" -d postgres -tAc "select 1 from pg_database where datname = '$1'" 2>/dev/null)" = 1 ]
  fi
}
_wtdb_create() {
  if [ "$WT_DB_ENGINE" = mysql ]; then _wtdb_sh "$_WTDB_MY -e \"CREATE DATABASE $1; GRANT ALL PRIVILEGES ON $1.* TO $_user@\\\"%\\\"\""
  else _wtdb_x createdb -U "$_user" "$1"; fi
}
_wtdb_dropx() {
  if [ "$WT_DB_ENGINE" = mysql ]; then _wtdb_sh "$_WTDB_MY -e \"DROP DATABASE IF EXISTS $1\""
  else _wtdb_x dropdb -U "$_user" --if-exists "$1"; fi
}
_wtdb_copy() {  # _wtdb_copy <target> — the source db into it
  if [ "$WT_DB_ENGINE" = mysql ]; then
    _wtdb_sh "set -o pipefail 2>/dev/null; MYSQL_PWD=\"\$MYSQL_ROOT_PASSWORD\" mysqldump -uroot --single-transaction --routines --triggers --no-tablespaces $_src | $_WTDB_MY $1"
  elif [ -n "$_wtdb_dry" ]; then   # the two ends of the pipe, in order
    _wtdb_x pg_dump -U "$_user" --no-owner --no-acl "$_src"; _wtdb_x psql -q -v ON_ERROR_STOP=1 -U "$_user" -d "$1"
  else
    ( set -o pipefail
      _wtdb_x pg_dump -U "$_user" --no-owner --no-acl "$_src" \
        | _wtdb_x psql -q -v ON_ERROR_STOP=1 -U "$_user" -d "$1" )
  fi
}
_wtdb_safe() {  # only per-worktree names; never the source db
  case "$1" in "$WT_DB_PREFIX"*) ;; *) _wtdb_say "WARNING: refusing '$1' — only $WT_DB_PREFIX* databases"; return 1 ;; esac
  printf %s "$1" | grep -qE "^${WT_DB_PREFIX}[a-z0-9_]+\$" || { _wtdb_say "WARNING: refusing '$1' — bad name"; return 1; }
  [ "$1" != "$_src" ] || { _wtdb_say "WARNING: refusing '$1' — that is the source db"; return 1; }
}

wt_db_exists() { _wtdb_init || return 2; _wtdb_has "$1"; }

wt_db_drop() {
  _wtdb_init || return 2
  _wtdb_safe "$1" || return 1
  _wtdb_dropx "$1" >&"$_wtdb_out" || { _wtdb_say "WARNING: drop $1 failed"; return 1; }
  _wtdb_say "dropped $1"
}

# wt_db_ensure <worktree-dir> [--fresh]
wt_db_ensure() {
  local dir=${1:-} fresh=${2:-} t env
  [ -n "$WT_DB_CONTAINER" ] || _wtdb_expected || return 0   # no DB on purpose: nothing to do, nothing to say
  env=$(_wtdb_envf "$dir")
  [ -f "$env" ] || { _wtdb_say "WARNING: no $WT_BE_DIR/.env in '$dir'"; return 1; }
  t=$(_wtdb_name "$env")
  if [ -z "$t" ] && [ -n "$WT_DB_URL_VAR" ]; then _wtdb_heal "$env" "$dir" || return 1; t=$(_wtdb_name "$env"); fi
  [ -n "$t" ] || { _wtdb_say "WARNING: no ${WT_DB_URL_VAR:-$_wtdb_var} in $env"; return 1; }
  _wtdb_init || return 2
  _wtdb_safe "$t" || return 1
  if _wtdb_has "$t"; then _wtdb_say "db exists: $t"; return 0; fi

  _wtdb_create "$t" >&"$_wtdb_out" || { _wtdb_say "WARNING: create $t failed"; return 1; }
  if [ "$fresh" = --fresh ]; then
    _wtdb_say "created $t (empty, --fresh)"
  else
    _wtdb_say "copying $_src → $t …"
    if [ -n "$_wtdb_dry" ]; then _wtdb_copy "$t"
    elif ! _wtdb_copy "$t" >/dev/null; then
      _wtdb_say "WARNING: copy $_src → $t failed — dropping the half-filled $t"
      _wtdb_dropx "$t" >&2
      return 1
    fi
    _wtdb_say "copied $_src → $t"
  fi

  [ -n "$WT_DB_MIGRATE_CMD" ] || { _wtdb_say "no WT_DB_MIGRATE_CMD configured — $t not migrated"; return 0; }
  if [ -n "$_wtdb_dry" ]; then echo "migrate: (cd $dir && $WT_DB_MIGRATE_CMD)"; return 0; fi
  if wt_side_is_node be; then   # mono, or a Node BE side: the repo's Node and its node_modules
    [ -d "$dir/node_modules" ] || { _wtdb_say "WARNING: no node_modules in $dir — run the setup command, then $WT_DB_MIGRATE_CMD there"; return 1; }
    ( cd "$dir" && set +u \
      && wt_node_use "$dir" >&2 \
      && eval "$WT_DB_MIGRATE_CMD" >&2 ) \
      || { _wtdb_say "WARNING: '$WT_DB_MIGRATE_CMD' failed in $dir — db $t is there, migrate it by hand"; return 1; }
  else
    ( cd "$dir" && set +u && eval "$WT_DB_MIGRATE_CMD" >&2 ) \
      || { _wtdb_say "WARNING: '$WT_DB_MIGRATE_CMD' failed in $dir — db $t is there, migrate it by hand"; return 1; }
  fi
  _wtdb_say "migrated $t"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then   # executed, not sourced
  cmd=${1:-}; shift || true
  case "$cmd" in
    ensure) wt_db_ensure "$@" ;;
    exists) wt_db_exists "$@" ;;
    drop)   wt_db_drop "$@" ;;
    name)   _wtdb_name "$(_wtdb_envf "${1:-}")" ;;
    *) echo "usage: db.sh ensure <worktree-dir> [--fresh] | exists <name> | drop <name> | name <worktree-dir>" >&2; exit 64 ;;
  esac
fi
