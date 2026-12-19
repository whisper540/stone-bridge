#!/bin/bash
set -euo pipefail

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
cd "$repo_dir"
version=$(node -p "require('./package.json').version")
[[ "$(uname -m)" == arm64 ]]
mkdir -p artifacts
artifact="$repo_dir/artifacts/stone-bridge_${version}_macos-arm64.dmg"
work_dir=$(mktemp -d "$HOME/stone-bridge-package.XXXXXX")
trap 'rm -rf -- "$work_dir"' EXIT

npm run package -- --bundles app
app=src-tauri/target/release/bundle/macos/stone-bridge.app
test -d "$app"
for binary in ssh sshd sshd-session sshd-auth ssh-keygen; do
  codesign --force --sign - "$app/Contents/Resources/payload/$binary"
done
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
payload="$repo_dir/$app/Contents/Resources/payload"
"$payload/ssh" -V
test_dir=$(mktemp -d "$work_dir/sshd-check.XXXXXX")
"$payload/ssh-keygen" -q -t ed25519 -N '' -f "$test_dir/host"
"$payload/ssh-keygen" -q -t ed25519 -N '' -f "$test_dir/client"
port=$(node -e 'const s=require("net").createServer(); s.listen(0,"127.0.0.1",()=>{console.log(s.address().port);s.close()})')
printf '[127.0.0.1]:%s %s\n' "$port" "$(cat "$test_dir/host.pub")" > "$test_dir/known_hosts"
cat > "$test_dir/sshd_config" <<EOF
Port $port
ListenAddress 127.0.0.1
HostKey "$test_dir/host"
AuthorizedKeysFile "$test_dir/client.pub"
SshdSessionPath "$payload/sshd-session"
SshdAuthPath "$payload/sshd-auth"
AllowUsers $(id -un)
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
DisableForwarding yes
EOF
"$payload/sshd" -t -f "$test_dir/sshd_config"
(
  "$payload/sshd" -D -e -f "$test_dir/sshd_config" > "$test_dir/server.log" 2>&1 &
  server=$!
  trap 'kill "$server" 2>/dev/null || true; wait "$server" 2>/dev/null || true' EXIT
  for attempt in 1 2 3 4 5; do
    if "$payload/ssh" -F /dev/null -i "$test_dir/client" -o IdentitiesOnly=yes -o BatchMode=yes \
      -o StrictHostKeyChecking=yes -o "UserKnownHostsFile=$test_dir/known_hosts" -o ConnectTimeout=2 \
      -p "$port" -l "$(id -un)" 127.0.0.1 /usr/bin/true > "$test_dir/client.log" 2>&1; then
      echo 'Bundled SSH authenticated successfully on localhost.'
      exit 0
    fi
    sleep 1
  done
  cat "$test_dir/server.log" "$test_dir/client.log"
  exit 1
)
rm -f "$test_dir/host" "$test_dir/client"
image_root=$(mktemp -d "$work_dir/image.XXXXXX")
ditto "$app" "$image_root/stone-bridge.app"
ln -s /Applications "$image_root/Applications"
hdiutil create -ov -volname 'stone-bridge' -srcfolder "$image_root" -fs HFS+ -format UDZO "$artifact"
hdiutil verify "$artifact"
printf 'Verified DMG: %s\n' "$artifact"
