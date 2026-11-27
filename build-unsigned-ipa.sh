#!/usr/bin/env bash
set -euo pipefail

project_dir="$(cd "$(dirname "$0")" && pwd)"
build_dir="$(mktemp -d)"
trap 'rm -rf "$build_dir"' EXIT

if ! xcodebuild -showsdks | grep -Eq 'iphoneos(2[7-9]|[3-9][0-9])\.'; then
    echo "Cần Xcode được chọn có iOS 27 SDK trở lên." >&2
    exit 1
fi

whisper_commit=a8d002cfd879315632a579e73f0148d06959de36
git init -q "$build_dir/whisper"
git -C "$build_dir/whisper" fetch --depth 1 https://github.com/ggml-org/whisper.cpp.git "$whisper_commit"
git -C "$build_dir/whisper" checkout -q FETCH_HEAD
test "$(git -C "$build_dir/whisper" rev-parse HEAD)" = "$whisper_commit"

model_name=ggml-tiny.en-q5_1.bin
model_sha=c77c5766f1cef09b6b7d47f21b546cbddd4157886b3b5d6d4f709e91e66c7c2b
curl --fail --silent --show-error --location --retry 2 --max-time 150 \
    --output "$build_dir/$model_name" \
    "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/$model_name"
(cd "$build_dir" && printf '%s  %s\n' "$model_sha" "$model_name" | shasum -a 256 -c -)

cmake -S "$build_dir/whisper" -B "$build_dir/whisper-build" \
    -D CMAKE_SYSTEM_NAME=iOS -D CMAKE_OSX_SYSROOT=iphoneos \
    -D CMAKE_OSX_ARCHITECTURES=arm64 -D CMAKE_OSX_DEPLOYMENT_TARGET=27.0 \
    -D CMAKE_BUILD_TYPE=Release -D CMAKE_INSTALL_PREFIX="$build_dir/whisper-install" \
    -D BUILD_SHARED_LIBS=OFF -D WHISPER_COREML=OFF -D WHISPER_BUILD_TESTS=OFF \
    -D WHISPER_BUILD_EXAMPLES=OFF -D WHISPER_BUILD_SERVER=OFF \
    -D GGML_NATIVE=OFF -D GGML_METAL=OFF -D GGML_OPENMP=OFF -D GGML_BLAS=OFF
cmake --build "$build_dir/whisper-build" --parallel 4
cmake --install "$build_dir/whisper-build"

bundle_id="${1:-com.vietdub.prototype}"
xcodebuild -project "$project_dir/VietDub.xcodeproj" \
    -scheme VietDub -configuration Release -sdk iphoneos \
    -destination 'generic/platform=iOS' -derivedDataPath "$build_dir/DerivedData" \
    "PRODUCT_BUNDLE_IDENTIFIER=$bundle_id" CODE_SIGNING_ALLOWED=NO \
    "SWIFT_OBJC_BRIDGING_HEADER=$project_dir/VietDub/WhisperBridge.h" \
    "HEADER_SEARCH_PATHS=$build_dir/whisper-install/include" \
    "LIBRARY_SEARCH_PATHS=$build_dir/whisper-install/lib" \
    "OTHER_LDFLAGS=-lwhisper -lggml -lggml-cpu -lggml-base -lc++ -framework Accelerate" \
    CODE_SIGNING_REQUIRED=NO build

app_dir="$build_dir/DerivedData/Build/Products/Release-iphoneos/VietDub.app"
cp "$build_dir/$model_name" "$app_dir/"
cp "$build_dir/whisper/LICENSE" "$app_dir/Whisper-LICENSE.txt"
mkdir -p "$build_dir/Payload"
cp -R "$app_dir" "$build_dir/Payload/"
(cd "$build_dir" && zip -q -r VietDub-unsigned.ipa Payload)
cp "$build_dir/VietDub-unsigned.ipa" "$project_dir/VietDub-unsigned.ipa"
echo "$project_dir/VietDub-unsigned.ipa"
