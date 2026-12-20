#!/bin/bash
set -euo pipefail
export PYTHONUTF8=1
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
sed -n '/^configure_paths(){/,/^probe() (/p' src-tauri/src/manager.sh | sed '$d' > "$work/functions"
source "$work/functions"
if [[ $(uname) == MINGW* ]]; then
  python3(){ { echo "import os; os.getuid=lambda: 0"; cat; } | python "$@"; }
fi
for brand in office-bridge stone-bridge; do
  export HOME="$work/$brand"
  base="$HOME/.local/share/$brand"
  if [[ $(uname) == MINGW* ]]; then export USERPROFILE="$(cygpath -w "$HOME")"; fi
  mkdir -p "$base/bin" "$base/node/bin" "$HOME/.local/bin"
  for file in "$base/bin/claude" "$base/node/bin/node" "$base/node/bin/npm" "$HOME/.local/bin/gh" "$base/bin/cloudcli"; do
    printf '#!/bin/bash\n[ "$1" = --version ] && echo test\n' > "$file"
    chmod +x "$file"
  done
  printf 'case $- in *i*) ;; *) return;; esac\n# keep me\n' > "$HOME/.bashrc"
  printf '# login\nexport PATH="$HOME/.local/share/%s/node/bin:$HOME/.local/share/%s/bin:$PATH"\n' "$brand" "$brand" > "$HOME/.profile"
  cp "$HOME/.bashrc" "$HOME/initial"
  configure_paths
  cmp "$HOME/initial" "$base"/path-backup-*/.bashrc
  grep -Fxq '# keep me' "$HOME/.bashrc"
  grep -Fxq '# login' "$HOME/.profile"
  configure_paths
  test "$(grep -c '^# >>> stone-bridge' "$HOME/.bashrc")" = 1
  test "$(find "$base" -name 'path-backup-*' | wc -l)" = 1
  incoming_path=$(PATH=/usr/bin:/bin /bin/bash --norc -c 'source "$HOME/.bashrc"; source "$HOME/.bashrc"; printf "%s" "$PATH"')
  [[ "$incoming_path" == "$HOME/.local/bin:$base/node/bin:$base/bin:/usr/bin:/bin" ]]
  (export PATH="$incoming_path"; check_environment) > "$work/result"
  cat "$work/result"
  test "$(grep -c '· 正常' "$work/result")" = 10
  (export PATH="$incoming_path"; incoming_path=/usr/bin:/bin; check_environment) > "$work/missing"
  grep -Fq "claude · 未找到" "$work/missing"
  grep -Fq "claude · 正常" "$work/missing"
  runtime="$HOME/.local/share/stone-bridge/runtime/active"
  mkdir -p "$runtime/node/bin" "$runtime/cloudcli/bin"
  selected_path=$(PATH=/usr/bin:/bin /bin/bash --norc -c 'source "$HOME/.bashrc"; printf "%s" "$PATH"')
  [[ "$selected_path" == "$runtime/node/bin:$runtime/cloudcli/bin:$incoming_path" ]]
  printf '# >>> stone-bridge PATH >>>\n' >> "$HOME/.profile"
  if configure_paths; then exit 1; fi
done
echo "PASS"
