#!/bin/bash
# ChatAlert 배포판 만들기 — 다른 맥에 그대로 옮겨 쓸 수 있는 .app 을 dmg·zip 으로 묶는다.
#   ./release.sh          Info.plist 의 버전으로
#   ./release.sh 1.1.0    버전을 정해서 (만드는 앱에만 적용, Info.plist 는 그대로)
# 결과: dist/ChatAlert-<버전>.dmg, dist/ChatAlert-<버전>.zip, dist/ChatAlert-<버전>.sha256
#
# - 유니버설 바이너리(Apple 실리콘 arm64 + Intel x86_64), macOS 14 이상.
# - 서명 (앞에서부터 있는 것으로):
#   1. 'Developer ID Application' 인증서 — hardened runtime, NOTARY_PROFILE(xcrun notarytool
#      store-credentials 로 저장한 이름)을 주면 공증·staple 까지. Gatekeeper 경고 없이 열린다.
#   2. 자체 서명 인증서 'ChatAlert Self-Signed'(./make-signing-cert.sh 로 만든다) — 판마다 서명이 같아
#      업데이트해도 권한이 유지된다. 받은 맥에서 처음 한 번 Gatekeeper 를 풀어야 한다.
#   3. ad-hoc — 업데이트할 때마다 권한을 다시 줘야 한다. 처음 한 번 Gatekeeper 도 풀어야 한다.
#   Apple Development 인증서는 다른 맥의 Gatekeeper 를 통과하지 못하고 인증서에 개인 이름이 들어가 쓰지 않는다.
set -euo pipefail
cd "$(dirname "$0")"

LABEL="local.chatalert"
SELF_NAME="ChatAlert Self-Signed"
SELF_KC="$HOME/Library/Keychains/chatalert-signing.keychain-db"
SELF_PW="$HOME/.config/chatalert-signing/keychain-password"
VERSION="${1:-$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Info.plist)}"
BUILD_NUM="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
DIST="$PWD/dist"
NAME="ChatAlert-$VERSION"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
APP="$WORK/ChatAlert.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# 1) 유니버설 바이너리
for arch in arm64 x86_64; do
  echo "빌드: $arch"
  swiftc -O -swift-version 5 -target "$arch-apple-macos14.0" -o "$WORK/ChatAlert-$arch" ChatAlert.swift
done
lipo -create -output "$APP/Contents/MacOS/ChatAlert" "$WORK/ChatAlert-arm64" "$WORK/ChatAlert-x86_64"

# 2) 묶음 채우기 — 버전은 만드는 앱의 Info.plist 에만 적는다
cp Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" \
                        -c "Set :CFBundleVersion $BUILD_NUM" "$APP/Contents/Info.plist"
cp config.example.json "$APP/Contents/Resources/config.example.json"

# 3) 서명 (식별자를 고정해야 전체 디스크 접근 권한이 앱에 붙는다)
IDENTITY="${RELEASE_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ {print $2; exit}')}"
if [[ -n "$IDENTITY" ]]; then
  codesign --force --options runtime --timestamp --sign "$IDENTITY" --identifier "$LABEL" "$APP"
  SIGNED="Developer ID"
elif [[ -f "$SELF_KC" && -f "$SELF_PW" ]]; then
  security unlock-keychain -p "$(cat "$SELF_PW")" "$SELF_KC"
  codesign --force --sign "$SELF_NAME" --keychain "$SELF_KC" --identifier "$LABEL" "$APP"
  SIGNED="자체 서명($SELF_NAME)"
else
  echo "참고: 서명 인증서가 없어 ad-hoc 으로 서명한다 — 업데이트마다 권한이 풀린다. ./make-signing-cert.sh 로 만들 수 있다."
  codesign --force --sign - --identifier "$LABEL" "$APP"
  SIGNED="ad-hoc"
fi
codesign --verify --strict "$APP"

# 4) 공증 (Developer ID 와 NOTARY_PROFILE 이 둘 다 있을 때만)
if [[ "$SIGNED" == "Developer ID" && -n "${NOTARY_PROFILE:-}" ]]; then
  ditto -c -k --keepParent "$APP" "$WORK/notarize.zip"
  xcrun notarytool submit "$WORK/notarize.zip" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$APP"
  SIGNED="Developer ID + 공증"
fi

# 5) 묶기
mkdir -p "$DIST"
rm -f "$DIST/$NAME.zip" "$DIST/$NAME.dmg" "$DIST/$NAME.sha256"

ditto -c -k --sequesterRsrc --keepParent "$APP" "$DIST/$NAME.zip"

# dmg: 앱과 '응용 프로그램' 바로가기를 나란히 두어 끌어다 놓기로 설치하게 한다
STAGE="$WORK/dmg"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
cat > "$STAGE/설치 방법.txt" <<'EOF'
ChatAlert 설치

1. ChatAlert 를 옆의 Applications(응용 프로그램) 폴더로 끌어다 놓는다.
2. 응용 프로그램 폴더에서 ChatAlert 를 연다.
   '확인되지 않은 개발자' 경고로 열리지 않으면
   시스템 설정 > 개인정보 보호 및 보안 > 아래쪽 '그래도 열기' 를 누른다.
   (또는 터미널에서: xattr -dr com.apple.quarantine /Applications/ChatAlert.app)
3. 처음 실행 안내에 따라 권한을 준다.
   - 전체 디스크 접근 권한 (필수): 알림 기록·메일 색인 읽기
   - 손쉬운 사용 (선택): 카카오톡 배지 읽기·채팅방 창 앞으로
4. 메뉴 막대 종 아이콘 > 설정… 에서 내 표시 이름·Slack 사용자 ID 를 넣는다.

요구 사항: macOS 14 이상 (Apple 실리콘·Intel 모두)
로그: ~/Library/Logs/ChatAlert.log
EOF
hdiutil create -quiet -volname "ChatAlert $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DIST/$NAME.dmg"
[[ "$SIGNED" == Developer* ]] && codesign --force --sign "$IDENTITY" --timestamp "$DIST/$NAME.dmg"

(cd "$DIST" && shasum -a 256 "$NAME.dmg" "$NAME.zip" > "$NAME.sha256")

echo
echo "배포판 $NAME — 서명: $SIGNED, 아키텍처: $(lipo -archs "$APP/Contents/MacOS/ChatAlert")"
ls -lh "$DIST/$NAME".*
