# Signing Renewal Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The app keeps opening on a free Apple ID. The Mac renews the 7-day signature before it runs out, and the app warns in its last 2 days if renewals stop.

**Architecture:**
- **`scripts/renew.sh`,** run every 2 hours by a LaunchAgent, sets Xcode's cached profile aside, builds and installs, but only once fewer than 4 days are left.
- **`scripts/app.sh install` records** the profile it installed for each device, because `devicectl` can't read it back.
- **A small `ProvisioningProfile` type in TranslatorCore** gives the app its expiry and warning text.

**Tech Stack:** bash 3.2 (macOS `/bin/bash`), launchd, `security cms`, Python 3 `plistlib` (`/usr/bin/python3`), Swift 6, Swift Testing, SwiftUI.

**Spec:** `docs/superpowers/specs/2026-11-16-signing-renewal-design.md`

**Status:** Done in 95a40c1..0b6ceb2, and verified live: a renewal got a new profile while the old one was still valid, and the job is loaded. Follow-ups:
- the thresholds were halved: renew below 2 days, and notify and warn in the last day;
- the job runs hourly on `StartCalendarInterval` instead of every 2 hours on `StartInterval`, which launchd skips while the Mac sleeps;
- a renewal over Wi-Fi, with the phone locked, was verified.

The code blocks below show the first version; the repo is the reference.

---

## Ground rules

- **Repo:** `real-time-translator-ios`, a personal git repo, branch `master`. Commit locally. Push only when the owner asks.
- **Commits:** plain messages ending with a `Co-Authored-By:` trailer naming the model. The owner asked for the trailer on 2026-11-09, so older commits don't have one.
- **Shell:** both scripts run under macOS's bash 3.2:
  - no associative arrays or `mapfile`;
  - never expand an empty array under `set -u`;
  - keep here-documents out of `$(...)`.
- **Swift tests:** `scripts/test-core.sh`.
- **A new Swift file needs `scripts/app.sh generate`** before an Xcode build, because XcodeGen lists the sources.

## Files

| File | Change |
|---|---|
| `TranslatorCore/Sources/TranslatorCore/ProvisioningProfile.swift` | Create: expiry from a profile's bytes, and the warning text. |
| `TranslatorCore/Tests/TranslatorCoreTests/ProvisioningProfileTests.swift` | Create: its tests. |
| `App/Support/Signing.swift` | Create: the app's own profile, its formatted expiry, and the launch log line. |
| `App/Screens/SettingsView.swift` | Modify: a "Signature" section. |
| `App/Screens/StartView.swift` | Modify: the warning at the top of the form. |
| `App/TranslatorApp.swift` | Modify: log the expiry at launch. |
| `scripts/app.sh` | Modify: `pick`, `install --no-launch`, and the install record. |
| `scripts/renew.sh` | Create: check, now, enable, disable and status. |
| `README.md` | Modify: a "Keeping it signed" section. |

---

### Task 1: `ProvisioningProfile`

**Files:**
- Create: `TranslatorCore/Tests/TranslatorCoreTests/ProvisioningProfileTests.swift`
- Create: `TranslatorCore/Sources/TranslatorCore/ProvisioningProfile.swift`

- [ ] **Step 1: Write the failing tests**

