set -euo pipefail
user=$1
action=$5
case "$action" in install|update|remove) ;; *) exit 2;; esac
. /etc/os-release
[[ "$ID" == ubuntu && "$VERSION_ID" == 22.04 ]] || { echo '此版本支持 Ubuntu 22.04'; exit 1; }
entry=$(getent -s files passwd "$user")
account_home=$(cut -d: -f6 <<< "$entry")
actual=$(runuser -u "$user" -- cut -d' ' -f1,2 "$account_home/.ssh/$2/$3/device.pub" </dev/null)
[[ "$actual" == "$4" ]] || { echo '配对信息不匹配'; exit 1; }

job=$(cat <<'JOB'
set -euo pipefail
action=$1
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l
state=/var/lib/stone-bridge-falkon
install -d -m 755 "$state"
umask 022
log=$(mktemp "$state/job.XXXXXX")
chmod 644 "$log"
ln -fT -- "$log" "$state/latest.log"
exec >"$log" 2>&1
printf '开始 %s · %s\n' "$action" "$(date -Is)"
trap 'result=$?; echo "结束 $action · 退出状态 $result · $(date -Is)"' EXIT
case "$action" in
  install|update)
    apt-get -o Acquire::Retries=2 update
    options=(-y --no-remove --no-install-recommends -o DPkg::Lock::Timeout=120)
    if [[ "$action" == update ]]; then options+=(--only-upgrade); fi
    apt-get "${options[@]}" install falkon
    dpkg-query -W falkon
    [[ -x /usr/bin/falkon ]]
    ;;
  remove)
    dpkg --remove falkon
    ;;
esac
JOB
)
encoded=$(printf '%s' "$job" | base64 -w0)
systemd-run --unit=stone-bridge-falkon --collect --property=Type=exec -- /bin/bash -c "echo $encoded | base64 -d | bash -s -- $action"
echo FALKON_STARTED
