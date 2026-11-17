#!/usr/bin/env bash
# Keeps the iPhone app's free signature renewed. A free Apple ID's signature lasts 7 days,
# and rebuilding doesn't renew it: Xcode reuses its cached profile until that runs out. A
# renewal sets the cached profile aside, builds and installs over the app, which keeps its
# models. See README.md, "Keeping it signed".
set -euo pipefail

usage() {
  cat >&2 <<'EOF'
usage: scripts/renew.sh <command> [--device <id>]

  check     renew if the installed signature has fewer than 2 days left (what the job runs)
  now       renew whatever the date
  enable    install the job that runs `check` hourly, after the Mac wakes and at login
  disable   stop the job and remove it
  status    when each installed signature runs out, whether the job is on, the log's end

Without --device, check, now and enable use the one connected iPhone, as scripts/app.sh
does. enable records that iPhone, so the job renews it even while it's away.
EOF
  exit "${1:-2}"
}

die() {
  echo "renew.sh: $*" >&2
  exit 1
}

root="$(cd "$(dirname "$0")/.." && pwd)"
state="$root/build/renew"
log_file="$state/renew.log"
app="$root/build/DerivedData/Build/Products/Debug-iphoneos/Translator.app"
# Renew in the signature's last 2 days, and notify only in the second of them, once
# renewing has failed for a day; the app warns from the same point.
renew_below=$((2 * 86400))
notify_below=$((1 * 86400))

[[ $# -ge 1 ]] || usage
command="$1"
shift
case "$command" in -h | --help | help) usage 0 ;; esac
device=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --device)
      [[ $# -ge 2 && -n "$2" ]] || die "--device needs an id"
      device="$2"
      shift 2
      ;;
    -h | --help) usage 0 ;;
    *) die "unknown argument: $1 (scripts/renew.sh --help shows the usage)" ;;
  esac
done

# The value of a setting in Config/Local.xcconfig, or nothing.
local_setting() {
  local file="$root/Config/Local.xcconfig"
  [[ -f "$file" ]] || return 0
  sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*\([^[:space:]]*\).*/\1/p" "$file" | tail -n 1
}
team="$(local_setting DEVELOPMENT_TEAM)"
prefix="$(local_setting BUNDLE_ID_PREFIX)"
[[ -n "$team" && -n "$prefix" ]] || die "Config/Local.xcconfig needs DEVELOPMENT_TEAM and BUNDLE_ID_PREFIX; see README.md"
app_id="$team.$prefix.translator"
label="$prefix.translator.renew"
agent="$HOME/Library/LaunchAgents/$label.plist"

# A line in the log, and on the terminal when there is one. Under launchd, stderr is the
# agent's own log, which keeps only what fails before this.
log() {
  mkdir -p "$state"
  local line
  line="$(date '+%Y-%m-%d %H:%M:%S') $*"
  echo "$line" >>"$log_file"
  if [[ -t 2 ]]; then echo "$line" >&2; fi
}

when() {
  date -r "$1" '+%a %b %e %H:%M'
}

# Prints "<expiration> <creation> <uuid> <app id>" for a profile file, times in epoch
# seconds, or nothing if it can't be read. plistlib's dates are naive UTC. It reads bytes,
# because the macOS Python 3.9 plistlib.load seeks, which a pipe can't.
IFS= read -r -d '' profile_reader <<'PY' || true
import plistlib
import sys
from datetime import timezone

try:
    profile = plistlib.loads(sys.stdin.buffer.read())
    epoch = lambda date: int(date.replace(tzinfo=timezone.utc).timestamp())
    app_id = profile.get("Entitlements", {}).get("application-identifier", "")
    print(epoch(profile["ExpirationDate"]), epoch(profile["CreationDate"]), profile["UUID"], app_id)
except Exception:
    pass
PY

profile_info() {
  [[ -f "$1" ]] || return 0
  security cms -D -i "$1" 2>/dev/null | /usr/bin/python3 -I -c "$profile_reader" || true
}

