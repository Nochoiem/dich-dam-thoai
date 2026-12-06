#!/usr/bin/env bash
# Build lõi Rust cho iPhone (thiết bị thật + Simulator Apple Silicon),
# sinh Swift bindings (UniFFI) và đóng gói DichCore.xcframework.
# Chạy trên máy Mac có Xcode + Rust (rustup).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT/core"

export IPHONEOS_DEPLOYMENT_TARGET=17.0
rustup target add aarch64-apple-ios aarch64-apple-ios-sim

echo "==> Build Rust cho iPhone"
cargo build --release --target aarch64-apple-ios
echo "==> Build Rust cho Simulator"
cargo build --release --target aarch64-apple-ios-sim

echo "==> Sinh Swift bindings"
rm -rf target/bindings target/headers
cargo run --release --features bindgen --bin uniffi-bindgen -- \
  generate --library target/aarch64-apple-ios/release/libdichcore.a \
  --language swift --out-dir target/bindings
# Header đặt trong thư mục con riêng để không đụng module.modulemap của thư viện khác (Moonshine).
mkdir -p target/headers/dichcoreFFI
cp target/bindings/dichcoreFFI.h target/headers/dichcoreFFI/
cp target/bindings/dichcoreFFI.modulemap target/headers/dichcoreFFI/module.modulemap
cp target/bindings/dichcore.swift "$ROOT/ios/DichDamThoai/Generated/dichcore.swift"

echo "==> Tạo DichCore.xcframework"
rm -rf "$ROOT/ios/DichCore.xcframework"
xcodebuild -create-xcframework \
  -library target/aarch64-apple-ios/release/libdichcore.a -headers target/headers \
  -library target/aarch64-apple-ios-sim/release/libdichcore.a -headers target/headers \
  -output "$ROOT/ios/DichCore.xcframework"
echo "Xong: ios/DichCore.xcframework"
