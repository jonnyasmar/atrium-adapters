# Python-free peer of hook-trust-lock.py, sourced by hooks.sh only when no
# Python 3 runs. It speaks the same owner protocol (owner.json, both ceilings)
# as hook-trust-lock.py, hook_trust/lock.rs and codexHookTrustLock.ts, so a
# holder here excludes those writers and they recover its locks.
#
# Windows (Git Bash/MSYS/Cygwin) owners publish the native pid with the
# `windows-live` token Node uses. Liveness there comes from `ps -W`, which
# enumerates every Windows process without opening it (`kill -W` reports a
# process it may not open as gone). A live pid with a FILETIME identity is
# left to the age ceiling: this side cannot read FILETIMEs.

TRUST_LOCK_MAX_HOLD_MS=120000
TRUST_LOCK_PUBLICATION_MS=60000

# Bash 3.2 (macOS /bin/bash) has no EPOCHREALTIME, so time there is whole
# seconds: pass `ceil` where a late reading is the safe error (expiry).
trust_lock_now_ms() {
  if [ -n "${EPOCHREALTIME:-}" ]; then
    local fraction="${EPOCHREALTIME#*[.,]}"
    printf '%s%s\n' "${EPOCHREALTIME%[.,]*}" "${fraction:0:3}"
  elif [ "${1:-}" = ceil ]; then
    printf '%s999\n' "$(date +%s)"
  else
    printf '%s000\n' "$(date +%s)"
  fi
}

# Unique, not secret: it only keeps an old holder from releasing its
# successor. Builtins only, since PATH may shadow coreutils (an `od` CLI).
trust_lock_token() {
  printf '%x-%s-%04x%04x%04x%04x\n' "$$" "$(trust_lock_now_ms)" "$RANDOM" "$RANDOM" "$RANDOM" "$RANDOM"
}

# Print a process's start identity in the shared format, an empty line when
# it is not running, or fail when this host cannot tell.
trust_lock_process_start() {
  local pid="$1" expected="${2:-}" stat rest ticks out code=0
  local -a fields
  if [ -r /proc/self/winpid ]; then
    out="$(ps -W 2>/dev/null)" || return 1
    if awk -v pid="$pid" '{ i = ($1 ~ /^[0-9]+$/) ? 4 : 5; if ($i == pid) found = 1 } END { exit !found }' <<< "$out"; then
      [ "$expected" = windows-live ] || return 1
      printf 'windows-live\n'
    else
      printf '\n'
    fi
    return 0
  fi
  if [ -r /proc/self/stat ] && { [ -z "$expected" ] || [ "${expected#linux:}" != "$expected" ]; }; then
    if [ ! -e "/proc/$pid" ]; then
      printf '\n'
      return 0
    fi
    { read -r stat < "/proc/$pid/stat"; } 2>/dev/null || { [ -e "/proc/$pid" ] && return 1; printf '\n'; return 0; }
    rest="${stat##*)}"
    read -r -a fields <<< "$rest"
    ticks="${fields[19]:-}"
    [[ "$ticks" =~ ^[0-9]+$ ]] || return 1
    printf 'linux:%s\n' "$ticks"
    return 0
  fi
  out="$(LC_ALL=C TZ=UTC ps -p "$pid" -o lstart= 2>/dev/null)" || code=$?
  [ "$code" -le 1 ] || return 1
  set -f
  # shellcheck disable=SC2086 # word splitting normalizes ps's padding
  set -- $out
  set +f
  printf '%s\n' "$*"
}

trust_lock_read_owner() {
  jq -er '
    select((.pid | type) == "number" and .pid > 0 and .pid == (.pid | floor)
      and (.startTime | type) == "string" and .startTime != ""
      and (.nonce | type) == "string" and .nonce != ""
      and (.createdAt | type) == "number")
    | [(.pid | tostring), .startTime, .nonce, (.createdAt | floor | tostring)]
    | @tsv' "$1/owner.json" 2>/dev/null
}