```swift
import Foundation
import Testing
import TranslatorCore

@Suite struct ProvisioningProfileTests {
    /// Binary bytes around an XML property list, like the CMS envelope Xcode embeds.
    private func envelope(_ plist: String) -> Data {
        Data([0x30, 0x80, 0x06, 0x09, 0x2A, 0x86]) + Data(plist.utf8) + Data([0xA0, 0x82, 0x00, 0x00, 0x31, 0x00])
    }

    private func plist(_ body: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
        \(body)
        </dict>
        </plist>
        """
    }

    @Test func readsTheExpirationDate() throws {
        let data = envelope(plist("""
            <key>Name</key><string>iOS Team Provisioning Profile: com.example.translator</string>
            <key>ExpirationDate</key><date>2026-11-24T00:44:33Z</date>
            """))
        let profile = try #require(ProvisioningProfile(data: data))
        #expect(profile.expiration == ISO8601DateFormatter().date(from: "2026-11-24T00:44:33Z"))
    }

    @Test func isNilWithoutAPropertyList() {
        #expect(ProvisioningProfile(data: Data([0x30, 0x80, 0x01, 0x02])) == nil)
        #expect(ProvisioningProfile(data: Data()) == nil)
    }

    @Test func isNilWithoutAnExpirationDate() {
        #expect(ProvisioningProfile(data: envelope(plist("<key>Name</key><string>x</string>"))) == nil)
    }

    @Test func isNilWhenThePropertyListIsCutOff() {
        let cut = plist("<key>ExpirationDate</key><date>2026-11-24T00:44:33Z</date>")
            .replacingOccurrences(of: "</plist>", with: "")
        #expect(ProvisioningProfile(data: envelope(cut)) == nil)
    }

    @Test func warnsOnlyInTheLastTwoDays() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let hour: TimeInterval = 3600
        func warning(_ left: TimeInterval) -> String? {
            ProvisioningProfile(expiration: now + left).warning(now: now)
        }
        #expect(warning(48 * hour) == nil)
        #expect(warning(48 * hour - 1)?.hasPrefix("Translator stops opening in 1 day.") == true)
        #expect(warning(24 * hour)?.hasPrefix("Translator stops opening in 1 day.") == true)
        #expect(warning(24 * hour - 1)?.hasPrefix("Translator stops opening in 23 hours.") == true)
        #expect(warning(hour + 1)?.hasPrefix("Translator stops opening in 1 hour.") == true)
        #expect(warning(hour - 1)?.hasPrefix("Translator stops opening in under an hour.") == true)
        #expect(warning(0)?.hasPrefix("Translator's signature ran out") == true)
        #expect(warning(-5 * hour)?.hasPrefix("Translator's signature ran out") == true)
    }

    @Test func everyWarningSaysHowToRenew() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        for left: TimeInterval in [47 * 3600, 5 * 3600, 60, -60] {
            let text = ProvisioningProfile(expiration: now + left).warning(now: now)
            #expect(text?.hasSuffix("so it can renew the signature.") == true)
        }
    }
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `scripts/test-core.sh --filter ProvisioningProfileTests`
Expected: a build failure, "cannot find 'ProvisioningProfile' in scope".

- [ ] **Step 3: Write `ProvisioningProfile`**

```swift
import Foundation

/// When the app's signature runs out, read from its `embedded.mobileprovision`.
///
/// A free Apple ID signs the app for 7 days. After that iOS won't open it until it's
/// installed again with a new profile, which `scripts/renew.sh` does from the Mac.
public struct ProvisioningProfile: Sendable, Equatable {
    public let expiration: Date

    public init(expiration: Date) {
        self.expiration = expiration
    }

    /// Reads a profile file: a signed CMS envelope around an XML property list. The
    /// property list is found by its markers. The envelope's signature isn't checked,
    /// which iOS did when it installed the app.
    public init?(data: Data) {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.upperBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(
                  from: data.subdata(in: start.lowerBound..<end.upperBound), format: nil
              ) as? [String: Any],
              let expiration = plist["ExpirationDate"] as? Date
        else { return nil }
        self.expiration = expiration
    }

    /// How long before the signature runs out the warning shows.
    public static let warningLead: TimeInterval = 2 * 24 * 3600

