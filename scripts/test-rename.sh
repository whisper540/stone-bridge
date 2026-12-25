#!/bin/bash
# Isolated check of rename-pairing: one folder remains and the key follows it.
# Run from the repository root: bash scripts/test-rename.sh
set -euo pipefail
manager=${1:-$PWD/src-tauri/src/manager.sh}
export HOME=$(mktemp -d)
trap 'rm -rf -- "$HOME"' EXIT
root=$HOME/.ssh/stone-bridge
old=desktop-270kplus-08
mkdir -p "$root/$old/custom-aliases" "$root/desktop-270kplus-04" "$root/desktop-270kplus-01" "$root/someone-else"
cp "$manager" "$root/$old/manager"
cat > "$root/$old/config" <<C
Host $old
  HostName 127.0.0.1
  Port 2222
  HostKeyAlias $old
  UserKnownHostsFile ~/.ssh/stone-bridge/$old/known_hosts
  IdentityFile ~/.ssh/stone-bridge/$old/device
C
echo "$old ssh-ed25519 HOSTKEY" > "$root/$old/known_hosts"
for a in desktop-270kplus-04 desktop-270kplus-01; do
  : > "$root/$old/custom-aliases/$a"
  { echo "# stone-bridge custom stone-bridge $old"; sed "s/^Host $old$/Host $a/" "$root/$old/config"; } > "$root/$a/config"
done
echo 'Host someone-else' > "$root/someone-else/config"
cat > "$HOME/.ssh/authorized_keys" <<K
ssh-rsa AAAA other-key
restrict,port-forwarding,permitlisten="127.0.0.1:2222",command="bash ~/.ssh/stone-bridge/desktop-270kplus-01/manager desktop-270kplus-01 2222" ssh-ed25519 STALE stone-bridge-desktop-270kplus-01
restrict,port-forwarding,permitlisten="127.0.0.1:2222",command="bash ~/.ssh/stone-bridge/$old/manager $old 2222" ssh-ed25519 MINE stone-bridge-$old
K
run(){ SSH_ORIGINAL_COMMAND="rename-pairing $2" bash "$root/$1/manager" "$1" 2222; }
# A folder that belongs to someone else is never taken over.
if run $old someone-else 2>/dev/null; then echo 'took a foreign folder'; exit 1; fi
[ -d "$root/$old" ] && [ "$(cat "$root/someone-else/config")" = 'Host someone-else' ]
out=$(run $old desktop-270kplus-01)
[ "$out" = 'PAIRING_RENAMED desktop-270kplus-01' ] || { echo "bad output $out"; exit 1; }
[ "$(ls "$root")" = "$(printf 'desktop-270kplus-01\nsomeone-else')" ] || { ls "$root"; exit 1; }
new=$root/desktop-270kplus-01
grep -Fxq 'Host desktop-270kplus-01' "$new/config"
grep -Fxq '  HostKeyAlias desktop-270kplus-01' "$new/config"
! grep -q "$old" "$new/config"
grep -Fxq 'desktop-270kplus-01 ssh-ed25519 HOSTKEY' "$new/known_hosts"
[ ! -e "$new/custom-aliases" ] && [ -f "$new/manager" ]
[ "$(grep -c . "$HOME/.ssh/authorized_keys")" = 2 ]
grep -Fxq 'restrict,port-forwarding,permitlisten="127.0.0.1:2222",command="bash ~/.ssh/stone-bridge/desktop-270kplus-01/manager desktop-270kplus-01 2222" ssh-ed25519 MINE stone-bridge-desktop-270kplus-01' "$HOME/.ssh/authorized_keys"
[ "$(stat -c %a "$HOME/.ssh/authorized_keys")" = 600 ]
ssh -G -F "$new/config" desktop-270kplus-01 | grep -Fxq 'identityfile ~/.ssh/stone-bridge/desktop-270kplus-01/device'
# Renaming to the current name is a no-op that still answers.
[ "$(run desktop-270kplus-01 desktop-270kplus-01)" = 'PAIRING_RENAMED desktop-270kplus-01' ]
echo 'rename-pairing passed'
