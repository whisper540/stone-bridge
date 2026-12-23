set -euo pipefail
user=$1
action=$5
version=$6
domain=$7
case "$action" in ubuntu-update|xui-install|xui-remove|xui-info|xui-domain) ;; *) exit 2;; esac
[[ -z "$version" || ( "$action" == xui-install && "$version" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ) ]] || exit 2
if [[ "$action" == xui-domain ]]; then
  [[ ${#domain} -le 253 && "$domain" =~ ^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])$ &&
     "${domain##*.}" =~ [a-z] ]] || exit 2
else
  [[ -z "$domain" ]] || exit 2
fi
. /etc/os-release
[[ "$ID" == ubuntu && "$VERSION_ID" == 22.04 ]] || { echo '此功能支持 Ubuntu 22.04'; exit 1; }
uid=$(id -u "$user")
[[ "$uid" -ge 1000 && "$uid" -lt 60000 ]] || { echo '请选择普通账号'; exit 1; }
entry=$(getent -s files passwd "$user")
account_home=$(cut -d: -f6 <<< "$entry")
actual=$(runuser -u "$user" -- cut -d' ' -f1,2 "$account_home/.ssh/$2/$3/device.pub" </dev/null)
[[ "$actual" == "$4" ]] || { echo '配对信息不匹配'; exit 1; }
if [[ "$action" == xui-info ]]; then
  [[ -x /usr/local/x-ui/x-ui ]] || exit 1
  exec python3 - <<'PY'
import json
import re
import shlex
import sqlite3
import subprocess
from pathlib import Path
from urllib.parse import urlsplit

fields = {
    "XUI_USERNAME": "username",
    "XUI_PASSWORD": "password",
    "XUI_PANEL_PORT": "port",
    "XUI_WEB_BASE_PATH": "webPath",
    "XUI_DB_TYPE": "database",
    "XUI_ACCESS_URL": "url",
    "XUI_API_TOKEN": "apiToken",
}
state = Path("/var/lib/stone-bridge-system")
record = Path("/etc/x-ui/install-result.env")
info = {}
if record.is_file():
    for line in record.read_text(encoding="utf-8").splitlines():
        key, separator, value = line.partition("=")
        if separator and key in fields:
            try:
                words = shlex.split(value)
            except ValueError:
                continue
            if len(words) == 1:
                info[fields[key]] = words[0]
else:
    logs = list(state.glob("3x-ui-private.*"))
    if logs:
        log = max(logs, key=lambda path: path.stat().st_mtime_ns)
        fields = dict(zip(
            ("Username", "Password", "Port", "WebBasePath", "Database", "Access URL", "API Token"),
            fields.values(),
        ))
        for line in log.read_text(encoding="utf-8", errors="replace").splitlines():
            label, separator, value = re.sub(r"\x1b\[[0-?]*[ -/]*[@-~]", "", line).strip().partition(":")
            if separator and label in fields:
                info.setdefault(fields[label], value.strip())
try:
    settings = subprocess.run(
        ["/usr/local/x-ui/x-ui", "setting", "-show"],
        capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=15,
    )
    if settings.returncode == 0:
        for key, pattern in (("port", r"^port: ([0-9]{1,5})$"), ("webPath", r"^webBasePath: (/\S*)$")):
            matches = re.findall(pattern, settings.stdout, re.MULTILINE)
            if len(matches) == 1:
                info[key] = matches[0]
except (OSError, subprocess.TimeoutExpired):
    pass
database = Path("/etc/x-ui/x-ui.db")
published_domain = state / "xui-domain"
recorded_domain = published_domain.read_text(encoding="ascii").strip() if published_domain.is_file() else ""
if database.is_file():
    info.setdefault("database", "sqlite")
    try:
        with sqlite3.connect(database.as_uri() + "?mode=ro", uri=True, timeout=3) as connection:
            certificate = connection.execute(
                "SELECT value FROM settings WHERE key = 'webCertFile'"
            ).fetchone()
        if certificate and certificate[0] and Path(certificate[0]).is_file():
            cert_path = Path(certificate[0])
            cert = subprocess.run(
                ["openssl", "x509", "-in", str(cert_path), "-noout", "-ext", "subjectAltName"],
                capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=5,
            )
            if cert.returncode == 0:
                names = list(dict.fromkeys(
                    name.lower().rstrip(".")
                    for name in re.findall(r"\bDNS:([A-Za-z0-9.-]+)(?=\s|,|$)", cert.stdout)
                ))
                directory = cert_path.parent.name.lower()
                if directory in names:
                    info["domain"] = directory
                elif recorded_domain in names:
                    info["domain"] = recorded_domain
                elif len(names) == 1:
                    info["domain"] = names[0]
    except (OSError, sqlite3.Error, subprocess.TimeoutExpired):
        pass
if not info.get("domain") and recorded_domain:
    info["domain"] = recorded_domain
if not info:
    raise SystemExit(1)
if info.get("database") == "sqlite":
    info["database"] = "SQLite (/etc/x-ui/x-ui.db)"
if "url" in info:
    try:
        url = urlsplit(info["url"])
        if url.scheme not in ("http", "https") or not url.hostname or url.username or url.password:
            info.pop("url")
    except ValueError:
        info.pop("url")
print("XUI_INFO " + json.dumps(info))
PY
fi
for unit in stone-bridge-browser stone-bridge-falkon stone-bridge-rdp; do
  if systemctl is-active --quiet "$unit"; then
    echo '另一个系统软件任务正在运行，请等待结束'
    exit 1
  fi
done

job=$(cat <<'JOB'
set -euo pipefail
action=$1
version=$2
domain=$3
export HOME=/root DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l
cd "$HOME"
state=/var/lib/stone-bridge-system
install -d -m 755 "$state"
umask 077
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

apt_job(){
  apt-get -o DPkg::Lock::Timeout=120 -o Dpkg::Options::=--force-confdef \
    -o Dpkg::Options::=--force-confold "$@"
}

case "$action" in
  ubuntu-update)
    apt_job -o APT::Update::Error-Mode=any update
    apt_job -y --with-new-pkgs upgrade
    apt_job -y --no-remove install sudo curl
    if [[ -f /var/run/reboot-required ]]; then echo 'Ubuntu 提示需要重启服务器'; fi
    ;;
  xui-install)
    if [[ -e /usr/local/x-ui/x-ui || -e /etc/x-ui/x-ui.db ]] ||
       [[ $(systemctl show -p LoadState --value x-ui.service) == loaded ]]; then
      echo '检测到已有 3x-ui，请先备份并卸载，再安装其他版本'
      exit 1
    fi
    rm -f -- "$state/xui-domain"
    if ! command -v curl >/dev/null; then
      apt_job -o APT::Update::Error-Mode=any update
      apt_job -y --no-remove install ca-certificates curl
    fi
    stage=$(mktemp -d)
    release_args=()
    if [[ -n "$version" ]]; then
      arch=$(dpkg --print-architecture)
      echo "检查 GitHub 发布版本 $version · $arch"
      curl -q --proto '=https' -fsSIL --retry 2 --connect-timeout 15 \
        "https://github.com/mhsanaei/3x-ui/releases/download/$version/x-ui-linux-$arch.tar.gz" >/dev/null ||
        { echo '版本不存在、缺少对应架构的安装包，或 GitHub 暂时无法访问'; exit 1; }
      release_args+=("$version")
    fi
    echo "下载 3x-ui 官方安装脚本 · ${version:-最新版}"
    curl -q --proto '=https' -fsSL --retry 2 --connect-timeout 15 \
      https://raw.githubusercontent.com/mhsanaei/3x-ui/master/install.sh -o "$stage/install.sh"
    private_log=$(mktemp "$state/3x-ui-private.XXXXXX")
    echo '开始安装 SQLite、随机面板端口及 IPv4 HTTPS（ACME 80）'
    env -u XUI_PANEL_PORT XUI_NONINTERACTIVE=1 XUI_DB_TYPE=sqlite \
      XUI_SSL_MODE=ip XUI_SSL_IPV6='' XUI_ACME_HTTP_PORT=80 \
      bash "$stage/install.sh" "${release_args[@]}" </dev/null 2>&1 |
      tee "$private_log" |
      awk '/Downloading x-ui/ { print "正在下载 3x-ui 软件包"; fflush() }
           /Setting up Let.s Encrypt IP certificate|Using Let.s Encrypt for IP certificate/ {
             print "正在申请 IPv4 证书"; fflush()
           }
           /Setting up systemd unit/ { print "正在配置 3x-ui 服务"; fflush() }' ||
      { echo "3x-ui 安装脚本失败，管理员日志 $private_log"; exit 1; }
    if ! [[ -x /usr/local/x-ui/x-ui ]] || ! systemctl is-active --quiet x-ui; then
      echo "3x-ui 服务未启动，管理员日志 $private_log"
      exit 1
    fi
    if ! grep -q 'Certificate paths configured successfully' "$private_log"; then
      echo "3x-ui 已启动，但未能确认 IPv4 HTTPS。请检查公网 IPv4、TCP 80 和管理员日志 $private_log"
      exit 1
    fi
    echo "3x-ui 服务已启动。面板登录信息见管理员日志 $private_log"
    ;;
  xui-remove)
    database=/etc/x-ui/x-ui.db
    if [[ ! -x /usr/bin/x-ui ]]; then
      echo '未找到 3x-ui 官方管理命令，已停止卸载'
      exit 1
    fi
    settings=$(systemctl show --property=Environment --value x-ui.service)
    if grep -Eq '(^|[[:space:]"])XUI_DB_(FOLDER=|DSN=|TYPE=[^[:space:]"]*postgres)' <<< "$settings" ||
       grep -Eq '^[[:space:]]*(export[[:space:]]+)?XUI_DB_(FOLDER[[:space:]]*=|DSN[[:space:]]*=|TYPE[[:space:]]*=.*postgres)' \
         /etc/default/x-ui 2>/dev/null; then
      echo '检测到非默认数据库配置，请由管理员处理卸载'
      exit 1
    fi
    printf 'y\n' | /usr/bin/x-ui uninstall || true
    if [[ -e /usr/local/x-ui/x-ui || -e "$database" || -e /usr/bin/x-ui ]] ||
       systemctl is-active --quiet x-ui; then
      echo '3x-ui 未完全卸载，请检查以上输出'
      exit 1
    fi
    rm -f -- "$state/xui-domain"
    echo '3x-ui 已卸载'
    ;;
  xui-domain)
    panel=/usr/local/x-ui/x-ui
    if [[ ! -x "$panel" ]] || ! systemctl is-active --quiet x-ui; then
      echo '请先启动 3x-ui 面板'
      exit 1
    fi
    private_log=$(mktemp "$state/3x-ui-domain-private.XXXXXX")
    settings=$(timeout 15 "$panel" setting -show 2>>"$private_log")
    port=$(awk '/^port: [0-9]+$/ { print $2 }' <<< "$settings")
    [[ "$port" =~ ^[1-9][0-9]{0,4}$ ]] && ((port <= 65535)) ||
      { echo '无法读取当前面板端口'; exit 1; }
    acme="$HOME/.acme.sh/acme.sh"
    echo "申请域名证书 · $domain · ACME HTTP-01 TCP 80"
    if ! command -v socat >/dev/null || ! command -v curl >/dev/null; then
      apt_job -o APT::Update::Error-Mode=any update
      apt_job -y --no-remove install curl socat ca-certificates
    fi
    if [[ ! -x "$acme" ]]; then
      echo '安装 acme.sh'
      stage=$(mktemp -d)
      curl -q --proto '=https' -fsSL --retry 2 --connect-timeout 15 \
        https://get.acme.sh -o "$stage/acme-install.sh"
      sh "$stage/acme-install.sh" >>"$private_log" 2>&1 ||
        { echo "acme.sh 安装失败，管理员日志 $private_log"; exit 1; }
    fi
    result=0
    timeout 300 "$acme" --issue --server letsencrypt --standalone --httpport 80 \
      --keylength ec-384 -d "$domain" >>"$private_log" 2>&1 || result=$?
    if [[ "$result" != 0 && "$result" != 2 ]]; then
      echo "证书申请失败，请检查域名解析及公网 TCP 80。管理员日志 $private_log"
      exit 1
    fi
    cert_dir="$HOME/cert/$domain"
    install -d -m 700 "$cert_dir"
    echo '安装证书并配置自动续期'
    "$acme" --install-cert --ecc -d "$domain" --key-file "$cert_dir/privkey.pem" \
      --fullchain-file "$cert_dir/fullchain.pem" --reloadcmd 'systemctl restart x-ui' >>"$private_log" 2>&1 ||
      { echo "证书安装失败，管理员日志 $private_log"; exit 1; }
    [[ -s "$cert_dir/privkey.pem" && -s "$cert_dir/fullchain.pem" ]] ||
      { echo "证书文件缺失，管理员日志 $private_log"; exit 1; }
    chmod 600 "$cert_dir/privkey.pem"
    echo '应用证书并检查面板 HTTPS'
    if ! "$panel" cert -webCert "$cert_dir/fullchain.pem" -webCertKey "$cert_dir/privkey.pem" >>"$private_log" 2>&1 ||
       ! systemctl restart x-ui ||
       ! curl -q --proto '=https' --noproxy '*' --connect-timeout 2 --max-time 5 \
          --retry 5 --retry-all-errors --retry-delay 1 --resolve "$domain:$port:127.0.0.1" \
          -sS -o /dev/null "https://$domain:$port/" >>"$private_log" 2>&1; then
      echo "未能确认面板已启用域名 HTTPS，管理员日志 $private_log"
      exit 1
    fi
    domain_file=$(mktemp "$state/xui-domain.XXXXXX")
    printf '%s\n' "$domain" >"$domain_file"
    chmod 644 "$domain_file"
    mv -fT -- "$domain_file" "$state/xui-domain"
    echo "域名 HTTPS 已启用 · $domain · 面板端口 $port"
    ;;
esac
JOB
)
encoded=$(printf '%s' "$job" | base64 -w0)
systemd-run --unit=stone-bridge-system --collect --property=Type=exec -- \
  /bin/bash -c 'printf %s "$1" | base64 -d | bash -s -- "$2" "$3" "$4"' system "$encoded" "$action" "$version" "$domain"
echo SYSTEM_STARTED
