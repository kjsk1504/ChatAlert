#!/bin/bash
# 배포판 서명용 자체 서명 인증서 만들기 — 배포판을 빌드하는 맥에서 한 번만.
#
# 왜: ad-hoc 서명은 빌드마다 서명이 달라져 macOS 가 업데이트한 앱을 다른 앱으로 본다.
#     그러면 업데이트할 때마다 전체 디스크 접근·손쉬운 사용 권한을 다시 줘야 한다.
#     같은 인증서로 계속 서명하면 같은 앱으로 알아봐 권한이 그대로 남는다.
#     (Apple Development 인증서도 되지만 인증서에 개인 이름이 들어가 공개 배포판엔 쓰지 않는다)
#
# 인증서는 전용 키체인 ~/Library/Keychains/chatalert-signing.keychain-db 에 두고,
# 그 키체인 암호는 ~/.config/chatalert-signing/keychain-password 에 둔다 — release.sh 가 이것으로 연다.
# 이 키체인을 잃어도 다시 만들면 된다. 그 판으로 바꿀 때 한 번만 권한을 다시 주면 된다.
set -euo pipefail

NAME="ChatAlert Self-Signed"
KC="$HOME/Library/Keychains/chatalert-signing.keychain-db"
DIR="$HOME/.config/chatalert-signing"

if [[ -f "$KC" ]]; then
  echo "이미 있음: $KC"
  security find-identity -p codesigning "$KC"
  exit 0
fi

mkdir -p "$DIR"
chmod 700 "$DIR"
PW="$(/usr/bin/openssl rand -hex 16)"
( umask 077; printf '%s' "$PW" > "$DIR/keychain-password" )

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF
# 20년짜리. 맥에 기본으로 있는 /usr/bin/openssl(LibreSSL)로 만들어야 security 가 p12 를 읽는다
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 7300 -config "$TMP/cert.cnf" \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -name "$NAME" -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
  -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 -passout pass:import -out "$TMP/id.p12"

security create-keychain -p "$PW" "$KC"
security set-keychain-settings "$KC"            # 자동 잠금 끔
security unlock-keychain -p "$PW" "$KC"
security import "$TMP/id.p12" -k "$KC" -P import -T /usr/bin/codesign >/dev/null
# codesign 이 키를 쓸 때 암호 창을 띄우지 않게 한다
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$PW" "$KC" >/dev/null

echo "만듦: $KC"
security find-identity -p codesigning "$KC"
