#!/bin/bash
set -euo pipefail
work=$(mktemp -d)
trap 'rc=$?; if ((rc)) && [[ -f "$work/logs/latest.log" ]]; then cat "$work/logs/latest.log" >&2; fi; rm -rf -- "$work"' EXIT
export TEST_BROWSER_ROOT="$work"
export TEST_BROWSER_VERSION=143.0.0
mkdir -p "$work/home/.config/google-chrome"
touch "$work/home/.config/google-chrome/Keep"
sed -n "/<<'JOB'/,/^JOB$/p" src-tauri/src/browser.sh | sed '1d;$d' | \
  sed "s@/var/lib/stone-bridge-browser@$work/logs@g; s@/var/tmp/stone-bridge-chrome@$work/download@g; s@/usr/bin/google-chrome-stable@$work/chrome-bin@g" > "$work/job.sh"

curl(){
  [[ "$*" == *'https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb'* ]]
  touch "${@: -1}"
}
dpkg-deb(){
  case "$3" in Package) echo google-chrome-stable;; Architecture) echo amd64;; Version) echo "$TEST_BROWSER_VERSION";; esac
}
dpkg-query(){
  if [[ -f "$TEST_BROWSER_ROOT/chrome" ]]; then
    if [[ "$*" == *'Status-Status'* ]]; then echo installed; else cat "$TEST_BROWSER_ROOT/chrome"; fi
  fi
}
dpkg(){
  case "$1:${2:-}" in
    --print-architecture:) echo amd64;;
    --compare-versions:*) [[ "$2" == "$4" ]];;
    --remove:google-chrome-stable) rm -f "$TEST_BROWSER_ROOT/chrome" "$TEST_BROWSER_ROOT/chrome-bin";;
    *) return 99;;
  esac
}
apt-get(){
  if [[ "${@: -1}" != update ]]; then
    echo "$TEST_BROWSER_VERSION" > "$TEST_BROWSER_ROOT/chrome"
    printf '#!/bin/sh\nexit 0\n' > "$TEST_BROWSER_ROOT/chrome-bin"
    chmod +x "$TEST_BROWSER_ROOT/chrome-bin"
  fi
}
export -f curl dpkg-deb dpkg-query dpkg apt-get

bash "$work/job.sh" install
[[ $(cat "$work/chrome") == 143.0.0 ]]
export TEST_BROWSER_VERSION=144.0.0
bash "$work/job.sh" update
[[ $(cat "$work/chrome") == 144.0.0 ]]
bash "$work/job.sh" update
grep -Fq '无需升级' "$work/logs/latest.log"
bash "$work/job.sh" remove
[[ ! -e "$work/chrome" && -e "$work/home/.config/google-chrome/Keep" ]]
grep -Fq '结束 remove · 退出状态 0' "$work/logs/latest.log"
echo 'PASS Chrome install/update/remove and task logging'
