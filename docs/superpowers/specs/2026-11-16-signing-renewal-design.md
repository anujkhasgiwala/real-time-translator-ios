# Keeping the Free Signature Renewed: Design

- **Date:** 2026-11-16
- **Status:** approved in chat (option 1, renew from the Mac, over AltStore). The thresholds were halved later the same day, at the owner's request: renew below 2 days instead of 4, and warn in the last day instead of the last 2.

## 1. Goal

Keep the app opening on a free Apple ID without paying for the Developer Program. A free signature lasts 7 days and can't be extended, so the Mac renews it before it runs out, and the app itself warns if the renewals stop.

## 2. Facts this design relies on

Checked on 2026-11-16, with Xcode 27.2 and the iPhone on iOS 27.3:
- **A free profile lasts exactly 7 days.** Today's build got one created Nov 16 16:44:33 that expires Nov 23 16:44:33.
- **Rebuilding doesn't renew it.** Each Oct 22 build carried the profile created Oct 21 11:18, which expired Oct 28 11:18. Xcode keeps using its cached copy in `~/Library/Developer/Xcode/UserData/Provisioning Profiles/<uuid>.mobileprovision` until it expires.
- **With no cached copy, `xcodebuild -allowProvisioningUpdates` gets a new profile from Apple in seconds.** Today's whole build took 21 s.
- **Installing over the app keeps its data,** including the 3 GB of models.
- **`devicectl` can't read the profile of the installed copy,** so the Mac keeps its own record of what it installed.

To verify when it's built: a cached copy set aside while it's still valid makes Xcode fetch a new one with a fresh 7 days. AltStore's refresh relies on the same Apple request returning a new profile.

## 3. Why not AltStore or SideStore

AltStore imitates Xcode's sign-in from a third-party app, and Apple's changes have broken it before. It also needs AltServer running on this Mac on the same Wi-Fi, so it depends on the Mac just as much. SideStore drops the Mac, but adds a VPN app, a pairing file that an iPhone reset breaks, and a third-party anisette server. Both take the Apple ID password, and this Mac is MDM-managed. Xcode's own signing is the path Apple supports.

## 4. Design

### `scripts/app.sh install`

- **Records what it installed:** after a successful install, it copies the app's `embedded.mobileprovision` to `build/installed/<udid>.mobileprovision`.
- **`--no-launch`** installs without launching, for the renewal job: launching needs an unlocked phone, and installing doesn't.

### `scripts/renew.sh`

| Command | What it does |
|---|---|
| `check [--device <id>]` | The job. Renews when the recorded install has fewer than 2 days left, or when there's no record. |
| `now [--device <id>]` | Renews regardless of the date. |
| `enable [--device <id>]` | Installs the LaunchAgent for that iPhone and starts it. |
| `disable` | Stops the LaunchAgent and removes it. |
| `status` | Shows when the installed copy's signature runs out, whether the job is loaded, and the log's last lines. |

**A renewal:**
1. Moves Xcode's cached profiles for `<team id>.<bundle id>` into `build/renew/old-profiles/`, so Xcode asks Apple for a new one. Profiles for other apps are left alone.
2. Runs `scripts/app.sh build`.
3. Checks that the new build's profile expires later than the recorded one. If it doesn't, the renewal failed.
4. Runs `scripts/app.sh install --no-launch`, which records the new profile.

**The job:**
- A LaunchAgent, `<bundle id prefix>.translator.renew`, in `~/Library/LaunchAgents`.
- It runs `renew.sh check --device <udid>` on the hour (`StartCalendarInterval`), and at every login (`RunAtLoad`), so a restart needs nothing from you.
- launchd runs a missed calendar run as soon as the Mac wakes. The first version used `StartInterval` every 2 hours, which launchd skips while the Mac sleeps. On 2026-11-16 a laptop asleep from 17:15 to 19:15 missed its 19:01 run.
- The 2-day threshold gives it 2 days to catch the phone on a cable or the same Wi-Fi, and a renewal about every 5 days.

**Logs:**
- One line per run in `build/renew/renew.log`, trimmed to its last 500 lines.
- The last renewal's full build and install output in `build/renew/last-build.log` and `last-install.log`.
- Anything the script prints before its own logging starts goes to `~/Library/Logs/translator-renew.log`.

**Failures:**
- **In the last day,** a failed renewal shows a Mac notification, at most once every 6 hours. The first day of the window retries quietly. The notification names the cause:
  - the phone isn't reachable;
  - the build failed, with its first error;
  - Apple returned no new profile.
- **An unreachable phone fails fast** at `app.sh`'s device check, and the job tries again an hour later.
- **A lock directory keeps two runs from overlapping.** A lock older than 2 hours is stale and is removed.

### The app

- **`ProvisioningProfile` in TranslatorCore** reads `ExpirationDate` from a profile's bytes. It finds the XML property list inside the CMS envelope by its markers, then parses it. It's tested on the Mac, like the rest of TranslatorCore.
- **Its warning text** applies in the last day, the second half of the renewal window: "Translator stops opening in 23 hours…", "in 1 hour", "in under an hour", and "Translator's signature ran out…" afterwards.
- **Settings shows "Signed until <date>".**
- **The Start screen shows the warning** at the top of its form.
- **At launch, a `[perf]` line logs** when the signature runs out.
- A build without a profile, such as one for the Simulator, shows neither.

The warning doesn't depend on the Mac job. If the job ever stops running, the phone still says so a day ahead.

## 5. Testing

- **Unit tests:** the parser on synthetic envelopes (bytes around a plist, no plist, no `ExpirationDate`), and the warning at each threshold. No real profile goes into the repo, because it names the team and the devices.
- **Shell:** `bash -n` on both scripts, and ShellCheck if it's installed.
- **Live, with the iPhone connected:**
  - `renew.sh now` gets a profile with a new UUID and a later creation date, which shows that Apple issued a fresh one;
  - `renew.sh enable`, then `launchctl print` shows the job loaded;
  - its first run at load logs "nothing to do";
  - Settings on the phone shows the new date.

## 6. Not in scope

- Local notifications on the phone. After a renewal the app hasn't seen yet, a notification it had scheduled would raise a false alarm.
- Building from a clean checkout. The job builds the working tree, like `app.sh` does. A broken working tree fails the build, which the log and the notification report.
