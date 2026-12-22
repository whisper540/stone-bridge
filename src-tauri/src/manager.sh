#!/bin/bash
set -euo pipefail
umask 077
id=$1
port=$2
dir=$(cd "$(dirname "$0")" && pwd -P)
brand=stone-bridge
if [[ "$dir" == "$HOME/.ssh/office-bridge/"* ]]; then brand=office-bridge; fi
base="$HOME/.local/share/$brand"
other=office-bridge
if [[ "$brand" == office-bridge ]]; then other=stone-bridge; fi
fallback="$HOME/.local/share/$other"
runtime="$HOME/.local/share/stone-bridge/runtime"
active="$runtime/active"
selected_node="$active/node"
selected_cloud="$active/cloudcli"
cloud_package=lib/node_modules/@cloudcli-ai/cloudcli
cloud_server=$cloud_package/dist-server/server/index.js
mkdir -p "$base"
cd "$base"
incoming_path=$PATH
manager_path(){
  export PATH="$selected_node/bin:$selected_cloud/bin:$HOME/.local/bin:$base/node/bin:$base/bin:$fallback/node/bin:$fallback/bin:$incoming_path"
  hash -r
}
manager_path
legacy_path="$HOME/.local/bin:$base/node/bin:$base/bin:$fallback/node/bin:$fallback/bin:$incoming_path"
export GH_PROMPT_DISABLED=1
export NO_COLOR=1

configure_paths(){
  # Write a guarded block before Ubuntu's non-interactive return in .bashrc.
  # Work on bytes so unrelated comments, encoding and line endings survive.
  python3 - "$brand" <<'PY'
import os, pathlib, shutil, stat, sys, tempfile
home=pathlib.Path.home()
brand=sys.argv[1]
assert brand in ("stone-bridge","office-bridge")
root=home/".local"/"share"/brand
targets=[home/".bashrc",home/".profile"]
for f in (home/".bash_profile",home/".bash_login"):
    if f.exists() or f.is_symlink():
        targets.append(f)
        break
begin=b"# >>> stone-bridge PATH >>>\n"
end=b"# <<< stone-bridge PATH <<<\n"
lines=[]
other="office-bridge" if brand=="stone-bridge" else "stone-bridge"
for folder in [f".local/share/{other}/bin",f".local/share/{other}/node/bin",f".local/share/{brand}/bin",f".local/share/{brand}/node/bin",".local/bin",".local/share/stone-bridge/runtime/active/cloudcli/bin",".local/share/stone-bridge/runtime/active/node/bin"]:
    path="$HOME/"+folder
    lines.append('case ":$PATH:" in *":'+path+':"*) ;; *) if [ -d "'+path+'" ]; then export PATH="'+path+':$PATH"; fi ;; esac\n')
block=begin+"".join(lines).encode()+end
plan=[]
for p in targets:
    if p.is_symlink() or (p.exists() and (not p.is_file() or p.stat().st_uid!=os.getuid() or p.stat().st_nlink!=1)):
        sys.exit(f"为保护已有配置，跳过特殊文件 {p}，请手动检查")
    old=p.read_bytes() if p.exists() else b""
    if old.count(begin)!=old.count(end) or old.count(begin)>1:
        sys.exit(f"配置标记不完整，未修改 {p}")
    body=old
    if begin in body:
        i=body.index(begin)
        j=body.index(end,i)+len(end)
        body=body[:i]+body[j:]
    # Only remove the exact line added by our previous installer.
    legacy=('export PATH="$HOME/.local/share/'+brand+'/node/bin:$HOME/.local/share/'+brand+'/bin:$PATH"\n').encode()
    body=b"".join(line for line in body.splitlines(keepends=True) if line!=legacy)
    if p.name==".bashrc":
        new=block+body
    else:
        new=body+(b"\n" if body and not body.endswith(b"\n") else b"")+block
    if new!=old:
        plan.append((p,old,new))
if plan:
    backup=pathlib.Path(tempfile.mkdtemp(prefix="path-backup-",dir=root))
    staged=[]
    try:
        for p,old,new in plan:
            if p.exists():
                shutil.copy2(p,backup/p.name)
            fd,tmp=tempfile.mkstemp(dir=home,prefix=".stone-bridge-")
            staged.append((p,tmp,old))
            with os.fdopen(fd,"wb") as stream:
                stream.write(new)
            if p.exists(): os.chmod(tmp,stat.S_IMODE(p.stat().st_mode))
        for p,tmp,old in staged:
            if p.is_symlink() or (p.read_bytes() if p.exists() else b"")!=old:
                sys.exit(f"文件已变化，请重试 {p}")
            os.replace(tmp,p)
        print("已更新 Bash 环境，原文件备份于",backup)
    finally:
        for p,tmp,old in staged:
            if os.path.exists(tmp): os.unlink(tmp)
else:
    print("Bash 环境配置已存在，无需重复写入")
PY
}

