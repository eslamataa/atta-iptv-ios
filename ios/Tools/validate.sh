#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
OUT="$ROOT/BuildOutput"
mkdir -p "$OUT"
xcodebuild -version
xcodegen --version
plutil -lint Config/Info.plist Resources/PrivacyInfo.xcprivacy
bash Tools/prepare-cast.sh
ARGS=(-project AttaPlayer.xcodeproj -scheme AttaPlayer -derivedDataPath "$ROOT/DerivedData" -onlyUsePackageVersionsFromResolvedFile)
if [[ "${ATTA_STORE_ONLY:-0}" != 1 ]]; then
xcodebuild "${ARGS[@]}" -configuration Release -destination 'generic/platform=iOS' \
   CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build 2>&1 | tee "$OUT/device.txt" | grep -E 'error:|warning:|BUILD |SwiftCompile normal arm64' || {
  tail -40 "$OUT/device.txt"; exit 1;
}
deviceApp="$ROOT/DerivedData/Build/Products/Release-iphoneos/AttaPlayer.app"
echo 'Inspecting Cast resources and embedded binaries'
find "$deviceApp" \( -name '*.bundle' -o -name '*.framework' -o -name 'PrivacyInfo.xcprivacy' \) -print
test -f "$deviceApp/AttaPlayer"
test -f "$deviceApp/PrivacyInfo.xcprivacy"
test -f "$deviceApp/GoogleCastCoreResources.bundle/PrivacyInfo.xcprivacy"
test -d "$deviceApp/GoogleCastUIResources.bundle"
if [[ -d "$deviceApp/Frameworks/GoogleCast.framework" ]]; then
    # Some Xcode versions also embed the static archive with duplicate resources. Keep
    # the original build intact. Only package a copy after proving static linkage.
    file "$deviceApp/Frameworks/GoogleCast.framework/GoogleCast"
    otool -L "$deviceApp/AttaPlayer" > "$OUT/device-dependencies.txt"
    if grep -q 'GoogleCast.framework' "$OUT/device-dependencies.txt"; then
        echo "Dynamic Google Cast is not allowed in the static release"; exit 1
    fi
    LC_ALL=C grep -aq 'GCKCastContext' "$deviceApp/AttaPlayer"
    python3 - "$deviceApp" "$OUT" <<'PY'
from pathlib import Path
import sys,shutil,tempfile
app=Path(sys.argv[1]).resolve()
out=Path(sys.argv[2]).resolve()
original=app/'Frameworks'/'GoogleCast.framework'
assert original.resolve()==original
for bundle in original.glob("*.bundle"):
    assert (app/bundle.name).is_dir()
for name in ["GoogleCastCoreResources.bundle/PrivacyInfo.xcprivacy","PrivacyInfo.xcprivacy"]:
    assert (app/name).is_file()
target=Path(tempfile.mkdtemp(prefix="static-",dir=out))/"AttaPlayer.app"
def already_linked(src,names):
    return ["GoogleCast.framework"] if Path(src)==app/"Frameworks" else []
shutil.copytree(app,target,ignore=already_linked,symlinks=True)
(out/"device-path").write_text(str(target))
PY
    deviceApp="$(cat "$OUT/device-path")"
