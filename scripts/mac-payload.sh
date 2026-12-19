#!/bin/bash
set -eu
dest=$1
work=$(mktemp -d)
cd "$work"
version=10.6p2
curl -fsSL "https://cdn.openbsd.org/pub/OpenBSD/OpenSSH/portable/openssh-$version.tar.gz" -o openssh.tar.gz
echo "9ae44872090cf2f06b3cf9ff147e7f16f309671340763ed2f99248398ae29d5b  openssh.tar.gz" | shasum -a 256 -c -
tar xf openssh.tar.gz
cd "openssh-$version"
# The macOS 27 SDK removes the named constant. Apply an inline Seatbelt
# profile on newer SDKs so the bundled daemon needs no system profile file.
perl -0pi -e '
  s/test "x\$ac_cv_header_sandbox_h" = "xyes" && \\\n\s*test "x\$ac_cv_have_decl_kSBXProfilePureComputation" = "xyes"/test "x\$ac_cv_header_sandbox_h" = "xyes"/ or die "Missing Darwin sandbox selection";
  s/"x\$ac_cv_header_sandbox_h" != "xyes" -o \\\n\s*"x\$ac_cv_have_decl_kSBXProfilePureComputation" != "xyes"/"x\$ac_cv_header_sandbox_h" != "xyes"/ or die "Missing Darwin sandbox check";
  s/sandbox\.h, sandbox_init\(\) and kSBXProfilePureComputation/sandbox.h and sandbox_init()/;
' configure
perl -0pi -e '
  s{(\tif \(sandbox_init\(kSBXProfilePureComputation, SANDBOX_NAMED,\n\t    &errmsg\) == -1\))}{#if HAVE_DECL_KSBXPROFILEPURECOMPUTATION\n$1\n#else\n\tif (sandbox_init("(version 1)(deny default)(allow sysctl-read)",\n\t    0, &errmsg) == -1)\n#endif} or die "Missing Darwin sandbox call";
' sandbox-darwin.c
ssl=$(brew --prefix openssl@3)
mkdir -p "$work/ssl/lib"
ln -s "$ssl/include" "$work/ssl/include"
cp "$ssl/lib/libcrypto.a" "$work/ssl/lib/"
./configure --prefix="$work/install" --with-ssl-dir="$work/ssl" --with-privsep-user=nobody --with-privsep-path=/var/empty --with-sandbox=darwin
make -j4
cp ssh sshd sshd-session sshd-auth ssh-keygen LICENCE "$dest/"
