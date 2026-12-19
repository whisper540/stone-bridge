#!/bin/bash
set -euo pipefail
umask 077
brand=stone-bridge
base="$HOME/.local/share/$brand"
[[ -d "$base" ]] || { echo '没有找到当前账号的 stone-bridge 目录'; exit 1; }
exec 9>"$base/lock"
flock -n 9 || { echo '软件任务忙，请稍后重试'; exit 1; }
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
for folder in [f".local/share/{other}/bin",f".local/share/{other}/node/bin",f".local/share/{brand}/bin",f".local/share/{brand}/node/bin",".local/bin"]:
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


found=0
for folder in "$HOME/.local/share/office-bridge/node/bin" "$HOME/.local/share/office-bridge/bin"; do
  for cmd in node npm claude cloudcli gh; do
    if [[ -x "$folder/$cmd" ]]; then
      echo "发现旧入口 $folder/$cmd"
      found=1
    fi
  done
done
if ((found)); then
  configure_paths
else
  echo '未发现旧目录可执行入口，未更改配置。'
fi
cd "$HOME"
env -i HOME="$HOME" USER="$(id -un)" TERM=dumb PATH=/usr/local/bin:/usr/bin:/bin /bin/bash --noprofile -ic '
  for cmd in node npm claude cloudcli; do
    echo "$cmd"
    type -aP "$cmd" || { echo "未找到"; continue; }
    timeout 12 "$cmd" --version </dev/null || echo "版本查询失败"
  done
' </dev/null
