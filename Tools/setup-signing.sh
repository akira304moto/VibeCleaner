#!/bin/bash
# 创建（或复用）一个固定的本地自签名代码签名证书，放在独立钥匙串里（空密码，不会弹窗，不碰登录钥匙串）。
# 用同一个证书签名后，应用的"指定要求"不再随每次编译变化，完全磁盘访问权限只需授权一次。
set -e
NAME="VibeCleaner Local Signing"
KC="$HOME/Library/Keychains/vibecleaner-signing.keychain-db"

if [ ! -f "$KC" ]; then
  T="$(mktemp -d)"
  trap 'rm -rf "$T"' EXIT
  cat > "$T/openssl.cnf" <<CNF
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=$NAME
[ext]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
CNF
  openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$T/openssl.cnf" \
    -keyout "$T/key.pem" -out "$T/cert.pem" >/dev/null 2>&1
  openssl pkcs12 -export -inkey "$T/key.pem" -in "$T/cert.pem" -name "$NAME" \
    -passout pass:vibecleaner -out "$T/id.p12" >/dev/null 2>&1
  security create-keychain -p "" "$KC"
  security set-keychain-settings "$KC"                 # 不自动锁定
  security unlock-keychain -p "" "$KC"
  security import "$T/id.p12" -k "$KC" -P vibecleaner -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple: -s -k "" "$KC" >/dev/null 2>&1 || true
fi

security unlock-keychain -p "" "$KC" 2>/dev/null || true
# 加入钥匙串搜索列表（保留原有的）
if ! security list-keychains -d user | grep -q vibecleaner-signing; then
  security list-keychains -d user -s "$KC" $(security list-keychains -d user | tr -d '"')
fi
echo "$NAME"
