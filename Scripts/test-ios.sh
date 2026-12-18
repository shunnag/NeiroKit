#!/bin/bash
# Exercise the libraries as a separate app would, without the macOS executables.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
work=$(mktemp -d "${TMPDIR:-/tmp}/neiro-ios.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
case ${1:---build-only} in
    --build-only) run=no ;;
    --simulator) run=yes ;;
    *) echo "Usage: $0 [--build-only | --simulator]" >&2; exit 2 ;;
esac
cd "$work"
ln -s "$root" NeiroKit
mkdir -p Tests/NeiroKitTests
ln -s "$root"/Tests/NeiroKitTests/*.swift "$root"/Examples/iOS/*.swift "$root"/Examples/Live/*.swift Tests/NeiroKitTests/
cat > Package.swift <<'SWIFT'
// swift-tools-version: 6.2
import PackageDescription
let package = Package(
    name: "NeiroHost",
    platforms: [.iOS(.v18), .macOS(.v15)],
    dependencies: [.package(path: "NeiroKit")],
    targets: [
        .testTarget(name: "NeiroKitTests", dependencies: [
            .product(name: "NeiroKit", package: "NeiroKit"),
            .product(name: "NeiroCore", package: "NeiroKit"),
            .product(name: "NeiroTestSupport", package: "NeiroKit"),
        ], swiftSettings: [.define("NEIRO_LIVE_EXAMPLE")]),
    ]
)
SWIFT

# All files used by these tests are synthesized in the test process.
unset NEIRO_SF2 NEIRO_NP2_ROOT NEIRO_AUDIO_TEST
args=(-scheme NeiroHost-Package -derivedDataPath "$work/DerivedData")
xcodebuild "${args[@]}" -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build-for-testing
if [[ $run == yes ]]; then
    device=${NEIRO_SIMULATOR_ID:-}
    if [[ -z $device ]]; then
        device=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
phones = [(tuple(map(int, runtime.rsplit("iOS-", 1)[1].split("-"))), d["udid"])
          for runtime, devices in json.load(sys.stdin)["devices"].items() if ".iOS-" in runtime
          for d in devices if "iPhone" in d["name"]]
print(max((p for p in phones if p[0][0] >= 18), default=((), ""))[1])
')
    fi
    if [[ -z $device ]]; then
        echo 'No iOS 18+ simulator. Install a runtime or use --build-only.' >&2
        exit 1
    fi
    xcodebuild "${args[@]}" -destination "platform=iOS Simulator,id=$device" test
else
    xcodebuild "${args[@]}" -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build-for-testing
fi

# Check both builds of the consuming package. Xcode may encode a plist
# differently, so compare the contents instead of the raw bytes.
python3 - "$root/Sources/NeiroEngine/PrivacyInfo.xcprivacy" <<'PYTHON'
import plistlib, sys
from pathlib import Path
expected = plistlib.loads(Path(sys.argv[1]).read_bytes())
for destination in ("iphoneos", "iphonesimulator"):
    products = Path("DerivedData/Build/Products/Debug-" + destination)
    manifests = list(products.glob("*_NeiroEngine.bundle/PrivacyInfo.xcprivacy"))
    if not manifests or any(plistlib.loads(p.read_bytes()) != expected for p in manifests):
        sys.exit("Missing or incorrect NeiroEngine privacy manifest for " + destination)
    print("Checked NeiroEngine privacy manifest for " + destination)
PYTHON
