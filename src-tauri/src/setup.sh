set -eu
user=$1
id=$2
port=$3
buser=$4
tunnel=$5
hostkey=$6
create=$7
case "$user" in root|''|-*|*[!a-z0-9_-]*) exit 2;; esac
case "$id" in ''|-*|*[!a-z0-9_-]*) exit 2;; esac
# Check the name before creating an account, so a taken name changes nothing.
home=$(getent passwd "$user" | cut -d: -f6 || true)
if [ -n "$home" ] && [ -e "$home/.ssh/stone-bridge/$id" ]; then
  echo "回连名称 $id 已在服务器使用，未覆盖，请换一个名称" >&2
  exit 1
fi
if ! getent passwd "$user" >/dev/null; then
  [ "$create" = yes ] || { echo NEED_USER; exit 0; }
  adduser --disabled-password --gecos '' "$user" >&2
  echo SB_CREATED
elif [ "$create" = yes ]; then
  echo '同名账号已经存在，未修改密码。请取消并重新检查账号。' >&2
  exit 1
fi
[ "$(id -u "$user")" -ge 1000 ] && ! id -nG "$user" | grep -Eq '(^| )(sudo|admin|root)( |$)' || { echo '请选择普通用户' >&2; exit 1; }
# Never expose a remote forward via a wildcard listener.
read -r addr peer localip localport <<< "$8"
/usr/sbin/sshd -T -C "user=$user,host=$addr,addr=$addr,laddr=$localip,lport=$localport" |
 awk '$1=="gatewayports"{safe=($2=="no" || $2=="clientspecified")} $1=="allowtcpforwarding"{ok=($2=="yes" || $2=="all")} $1=="disableforwarding"{enabled=($2=="no")} END{exit !(safe && ok && enabled)}' || { echo '请检查 VPS 的 GatewayPorts 与 AllowTcpForwarding' >&2; exit 1; }
runuser -u "$user" -- bash -s -- "$id" "$port" "$buser" "$tunnel" "$hostkey" "$9" <<'ACCOUNT'
set -eu
umask 077
cd "$HOME"
dir="$HOME/.ssh/stone-bridge/$1"
mkdir -p "$HOME/.ssh/stone-bridge"
mkdir "$dir" || { echo "回连名称 $1 已在服务器使用，未覆盖，请换一个名称" >&2; exit 1; }
chmod 700 "$dir"
cd "$dir"
if [ ! -e device ]; then ssh-keygen -q -t ed25519 -N '' -f device; fi
printf '%s %s\n' "$1" "$5" > known_hosts
cat > config <<EOF
Host $1
  HostName 127.0.0.1
  Port $2
  User $3
  HostKeyAlias $1
  UserKnownHostsFile ~/.ssh/stone-bridge/$1/known_hosts
  StrictHostKeyChecking yes
  IdentityFile ~/.ssh/stone-bridge/$1/device
  IdentitiesOnly yes
  BatchMode yes
  ConnectTimeout 7
  ClearAllForwardings yes
EOF
printf '%s' "$6" | base64 -d | gzip -dc > manager.new
chmod 700 manager.new
mv manager.new manager
auth="$HOME/.ssh/authorized_keys"
touch "$auth"
chmod 600 "$auth"
line="restrict,port-forwarding,permitlisten=\"127.0.0.1:$2\",permitopen=\"127.0.0.1:3001\",command=\"bash ~/.ssh/stone-bridge/$1/manager $1 $2\" $4 stone-bridge-$1"
grep -Fqx -- "$line" "$auth" || printf '\n%s\n' "$line" >> "$auth"
printf 'DEVICE %s\n' "$(cut -d' ' -f1,2 device.pub)"
ACCOUNT
