#!/usr/bin/env bash
# Builds the Rust core into app/Frameworks and generates its Swift bindings.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="/opt/homebrew/opt/rustup/bin:$PATH"
export MACOSX_DEPLOYMENT_TARGET=26.0
target=aarch64-apple-darwin
lib="$root/core/target/$target/release"
gen="$root/core/target/bindings"
framework="$root/app/Frameworks/BambooCoreFFI.xcframework"

cd "$root/core"
cargo build --release --lib --target "$target"
rm -rf "$gen"
cargo run -q --bin uniffi-bindgen -- generate "$lib/libbamboo_core.dylib" --language swift --out-dir "$gen"

mkdir -p "$gen/headers" "$root/app/Sources/BambooCore" "$root/app/Frameworks"
cp "$gen"/*.h "$gen/headers/"
cp "$gen"/*.modulemap "$gen/headers/module.modulemap"
cp "$gen"/*.swift "$root/app/Sources/BambooCore/"

rm -rf "$framework"
xcodebuild -create-xcframework -library "$lib/libbamboo_core.a" -headers "$gen/headers" -output "$framework" >/dev/null