check_environment(){
  # Compare the actual SSH command's inherited PATH with a fresh interactive Bash.
  # No version output or environment values from the user's session are logged.
  local tools=() tool path script
  for tool in gh node npm claude cloudcli; do
    path=$(type -P "$tool" || true)
    if [ -n "$path" ]; then tools+=("$tool" "$path")
    elif [ "$tool" = npm ] && command -v node >/dev/null; then echo "npm · 未找到，Node.js 安装可能不完整"
    fi
  done
  if [ "$#" -gt 0 ]; then
    tools=("$1" "$(type -P "$1")")
    if [ "$1" = node ]; then tools+=(npm "$(type -P npm || true)"); fi
  fi
  if [ "${#tools[@]}" = 0 ]; then echo "未检测到可验证的软件"; return; fi
  script='
    cd "$HOME" || exit 1
    while (( $# >= 2 )); do
      tool=$1; expected=$2; shift 2
      found=$(type -P "$tool" || true)
      if [[ -z "$found" ]]; then result="未找到"
      elif [[ ! "$found" -ef "$expected" ]]; then result="其他版本优先"
      elif timeout 7 "$found" --version </dev/null >/dev/null 2>&1; then result="正常"
      else result="运行失败或超时"; fi
      printf "SB_ENV %s · %s\n" "$tool" "$result"
    done'
  if [ "$#" = 0 ]; then
    echo 'SSH 非交互命令'
    PATH="$incoming_path" /bin/bash --noprofile --norc -c "$script" check "${tools[@]}" | sed -n 's/^SB_ENV /  /p'
  fi
  echo '新 Bash 终端'
  local report
  report=$(cd "$HOME" && timeout 50 env -i HOME="$HOME" USER="$(id -un)" TERM=dumb PATH=/usr/local/bin:/usr/bin:/bin \
    /bin/bash --noprofile -ic "$script" check "${tools[@]}" </dev/null 2>/dev/null | sed -n 's/^SB_ENV /  /p') || true
  printf '%s\n' "${report:-  未取得终端结果，请检查 .bashrc}"
}

probe() (
  ss -H -ltn "sport = :$port" | awk -v target="127.0.0.1:$port" 'NF {if ($4 != target) bad=1; else found=1} END {exit (bad || !found)}' || { echo "未检测到独占回环端口" >&2; exit 1; }
  local account marker pid read_fd
  account=$(ssh -G -F "$dir/config" "$id" 2>/dev/null | awk '$1=="user" {print $2}')
  [[ -n "$account" ]] || { echo '回连配置缺少账号' >&2; return 1; }
  # LocalCommand runs on Ubuntu after authentication. -N opens no Windows session.
  coproc SB_AUTH_PROBE {
    exec timeout 12 ssh -nNT -F "$dir/config" -o ControlMaster=no -o ControlPath=none \
      -o PermitLocalCommand=yes -o 'LocalCommand=echo SB_AUTHENTICATED' "$id"
  }
  pid=${SB_AUTH_PROBE_PID:-}
  read_fd=${SB_AUTH_PROBE[0]:-}
  if [[ -z "$pid" || -z "$read_fd" ]]; then
    echo '无法启动回连身份探测' >&2
    return 1
  fi
  trap 'kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true' EXIT
  if ! IFS= read -r -t 11 marker <&"$read_fd" || [[ "$marker" != SB_AUTHENTICATED ]]; then
    echo '回连 SSH 身份验证失败，请检查隧道、密钥和本机账户' >&2
    return 1
  fi
  printf '%s\n' "$account"
)
pidfile="$base/web.pid"
running(){
  [ -s "$pidfile" ] && [ "$(cat "$pidfile")" = "$(ps -p "$(cat "$pidfile")" -o pid= 2>/dev/null | tr -d ' ')" ] && grep -aq cloudcli "/proc/$(cat "$pidfile")/cmdline"
}
if ! running && (pidfile="$fallback/web.pid"; running); then
  pidfile="$fallback/web.pid"
fi
stop(){
  if running; then
    kill "$(cat "$pidfile")"
    for i in {1..20}; do running || break; sleep .25; done
    if running; then echo '服务仍在停止中' >&2; return 1; fi
  fi
  rm -f "$pidfile"
}
web_error(){
  if grep -Eqi 'Could not locate the bindings|ERR_DLOPEN_FAILED|NODE_MODULE_VERSION|Cannot find module' web.log; then
    echo 'CloudCLI 依赖缺失或与 Node.js 不兼容，请检查 web.log 中的模块名' >&2
  elif grep -qi 'unknown command' web.log; then
    echo 'CloudCLI 不识别启动参数，请更新云端管理脚本' >&2
  elif grep -qi 'EADDRINUSE' web.log; then
    echo 'CloudCLI 的 3001 端口已被占用' >&2
  else
    echo "CloudCLI 未能启动，请查看 ~/.local/share/$brand/web.log" >&2
  fi
}
start(){
  if ! running; then
    pidfile="$base/web.pid"
    command -v cloudcli >/dev/null || { echo '请先安装 CloudCLI' >&2; exit 1; }
    [ -z "$(ss -H -ltn 'sport = :3001')" ] || { echo '3001 已占用' >&2; exit 1; }
    if [[ -f "$selected_cloud/$cloud_server" ]]; then
      [[ -x "$selected_node/bin/node" ]] || { echo '请先安装专用 Node.js' >&2; return 1; }
      NODE_ENV=production HOST=127.0.0.1 SERVER_PORT=3001 nohup "$selected_node/bin/node" "$selected_cloud/$cloud_server" 8>&- </dev/null >web.log 2>&1 &
    else
      PATH="$legacy_path" HOST=127.0.0.1 SERVER_PORT=3001 nohup cloudcli start --port 3001 8>&- </dev/null >web.log 2>&1 &
    fi
    echo $! > "$pidfile"
  fi
  for i in {1..120}; do
    sleep .25
    if ! running; then
      if [ "$i" -gt 4 ]; then rm -f "$pidfile"; web_error; return 1; fi
      continue
    fi
    sockets=$(ss -H -ltnp 'sport = :3001')
    if [ -n "$sockets" ]; then
      if ! awk -v pid="$(cat "$pidfile")" 'NF {if($4!="127.0.0.1:3001" || !index($0,"pid=" pid ",")) bad=1; else ok=1} END{exit (!ok||bad)}' <<< "$sockets"; then
        stop
        echo '未确认 3001 端口由本次 CloudCLI 单独监听在 127.0.0.1，已停止启动' >&2
        return 1
      fi
      return 0
    fi
  done
  stop
  web_error
  return 1
}
rdp_status(){
  local state=/var/lib/stone-bridge-rdp/$(id -un) progress='' rdp=missing
  if [[ -r "$state" ]]; then progress=$(head -1 "$state" || true); fi
  if [[ $progress == running* ]] && ! systemctl is-active --quiet stone-bridge-rdp 2>/dev/null; then
    progress='failed 安装任务已中断'
  fi
  if [[ $progress == running* || $progress == failed* ]]; then
    echo "RDP $progress"
  elif [[ -x /usr/bin/startxfce4 && -x /usr/sbin/xrdp ]] &&
    systemctl is-active --quiet xrdp 2>/dev/null && systemctl is-active --quiet xrdp-sesman 2>/dev/null &&
    [[ -n $(ss -H -ltn 'sport = :3389' 2>/dev/null) ]]; then
    rdp=ready
  elif [[ -x /usr/sbin/xrdp ]]; then
    echo 'RDP failed 桌面、服务或默认端口尚未就绪'
  fi
  echo "RDP_STATE $rdp"
  if [[ $(passwd -S "$(id -un)" 2>/dev/null | awk '{print $2}' || true) != P ]]; then echo RDP_PASSWORD; fi
}
status(){
  echo CHROME_V1
  echo PROBE_TRANSPORT_V1
  local chrome
  chrome=$(dpkg-query -W -f='${db:Status-Status}|${Version}' google-chrome-stable 2>/dev/null || true)
  if [[ "$chrome" == installed\|* && -x /usr/bin/google-chrome-stable ]]; then
    printf 'CHROME_VERSION|%s\n' "${chrome#*|}"
  fi
  echo SOFTWARE_JOBS_V2
  echo NODE_RUNTIME_V1
  echo NODE_LIBATOMIC_V1
  if [[ -x "$selected_node/bin/node" ]]; then echo NODE_RUNTIME_ACTIVE; fi
  if [[ -f "$selected_cloud/$cloud_server" ]]; then echo CLOUD_RUNTIME_ACTIVE; fi
  echo SOFTWARE_PATHS_V2
  echo ENV_V1
  echo WEB_V2
  echo CLAUDE_V1
  echo RDP_V1
  echo TASK_STATUS_V1
  if [ -s env-run ]; then printf "ENV_RUN %s\n" "$(cat env-run)"; fi
  for tool in gh node claude cloudcli; do
    location=$(type -P "$tool" || true)
    version=''
    source=missing
    login=unknown
    if [ -n "$location" ]; then
      if [[ "$tool" == cloudcli && "$location" == "$selected_cloud/bin/cloudcli" ]]; then
        version=$(cloud_version "$selected_cloud" 2>/dev/null || true)
      else
        version=$(timeout 5 "$tool" --version 2>/dev/null | head -1 | cut -c1-90 || true)
      fi
      source=existing
      case "$(install_location "$tool" "$location")" in
        "$base"|native|runtime) source=managed;;
        "$fallback") source=legacy;;
      esac
      case "$tool" in
        gh) if timeout 6 gh auth status >/dev/null 2>&1; then login=yes; else login=check; fi;;
        claude) if timeout 6 claude auth status >/dev/null 2>&1; then login=yes; else login=check; fi;;
        cloudcli) login=browser;;
      esac
    fi
    printf 'ITEM|%s|%s|%s|%s\n' "$tool" "$source" "$login" "$version"
  done
  task_status
}
task_status(){
  rdp_status
  if systemctl is-active --quiet stone-bridge-browser 2>/dev/null ||
     systemctl is-active --quiet stone-bridge-falkon 2>/dev/null; then echo BROWSER_RUNNING; fi
  if [[ -r /var/lib/stone-bridge-browser/latest.log ]]; then
    tail -80 /var/lib/stone-bridge-browser/latest.log | sed 's/^/BROWSER_LOG|/'
  elif [[ -r /var/lib/stone-bridge-falkon/latest.log ]]; then
    tail -80 /var/lib/stone-bridge-falkon/latest.log | sed 's/^/BROWSER_LOG|/'
  fi
  if running; then echo WEB_ON; fi
  if ! flock -n lock true; then echo BUSY; fi
  if [[ -f "$runtime/lock" ]] && ! flock -n "$runtime/lock" true; then echo BUSY; fi
  if [ -f task.log ]; then
    awk '/^ACTION (install|update|remove)$/ {action=$2}
      /^BEGIN / {delete failure[$2]}
      /^FAILED / && action {failure[$2]=action}
      END {for (tool in failure) print "JOB_FAILED|" tool "|" failure[tool]}' task.log
    echo LOG
    tail -200 task.log
  fi
}
install_location(){
  local tool=$1 path=$2 root relative="bin/$1" target
  if [[ "$tool" == node && "$path" == "$selected_node/bin/node" ]] ||
     [[ "$tool" == cloudcli && "$path" == "$selected_cloud/bin/cloudcli" ]]; then
    echo runtime
    return
  fi
  if [[ "$tool" == node ]]; then relative=node/bin/node; fi
  for root in "$base" "$fallback"; do
    if [[ "$path" == "$root/$relative" ]]; then
      printf '%s\n' "$root"
      return
    fi
  done
  if [[ "$tool" == claude && "$path" == "$HOME/.local/bin/claude" && -L "$path" ]]; then
    target=$(readlink -f -- "$path") || return 0
    if [[ "$target" == "$HOME/.local/share/claude/versions/"* ]]; then echo native; fi
  fi
}
repair_claude(){
  local canonical="$HOME/.local/bin/claude" current before=0 resolved doctor
  [[ -x "$canonical" ]] && before=1
  current=$(type -P claude || true)
  if [[ -n "$current" && -x "$current" ]]; then
    "$current" install
  else
    curl -fsSL https://claude.ai/install.sh -o install-claude.sh
    PATH="$HOME/.local/bin:$PATH" bash install-claude.sh
  fi
  hash -r
  [[ -x "$canonical" ]] || { echo "Claude 未创建 $canonical，请检查安装输出" >&2; return 1; }
  resolved=$(readlink -f -- "$canonical") || { echo 'Claude 启动器无效' >&2; return 1; }
  [[ "$resolved" == "$HOME/.local/share/claude/versions/"* ]] || { echo 'Claude 启动器未指向官方原生版本目录' >&2; return 1; }
  timeout 15 "$canonical" --version
  doctor=$(timeout 25 "$canonical" doctor 2>&1 || true)
  if grep -Eqi 'native installation exists but.*not in your PATH|install method is .unknown.|command at .*/\.local/bin/claude missing or broken' <<< "$doctor"; then
    echo 'Claude doctor 仍报告启动器或 PATH 配置异常' >&2
    return 1
  fi
  [[ "$before" = 1 ]] || : > "$base/claude-native-install"
  local root
  for root in "$base" "$fallback"; do
    if [[ -L "$root/bin/claude" && "$(readlink "$root/bin/claude")" == "$root/claude-home/.local/bin/claude" ]]; then
      rm -f -- "$root/bin/claude"
    fi
  done
  echo 'Claude 原生安装、启动器和 doctor 检查正常'
}

