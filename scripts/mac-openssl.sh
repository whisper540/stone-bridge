#!/bin/bash
set -euo pipefail

work=$1
version=3.5.10
archive="openssl-$version.tar.gz"
[[ "$(uname -m)" == arm64 ]]
cd "$work"
curl -fLsS --retry 3 "https://github.com/openssl/openssl/releases/download/openssl-$version/$archive" -o "$archive"
echo "809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03  $archive" | shasum -a 256 -c -
tar xf "$archive"
cd "openssl-$version"
cp LICENSE.txt "$work/openssl-LICENSE.txt"
perl Configure darwin64-arm64-cc no-shared no-module no-tests \
  --prefix="$OPENSSL_DIR" --libdir=lib --openssldir=/etc/ssl
make -j4
make install_dev
