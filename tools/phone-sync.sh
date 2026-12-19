#!/bin/bash
# Phone <-> this Mac: copy new recordings from the app into data/, back up the app's saved state, and reinstall when needed (a free signature has to be renewed every 7 days).
#
#   sh tools/phone-sync.sh             copy files, back up the saved state; write only a small list to the phone (see "backed up" below)
#   sh tools/phone-sync.sh --install   first get a fresh 7-day signature, rebuild and install to the phone (data is kept), then copy files and back up the saved state
#
# Just have the phone on the cable and unlocked. It looks for the one paired, available iPhone; with two, name one with AURION_DEVICE (name or UDID).
# Where files go:
#   aurion-*.csv                      -> data/recordings/
#   aurion-scan-*, aurion-listen-*    -> data/scans/
#   the app's saved state (fuel estimate, misfire totals, daily backups, etc.) -> private/phone-state/<timestamp>/   (private/ is not under version control)
# A file that already exists under the same name is not copied again; it is replaced only if the phone's copy has grown (it was still recording at the last copy), after checking that the old one is the beginning of the new one.
# Remember to register newly copied recordings in data/README.md.
#
# "Backed up" list: for each file on the phone, if the Mac has a file with the same name and size that was compared byte for byte and is identical, it goes on the list,
# written to the app's Library/Application Support/OBDMeter/backed-up.json. The app's export/share page uses it to mark files "backed up":
# marked ones can be deleted with a left swipe; unmarked ones ask first. Files already compared are recorded in private/phone-state/verified.tsv so they are not compared again.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
BUNDLE="dev.obdmeter.recorder.k7q2"
BUILD_DIR="${AURION_BUILD_DIR:-$HOME/Library/Caches/OBDMeter-build}"
DATA="${AURION_DATA_DIR:-data}"            # can point elsewhere to try the script without touching the real data/
STATE="${AURION_STATE_DIR:-private/phone-state}"
case "$DATA" in /*) ;; *) DATA="$ROOT/$DATA" ;; esac
case "$STATE" in /*) ;; *) STATE="$ROOT/$STATE" ;; esac
PROFILES="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/obdmeter-sync.XXXXXX")"
cleanup() {   # if interrupted: first put back old signature files not yet replaced by a new one, then delete the temp folder
    if [ -d "$WORK/old-profiles" ] && [ -z "${SIGNED:-}" ]; then
        find "$WORK/old-profiles" -name '*.mobileprovision' -exec mv -n {} "$PROFILES/" \;
    fi
    rm -rf "$WORK"
}
trap cleanup EXIT

# ---- find the phone
xcrun devicectl list devices --json-output "$WORK/devices.json" -q >/dev/null 2>&1 || true
DEVICE="$(/usr/bin/python3 -I - "$WORK/devices.json" "${AURION_DEVICE:-}" <<'EOF'
import json, sys
try:
    devs = json.load(open(sys.argv[1]))["result"]["devices"]
except Exception:
    devs = []
want = sys.argv[2]
ok = []
for d in devs:
    hw, conn, props = d.get("hardwareProperties", {}), d.get("connectionProperties", {}), d.get("deviceProperties", {})
    if hw.get("reality") != "physical" or hw.get("deviceType") != "iPhone":
        continue
    if conn.get("pairingState") != "paired" or conn.get("tunnelState") == "unavailable":
        continue
    name, udid = props.get("name", ""), hw.get("udid", "")
    if want and want not in (name, udid, d.get("identifier", "")):
        continue
    ok.append((udid, name))
if len(ok) == 1:
    print(ok[0][0])
elif not ok:
    sys.stderr.write("No paired, available iPhone found (is the cable connected and the phone unlocked?)\n")
else:
    sys.stderr.write("%d iPhones are available: %s. Pick one with AURION_DEVICE=name.\n" % (len(ok), ", ".join(n for _, n in ok)))
EOF
)"
[ -n "$DEVICE" ] || exit 1

# ---- reinstall (renew the signature)
if [ "${1:-}" = "--install" ]; then
    echo "== Build and install to the phone (intermediate files are in $BUILD_DIR, a few hundred MB, safe to delete any time)"
    build() {
        xcodebuild -project OBDMeter/OBDMeter.xcodeproj -scheme OBDMeter -destination "id=$DEVICE" \
            -allowProvisioningUpdates -derivedDataPath "$BUILD_DIR" build > "$WORK/build.log" 2>&1
    }
    # Get a new signature every time: Xcode keeps reusing an unexpired signature file, so move this app's (main app and Dynamic Island widget) out of the way to make it generate a fresh 7-day one.
    # If that cannot be generated (no network, Apple refuses), put the old ones back and install with the old signature. Only this app's files are touched, never other apps'.
    mkdir -p "$WORK/old-profiles"
    for f in "$PROFILES"/*.mobileprovision; do
        [ -e "$f" ] || continue
        name="$(security cms -D -i "$f" 2>/dev/null | plutil -extract Name raw - 2>/dev/null || true)"
        case "$name" in *" $BUNDLE" | *" $BUNDLE.live") mv "$f" "$WORK/old-profiles/" ;; esac
    done
    if ! build; then
        echo "  Could not get a new signature; putting the old ones back and trying once more"
        cp "$WORK/build.log" "$WORK/build-first.log"
        find "$WORK/old-profiles" -name '*.mobileprovision' -exec mv -n {} "$PROFILES/" \;
        build || { tail -30 "$WORK/build.log"; echo "Build failed"; exit 1; }
    fi
    SIGNED=1
    APP="$BUILD_DIR/Build/Products/Debug-iphoneos/OBDMeter.app"
    xcrun devicectl device install app --device "$DEVICE" "$APP" > "$WORK/install.log" 2>&1 \
        || { tail -15 "$WORK/install.log"; echo "Install failed (is the phone unlocked?)"; exit 1; }
    # A free signature's 7 days count from the moment the signature file was generated.
    expires="$(security cms -D -i "$APP/embedded.mobileprovision" 2>/dev/null | plutil -extract ExpirationDate raw - 2>/dev/null || true)"
    echo "  Installed on the phone. Signature expires: $(/usr/bin/python3 -I -c 'import sys, datetime as d; t = d.datetime.strptime(sys.argv[1], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=d.timezone.utc).astimezone(); left = t - d.datetime.now(d.timezone.utc); print(t.strftime("%m-%d %H:%M") + " (%.1f days left)" % (left.total_seconds() / 86400))' "$expires" 2>/dev/null || echo "unreadable")"
elif [ -n "${1:-}" ]; then
    echo "Unknown argument: $1 (only --install)"; exit 2
fi

from_phone() {   # path on the phone (relative to the app's container) -> path on this Mac
    xcrun devicectl device copy from --device "$DEVICE" --domain-type appDataContainer --domain-identifier "$BUNDLE" \
        --source "$1" --destination "$2" -q >/dev/null
}

# ---- recordings and scans
echo "== Recordings"
xcrun devicectl device info files --device "$DEVICE" --domain-type appDataContainer --domain-identifier "$BUNDLE" \
    --subdirectory Documents --json-output "$WORK/docs.json" -q >/dev/null
/usr/bin/python3 -I - "$WORK/docs.json" > "$WORK/list.txt" <<'EOF'
import json, sys
for f in json.load(open(sys.argv[1]))["result"]["files"]:
    if f.get("resources", {}).get("isDirectory"):
        continue
    name = f["name"]
    if "/" in name or "\t" in name or not name.lower().endswith((".csv", ".json")):
        continue
    print("%s\t%d" % (name, f.get("metadata", {}).get("size", -1)))
EOF
new=0
while IFS=$'\t' read -r name size; do
    case "$name" in
        aurion-scan-*|aurion-listen-*) dir="$DATA/scans" ;;
        *) dir="$DATA/recordings" ;;
    esac
    local_file="$dir/$name"
    if [ -f "$local_file" ]; then
        have=$(stat -f %z "$local_file")
        [ "$have" -eq "$size" ] && continue
        if [ "$have" -gt "$size" ]; then
            echo "  $name: the Mac copy ($have bytes) is larger than the phone copy ($size bytes); left alone, please check"
            continue
        fi
        from_phone "Documents/$name" "$WORK/$name"
        if head -c "$have" "$WORK/$name" | cmp -s - "$local_file"; then
            mv "$WORK/$name" "$local_file"
            echo "  $name: the phone kept recording; replaced with the complete file ($have -> $size bytes)"
            new=$((new + 1))
        else
            echo "  $name: the phone copy and the Mac copy differ at the start; left alone, please check"
        fi
        continue
    fi
    mkdir -p "$dir"
    from_phone "Documents/$name" "$local_file"
    echo "  New: ${local_file#"$ROOT"/} ($size bytes)"
    new=$((new + 1))
done < "$WORK/list.txt"
[ "$new" -gt 0 ] && echo "  $new files changed. Remember to register new recordings in data/README.md." || echo "  Nothing new (the Mac has all $(wc -l < "$WORK/list.txt" | tr -d ' ') files on the phone)"

# ---- "backed up" list
echo "== Checking backups"
mkdir -p "$STATE"
VERIFIED="$STATE/verified.tsv"          # compared byte for byte: file name<TAB>size
touch "$VERIFIED"
: > "$WORK/backed.tsv"
: > "$WORK/unbacked.txt"
while IFS=$'\t' read -r name size; do
    case "$name" in
        aurion-scan-*|aurion-listen-*) dir="$DATA/scans" ;;
        *) dir="$DATA/recordings" ;;
    esac
    local_file="$dir/$name"
    if [ ! -f "$local_file" ] || [ "$(stat -f %z "$local_file")" -ne "$size" ]; then
        echo "$name" >> "$WORK/unbacked.txt"
        continue
    fi
    if ! grep -qxF "$name"$'\t'"$size" "$VERIFIED"; then
        from_phone "Documents/$name" "$WORK/verify.bin"
        if cmp -s "$WORK/verify.bin" "$local_file"; then
            printf '%s\t%s\n' "$name" "$size" >> "$VERIFIED"
            rm -f "$WORK/verify.bin"
        else
            rm -f "$WORK/verify.bin"
            echo "  $name: same size but the content differs from the Mac copy; not counted as backed up, please check"
            echo "$name" >> "$WORK/unbacked.txt"
            continue
        fi
    fi
    printf '%s\t%s\n' "$name" "$size" >> "$WORK/backed.tsv"
done < "$WORK/list.txt"
/usr/bin/python3 -I - "$WORK/backed.tsv" "$WORK/backed-up.json" <<'EOF'
import json, sys, time
files = {}
for line in open(sys.argv[1], encoding="utf-8"):
    name, size = line.rstrip("\n").split("\t")
    files[name] = int(size)
with open(sys.argv[2], "w", encoding="utf-8") as f:
    json.dump({"checked": int(time.time()), "files": files}, f, ensure_ascii=False)
EOF
backed="$(wc -l < "$WORK/backed.tsv" | tr -d ' ')"
total="$(wc -l < "$WORK/list.txt" | tr -d ' ')"
if xcrun devicectl device copy to --device "$DEVICE" --domain-type appDataContainer --domain-identifier "$BUNDLE" \
        --source "$WORK/backed-up.json" --destination "Library/Application Support/OBDMeter/backed-up.json" -q >/dev/null 2>&1; then
    echo "  $total files on the phone, $backed have a byte-identical copy on the Mac. The list was written to the app: these can be deleted in the app with a left swipe."
else
    echo "  $total files on the phone, $backed have a byte-identical copy on the Mac. The list could not be written to the app (the app will ask before deleting each file)."
fi
[ ! -s "$WORK/unbacked.txt" ] || { echo "  Not yet backed up:"; sed 's/^/    /' "$WORK/unbacked.txt"; }

# ---- saved state
stamp="$(date +%Y%m%d-%H%M%S)"
dest="$STATE/$stamp"
mkdir -p "$STATE"
if from_phone "Library/Application Support/OBDMeter" "$dest" 2>/dev/null; then
    echo "== Saved state backed up to ${dest#"$ROOT"/}"
    ls "$dest" | sed 's/^/  /'
else    # a freshly installed app has no such folder until it has been opened once
    rmdir "$dest" 2>/dev/null || true
    echo "== No saved state on the phone yet (open the app once, then run this again)"
fi
