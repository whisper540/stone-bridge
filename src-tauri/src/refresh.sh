set -eu
update_manager() (
  set -eu
  umask 077
  case "$1" in stone-bridge|office-bridge) ;; *) exit 2;; esac
  [[ "$2" =~ ^[a-z0-9_][a-z0-9_-]{0,31}$ ]] || exit 2
  cd "$HOME/.ssh/$1/$2"
  [ "$(cut -d' ' -f1,2 device.pub)" = "$4" ] || { echo '设备公钥不一致，未更新' >&2; exit 1; }
  [ -f manager ] && [ ! -L manager ] || exit 1
  mkdir -p "$HOME/.local/share/$1"
  exec 9>"$HOME/.local/share/$1/lock"
  flock -n 9 || { echo '请等待软件任务完成' >&2; exit 1; }
  temp=$(mktemp .manager.XXXXXX)
  trap 'rm -f "$temp"' EXIT
  printf '%s' "$3" | base64 -d | gzip -dc > "$temp"
  bash -n "$temp"
  chmod 700 "$temp"
  mv -fT "$temp" manager
  echo MANAGER_UPDATED
)

if [[ "$1" == --current-user ]]; then
  shift
  [[ $(id -u) != 0 && $(id -un) == "$1" ]] || exit 2
  shift
  update_manager "$@"
else
  account=$1
  shift
  runuser -u "$account" -- bash -c "$(declare -f update_manager); update_manager \"\$@\"" bridge "$@"
fi
