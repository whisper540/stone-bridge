set -euo pipefail
user=$1
. /etc/os-release
[[ $ID == ubuntu && $VERSION_ID == 22.04 ]] || { echo '此版本支持 Ubuntu 22.04'; exit 1; }
[[ $(id -u "$user") -ge 1000 && $(id -u "$user") -lt 60000 ]] || exit 1
case " $(id -nG "$user") " in *' sudo '*|*' root '*|*' admin '*) echo '请选择普通账号'; exit 1;; esac
home=$(getent -s files passwd "$user" | cut -d: -f6)
actual=$(runuser -u "$user" -- cut -d' ' -f1,2 "$home/.ssh/$2/$3/device.pub" </dev/null)
[[ $actual == "$4" ]] || { echo '配对信息不匹配'; exit 1; }
job=$(cat <<'JOB'
set -euo pipefail
user=$1
state=/var/lib/stone-bridge-rdp
install -d -m 755 "$state"
log=$(mktemp "$state/desktop.XXXXXXXX")
chmod 644 "$log"
mv -Tf -- "$log" "$state/$user.log"
exec >"$state/$user.log" 2>&1
report(){ printf '%s\n' "$*" > "$state/$user.tmp"; chmod 644 "$state/$user.tmp"; mv -fT "$state/$user.tmp" "$state/$user"; }
step(){ phase=$1; report "running $phase"; printf '%s · %s\n' "$(date -Is)" "$phase"; }
trap 'rc=$?; if ((rc)); then report "failed $phase"; fi; printf "退出状态 %s · %s\n" "$rc" "$(date -Is)"' EXIT
step '检查已有桌面和端口'
if [[ -n $(ss -H -ltn 'sport = :3389') ]] && ! systemctl is-active --quiet xrdp; then
  phase='3389 已被其他服务占用'; exit 1
fi
fresh=0
if [[ -e /etc/xrdp/xrdp.ini ]]; then
  awk '/^\[/{g=($0=="[Globals]")} g && /^port=3389[[:space:]]*$/{ok=1} END{exit !ok}' /etc/xrdp/xrdp.ini || { phase='已有 xrdp 使用自定义端口，已保留原配置'; exit 1; }
else
  fresh=1
fi
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l
step '更新 APT 软件索引'
apt-get -o Acquire::Retries=2 update </dev/null
step '安装 Xfce、Xorg 和 xrdp'
apt-get -o DPkg::Lock::Timeout=120 install -y --no-remove --no-install-recommends xfce4 xfce4-terminal dbus-x11 xorgxrdp xrdp ssl-cert </dev/null
step '配置桌面会话'
adduser xrdp ssl-cert
if ((fresh)); then
  sed -i -E 's/^AllowRootLogin=.*/AllowRootLogin=false/' /etc/xrdp/sesman.ini
fi
runuser -u "$user" -- /bin/bash -c '
  cd "$HOME" || exit 1
  if [[ ! -e .xsession && ! -L .xsession ]]; then
    umask 077
    set -C
    echo "exec startxfce4" > .xsession
  fi'
step '启动 xrdp 并检查 TCP 3389'
systemctl enable xrdp
if ((fresh)); then systemctl restart xrdp-sesman xrdp; else systemctl start xrdp; fi
systemctl is-active --quiet xrdp
systemctl is-active --quiet xrdp-sesman
ss -H -ltnp 'sport = :3389' | grep -F '"xrdp"' >/dev/null
report done
JOB
)
encoded=$(printf '%s' "$job" | base64 -w0)
systemd-run --unit=stone-bridge-rdp --collect --property=Type=exec -- /bin/bash -c "echo $encoded | base64 -d | bash -s -- $user"
echo RDP_STARTED