trust_lock_stamp() {
  local inode mtime
  inode="$(ls -di "$1" 2>/dev/null)" || return 1
  mtime="$(stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null)" || return 1
  [[ "$mtime" =~ ^[0-9]+$ ]] || return 1
  printf '%s %s\n' "${inode%% *}" "$mtime"
}

trust_lock_retire() {
  local tombstone
  tombstone="$1.retired-$(trust_lock_token)"
  mv "$1" "$tombstone" 2>/dev/null || return 0
  rm -rf "${tombstone:?}"
}

trust_lock_recover() {
  local lock="$1" before after owner now age pid start nonce created actual stale=false
  before="$(trust_lock_stamp "$lock")" || return 0
  owner="$(trust_lock_read_owner "$lock")" || owner=""
  now="$(trust_lock_now_ms)"
  # The stamp is whole seconds and the real mtime lies within the following
  # second: take its end, so both ceilings can fire late but never before the
  # peers' precise boundary. A floored `now` only errs late as well.
  age=$((now - (${before##* } + 1) * 1000))
  if [ "$age" -ge "$TRUST_LOCK_MAX_HOLD_MS" ]; then
    stale=true
  elif [ -n "$owner" ]; then
    IFS=$'\t' read -r pid start nonce created <<< "$owner"
    if [ $((now - created)) -ge "$TRUST_LOCK_MAX_HOLD_MS" ]; then
      stale=true
    elif actual="$(trust_lock_process_start "$pid" "$start")" && [ "$actual" != "$start" ]; then
      stale=true
    fi
  elif [ "$age" -ge "$TRUST_LOCK_PUBLICATION_MS" ]; then
    stale=true
  fi
  [ "$stale" = true ] || return 0
  after="$(trust_lock_stamp "$lock")" || return 0
  [ "$after" = "$before" ] || return 0
  [ "$(trust_lock_read_owner "$lock" || true)" = "$owner" ] || return 0
  trust_lock_retire "$lock"
}

# Take the lock for this shell; sets TRUST_LOCK_NONCE.
trust_lock_acquire() {
  local lock="$1" pid start nonce deadline
  if [ -r /proc/self/winpid ]; then
    { read -r pid < "/proc/$$/winpid"; } 2>/dev/null || return 1
    start=windows-live
  else
    pid=$$
    start="$(trust_lock_process_start "$pid")" || return 1
  fi
  [[ "$pid" =~ ^[0-9]+$ ]] && [ -n "$start" ] || return 1
  nonce="$(trust_lock_token)"
  [ -n "$nonce" ] || return 1
  deadline=$(($(trust_lock_now_ms) + 5000))
  while :; do
    if mkdir "$lock" 2>/dev/null; then
      if (set -o noclobber; jq -nc --argjson pid "$pid" --arg startTime "$start" \
        --arg nonce "$nonce" --argjson createdAt "$(trust_lock_now_ms)" \
        '{pid: $pid, startTime: $startTime, nonce: $nonce, createdAt: $createdAt}' \
        > "$lock/owner.json") 2>/dev/null; then
        TRUST_LOCK_NONCE="$nonce"
        return 0
      fi
      trust_lock_retire "$lock"
      return 1
    fi
    trust_lock_recover "$lock"
    [ "$(trust_lock_now_ms)" -lt "$deadline" ] || return 1
    sleep 0.025
  done
}

trust_lock_validate() {
  local owner pid start nonce created
  if owner="$(trust_lock_read_owner "$1")"; then
    IFS=$'\t' read -r pid start nonce created <<< "$owner"
    if [ "$nonce" = "$2" ] && [ $(($(trust_lock_now_ms ceil) - created)) -lt "$TRUST_LOCK_MAX_HOLD_MS" ]; then
      return 0
    fi
  fi
  echo "atrium: hook trust lock expired: $1" >&2
  return 1
}

trust_lock_release() {
  local owner pid start nonce created
  owner="$(trust_lock_read_owner "$1")" || return 0
  IFS=$'\t' read -r pid start nonce created <<< "$owner"
  [ "$nonce" != "$2" ] || trust_lock_retire "$1"
}
