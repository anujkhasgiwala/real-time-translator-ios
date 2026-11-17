#!/usr/bin/env bash
# Builds the iPhone app and puts it on a connected iPhone. See README.md, "Run on
# the iPhone".
set -euo pipefail

usage() {
  cat >&2 <<'EOF'
usage: scripts/app.sh <command> [options]

  generate    generate Translator.xcodeproj with XcodeGen
  build       build the app for the iPhone          [--device <id>] [--release]
  install     install the built app and launch it   [--device <id>] [--release]
              [--no-launch] [-- <app arguments>], e.g. -- -runDiagnostics
  pick        print the UDID and name of the device build and install would use
              [--device <id>]
  devices     list the devices Xcode knows

Without --device, the one connected iPhone is used. <id> is its UDID, its CoreDevice
identifier or its name, as `devices` lists them. build and install need Xcode;
generate needs only XcodeGen (brew install xcodegen).
EOF
  exit "${1:-2}"
}

die() {
  echo "app.sh: $*" >&2
  exit 1
}

root="$(cd "$(dirname "$0")/.." && pwd)"
project="$root/Translator.xcodeproj"
derived="$root/build/DerivedData"

[[ $# -ge 1 ]] || usage
command="$1"
shift
case "$command" in -h | --help | help) usage 0 ;; esac
device=""
configuration=Debug
launches=true
app_args=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --device)
      [[ $# -ge 2 && -n "$2" ]] || die "--device needs an id"
      device="$2"
      shift 2
      ;;
    --release)
      configuration=Release
      shift
      ;;
    --no-launch)
      launches=false
      shift
      ;;
    --)
      shift
      app_args=("$@")
      break
      ;;
    -h | --help) usage 0 ;;
    *) die "unknown argument: $1 (scripts/app.sh --help shows the usage)" ;;
  esac
done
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

# Exits unless Xcode, not just the Command Line Tools, is selected.
need_xcode() {
  local developer
  developer="$(xcode-select -p 2>/dev/null || true)"
  if [[ -z "$developer" || "$developer" == */CommandLineTools* ]] || ! xcrun --find xcodebuild >/dev/null 2>&1; then
    die "this needs Xcode, and the developer directory is ${developer:-not set}. Install Xcode from the App Store, open it once, then run: sudo xcode-select -s /Applications/Xcode.app"
  fi
  xcrun --find devicectl >/dev/null 2>&1 || die "this Xcode has no devicectl; it needs Xcode 15 or later"
}

# Reads devicectl's JSON listing and prints "<udid><TAB><name>" for the device to use.
# It's kept out of $(...), where bash 3.2 misreads a here-document.
IFS= read -r -d '' device_picker <<'PY' || true
import json
import sys

listing, wanted = sys.argv[1], sys.argv[2]
with open(listing) as file:
    devices = json.load(file).get("result", {}).get("devices", [])


# Xcode 27 moved the fields into "properties" and deprecated the old dictionaries, so
# both are read, the new ones winning.
def describe(device):
    new = device.get("properties") or {}
    hardware = {**(device.get("hardwareProperties") or {}), **(new.get("hardware") or {})}
    state = {**(device.get("deviceProperties") or {}), **(new.get("state") or {})}
    old_connection = device.get("connectionProperties") or {}
    connection = new.get("connection") or {}
    mode = state.get("developerModeStatus") or ""
    if isinstance(mode, dict):  # the new format: {"enabled": {}}
        mode = next(iter(mode), "")
    return {
        "udid": hardware.get("udid") or "",
        "identifier": device.get("identifier") or "",
        "name": state.get("name") or hardware.get("marketingName") or "",
        "serial": hardware.get("serialNumber") or "",
        "ecid": str(hardware.get("ecid") or ""),
        "type": hardware.get("deviceType") or "",
        "physical": hardware.get("reality", "physical") == "physical",
        "state": connection.get("state") or old_connection.get("tunnelState") or "",
        "paired": (connection.get("pairingState") or old_connection.get("pairingState")) == "paired",
        "developer_mode": mode,
        "model": hardware.get("marketingName") or hardware.get("productType") or "",
    }