fi
for framework in "$deviceApp"/Frameworks/*.framework; do
    [[ -e "$framework" ]] || continue
    library="$(basename "$framework" .framework)"
    if [[ -f "$framework/$library" ]]; then echo "Unexpected embedded framework $library";exit 1;fi
done
test -f "$deviceApp/ar.lproj/InfoPlist.strings"
test -f "$deviceApp/en.lproj/InfoPlist.strings"
# Check the processed product as resource compilation can drop a localization.
python3 - "$deviceApp" <<'PY'
import plistlib, re, subprocess, sys
from pathlib import Path
app = Path(sys.argv[1])
info = plistlib.loads((app / "Info.plist").read_bytes())
key = "NSBluetoothAlwaysUsageDescription"
assert info.get("UILaunchScreen", {}).get("UIColorName") == "Launch"
assert info.get("ITSAppUsesNonExemptEncryption") is False, "Check the export declaration in the device build"
assert "UIApplicationSceneManifest" in info
assert not {"bluetooth-central", "bluetooth-peripheral"}.intersection(info.get("UIBackgroundModes", []))
assert "Bluetooth" in info[key] and "Google Cast" in info[key]
for lang in ("en", "ar"):
    strings = app / (lang + ".lproj") / "InfoPlist.strings"
    decoded = subprocess.check_output(["plutil", "-convert", "xml1", "-o", "-", str(strings)])
    prompt = plistlib.loads(decoded)[key]
    assert "Google Cast" in prompt
    if lang == "ar":
        assert "البلوتوث" in prompt
    else:
        assert prompt == info[key]
sdk = str(info.get("DTSDKName", ""))
assert re.fullmatch(r"iphoneos(\d+)(?:\.\d+)*", sdk) and int(re.search(r"\d+", sdk).group()) >= 27, sdk
print("Launch configuration and Cast permission text verified in en and ar on", sdk)
PY
test -z "$(find "$deviceApp" \( -name 'Reference.mp4' -o -name 'BridgeCfg.json' \) -print -quit)"
test -z "$(find "$deviceApp" -name '*.storekit' -print -quit)"
if LC_ALL=C grep -aq 'ATTA_GALLERY' "$deviceApp/AttaPlayer"; then
    echo "Release cannot include preview fixtures"; exit 1
fi
file "$deviceApp/AttaPlayer"
test "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$deviceApp/Info.plist")" = "com.attaproductlabs.iptv.ios"
ditto -c -k --keepParent "$deviceApp" "$OUT/ATTA-iOS-unsigned-device.zip"
fi
export DEVICE_LIST="$ROOT/available.json"
xcrun simctl list devices available -j > "$DEVICE_LIST"
pick() {
    python3 - "$1" <<'PY'
import os,json,sys,re
options=[]
for key,items in json.load(open(os.environ["DEVICE_LIST"]))["devices"].items():
    if ".iOS-" not in key:continue
    v=tuple(int(x) for x in key.split('.iOS-')[1].split('-') if x.isdigit())
    if os.getenv("ATTA_STORE_ONLY")=="1" and v[:2] != (18,5):continue
    for d in items:
        if d.get("isAvailable") and d["name"].startswith(sys.argv[1]):
            preferred=d["name"].startswith(("iPhone 17 Pro Max","iPad Pro 13-inch (M5)"))
            large="13-inch" in d["name"] or "Pro Max" in d["name"]
            if os.getenv("ATTA_GUEST_FRAMES")=="1" and os.getenv("ATTA_STORE_ONLY")!="1":
                # A Pro Max has a single display. A dual display simulator
                # requires a separate screenshot target and different layout.
                if sys.argv[1]=="iPhone" and "Pro Max" not in d["name"]:continue
                if sys.argv[1]=="iPad" and not any(size in d["name"] for size in ("13-inch","12.9-inch")):continue
            options.append((v,preferred,large,d["udid"]))
if not options:sys.exit("No compatible "+sys.argv[1]+" simulator available")
selected=sorted(options)[-1][-1]
if os.getenv("ATTA_GUEST_FRAMES")=="1":
    print("Guest QA simulator",next(d["name"] for ds in json.load(open(os.environ["DEVICE_LIST"]))["devices"].values() for d in ds if d["udid"]==selected),file=sys.stderr)
print(selected)
PY
}
PHONE="$(pick iPhone)"
echo "Using installed iOS destination $PHONE"
xcrun simctl bootstatus "$PHONE" -b
# StoreKit tests use a separate iOS 18.5 runner while 26.5 has FB22237318.
FILTER=(-skip-testing:AttaPlayerTests/LocalStoreTest)
if [[ "${ATTA_STORE_ONLY:-0}" == 1 ]]; then
  FILTER=(-only-testing:AttaPlayerTests/LocalStoreTest)
fi
xcodebuild "${ARGS[@]}" -destination "platform=iOS Simulator,id=$PHONE" \
    -configuration Debug -parallel-testing-enabled NO -maximum-concurrent-test-simulator-destinations 1 \
    "${FILTER[@]}" test 2>&1 | tee "$OUT/tests.txt" | grep -E 'error:|warning:|Test Case|ATTA contract |Local TLS |with [0-9]+ failure|TEST (SUCCEEDED|FAILED)' || {
  tail -45 "$OUT/tests.txt"; exit 1;
}
if [[ "${ATTA_STORE_ONLY:-0}" == 1 ]]; then
  grep -q 'testAnnualSubscriptionAndCancellation.*passed' "$OUT/tests.txt"
  exit 0
fi
grep -Eq 'Executed [1-9][0-9]* tests?, with 0 failures' "$OUT/tests.txt"
# Guest-only visual verification on a hosted CI simulator. Capture the actual
# app at its native display size. No account, gallery enrollment or test grant.
if [[ "${ATTA_GUEST_FRAMES:-0}" == 1 ]]; then
  [[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]]
  [[ "${ATTA_TEST_LINK:-0}" == 0 && "${ATTA_TEST_DESKTOP:-0}" == 0 ]]
  APP="$ROOT/DerivedData/Build/Products/Debug-iphonesimulator/AttaPlayer.app"
  BUNDLE=com.attaproductlabs.iptv.ios
  [[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP/Info.plist")" == "$BUNDLE" ]]
  FRAMES="$(mktemp -d "$RUNNER_TEMP/atta-screens.XXXXXXXX")"
  capture_home() {
    local sim="$1" family="$2" lang folder frame degrees w h attempt
    xcrun simctl install "$sim" "$APP"
    xcrun simctl status_bar "$sim" override --time '9:41' --batteryState charged --batteryLevel 100 >/dev/null || true
    folder="$(xcrun simctl get_app_container "$sim" "$BUNDLE" data)/Documents"
    for lang in en ar;do
      frame="$FRAMES/$family-$lang.png"
      [[ ! -e "$frame" ]]
      # The app records its own scene orientation in DEBUG simulator builds.
      if [[ -f "$folder/FrameOrientation" && ! -L "$folder/FrameOrientation" ]]; then
        mv "$folder/FrameOrientation" "$FRAMES/$family-before-$lang"
      fi
      SIMCTL_CHILD_ATTA_GALLERY=0 xcrun simctl launch --terminate-running-process "$sim" "$BUNDLE" -language "$lang" -AppleLanguages "($lang)"
      for attempt in {1..240};do
        [[ ! -s "$folder/FrameOrientation" ]] || break
        sleep 0.25
      done
      [[ -s "$folder/FrameOrientation" && ! -f "$folder/Gallery-en-library" ]]
      degrees="$(cat "$folder/FrameOrientation")"
      case "$family:$degrees" in
        iphone:90|iphone:270|ipad:90|ipad:270|ipad:0|ipad:180) ;;
        *) echo "Invalid scene for $family";return 1 ;;
      esac
      sleep 3
      xcrun simctl io "$sim" screenshot "$frame"
      w="$(sips -g pixelWidth "$frame" | awk '/pixelWidth/ {print $2}')"
      h="$(sips -g pixelHeight "$frame" | awk '/pixelHeight/ {print $2}')"
      # A multitasking iPad window can stay upright. Preserve its native layout.
      if [[ "$w" -lt "$h" && "$degrees" != 0 ]];then sips -r "$degrees" "$frame" >/dev/null;fi
      w="$(sips -g pixelWidth "$frame" | awk '/pixelWidth/ {print $2}')"
      h="$(sips -g pixelHeight "$frame" | awk '/pixelHeight/ {print $2}')"
      case "$family:$w:$h" in
        iphone:2868:1320|iphone:2796:1290|iphone:2736:1260) ;;
        ipad:2752:2064|ipad:2064:2752|ipad:2732:2048|ipad:2048:2732) ;;
        *) echo "Unexpected $family screenshot: $w x $h";return 1 ;;
      esac
      echo "Guest library $family $lang $w x $h"
      xcrun simctl terminate "$sim" "$BUNDLE"
    done
    if cmp -s "$FRAMES/$family-ar.png" "$FRAMES/$family-en.png"; then echo "Duplicate locale image"; exit 1; fi
    xcrun simctl shutdown "$sim"
  }
  capture_home "$PHONE" iphone
  TABLET="$(pick iPad)"
  xcrun simctl bootstatus "$TABLET" -b
  sleep 12
  capture_home "$TABLET" ipad
  (
    cd "$FRAMES"
    /usr/bin/zip -q -X "$OUT/Guest-frames.zip" iphone-en.png iphone-ar.png ipad-en.png ipad-ar.png
  )
  (cd "$OUT" && shasum -a 256 Guest-frames.zip > Guest-frames.sha256)
fi
cd "$OUT"
shasum -a 256 ATTA-iOS-unsigned-device.zip > SHA256SUMS.txt
cat SHA256SUMS.txt
