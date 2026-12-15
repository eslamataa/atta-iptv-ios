#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# The official static framework contains seven resource bundles. SwiftPM links the code
# and validates the binary. XcodeGen needs the resource files before indexing the target.
mkdir -p DerivedData/ATTA CastResources
sdk="DerivedData/ATTA/GoogleCastSDK-ios-4.8.6_static.zip"
if [[ ! -f "$sdk" ]]; then
    curl -fLsS --proto '=https' --max-time 180 --retry 2 -o "$sdk" 'https://dl.google.com/dl/chromecast/sdk/ios/GoogleCastSDK-ios-4.8.6_static.zip'
fi
echo "e1fe7fd6f2bf4b58e830d378fafc435d159bd755f7ee20fd3033aa1ce313cd6e  $sdk" | shasum -a 256 -c -
python3 - "$sdk" <<'PY'
import pathlib,zipfile,sys,stat
p=pathlib.Path("CastResources").resolve()
root="GoogleCastSDK-ios-4.8.6_static_xcframework/GoogleCast.xcframework/ios-arm64/GoogleCast.framework/"
bundles={"GoogleCastCoreResources.bundle","GoogleCastOptionalUIResources.bundle","GoogleCastUIResources.bundle","GoogleSansBold.bundle","GoogleSansMedium.bundle","GoogleSansRegular.bundle","MaterialDialogs.bundle"}
expected=set()
with zipfile.ZipFile(sys.argv[1]) as z:
    for info in z.infolist():
        if not info.filename.startswith(root) or info.is_dir():continue
        rel=info.filename[len(root):]
        if rel=="PrivacyInfo.xcprivacy":rel="GoogleCastCoreResources.bundle/"+rel
        if rel.split("/")[0] not in bundles:continue
        dst=(p/rel).resolve()
        assert p in dst.parents and not stat.S_ISLNK(info.external_attr>>16) and dst not in expected
        dst.parent.mkdir(parents=True,exist_ok=True)
        dst.write_bytes(z.read(info))
        expected.add(dst)
    assert all((p/b).is_dir() for b in bundles)
    assert {f.resolve() for f in p.rglob('*') if f.is_file()}==expected
PY
xcodegen generate --spec project.yml
lock="AttaPlayer.xcodeproj/project.xcworkspace/xcshareddata/swiftpm"
mkdir -p "$lock"
cat > "$lock/Package.resolved" <<'JSON'
{
  "pins": [
    {"identity":"google-cast-ios-sdk","kind":"remoteSourceControl","location":"https://github.com/googlecast/google-cast-ios-sdk.git","state":{"revision":"104500df8ce2a827ca3b3392bf16877fae413a33","version":"4.8.6"}},
    {"identity":"gtm-session-fetcher","kind":"remoteSourceControl","location":"https://github.com/google/gtm-session-fetcher.git","state":{"revision":"a2ab612cb980066ee56d90d60d8462992c07f24b","version":"3.5.0"}}
  ],
  "version":2
}
JSON
