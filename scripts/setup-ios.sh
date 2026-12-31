#!/usr/bin/env bash
# Build libghostty-vt for the iOS app from setup.sh's GHOSTTY_REV and ghostty patches, so the phone parses
# terminal output with the same core as the Mac. The stamp, not the directory, decides whether the staged
# xcframework is current.
set -euo pipefail
cd "$(dirname "$0")/.."

GHOSTTY_REPO="https://github.com/ghostty-org/ghostty"
GHOSTTY_REV="$(sed -nE 's/^GHOSTTY_REV="([^"]+)".*/\1/p' scripts/setup.sh)"
AROCC_PACKAGE="$(sed -nE 's/^AROCC_PACKAGE="([^"]+)".*/\1/p' scripts/setup.sh)"
ZIG_FORMULA="$(sed -nE 's/^ZIG_FORMULA="([^"]+)".*/\1/p' scripts/setup.sh)"
PATCH_DIR="scripts/ghostty-patches"
PATCH_DIGEST="$(cat "$PATCH_DIR"/*.patch | shasum -a 256 | cut -c1-16)"
XCFRAMEWORK_DIR="ios/ghostty-vt.xcframework"
STAMP_FILE="ios/.ghostty-vt-build-stamp"
STAMP="$GHOSTTY_REV $PATCH_DIGEST"

# the app runs on arm64 phones and Apple silicon simulators only; an artifact without both slices is unusable
check_slices() {
  local slice
  for slice in ios-arm64 ios-arm64-simulator; do
    grep -qw arm64 <<<"$(lipo -archs "$XCFRAMEWORK_DIR/$slice"/libghostty-vt*.a)" || {
      echo "error: $XCFRAMEWORK_DIR has no arm64 $slice slice" >&2
      return 1
    }
  done
}

if [[ -d "$XCFRAMEWORK_DIR" && -f "$STAMP_FILE" && "$(cat "$STAMP_FILE")" == "$STAMP" ]]; then
  check_slices
  echo "ghostty-vt.xcframework already current"
  exit 0
fi

zig="$(brew --prefix "$ZIG_FORMULA" 2>/dev/null || true)/bin/zig"
if [[ ! -x "$zig" ]]; then
  brew install "$ZIG_FORMULA"
  zig="$(brew --prefix "$ZIG_FORMULA")/bin/zig"
fi

build_dir="$(mktemp -d)"
trap 'rm -rf "$build_dir"' EXIT
echo "fetching ghostty $GHOSTTY_REV..."
git init -q "$build_dir"
git -C "$build_dir" remote add origin "$GHOSTTY_REPO"
git -C "$build_dir" -c http.followRedirects=false fetch -q --depth 1 origin "$GHOSTTY_REV"
git -C "$build_dir" -c advice.detachedHead=false checkout -q FETCH_HEAD
for patch in "$PATCH_DIR"/*.patch; do
  git -C "$build_dir" apply --whitespace=nowarn "$PWD/$patch"
done

echo "fetching $AROCC_PACKAGE..."
"$zig" fetch "$AROCC_PACKAGE" || echo "fetch failed, leaving $AROCC_PACKAGE to zig build" >&2
echo "building ghostty-vt.xcframework with zig..."
( cd "$build_dir" && "$zig" build -Doptimize=ReleaseFast -Demit-lib-vt=true -Demit-xcframework=true )

rm -rf "$XCFRAMEWORK_DIR"
mkdir -p ios
cp -R "$build_dir/zig-out/lib/ghostty-vt.xcframework" "$XCFRAMEWORK_DIR"
check_slices
printf '%s\n' "$STAMP" > "$STAMP_FILE"