valid_node_version(){ [[ "$1" =~ ^v[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]]; }

node_npm(){
  local distro=$1
  shift
  PATH="$distro/bin:$PATH" "$distro/bin/node" "$distro/lib/node_modules/npm/bin/npm-cli.js" "$@"
}

install_private_libatomic(){
  local distro=$1 stage=$2 arch=$3 deb_arch tuple package library pkgroot private
  case "$arch" in
    x64) deb_arch=amd64; tuple=x86_64-linux-gnu;;
    arm64) deb_arch=arm64; tuple=aarch64-linux-gnu;;
    *) return 1;;
  esac
  command -v apt-get >/dev/null && command -v dpkg-deb >/dev/null || {
    echo '缺少 apt-get 或 dpkg-deb，无法为当前账号补齐 libatomic.so.1' >&2
    return 1
  }
  pkgroot="$stage/libatomic-package"
  mkdir -p "$pkgroot"
  echo '检测到缺少 libatomic.so.1，正在从服务器配置的 APT 软件源下载用户级运行库'
  if ! (cd "$pkgroot" && apt-get -o Acquire::AllowInsecureRepositories=false \
    -o APT::Get::AllowUnauthenticated=false download "libatomic1:$deb_arch"); then
    echo 'APT 未能下载 libatomic1，请检查服务器的软件源和索引，或联系管理员补齐系统依赖' >&2
    return 1
  fi
  local packages=("$pkgroot"/libatomic1_*.deb)
  (( ${#packages[@]} == 1 )) && [[ -f "${packages[0]}" ]] || return 1
  package=${packages[0]}
  [[ "$(dpkg-deb -f "$package" Package)" == libatomic1 &&
     "$(dpkg-deb -f "$package" Architecture)" == "$deb_arch" ]] || {
    echo '下载的 libatomic1 软件包与服务器架构不符' >&2
    return 1
  }
  dpkg-deb -x "$package" "$pkgroot/extracted"
  library=$(readlink -f -- "$pkgroot/extracted/usr/lib/$tuple/libatomic.so.1" || true)
  if [[ ! -f "$library" ]]; then
    library=$(readlink -f -- "$pkgroot/extracted/lib/$tuple/libatomic.so.1" || true)
  fi
  [[ "$library" == "$(realpath -- "$pkgroot/extracted")/"* && -f "$library" ]] || {
    echo 'libatomic1 软件包中缺少预期的 libatomic.so.1' >&2
    return 1
  }
  private="$distro/lib/stone-bridge"
  mkdir -p "$private"
  cp -- "$library" "$private/libatomic.so.1"
  mv -- "$distro/bin/node" "$distro/bin/node.real"
  cat > "$distro/bin/node" <<'NODE'
#!/bin/sh
set -e
bin_dir=$(dirname -- "$(readlink -f -- "$0")")
export LD_LIBRARY_PATH="$bin_dir/../lib/stone-bridge${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
exec "$bin_dir/node.real" "$@"
NODE
  chmod 700 "$distro/bin/node"
}

download_node(){
  local version=$1 arch=$2 stage=$3 destination=$4 archive expected url distro=$4 result
  archive="node-$version-linux-$arch.tar.xz"
  url="https://nodejs.org/dist/$version"
  if [[ ! -d "$destination" ]]; then
    echo "下载 Node.js $version · $arch"
    curl --proto '=https' -fsSL --retry 2 "$url/SHASUMS256.txt" -o "$stage/checksums"
    expected=$(awk -v file="$archive" '$2==file {print $1}' "$stage/checksums")
    [[ "$expected" =~ ^[a-f0-9]{64}$ ]] || { echo '官方清单没有此版本的下载校验值' >&2; return 1; }
    curl --proto '=https' -fSL --retry 2 "$url/$archive" -o "$stage/$archive"
    (cd "$stage" && printf '%s  %s\n' "$expected" "$archive" | sha256sum -c -)
    tar -xJf "$stage/$archive" --no-same-owner -C "$stage"
    distro="$stage/${archive%.tar.xz}"
  fi
  if ! result=$("$distro/bin/node" --version 2>&1) && [[ "$result" == *libatomic.so.1* && "$distro" != "$destination" ]]; then
    install_private_libatomic "$distro" "$stage" "$arch" || return 1
    result=$("$distro/bin/node" --version 2>&1) || true
  fi
  if [[ "$result" != "$version" ]]; then
    printf '%s\n' "$result" >&2
    echo 'Node.js 运行失败或版本不符，请检查 VPS 系统库（如 libatomic1）' >&2
    return 1
  fi
  node_npm "$distro" --version
  if [[ "$distro" != "$destination" ]]; then mv -T -- "$distro" "$destination"; fi
}

cloud_version(){
  python3 -c 'import json,sys; p=json.load(open(sys.argv[1])); assert p["name"]=="@cloudcli-ai/cloudcli"; print(p["version"])' "$1/$cloud_package/package.json"
}

stage_cloudcli(){
  local distro=$1 stage=$2 version=$3 testroot="$2/.startup-check" testport pid attempt
  echo "使用 $distro/bin/node 安装 CloudCLI $version"
  npm_config_allow_scripts='@cloudcli-ai/cloudcli,bcrypt,better-sqlite3,node-pty' \
    node_npm "$distro" install -g --prefix "$stage" --engine-strict --no-audit --no-fund "@cloudcli-ai/cloudcli@$version"
  test -f "$stage/$cloud_server"
  echo "CloudCLI $(cloud_version "$stage") · 验证启动"
  mkdir -p "$testroot/home"
  testport=$("$distro/bin/node" -e 'const server=require("net").createServer();server.listen(0,"127.0.0.1",()=>{console.log(server.address().port);server.close()})')
  (
    cd "$testroot"
    PATH="$distro/bin:$PATH" NODE_ENV=production HOME="$testroot/home" HOST=127.0.0.1 SERVER_PORT="$testport" DATABASE_PATH="$testroot/auth.db" \
      "$distro/bin/node" "$stage/$cloud_server" >startup.log 2>&1 &
    pid=$!
    trap 'kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true' EXIT
    for attempt in {1..25}; do
      if ! kill -0 "$pid" 2>/dev/null; then break; fi
      if curl -fsS --max-time 1 "http://127.0.0.1:$testport/api/auth/status" 2>/dev/null |
        python3 -c 'import json,sys; sys.exit(not isinstance(json.load(sys.stdin).get("needsSetup"), bool))' 2>/dev/null; then
        exit 0
      fi
      sleep .5
    done
    tail -40 startup.log
    echo 'CloudCLI 启动验证失败，保留此前选中的版本' >&2
    exit 1
  )
  rm -rf -- "$testroot"
}

publish_runtime(){
  local stage=$1 node=$2 cloud=$3 selection
  if [[ -e "$active" && ! -L "$active" ]]; then echo '运行时选择路径不是链接，未修改' >&2; return 1; fi
  selection=$(mktemp -d "$runtime/selections/local.XXXXXXXX")
  if [[ -n "$node" ]]; then ln -s -- "$node" "$selection/node"; fi
  if [[ -n "$cloud" ]]; then ln -s -- "$cloud" "$selection/cloudcli"; fi
  ln -s -- "$selection" "$stage/selection"
  mv -Tf -- "$stage/selection" "$active"
}

runtime_job() (
  local action=$1 tool=$2 requested=${3:-} stage distro='' cloud='' version arch choice install_root
  mkdir -p "$runtime/nodes" "$runtime/cloudcli" "$runtime/selections"
  stage=$(mktemp -d "$runtime/.work.XXXXXXXX")
  trap 'rm -rf -- "$stage"' EXIT
  if [[ -x "$selected_node/bin/node" ]]; then distro=$(readlink -f -- "$selected_node"); fi
  if [[ -f "$selected_cloud/$cloud_server" ]]; then cloud=$(readlink -f -- "$selected_cloud"); fi
  if running && [[ "$tool" == cloudcli || -n "$cloud" ]]; then
    echo '请先在管理页面停止 CloudCLI，再切换 Node.js 或更新软件' >&2
    return 1
  fi
  if [[ "$tool" == node ]]; then
    if [[ "$action" == remove ]]; then
      if command -v cloudcli >/dev/null; then echo 'CloudCLI 仍需要 Node.js'; return 1; fi
      publish_runtime "$stage" '' ''
      return
    fi
    case $(uname -m) in x86_64) arch=x64;; aarch64) arch=arm64;; *) echo '暂不支持该 CPU'; return 1;; esac
    if [[ "$action" == select ]]; then
      valid_node_version "$requested" || { echo '请输入完整 Node.js 版本号'; return 1; }
      version=$requested
    else
      choice=26
      if [[ -n "$distro" ]]; then
        choice=$("$distro/bin/node" -p 'process.versions.node.split(".")[0]')
      fi
      version=$(curl --proto '=https' -fsSL --retry 2 https://nodejs.org/dist/index.json | python3 -c '
import json, sys
major = sys.argv[1]
versions = [entry for entry in json.load(sys.stdin) if entry["version"].startswith("v" + major + ".")]
print(next(entry["version"] for entry in versions if major != "26" or entry.get("lts")))' "$choice")
      valid_node_version "$version" || { echo '未找到可用的官方 Node.js 版本'; return 1; }
    fi
    choice="$runtime/nodes/node-$version-linux-$arch"
    if [[ "$choice" == "$distro" ]]; then echo "已使用 Node.js $version"; return; fi
    download_node "$version" "$arch" "$stage" "$choice"
    distro=$choice
    if [[ -n "$cloud" ]]; then version=$(cloud_version "$cloud"); else version=''; fi
  else
    if [[ "$action" == remove ]]; then
      publish_runtime "$stage" "$distro" ''
      return
    fi
    [[ -n "$distro" ]] || { echo '请先安装或选择专用 Node.js'; return 1; }
    version=latest
    if [[ "$action" == migrate ]]; then
      install_root=$(install_location cloudcli "$(type -P cloudcli || true)")
      [[ "$install_root" == "$base" || "$install_root" == "$fallback" ]] || { echo '未找到可迁移的旧目录 CloudCLI'; return 1; }
      version=$(cloud_version "$install_root")
    fi
  fi
  if [[ -n "$version" ]]; then
    [[ "$version" == latest || "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo 'CloudCLI 版本不受支持'; return 1; }
    stage_cloudcli "$distro" "$stage/cloudcli" "$version"
    cloud=$(mktemp -d "$runtime/cloudcli/install.XXXXXXXX")
    mv -T -- "$stage/cloudcli" "$cloud"
  fi
  publish_runtime "$stage" "$distro" "$cloud"
  manager_path
  configure_paths
  echo "运行时已启用：$("$selected_node/bin/node" --version)"
  if [[ -n "$cloud" ]]; then echo "CloudCLI $(cloud_version "$cloud")"; fi
  check_environment "$tool"
  cat /proc/sys/kernel/random/uuid > "$base/env-run"
)

install_tool(){
  local tool=$1 arch version file url
  case $(uname -m) in x86_64) arch=x64;; aarch64) arch=arm64;; *) echo '暂不支持该 CPU'; return 1;; esac
  mkdir -p bin
  case "$tool" in
    gh)
      [ "$arch" != x64 ] || arch=amd64
      version=$(curl -fsSL https://api.github.com/repos/cli/cli/releases/latest | python3 -c 'import json,sys; print(json.load(sys.stdin)["tag_name"].lstrip("v"))')
      url=https://github.com/cli/cli/releases/download/v$version
      file=gh_${version}_linux_$arch.tar.gz
      curl -fsSL "$url/$file" -o "$file"
      curl -fsSL "$url/gh_${version}_checksums.txt" | grep -F "  $file" | sha256sum -c -
      tar xf "$file" --strip-components=1 "${file%.tar.gz}/bin/gh"
      rm "$file";;
    claude) repair_claude;;
  esac
  hash -r
  "$tool" --version
  configure_paths
  check_environment "$tool"
  cat /proc/sys/kernel/random/uuid > env-run
}
remove_tool(){
  case "$1" in
    node) if command -v cloudcli >/dev/null; then echo 'CloudCLI 仍需要 Node.js'; return 1; fi

      unlink node;;
    gh) rm -f bin/gh;;
    cloudcli) stop; npm uninstall -g --prefix "$base" @cloudcli-ai/cloudcli;;
    claude)
      if [[ ${2:-} == native ]]; then
        target=$(readlink -f -- "$HOME/.local/bin/claude")
        case "$target" in "$HOME/.local/share/claude/versions/"*)
          rm -f "$HOME/.local/bin/claude"
          if [ -d "$HOME/.local/share/claude/versions" ] && [ ! -L "$HOME/.local/share/claude/versions" ]; then rm -rf -- "$HOME/.local/share/claude/versions"; fi
          rmdir "$HOME/.local/share/claude" 2>/dev/null || true
          rm -f "$base/claude-native-install";;
          *) echo '为保护已有 Claude 安装，未卸载异常启动器'; return 1;;
        esac
      fi
      if [[ ${2:-} != native ]]; then
        rm -f bin/claude
      fi;;
  esac
}
software_job(){
  local action=$1 tool=$2 requested=${3:-} path root
  path=$(type -P "$tool" || true)
  root=$(install_location "$tool" "$path")
  if [[ "$tool" == node && "$action" != remove || "$root" == runtime ||
        "$tool" == cloudcli && "$action" != remove && ( "$root" == "$base" || "$root" == "$fallback" || -z "$path" ) ]]; then
    runtime_job "$action" "$tool" "$requested"
    return
  fi
  if [[ "$action" == install ]]; then
    if [[ -n "$path" ]]; then echo "已有版本 $path，请使用更新"; return 1; fi
  else
    if [[ -z "$root" ]]; then
      echo "无法确认安装来源，请通过原安装方式处理。入口 ${path:-未找到}"
      return 1
    fi
    if [[ "$root" != native ]]; then base=$root; cd -- "$base"; fi
  fi
  echo "操作目标 ${path:-$base}"
  if [[ "$action" == remove ]]; then
    remove_tool "$tool" "$root"
    hash -r
    path=$(type -P "$tool" || true)
    if [[ -n "$path" ]]; then echo "已移除目标入口，另有版本 $path"; fi
  else
    install_tool "$tool"
  fi
}
bridge_session(){
  local action result output
  output=$(mktemp)
  trap 'rm -f -- "$output"' EXIT
  echo SB_SESSION_V1
  while IFS= read -r action; do
    case "$action" in
      probe|probe-sftp|probe-transport|status|task-status|hardware-status|env-check|env-repair|claude-repair|start|stop|restart|job\ *|rename-alias\ *) ;;
      *) printf 'SB_RESULT 126 \n'; continue;;
    esac
    if [[ ${#action} -gt 160 ]]; then printf 'SB_RESULT 126 \n'; continue; fi
    result=0
    SSH_ORIGINAL_COMMAND="$action" /bin/bash "$dir/manager" "$id" "$port" </dev/null >"$output" 2>&1 || result=$?
    printf 'SB_RESULT %s ' "$result"
    tail -c 262144 "$output" | base64 -w0
    printf '\n'
  done
  rm -f -- "$output"
  trap - EXIT
}
hardware_status() (
  export LC_ALL=C
  cpu_sample() {
    awk '$1 == "cpu" {
      total = 0; for (i = 2; i <= 9; i++) total += $i
      printf "%.0f %.0f\n", total, $5 + $6
      exit
    }' /proc/stat
  }
  printf 'HARDWARE_STATUS_V1\n'
  printf 'HOST\t%s\t%s\n' "$(uname -n)" "$(uname -sr)"
  model=$(lscpu 2>/dev/null | awk '/^Model name:/ && !found++ { sub(/^[^:]*:[[:space:]]*/, ""); print }' || true)
  printf 'CPU\t%s\t%s\t%s\n' "$model" "$(uname -m)" "$(getconf _NPROCESSORS_ONLN 2>/dev/null || true)"
  awk '/^MemTotal:/ { total=$2 } /^MemAvailable:/ { available=$2 }
    END { if (total>0 && available!="" && available<=total) printf "MEMORY\t%s\t%s\n", total, available }' /proc/meminfo
  if read -r total_before idle_before < <(cpu_sample); then
    sleep 1
    if read -r total_after idle_after < <(cpu_sample); then
      awk -v total="$((total_after-total_before))" -v idle="$((idle_after-idle_before))" \
        'BEGIN { if (total>0 && idle>=0 && idle<=total) printf "CPU_USAGE\t%.1f\n", 100*(total-idle)/total }'
    fi
  fi
  disks=$(timeout 5s df -lkPT 2>/dev/null || true)
  printf '%s\n' "$disks" | awk 'NR > 1 && $3 ~ /^[0-9]+$/ && $3 > 0 && $4 ~ /^[0-9]+$/ && $5 ~ /^[0-9]+$/ {
    mount=$0
    for (i = 0; i < 6; i++) sub(/^[[:space:]]*[^[:space:]]+[[:space:]]+/, "", mount)
    if (mount != "/" && ($2 == "squashfs" || $2 == "iso9660" || ($1 !~ /^\/dev\// && $2 != "zfs"))) next
    gsub(/[[:cntrl:]]/, " ", mount)
    printf "DISK\t%s\t%s\t%s\t%s\t%s\n", $3, $4, $5, $1, mount
  }'
)
lock_runtime(){
  mkdir -p "$runtime"
  exec 8>"$runtime/lock"
  flock -n 8 || { echo '当前账号正在处理 Node.js 或 CloudCLI，请稍后重试' >&2; return 1; }
}
save_alias() (
  local name=$1 dest temp
  [[ "$name" =~ ^[a-z0-9_][a-z0-9_-]{0,31}$ ]] || { echo '无效自定义名称' >&2; exit 2; }
  [[ "$name" != "$id" ]] || { echo '该名称是原配对名称' >&2; exit 2; }
  dest="$HOME/.ssh/stone-bridge/$name"
  mkdir -p -- "$HOME/.ssh/stone-bridge" "$dir/custom-aliases"
  temp=$(mktemp "$dir/.alias.XXXXXX")
  trap 'rm -f -- "$temp"' EXIT
  grep -Fxq "Host $id" "$dir/config"
  { printf '# stone-bridge custom %s %s\n' "$brand" "$id"; sed "s/^Host $id$/Host $name/" "$dir/config"; } > "$temp"
  if mkdir -- "$dest" 2>/dev/null; then
    if ! mv -- "$temp" "$dest/config"; then rmdir -- "$dest" || true; exit 1; fi
  elif [[ -L "$dest" || -L "$dest/config" ]] || ! cmp -s -- "$temp" "$dest/config"; then
    echo '该名称已在服务器使用，未覆盖现有配置' >&2
    exit 1
  fi
  : > "$dir/custom-aliases/$name"
  printf 'ALIAS_SAVED %s\n' "$name"
)
case "${SSH_ORIGINAL_COMMAND:-}" in
  session-capability) echo SB_SESSION_V1;;
  bridge-session) bridge_session;;
  rename-alias\ *) save_alias "${SSH_ORIGINAL_COMMAND#rename-alias }";;
  probe-method) echo PROBE_TRANSPORT_V1;;
  probe|probe-sftp|probe-transport) probe;;
  status) status;;
  task-status) task_status;;
  hardware-status) hardware_status;;
  env-check) check_environment;;
  env-repair)
    exec 9>lock
    flock -n 9 || { echo '请等待软件任务完成' >&2; exit 1; }
    configure_paths;;
  claude-repair)
    exec 9>lock
    flock -n 9 || { echo '请等待软件任务完成' >&2; exit 1; }
    repair_claude
    configure_paths
    check_environment claude;;
  start) lock_runtime; start;;
  stop) lock_runtime; stop;;
  restart) lock_runtime; stop; start;;
  revoke)
    sed -i "/ $brand-$id$/d" "$HOME/.ssh/authorized_keys"
    for alias_record in "$dir/custom-aliases/"*; do
      [[ -f "$alias_record" ]] || continue
      name=${alias_record##*/}
      [[ "$name" =~ ^[a-z0-9_][a-z0-9_-]{0,31}$ ]] || continue
      dest="$HOME/.ssh/stone-bridge/$name"
      if [[ ! -L "$dest" && ! -L "$dest/config" ]] && grep -Fxq "# stone-bridge custom $brand $id" "$dest/config" 2>/dev/null; then
        rm -f -- "$dest/config"
        rmdir -- "$dest" || true
      fi
      rm -f -- "$alias_record"
    done
    if [[ -d "$dir/custom-aliases" ]]; then rmdir -- "$dir/custom-aliases"; fi
    if [ -f "$dir/shortcut" ]; then
      name=$(cat "$dir/shortcut")
      if [[ "$name" =~ ^[a-z0-9-]+$ ]]; then
        dest="$HOME/.ssh/stone-bridge/$name"
        if [ ! -L "$dest" ] && grep -Fxq "# stone-bridge $id" "$dest/config"; then
          rm -f "$dest/config"
          rmdir "$dest" || true
        fi
      fi
      rm -f "$dir/shortcut"
    fi
    rm -f "$dir/device" "$dir/device.pub" "$dir/known_hosts" "$dir/config" "$dir/manager"
    rmdir "$dir" || true;;
  job\ *)
    read -ra args <<< "$SSH_ORIGINAL_COMMAND"
    requested=''
    case "${args[1]:-}" in
      install|update|remove)
        (( ${#args[@]} >= 3 )) || exit 2
        for t in "${args[@]:2}"; do [[ $t =~ ^(gh|node|claude|cloudcli)$ ]] || exit 2; done
        tools=("${args[@]:2}");;
      select)
        [[ ${#args[@]} == 4 && ${args[2]} == node ]] && valid_node_version "${args[3]}" || exit 2
        tools=(node); requested=${args[3]};;
      migrate)
        [[ ${#args[@]} == 3 && ${args[2]} == cloudcli ]] || exit 2
        tools=(cloudcli);;
      *) exit 2;;
    esac
    exec 9>lock
    flock -n 9 || { echo '已有任务执行中' >&2; exit 1; }
    for t in "${tools[@]}"; do
      if [[ "$t" == node || "$t" == cloudcli ]]; then lock_runtime; break; fi
    done
    mkdir -p software-logs
    job_log=$(mktemp "software-logs/$(date -u +%Y%m%dT%H%M%SZ)-XXXXXX.log")
    ln -f -- "$job_log" task.log
    printf '提交时间 %s\n日志 %s/%s\n' "$(date -Is)" "$base" "$job_log" >> "$job_log"
    trap '' HUP
    (
      for t in "${tools[@]}"; do
        echo "ACTION ${args[1]}"
        echo "BEGIN $t"
        if [[ -n "$requested" ]]; then echo "指定版本 $requested"; fi
        set +e
        ( set -e; software_job "${args[1]}" "$t" "$requested" )
        result=$?
        set -e
        manager_path
        if [ "$result" = 0 ]; then echo "OK $t"; else echo "FAILED $t"; echo "退出状态 $result"; fi
        printf '完成时间 %s\n' "$(date -Is)"
      done
    ) </dev/null >>"$job_log" 2>&1 &
    ;;
  *) exit 126;;
esac
