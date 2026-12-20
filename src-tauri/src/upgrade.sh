set -eu
user=$1
id=$2
alias_name=$3
manager=$4
runuser -u "$user" -- bash -s -- "$id" "$alias_name" "$manager" "$5" <<'ACCOUNT'
set -eu
umask 077
cd "$HOME/.ssh/office-bridge/$1"
grep -Fxq "Host $1" config
[ "$(cut -d' ' -f1,2 device.pub)" = "$4" ] || { echo '原设备公钥不一致' >&2; exit 1; }
dest="$HOME/.ssh/stone-bridge/$2"
mkdir -p "$HOME/.ssh/stone-bridge"
if ! mkdir "$dest" 2>/dev/null; then
  [ ! -L "$dest" ] && [ -f "$dest/config" ] && grep -Fxq "# stone-bridge $1" "$dest/config" || { echo '目标别名已存在，未覆盖' >&2; exit 1; }
fi
temp=$(mktemp "$dest/.config.XXXXXX")
trap 'rm -f "$temp"' EXIT
{ echo "# stone-bridge $1"; sed "s/^Host $1$/Host $2/" config; } > "$temp"
ssh -G -F "$temp" "$2" | grep -Fxq "hostkeyalias $1"
mv "$temp" "$dest/config"
printf '%s' "$3" | base64 -d | gzip -dc > manager.new
chmod 700 manager.new
printf '%s\n' "$2" > shortcut
mv manager.new manager
printf 'ALIAS %s\n' "$2"
ACCOUNT
