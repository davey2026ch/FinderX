#!/bin/bash
# 一次性创建并安装本地代码签名证书。
#
# 作用：让应用有稳定的签名标识，系统只记一次文件夹访问授权，
# 之后重新编译也不会再弹「想访问文稿文件夹中的文件」。
#
# 只需运行一次。重复运行是安全的（已存在会跳过）。
set -euo pipefail

CERT_NAME="FinderX Local Code Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning 2>/dev/null | grep -q "$CERT_NAME"; then
    echo "==> 证书已就绪: $CERT_NAME"
    exit 0
fi

echo "==> 正在创建本地签名证书（仅第一次需要）"
WORKDIR=$(mktemp -d)
cd "$WORKDIR"

cat > openssl.cnf <<'CNF'
[ req ]
distinguished_name = dn
x509_extensions = ext
prompt = no
[ dn ]
CN = FinderX Local Code Signing
O = FinderX
[ ext ]
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
basicConstraints = critical, CA:false
CNF

openssl req -x509 -newkey rsa:2048 -nodes -keyout key.pem -out cert.pem \
    -days 3650 -config openssl.cnf >/dev/null 2>&1

# -legacy 是为了兼容 macOS 的 security import
openssl pkcs12 -export -inkey key.pem -in cert.pem -out cert.p12 \
    -passout pass:finderx -name "$CERT_NAME" -legacy >/dev/null 2>&1

security import cert.p12 -k "$KEYCHAIN" -P "finderx" -T /usr/bin/codesign -A
security add-trusted-cert -d -r trustRoot -p codeSign -k "$KEYCHAIN" cert.pem 2>/dev/null || true

cd /
rm -rf "$WORKDIR"

if security find-identity -v -p codesigning 2>/dev/null | grep -q "$CERT_NAME"; then
    echo "==> 完成。以后编译都使用固定签名，系统只记一次目录访问授权。"
else
    echo "!! 证书创建失败，请手动在「钥匙串访问 > 证书助理 > 创建证书」中创建："
    echo "   名称: $CERT_NAME，类型: 代码签名"
    exit 1
fi
