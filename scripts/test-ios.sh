#!/usr/bin/env bash
# Build and test the iOS app: unit tests on an iOS simulator, then an unsigned device build, which is the only
# build that compiles the Secure Enclave branch.
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/setup-ios.sh
(cd ios && xcodegen generate --quiet)

# Xcode records a project's package pins in the Package.resolved of the local agtermCore package when that file
# exists, so the iOS pins in ios/Package.resolved are swapped in for the build and agtermCore's own are put back.
saved="$(mktemp)"
cp agtermCore/Package.resolved "$saved"
trap 'cp "$saved" agtermCore/Package.resolved; rm -f "$saved"' EXIT
cp ios/Package.resolved agtermCore/Package.resolved

derived="${AGTERM_IOS_DERIVED_DATA:-build/ios-dd}"
device="$(xcrun simctl list devices available -j |
  jq -r '[.devices | to_entries[] | select(.key | test("iOS-(1[7-9]|[2-9][0-9])")) | .value[] |
          select(.name | startswith("iPhone"))] | last | .udid // empty')"
if [[ -z "$device" ]]; then
  echo "error: no available iPhone simulator on iOS 17 or later" >&2
  exit 1
fi

# let the simulator finish booting before the first web view load, which can otherwise time out on CI.
xcrun simctl bootstatus "$device" -b >/dev/null

# -quiet hides Swift Testing's failed expectations; the summary after "Failing tests:" names tests a crashed host failed.
# a second checkout testing on the same simulator kills the first run's test host.
lock="$(getconf DARWIN_USER_TEMP_DIR)agterm-test-ios-$device.lock"
/usr/bin/lockf -k "$lock" xcodebuild test -project ios/agtermiOS.xcodeproj -scheme agtermiOS -destination "id=$device" \
  -derivedDataPath "$derived" -onlyUsePackageVersionsFromResolvedFile 2>&1 |
  awk '/Failing tests:|Testing failed:/ { rest = 1 } rest || /✘|error:|warning:|\*\* TEST/ { print; fflush() }'
xcodebuild build -project ios/agtermiOS.xcodeproj -scheme agtermiOS -destination 'generic/platform=iOS' \
  -derivedDataPath "$derived" -onlyUsePackageVersionsFromResolvedFile -quiet CODE_SIGNING_ALLOWED=NO