def line(entry):
    return f"  {entry['name']}  ({entry['model']}, {entry['udid']}, {entry['state'] or 'state unknown'})"


def use(entry):
    """Prints the device and exits, or exits saying what it still needs."""
    name = entry["name"] or "The iPhone"
    if not entry["paired"] or not entry["udid"]:
        sys.exit(f"app.sh: {name} isn't paired with this Mac. Unlock it, open Xcode → Window → Devices and "
                 "Simulators, and tap Trust on the phone, then try again.")
    developer_mode = ("Developer Mode is on in Settings → Privacy & Security → Developer Mode, at the bottom. "
                      "Turning it on restarts the phone, which asks once more after you unlock it")
    # An unreachable phone's Developer Mode status is the last one seen, so reachability comes first.
    if entry["state"] == "unavailable":
        sys.exit(f"app.sh: {name} is paired, but this Mac can't reach it. Connect it with a cable, unlock it, and check "
                 f"that {developer_mode}. Then try again.")
    if entry["developer_mode"] == "disabled":
        sys.exit(f"app.sh: Developer Mode is off on {name}. Check that {developer_mode}. Then try again.")
    print(entry["udid"], entry["name"], sep="\t")
    sys.exit(0)


entries = [describe(device) for device in devices]
if wanted:
    for entry in entries:
        if wanted in (entry["udid"], entry["identifier"], entry["name"], entry["serial"], entry["ecid"]):
            use(entry)
    sys.exit(f"app.sh: there's no device {wanted!r}. The devices are:\n" + "\n".join(map(line, entries)))

# A paired iPhone that's away shows as unavailable; one plugged in but not yet paired shows
# up too, so that the message can say to pair it.
iphones = [
    e for e in entries
    if e["type"] == "iPhone" and e["physical"] and (e["state"] != "unavailable" or not e["paired"])
]
if len(iphones) == 1:
    use(iphones[0])
elif not iphones:
    # The only iPhone this Mac knows, though it can't reach it: say what it needs.
    known = [e for e in entries if e["type"] == "iPhone" and e["physical"]]
    if len(known) == 1:
        use(known[0])
    sys.exit("app.sh: no iPhone is connected. Connect it with a cable, unlock it and tap Trust, then try again.")
else:
    sys.exit("app.sh: more than one iPhone is connected, so pick one with --device <id>:\n" + "\n".join(map(line, iphones)))
PY

# Prints "<udid><TAB><name>" for the device to use: the one --device names, or else
# the only iPhone that isn't unavailable.
pick_device() {
  local listing picked status=0
  listing="$(mktemp -t app-devices)"
  if ! xcrun devicectl list devices --json-output "$listing" >/dev/null; then
    rm -f "$listing"
    die "devicectl couldn't list the devices"
  fi
  picked="$(/usr/bin/python3 -I -c "$device_picker" "$listing" "$device")" || status=$?
  rm -f "$listing"
  [[ $status -eq 0 ]] || exit 1
  echo "$picked"
}

# The value of a setting in Config/Local.xcconfig, or nothing.
local_setting() {
  local file="$root/Config/Local.xcconfig"
  [[ -f "$file" ]] || return 0
  sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*\([^[:space:]]*\).*/\1/p" "$file" | tail -n 1
}

check_signing() {
  [[ -f "$root/Config/Local.xcconfig" ]] ||
    die "there's no Config/Local.xcconfig. Copy Config/Local.xcconfig.example there and fill in your team id and bundle id prefix."
  local team prefix
  team="$(local_setting DEVELOPMENT_TEAM)"
  prefix="$(local_setting BUNDLE_ID_PREFIX)"
  [[ -n "$team" && "$team" != ABCDE12345 ]] ||
    die "set DEVELOPMENT_TEAM in Config/Local.xcconfig to your team id; the comments there say where to find it"
  [[ -n "$prefix" && "$prefix" != com.example && "$prefix" != com.yourname ]] ||
    die "set BUNDLE_ID_PREFIX in Config/Local.xcconfig to a prefix of your own, such as com.<yourname>: bundle ids are unique across Apple"
}

