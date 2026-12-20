#!/bin/bash
set -euo pipefail
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
sed -n '/^web_error(){/,/^status(){/p' src-tauri/src/manager.sh | sed '$d' > "$work/functions"
source "$work/functions"
cd "$work"
brand=stone-bridge
base="$work"
runtime="$work/runtime"
selected_node="$runtime/active/node"
selected_cloud="$runtime/active/cloudcli"
cloud_server=lib/node_modules/@cloudcli-ai/cloudcli/dist-server/server/index.js
legacy_path=$PATH
cloudcli(){ :; }
sleep(){ /usr/bin/sleep 0.03; }
running(){ [ -s web.pid ]; }
stop(){ rm -f web.pid; touch stopped; }
nohup(){
  [[ "$HOST" == '127.0.0.1' && "$SERVER_PORT" == 3001 && "$*" == "cloudcli start --port 3001" ]] && touch valid
}
ss(){
  if [ -s web.pid ]; then
    printf 'LISTEN 0 100 %s:3001 0.0.0.0:* users:(("node",pid=%s,fd=17))\n' "$bind" "$(cat web.pid)"
  fi
}
bind=127.0.0.1
start
test -f valid
bind=0.0.0.0
if start 2>/dev/null; then exit 1; fi
test -f stopped
echo 'PASS loopback host, supported CLI arguments, wildcard rejection'
