#!/bin/bash
# Run only the ordinary-account portion with an isolated HOME. ssh -G parses
# the result locally without opening an SSH connection.
set -euo pipefail
export HOME="$(mktemp -d)"
trap 'rm -rf -- "$HOME"' EXIT
id=ob-1234
name=desktop-270kplus-01
old="$HOME/.ssh/office-bridge/$id"
new="$HOME/.ssh/stone-bridge/$name"
mkdir -p "$old"
echo 'ssh-ed25519 fixture' > "$old/device.pub"
printf 'Host %s\n HostName 127.0.0.1\n HostKeyAlias %s\n Port 2222\n IdentityFile ~/.ssh/office-bridge/%s/device\n' "$id" "$id" "$id" > "$old/config"
sed -n "/<<'ACCOUNT'/,/^ACCOUNT$/p" src-tauri/src/upgrade.sh | sed '1d;$d' > "$HOME/check.sh"
manager=$(gzip -c src-tauri/src/manager.sh | base64 -w0)
for round in 1 2; do
 bash "$HOME/check.sh" "$id" "$name" "$manager" 'ssh-ed25519 fixture'
done
grep -Fxq "Host $id" "$old/config"
grep -Fxq "Host $name" "$new/config"
ssh -G -F "$new/config" "$name" | grep -Fxq "port 2222"
echo '# belongs to someone else' > "$new/config"
if bash "$HOME/check.sh" "$id" "$name" '' 'ssh-ed25519 fixture'; then exit 1; fi
grep -Fxq '# belongs to someone else' "$new/config"
echo 'alias upgrade, retry, collision protection passed'