# The recorded install's expiry in epoch seconds, or 0 without a record.
recorded_expiry() {
  local info
  info="$(profile_info "$root/build/installed/$udid.mobileprovision")"
  echo "${info%% *}" | grep -E '^[0-9]+$' || echo 0
}

# Xcode's cached profiles for this app, one path per line.
cached_profiles() {
  local dir file info
  for dir in "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles" "$HOME/Library/MobileDevice/Provisioning Profiles"; do
    [[ -d "$dir" ]] || continue
    for file in "$dir"/*.mobileprovision; do
      [[ -f "$file" ]] || continue
      info="$(profile_info "$file")"
      if [[ "${info##* }" == "$app_id" ]]; then
        echo "$file"
      fi
    done
  done
}

# The first error line in a log, for the log and the notification.
first_error() {
  local line
  line="$(grep -m 1 -E 'error:|ERROR:|app\.sh:' "$1" 2>/dev/null | sed 's/^[[:space:]]*//' | cut -c 1-160 || true)"
  echo "${line:-see $1}"
}

# A Mac notification, at most every 6 hours.
notify() {
  local stamp="$state/notified" now last
  now="$(date +%s)"
  last="$(cat "$stamp" 2>/dev/null || echo 0)"
  [[ "$last" =~ ^[0-9]+$ ]] || last=0
  ((now - last >= 6 * 3600)) || return 0
  echo "$now" >"$stamp"
  /usr/bin/osascript - "$1" >/dev/null 2>&1 <<'APPLESCRIPT' || true
on run argv
  display notification (item 1 of argv) with title "Translator" subtitle "Signature renewal"
end run
APPLESCRIPT
}

# Logs a failed renewal and, in the signature's last day, notifies.
fail() {
  local reason="$1" expires="$2" left
  log "renewal failed: $reason"
  left=$((expires - $(date +%s)))
  ((expires == 0 || left < notify_below)) || return 0
  if ((expires == 0)); then
    notify "Couldn't renew Translator's signature: $reason."
  elif ((left > 0)); then
    notify "Translator stops opening $(when "$expires"). Renewing failed: $reason."
  else
    notify "Translator's signature ran out. Renewing failed: $reason."
  fi
}

renew() {
  local old_expires="$1" picked stamp file moved=0 info new_expires
  # Reachable first, so an absent phone leaves Xcode's cache alone.
  if ! picked="$("$root/scripts/app.sh" pick --device "$udid" 2>&1)"; then
    fail "the iPhone isn't on a cable or the same Wi-Fi (${picked#app.sh: })" "$old_expires"
    return 1
  fi
  # Without a cached profile, the build asks Apple for a new one.
  stamp="$(date +%Y%m%d-%H%M%S)"
  while IFS= read -r file; do
    mkdir -p "$state/old-profiles/$stamp"
    mv "$file" "$state/old-profiles/$stamp/"
    moved=$((moved + 1))
  done < <(cached_profiles)
  if ! "$root/scripts/app.sh" build --device "$udid" >"$state/last-build.log" 2>&1; then
    fail "the build failed: $(first_error "$state/last-build.log")" "$old_expires"
    return 1
  fi
  info="$(profile_info "$app/embedded.mobileprovision")"
  new_expires="${info%% *}"
  if ! [[ "$new_expires" =~ ^[0-9]+$ ]] || ((new_expires <= old_expires)); then
    fail "Apple didn't issue a new signature (see $state/last-build.log)" "$old_expires"
    return 1
  fi
  if ! "$root/scripts/app.sh" install --no-launch --device "$udid" >"$state/last-install.log" 2>&1; then
    fail "installing failed: $(first_error "$state/last-install.log")" "$old_expires"
    return 1
  fi
  log "renewed: signed until $(when "$new_expires") (set $moved cached profile(s) aside)"
}

check() {
  local expires left
  expires="$(recorded_expiry)"
  if ((expires == 0)); then
    log "no record of what $udid was given; renewing"
  else
    left=$((expires - $(date +%s)))
    if ((left >= renew_below)); then
      log "signed until $(when "$expires"); nothing to do"
      return 0
    fi
    log "signed until $(when "$expires"), under $((renew_below / 86400)) days away; renewing"
  fi
  renew "$expires"
}

