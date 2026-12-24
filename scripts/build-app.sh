#!/bin/bash
# release ビルドから build/Atmos.app を組み立て、ad-hoc 署名する。
set -euo pipefail
cd "$(dirname "$0")/.."

app="build/Atmos.app"

swift build -c release --product Atmos
bin_dir="$(swift build -c release --show-bin-path)"

rm -rf "${app}"
mkdir -p "${app}/Contents/MacOS"
cp "${bin_dir}/Atmos" "${app}/Contents/MacOS/Atmos"
cp Support/Info.plist "${app}/Contents/Info.plist"
codesign --force --sign - "${app}"
echo "作成しました: ${app}"