    /// A warning for the Start screen in the signature's last 2 days and after it ran out,
    /// or nil before then.
    public func warning(now: Date) -> String? {
        let left = expiration.timeIntervalSince(now)
        guard left < Self.warningLead else { return nil }
        let renew = "Connect your iPhone to your Mac, by cable or on the same Wi-Fi, so it can renew the signature."
        guard left > 0 else {
            return "Translator's signature ran out, so it won't open again once it's closed. \(renew)"
        }
        let when: String
        if left < 3600 {
            when = "in under an hour"
        } else if left < 24 * 3600 {
            let hours = Int(left / 3600)
            when = hours == 1 ? "in 1 hour" : "in \(hours) hours"
        } else {
            when = "in 1 day"
        }
        return "Translator stops opening \(when). \(renew)"
    }
}
```

- [ ] **Step 4: Run the tests to see them pass**

Run: `scripts/test-core.sh --filter ProvisioningProfileTests`
Expected: 6 tests pass.

Then run: `scripts/test-core.sh`
Expected: every test passes.

- [ ] **Step 5: Commit**

```bash
git add TranslatorCore/Sources/TranslatorCore/ProvisioningProfile.swift TranslatorCore/Tests/TranslatorCoreTests/ProvisioningProfileTests.swift
git commit -m "Read when the signature runs out, and warn in its last 2 days" -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

### Task 2: Show the signature in the app

**Files:**
- Create: `App/Support/Signing.swift`
- Modify: `App/Screens/SettingsView.swift`, the `Form` body, after the "Models" section
- Modify: `App/Screens/StartView.swift`, the top of the `Form`
- Modify: `App/TranslatorApp.swift`, `TranslatorApp`

The app layer has no test target. It's checked by building, and on the phone.

- [ ] **Step 1: Create `App/Support/Signing.swift`**

```swift
import Foundation
import TranslatorCore

/// The profile this copy of the app was installed with. A free Apple ID's lasts 7 days;
/// on the Mac, `scripts/renew.sh` installs a new one before then.
enum Signing {
    /// Nil without a profile, as in the Simulator.
    static let profile: ProvisioningProfile? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url)
        else { return nil }
        return ProvisioningProfile(data: data)
    }()

    /// When the signature runs out, for Settings and the launch log.
    static var expirationText: String? {
        profile?.expiration.formatted(date: .abbreviated, time: .shortened)
    }

    /// A "[perf]" line saying when the signature runs out.
    static func noteAtLaunch() {
        PerfLog.note(expirationText.map { "signed until \($0)" } ?? "no provisioning profile")
    }
}
```

- [ ] **Step 2: Settings: add the "Signature" section after "Models"**

```swift
            if let expirationText = Signing.expirationText {
                Section {
                    LabeledContent("Signed until", value: expirationText)
                } header: {
                    Text("Signature")
                } footer: {
                    Text("A free Apple ID signs Translator for 7 days. On the Mac, scripts/renew.sh installs a new signature when fewer than 4 days are left.")
                }
            }
```

- [ ] **Step 3: Start: add the warning as the form's first section**

```swift
                if let warning = Signing.profile?.warning(now: .now) {
                    Section {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
```

- [ ] **Step 4: Log the expiry at launch**

In `TranslatorApp`, after `@State private var model = AppModel()`:

```swift
    init() {
        Signing.noteAtLaunch()
    }
```

- [ ] **Step 5: Generate and build**

Run: `scripts/app.sh generate && scripts/app.sh build --device <udid>`
Expected: `** BUILD SUCCEEDED **` and "Built …/Translator.app".

- [ ] **Step 6: Commit**

```bash
git add App/Support/Signing.swift App/Screens/SettingsView.swift App/Screens/StartView.swift App/TranslatorApp.swift
git commit -m "Show when the signature runs out, and warn on Start in its last 2 days" -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

### Task 3: `app.sh`: `pick`, `install --no-launch`, and the install record

**Files:**
- Modify: `scripts/app.sh`, in its usage, argument parsing, `install_app` and command dispatch

- [ ] **Step 1: Usage**

Replace the `install` and `devices` lines of the usage with:

```
  install     install the built app and launch it   [--device <id>] [--release]
              [--no-launch] [-- <app arguments>], e.g. -- -runDiagnostics
  pick        print the UDID and name of the device build and install would use
              [--device <id>]
  devices     list the devices Xcode knows
