#!/bin/bash
set -euo pipefail
# Exercise only stubs. Refuse to run any real password tool.
bash -n src-tauri/src/account.sh
bash -n src-tauri/src/setup.sh
body=$(sed -e 's@/usr/sbin/chpasswd@fake_change@g' -e 's@\[ -x fake_change \]@true@' src-tauri/src/account.sh)
[[ $body != *chpasswd* && $body == *'| fake_change'* ]] || exit 1
getent(){ echo 'worker:x:1001:1001::/home/worker:/bin/bash'; }
id(){ if [ "$1" = -u ]; then echo 1001; else echo "$roles"; fi; }
runuser(){ echo 'ssh-ed25519 fixture'; }
fake_change(){
  IFS= read -r data
  [[ "$data" == 'worker:demo $! spaces:ok' ]]
}
export -f getent id runuser fake_change
export roles=worker
check(){ bash -c "$body" bridge "$1" "$2" sample "$3"; }
for brand in office-bridge stone-bridge; do
  result=$(check worker "$brand" 'ssh-ed25519 fixture' <<< 'demo $! spaces:ok')
  [[ "$result" == *SB_CHANGED* && "$result" != *demo* ]]
  if check worker "$brand" wrong </dev/null >/dev/null; then exit 1; fi
  if check root "$brand" 'ssh-ed25519 fixture' </dev/null >/dev/null; then exit 1; fi
  if printf 'demo $! spaces:ok' | check worker "$brand" 'ssh-ed25519 fixture' >/dev/null; then exit 1; fi
  if roles='worker sudo' check worker "$brand" 'ssh-ed25519 fixture' <<< 'demo $! spaces:ok' >/dev/null; then exit 1; fi
  if check worker "$brand" 'ssh-ed25519 fixture' <<< 'reject' >/dev/null; then exit 1; fi
done
echo 'PASS account stubs'
