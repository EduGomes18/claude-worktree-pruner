#!/usr/bin/env bash
set -uo pipefail

ROOT="${PRUNE_WORKTREES_ROOT:-$HOME/www}"
JOBS="${PRUNE_WORKTREES_JOBS:-8}"
NETWORK_TIMEOUT="${PRUNE_WORKTREES_NETWORK_TIMEOUT:-60}"
LOCK_TTL_DAYS="${PRUNE_WORKTREES_LOCK_TTL_DAYS:-3}"
APPLY=0
[ "${1:-}" = "--apply" ] && APPLY=1

export GIT_TERMINAL_PROMPT=0
export GIT_SSH_COMMAND="ssh -o BatchMode=yes -o ConnectTimeout=15"
export GH_PROMPT_DISABLED=1
export NETWORK_TIMEOUT LOCK_TTL_DAYS

with_timeout() {
  perl -e 'alarm shift; exec @ARGV or exit 127' "$NETWORK_TIMEOUT" "$@"
}
export -f with_timeout

lock_age_days() {
  local lock_file
  lock_file="$(git -C "$1" rev-parse --absolute-git-dir 2>/dev/null)/locked"
  [ -f "$lock_file" ] || { echo 0; return; }
  echo $(( ( $(date +%s) - $(stat -f %m "$lock_file") ) / 86400 ))
}
export -f lock_age_days

process_repo() {
  local repo="$1" apply="$2" busy_cwds="$3"
  [ "$apply" = 1 ] && git -C "$repo" worktree prune 2>/dev/null
  with_timeout git -C "$repo" fetch --quiet origin 2>/dev/null

  local pr_states=""
  pr_states=$(cd "$repo" && with_timeout gh pr list --state all --limit 1000 --json headRefName,state \
    -q '.[] | "\(.headRefName)\t\(.state)"' 2>/dev/null)

  local main_wt path branch head locked lock_reason age
  main_wt=$(git -C "$repo" rev-parse --show-toplevel 2>/dev/null) || return

  git -C "$repo" worktree list --porcelain | awk '
    /^worktree /{ if (p) print p "\t" b "\t" h "\t" l; p=substr($0,10); b=""; h=""; l=0 }
    /^branch /{ b=substr($0,19) }
    /^HEAD /{ h=substr($0,6) }
    /^locked/{ l=1 }
    END{ if (p) print p "\t" b "\t" h "\t" l }' |
  while IFS=$'\t' read -r path branch head locked; do
    [ "$path" = "$main_wt" ] && continue
    local verdict reason state
    age=""
    if [ "$locked" = 1 ] && [ -d "$path" ]; then
      age=$(lock_age_days "$path")
      lock_reason=$(git -C "$repo" worktree list --porcelain | awk -v p="$path" '
        /^worktree /{ cur=substr($0,10) }
        cur==p && /^locked/{ sub(/^locked ?/, ""); print; exit }')
    fi
    if [ "$locked" = 1 ] && [ -z "$age" ]; then
      verdict=KEEP; reason="locked, directory missing"
    elif [ "$locked" = 1 ] && [ "$age" -lt "$LOCK_TTL_DAYS" ]; then
      verdict=KEEP; reason="locked ${age}d ago"
    elif [ ! -d "$path" ]; then
      verdict=REMOVE; reason="directory no longer exists"
    elif grep -qxF "$path" <<<"$busy_cwds" || grep -q "^$path/" <<<"$busy_cwds"; then
      verdict=KEEP; reason="a process is running in it"
    elif [ -n "$(git -C "$path" status --porcelain 2>/dev/null)" ]; then
      verdict=KEEP; reason="uncommitted changes"
    else
      state=""
      [ -n "$branch" ] && state=$(awk -F'\t' -v b="$branch" '$1==b{s[$2]=1} END{print (s["OPEN"]?"OPEN":s["MERGED"]?"MERGED":s["CLOSED"]?"CLOSED":"")}' <<<"$pr_states")
      if [ "$state" = MERGED ] || [ "$state" = CLOSED ]; then
        verdict=REMOVE; reason="PR $state"
      elif git -C "$repo" merge-base --is-ancestor "$head" origin/main 2>/dev/null; then
        verdict=REMOVE; reason="HEAD already in origin/main"
      elif [ -z "$branch" ] && [ -n "$(git -C "$repo" branch -r --contains "$head" 2>/dev/null)" ]; then
        verdict=REMOVE; reason="detached, commit is on a remote branch"
      elif [ "$state" = OPEN ]; then
        verdict=KEEP; reason="PR open"
      else
        verdict=KEEP; reason="unmerged work, no merged PR"
      fi
      if [ "$locked" = 1 ]; then
        reason="$reason; lock expired (${age}d)"
      fi
    fi
    if [ "$verdict" = REMOVE ] && [ "$apply" = 1 ]; then
      [ "$locked" = 1 ] && git -C "$repo" worktree unlock "$path" 2>/dev/null
      if git -C "$repo" worktree remove "$path" 2>/dev/null; then
        verdict=REMOVED
      else
        [ "$locked" = 1 ] && git -C "$repo" worktree lock "$path" --reason "$lock_reason" 2>/dev/null
        verdict=KEEP; reason="git worktree remove refused"
      fi
    fi
    printf '%s\t%s\t%s\t%s\n' "$verdict" "$(basename "$repo")" "$path" "$reason"
  done
}
export -f process_repo

BUSY_CWDS=$(lsof -a -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' | sort -u)
export BUSY_CWDS

find "$ROOT" -maxdepth 3 -name .git -type d -prune 2>/dev/null |
  sed 's#/\.git$##' |
  xargs -P "$JOBS" -I{} bash -c 'process_repo "$1" "$2" "$BUSY_CWDS"' _ {} "$APPLY" |
  sort
