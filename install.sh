#!/bin/bash
# TakeLife 설치/업데이트: 최신 릴리스를 받아 /Applications 에 설치하고 실행
set -euo pipefail

URL="https://github.com/qkrrjs1357/TakeLife/releases/latest/download/TakeLife.zip"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "TakeLife 다운로드 중…"
curl -fL --progress-bar "$URL" -o "$TMP/TakeLife.zip"
ditto -x -k "$TMP/TakeLife.zip" "$TMP"

pkill -x TakeLife 2>/dev/null && sleep 1 || true
rm -rf /Applications/TakeLife.app
mv "$TMP/TakeLife.app" /Applications/
xattr -dr com.apple.quarantine /Applications/TakeLife.app 2>/dev/null || true

open /Applications/TakeLife.app
echo "설치 완료: /Applications/TakeLife.app"
