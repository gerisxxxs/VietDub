#!/usr/bin/env bash
set -euo pipefail

project_dir="$(cd "$(dirname "$0")" && pwd)"
build_dir="$(mktemp -d)"
trap 'rm -rf "$build_dir"' EXIT

if ! xcodebuild -showsdks | grep -Eq 'iphoneos(2[7-9]|[3-9][0-9])\.'; then
    echo "Cần Xcode được chọn có iOS 27 SDK trở lên." >&2
    exit 1
fi

bundle_id="${1:-com.vietdub.prototype}"
xcodebuild -project "$project_dir/VietDub.xcodeproj" \
    -scheme VietDub -configuration Release -sdk iphoneos \
    -destination 'generic/platform=iOS' -derivedDataPath "$build_dir/DerivedData" \
    "PRODUCT_BUNDLE_IDENTIFIER=$bundle_id" CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO build

mkdir -p "$build_dir/Payload"
cp -R "$build_dir/DerivedData/Build/Products/Release-iphoneos/VietDub.app" "$build_dir/Payload/"
(cd "$build_dir" && zip -q -r VietDub-unsigned.ipa Payload)
cp "$build_dir/VietDub-unsigned.ipa" "$project_dir/VietDub-unsigned.ipa"
echo "$project_dir/VietDub-unsigned.ipa"