```

- [ ] **Step 2: Parse `--no-launch`**

Add `launches=true` next to `configuration=Debug`. Add this case to the option loop, before `--)`:

```bash
    --no-launch)
      launches=false
      shift
      ;;
```

Replace the validation `case` after the loop with:

```bash
case "$command" in
  generate | devices)
    [[ -z "$device" && $configuration == Debug && ${#app_args[@]} -eq 0 && $launches == true ]] || die "$command takes no options"
    ;;
  pick)
    [[ $configuration == Debug && ${#app_args[@]} -eq 0 && $launches == true ]] || die "pick takes only --device"
    ;;
  build)
    [[ ${#app_args[@]} -eq 0 ]] || die "build takes no app arguments; pass them to install"
    [[ $launches == true ]] || die "--no-launch is for install"
    ;;
  install)
    [[ $launches == true || ${#app_args[@]} -eq 0 ]] || die "--no-launch takes no app arguments"
    ;;
esac
```

- [ ] **Step 3: Record and maybe skip the launch in `install_app`**

After `xcrun devicectl device install app --device "$udid" "$app"`:

```bash
  # What each device was last given, for scripts/renew.sh: devicectl can't read the
  # profile of an installed app.
  if [[ -f "$app/embedded.mobileprovision" ]]; then
    mkdir -p "$root/build/installed"
    cp "$app/embedded.mobileprovision" "$root/build/installed/$udid.mobileprovision"
  fi
  if [[ $launches == false ]]; then
    echo "Installed $bundle_id; not launching it (--no-launch)" >&2
    return 0
  fi
```

- [ ] **Step 4: Dispatch `pick`**

Add to the final `case`, before `devices)`:

```bash
  pick)
    need_xcode
    pick_device
    ;;
```

- [ ] **Step 5: Check it**

Run: `bash -n scripts/app.sh && scripts/app.sh pick && scripts/app.sh build --no-launch; echo "exit=$?"`
Expected: no syntax errors, then the iPhone's `<udid><TAB><name>`, then "app.sh: --no-launch is for install" and `exit=1`.

- [ ] **Step 6: Commit**

```bash
git add scripts/app.sh
git commit -m "Let app.sh install without launching, record what it installed, and pick a device" -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

### Task 4: `scripts/renew.sh`

**Files:**
- Create: `scripts/renew.sh`, executable

- [ ] **Step 1: Write the script**

```bash
#!/usr/bin/env bash
# Keeps the iPhone app's free signature renewed. A free Apple ID's signature lasts 7 days,
# and rebuilding doesn't renew it: Xcode reuses its cached profile until that runs out. A
# renewal sets the cached profile aside, builds and installs over the app, which keeps its
# models. See README.md, "Keeping it signed".
set -euo pipefail

usage() {
  cat >&2 <<'EOF'
usage: scripts/renew.sh <command> [--device <id>]

  check     renew if the installed signature has fewer than 4 days left (what the job runs)
  now       renew whatever the date
  enable    install the job that runs `check` every 2 hours and at login, and start it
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
renew_below=$((4 * 86400))
notify_below=$((2 * 86400))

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

# Logs a failed renewal and, in the signature's last 2 days, notifies.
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
    log "signed until $(when "$expires"), under 4 days away; renewing"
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

IFS= read -r -d '' agent_writer <<'PY' || true
import plistlib
import sys

path, label, script, udid, log = sys.argv[1:6]
with open(path, "wb") as file:
    plistlib.dump({
        "Label": label,
        "ProgramArguments": ["/bin/bash", script, "check", "--device", udid],
        "StartInterval": 7200,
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
  echo "On: $label runs scripts/renew.sh check --device $udid every 2 hours and at login." >&2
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
    echo "Job: on ($label, every 2 hours and at login)"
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
```

- [ ] **Step 2: Record an install made before `app.sh` recorded installs**

Without a record, `check` renews, and installing ends the running app, which could be in the middle of its first model download. Today's install carried the profile Xcode still has cached, so copy that one. Its UUID is the one in the built app's `embedded.mobileprovision`, as `security cms -D -i` shows:

Run: `mkdir -p build/installed && cp "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles/<uuid>.mobileprovision" build/installed/<udid>.mobileprovision`

- [ ] **Step 3: Syntax and the quiet paths**

Run: `chmod +x scripts/renew.sh && bash -n scripts/renew.sh && scripts/renew.sh status && scripts/renew.sh check; echo "exit=$?"`
Expected:
- no syntax errors;
- `status` prints the iPhone's "signed until" date from today's install, and "Job: off";
- `check` logs "signed until …; nothing to do" and exits 0.

- [ ] **Step 4: Commit**

```bash
git add scripts/renew.sh
git commit -m "Add renew.sh, which keeps the free signature renewed from the Mac" -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

### Task 5: Live renewal, the job, and the README

**Files:**
- Modify: `README.md`, "Run on the iPhone" step 4, and a new "Keeping it signed" section after it

- [ ] **Step 1: Renew for real**

With the iPhone connected, after the app's first model download has finished, because an install ends a running app:

Run: `scripts/renew.sh now && scripts/renew.sh status`
Expected:
- "renewed: signed until <7 days from now> (set 1 cached profile(s) aside)";
- a profile with a new UUID and a later `CreationDate` than today's first build. Compare `security cms -D -i build/installed/<udid>.mobileprovision` with the one set aside in `build/renew/old-profiles/`.

- [ ] **Step 2: Turn the job on**

Run: `scripts/renew.sh enable && launchctl print gui/$(id -u)/<prefix>.translator.renew | head -20 && tail -n 2 build/renew/renew.log`
Expected:
- the job is loaded, with `run interval = 7200 seconds`;
- the log's last line, from the run at load, is "signed until …; nothing to do".

- [ ] **Step 3: README**

Replace step 4 of "Run on the iPhone" with:

```
4. With a free Apple ID, the app stops opening after 7 days. `scripts/renew.sh` renews it; see "Keeping it signed".
```

Add after "Run on the iPhone":

````markdown
## Keeping it signed

A free Apple ID's signature lasts 7 days, and rebuilding doesn't renew it: Xcode reuses its cached profile until that runs out. `scripts/renew.sh` sets that profile aside so Apple issues a new one, then builds and installs over the app, which keeps its models.

```sh
scripts/renew.sh enable    # with the iPhone connected: the job that renews it, every 2 hours and at login
scripts/renew.sh status    # when the signature runs out, whether the job is on, the log's end
scripts/renew.sh now       # renew right away
scripts/renew.sh disable   # remove the job
```

- **When it renews:** once fewer than 4 days are left, whenever the iPhone is on a cable or the same Wi-Fi as the Mac.
- **When it can't:**
  - in the last 2 days, a failed renewal shows a Mac notification, at most every 6 hours;
  - the app's Start screen shows a warning;
  - Settings shows when the signature runs out.
- **Log:** `build/renew/renew.log`.
- **It builds the working tree,** so a change that doesn't build stops renewals until it's fixed.
- **Why there's a record:** `scripts/app.sh install` records each device's profile in `build/installed/`, because `devicectl` can't read it back.
````

- [ ] **Step 4: Commit**

```bash
git add README.md
git commit -m "Document keeping the signature renewed" -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

## Done when

- `scripts/test-core.sh` passes, including the 6 new tests.
- `renew.sh now` installed a profile with a new UUID and a later creation date.
- The job is loaded, and its run at load logged "nothing to do".
- Settings on the phone shows the new "Signed until" date.
