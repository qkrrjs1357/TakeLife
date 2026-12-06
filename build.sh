#!/bin/bash
# TakeLife.app 빌드 (macOS + Xcode 커맨드라인 도구 필요)
set -euo pipefail
cd "$(dirname "$0")"

VERSION="${1:-1.0.0}"
APP="build/TakeLife.app"

rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

for arch in arm64 x86_64; do
  xcrun -sdk macosx swiftc -O -parse-as-library \
    -target "$arch-apple-macos13.0" \
    Sources/*.swift \
    -o "build/TakeLife-$arch"
done
lipo -create build/TakeLife-arm64 build/TakeLife-x86_64 -output "$APP/Contents/MacOS/TakeLife"

sed "s/__VERSION__/$VERSION/g" Info.plist > "$APP/Contents/Info.plist"

# 구글포토 정리 프로그램 (앱이 처음 실행할 때 ~/Applications/TL-Organizer 로 복사)
cp -R organizer "$APP/Contents/Resources/organizer"

# 앱 아이콘 (실패해도 빌드는 계속)
if xcrun swift tools/make_icon.swift build/icon_1024.png; then
  ICONSET=build/AppIcon.iconset
  mkdir -p "$ICONSET"
  for s in 16 32 128 256 512; do
    sips -z $s $s build/icon_1024.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    d=$((s * 2))
    sips -z $d $d build/icon_1024.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns" || true
fi

# 업데이트 후에도 화면 기록/카메라 권한이 유지되도록 번들 ID 기반 요구사항으로 서명
codesign --force --sign - \
  --identifier com.gun.takelife \
  --requirements '=designated => identifier "com.gun.takelife"' \
  "$APP"

(cd build && ditto -c -k --keepParent TakeLife.app TakeLife.zip)
echo "완료: build/TakeLife.zip (v$VERSION)"