# Sets udid: --device when it names a recorded install, so the job needs no phone to
# decide; otherwise whichever device scripts/app.sh picks.
resolve_device() {
  local picked
  if [[ -n "$device" && -f "$root/build/installed/$device.mobileprovision" ]]; then
    udid="$device"
    return 0
  fi
  if [[ -n "$device" ]]; then
    picked="$("$root/scripts/app.sh" pick --device "$device")" || exit 1
  else
    picked="$("$root/scripts/app.sh" pick)" || exit 1
  fi
  udid="${picked%%$'\t'*}"
}

# One run at a time. A lock older than 2 hours was left by a run that died.
take_lock() {
  local lock="$state/lock"
  mkdir -p "$state"
  if ! mkdir "$lock" 2>/dev/null; then
    if [[ -n "$(find "$lock" -maxdepth 0 -mmin +120 2>/dev/null)" ]]; then
      rm -rf "$lock"
      mkdir "$lock"
    else
      log "another renewal is running; skipping"
      exit 0
    fi
  fi
  trap 'rm -rf "'"$lock"'"' EXIT
}

trim_log() {
  [[ -f "$log_file" ]] || return 0
  if (($(wc -l <"$log_file") > 500)); then
    tail -n 500 "$log_file" >"$log_file.tmp" && mv "$log_file.tmp" "$log_file"
  fi
}

# The job runs on the hour, at login and after a wake. launchd skips a StartInterval
# run that falls while the Mac sleeps, but runs a missed calendar run when it wakes,
# which suits a laptop.
IFS= read -r -d '' agent_writer <<'PY' || true
import plistlib
import sys

path, label, script, udid, log = sys.argv[1:6]
with open(path, "wb") as file:
    plistlib.dump({
        "Label": label,
        "ProgramArguments": ["/bin/bash", script, "check", "--device", udid],
        "StartCalendarInterval": {"Minute": 0},
        "RunAtLoad": True,
        "StandardOutPath": log,
        "StandardErrorPath": log,
        "EnvironmentVariables": {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin"},
    }, file)
PY

enable() {
  resolve_device
  mkdir -p "$(dirname "$agent")"
  /usr/bin/python3 -I -c "$agent_writer" "$agent" "$label" "$root/scripts/renew.sh" "$udid" "$HOME/Library/Logs/translator-renew.log"
  launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$agent"
  echo "On: $label runs scripts/renew.sh check --device $udid hourly, after the Mac wakes and at login." >&2
  echo "Its log: $log_file" >&2
}

disable() {
  launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
  rm -f "$agent"
  echo "Off: $label is stopped and removed." >&2
}

status() {
  local file info found=false
  for file in "$root"/build/installed/*.mobileprovision; do
    [[ -f "$file" ]] || continue
    info="$(profile_info "$file")"
    [[ -n "$info" ]] || continue
    found=true
    echo "$(basename "$file" .mobileprovision): signed until $(when "${info%% *}")"
  done
  [[ $found == true ]] || echo "No install recorded yet; scripts/app.sh install records one."
  if launchctl print "gui/$(id -u)/$label" >/dev/null 2>&1; then
    echo "Job: on ($label, hourly, after the Mac wakes and at login)"
  else
    echo "Job: off; scripts/renew.sh enable turns it on"
  fi
  if [[ -f "$log_file" ]]; then
    echo "Log ($log_file):"
    tail -n 5 "$log_file"
  fi
}

udid=""
case "$command" in
  check | now)
    resolve_device
    take_lock
    trim_log
    if [[ $command == now ]]; then
      log "renewing now, as asked"
      renew "$(recorded_expiry)"
    else
      check
    fi
    ;;
  enable) enable ;;
  disable)
    [[ -z "$device" ]] || die "disable takes no --device"
    disable
    ;;
  status)
    [[ -z "$device" ]] || die "status takes no --device"
    status
    ;;
  *) die "unknown command: $command (scripts/renew.sh --help shows the usage)" ;;
esac
