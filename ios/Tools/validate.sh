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
            options.append((v,preferred,large,d["udid"]))
if not options:sys.exit(2)
print(sorted(options)[-1][-1])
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
cd "$OUT"
shasum -a 256 ATTA-iOS-unsigned-device.zip > SHA256SUMS.txt
cat SHA256SUMS.txt
