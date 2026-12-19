set -eu
# The privileged part only switches to the paired account.
runuser -u "$1" -- bash -s -- "$2" "$3" "$4" "$5" <<'ACCOUNT'
set -eu
umask 077
case "$1" in stone-bridge|office-bridge) ;; *) exit 2;; esac
cd "$HOME/.ssh/$1/$2"
[ "$(cut -d' ' -f1,2 device.pub)" = "$4" ] || { echo '设备公钥不一致，未更新' >&2; exit 1; }
[ -f manager ] && [ ! -L manager ] || exit 1
exec 9>"$HOME/.local/share/$1/lock"
flock -n 9 || { echo '请等待软件任务完成' >&2; exit 1; }
temp=$(mktemp .manager.XXXXXX)
trap 'rm -f "$temp"' EXIT
printf '%s' "$3" | base64 -d > "$temp"
bash -n "$temp"
chmod 700 "$temp"
mv -fT "$temp" manager
echo MANAGER_UPDATED
ACCOUNT
