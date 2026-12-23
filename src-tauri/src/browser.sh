set -euo pipefail
user=$1
action=$5
case "$action" in install|update|remove) ;; *) exit 2;; esac
. /etc/os-release
[[ "$ID" == ubuntu && "$VERSION_ID" == 22.04 ]] || { echo '此版本支持 Ubuntu 22.04'; exit 1; }
uid=$(id -u "$user")
[[ "$uid" -ge 1000 && "$uid" -lt 60000 ]] || { echo '请选择普通账号'; exit 1; }
entry=$(getent -s files passwd "$user")
account_home=$(cut -d: -f6 <<< "$entry")
actual=$(runuser -u "$user" -- cut -d' ' -f1,2 "$account_home/.ssh/$2/$3/device.pub" </dev/null)
[[ "$actual" == "$4" ]] || { echo '配对信息不匹配'; exit 1; }
if systemctl is-active --quiet stone-bridge-falkon stone-bridge-system; then
  echo '另一个系统软件任务正在运行，请等待结束'
  exit 1
fi

job=$(cat <<'JOB'
set -euo pipefail
action=$1
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l
state=/var/lib/stone-bridge-browser
install -d -m 755 "$state"
umask 022
log=$(mktemp "$state/job.XXXXXX")
chmod 644 "$log"
ln -fT -- "$log" "$state/latest.log"
exec >"$log" 2>&1
stage=''
finish(){
  result=$?
  if [[ -n "$stage" ]]; then rm -rf -- "$stage" || true; fi
  printf '结束 %s · 退出状态 %s · %s\n' "$action" "$result" "$(date -Is)"
}
trap finish EXIT
printf '开始 %s · %s\n' "$action" "$(date -Is)"

chrome_installed(){
  [[ $(dpkg-query -W -f='${db:Status-Status}' google-chrome-stable 2>/dev/null || true) == installed ]]
}

case "$action" in
  install|update)
    arch=$(dpkg --print-architecture)
    case "$arch" in amd64|arm64) ;; *) echo "Chrome 暂不支持服务器架构 $arch"; exit 1;; esac
    if [[ "$action" == update ]] && ! chrome_installed; then echo '请先安装 Chrome'; exit 1; fi
    stage=$(mktemp -d /var/tmp/stone-bridge-chrome.XXXXXXXX)
    chmod 755 "$stage"
    package="$stage/google-chrome-stable.deb"
    echo "从 Google 下载 Chrome 稳定版 · $arch"
    curl -q --proto '=https' -fSL --retry 2 \
      "https://dl.google.com/linux/direct/google-chrome-stable_current_${arch}.deb" -o "$package"
    [[ $(dpkg-deb -f "$package" Package) == google-chrome-stable &&
       $(dpkg-deb -f "$package" Architecture) == "$arch" ]] || {
      echo 'Chrome 软件包名称或架构与预期不符'; exit 1;
    }
    version=$(dpkg-deb -f "$package" Version)
    echo "Chrome 软件包版本 $version"
    if chrome_installed; then
      current=$(dpkg-query -W -f='${Version}' google-chrome-stable)
      if dpkg --compare-versions "$version" le "$current"; then
        echo "已安装的 Chrome $current 无需升级"
        exit 0
      fi
    fi
    apt-get -o Acquire::Retries=2 update
    apt-get -y --no-remove --no-install-recommends -o DPkg::Lock::Timeout=120 install "$package"
    chrome_installed
    test -x /usr/bin/google-chrome-stable
    dpkg-query -W google-chrome-stable;;
  remove)
    if chrome_installed; then dpkg --remove google-chrome-stable; fi
    if chrome_installed; then echo 'Chrome 软件包仍在安装状态'; exit 1; fi
    echo 'Chrome 已卸载，账号目录中的浏览器数据已保留';;
  *) echo '不支持的浏览器操作'; exit 2;;
esac
JOB
)
encoded=$(printf '%s' "$job" | base64 -w0)
systemd-run --unit=stone-bridge-browser --collect --property=Type=exec -- \
  /bin/bash -c 'printf %s "$1" | base64 -d | bash -s -- "$2"' browser "$encoded" "$action"
echo BROWSER_STARTED