app_path() {
  echo "$derived/Build/Products/$configuration-iphoneos/Translator.app"
}

# Checks what the folder references and the static frameworks should have left in the app.
check_bundle() {
  local app framework
  app="$(app_path)"
  [[ -d "$app" ]] || die "the build finished, but there's no $app"
  [[ -f "$app/Fixtures/fixtures.json" && -d "$app/Fixtures/wav" ]] || die "$app has no Fixtures/ with its wav/ folder"
  # Xcode embeds a stub of about 33 KB for each and links the static library into the app.
  # A full copy would be the static library itself, embedded by mistake.
  for framework in onnxruntime; do
    local binary="$app/Frameworks/$framework.framework/$framework"
    if [[ -f "$binary" && $(stat -f %z "$binary") -gt 1000000 ]]; then
      echo "app.sh: warning: the app embeds all of $framework.framework, which is static: it's dead weight there. It installs and runs anyway." >&2
    fi
  done
}

generate() {
  local xcodegen
  xcodegen="$(command -v xcodegen || true)"
  if [[ -z "$xcodegen" && -x /opt/homebrew/bin/xcodegen ]]; then
    xcodegen=/opt/homebrew/bin/xcodegen
  fi
  [[ -n "$xcodegen" ]] || die "XcodeGen isn't installed: brew install xcodegen"
  "$xcodegen" generate --spec "$root/project.yml"
  if [[ ! -f "$root/Config/Local.xcconfig" ]]; then
    echo "Next: copy Config/Local.xcconfig.example to Config/Local.xcconfig and fill it in." >&2
  fi
}

build() {
  need_xcode
  [[ -d "$project" ]] || die "there's no Translator.xcodeproj; run scripts/app.sh generate first"
  check_signing
  local picked udid name
  picked="$(pick_device)"
  udid="${picked%%$'\t'*}"
  name="${picked#*$'\t'}"
  echo "Building $configuration for $name ($udid)" >&2
  # LiteRT-LM's repository keeps large test files in Git LFS; the build needs only its sources.
  GIT_LFS_SKIP_SMUDGE=1 xcodebuild \
    -project "$project" \
    -scheme Translator \
    -configuration "$configuration" \
    -destination "platform=iOS,id=$udid" \
    -derivedDataPath "$derived" \
    -allowProvisioningUpdates \
    -allowProvisioningDeviceRegistration \
    build
  check_bundle
  echo "Built $(app_path)" >&2
}

install_app() {
  need_xcode
  local app picked udid name bundle_id launch
  app="$(app_path)"
  if [[ ! -d "$app" ]]; then
    if [[ $configuration == Release ]]; then
      die "there's no $app; run scripts/app.sh build --release first"
    fi
    die "there's no $app; run scripts/app.sh build first"
  fi
  picked="$(pick_device)"
  udid="${picked%%$'\t'*}"
  name="${picked#*$'\t'}"
  bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")"
  echo "Installing on $name ($udid)" >&2
  xcrun devicectl device install app --device "$udid" "$app"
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
  echo "Launching $bundle_id" >&2
  launch=(xcrun devicectl device process launch --device "$udid" --terminate-existing "$bundle_id")
  if [[ ${#app_args[@]} -gt 0 ]]; then
    launch+=(-- "${app_args[@]}")
  fi
  if ! "${launch[@]}"; then
    cat >&2 <<'EOF'
app.sh: the app is installed, but it didn't launch. Check that the iPhone is unlocked. After
the first install with a free Apple ID, also trust the developer on the iPhone: Settings →
General → VPN & Device Management → your Apple ID → Trust. Then run the install again.
EOF
    exit 1
  fi
}

case "$command" in
  generate) generate ;;
  build) build ;;
  install) install_app ;;
  pick)
    need_xcode
    pick_device
    ;;
  devices)
    need_xcode
    xcrun devicectl list devices
    ;;
  *) die "unknown command: $command (scripts/app.sh --help shows the usage)" ;;
esac
