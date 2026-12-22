#!/bin/sh
# Builds the Rust core for what Xcode is building for, before it links the app.
set -eu
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:$PATH"
root="${PROJECT_DIR:-$(cd "$(dirname "$0")/.." && pwd)}"
platform="${PLATFORM_NAME:-iphoneos}"
case "$platform" in
  iphoneos) target=aarch64-apple-ios ;;
  iphonesimulator) target=aarch64-apple-ios-sim ;;
  *) echo "error: no core for $platform" >&2; exit 1 ;;
esac
command -v cargo >/dev/null || { echo "error: install Rust from https://rustup.rs first" >&2; exit 1; }
if command -v rustup >/dev/null; then rustup target add "$target"; fi
cd "$root/core"
# Xcode's own SDKROOT would be used for build scripts, which run on the Mac.
sdk="$(xcrun --sdk "$platform" --show-sdk-path)"
env -u SDKROOT BINDGEN_EXTRA_CLANG_ARGS="-isysroot $sdk" IPHONEOS_DEPLOYMENT_TARGET=17.0 cargo build --release --locked --target "$target"
mkdir -p "$root/build/core/$platform"
cp "target/$target/release/libaeri_core.a" "$root/build/core/$platform/"
