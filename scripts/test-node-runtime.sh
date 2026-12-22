#!/bin/bash
set -euo pipefail
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
sed -n '/^valid_node_version(){/,/^install_tool(){/p' src-tauri/src/manager.sh | sed '$d' > "$work/functions"
source "$work/functions"
export HOME="$work/home"
base="$HOME/.local/share/stone-bridge"
fallback="$HOME/.local/share/office-bridge"
runtime="$base/runtime"
codex_entry_disabled="$runtime/codex-entry-disabled"
active="$runtime/active"
selected_node="$active/node"
selected_cloud="$active/cloudcli"
cloud_package=lib/node_modules/@cloudcli-ai/cloudcli
cloud_server=$cloud_package/dist-server/server/index.js
mkdir -p "$base" "$work/releases"
manager_path(){ :; }
configure_paths(){ :; }
install_codex_entry(){ :; }
remove_codex_entry(){ :; }
check_environment(){ :; }
cat(){ if [[ "$*" == /proc/sys/kernel/random/uuid ]]; then echo fixture; else command cat "$@"; fi; }
running(){ return 1; }
uname(){ echo x86_64; }
sleep(){ /usr/bin/sleep .01; }
if [[ -n ${SB_TEST_PYTHON:-} ]]; then python3(){ "$SB_TEST_PYTHON" "$@"; }; fi
health=true
latest=1.37.13
apt_available=true

apt-get(){
  [[ "$*" == *'APT::Get::AllowUnauthenticated=false download libatomic1:amd64' ]]
  [[ "$apt_available" == true ]] || return 1
  touch libatomic1_fixture_amd64.deb
  echo requested >> "$work/apt-calls"
}

dpkg-deb(){
  case "$1" in
    -f) case "$3" in Package) echo libatomic1;; Architecture) echo amd64;; esac;;
    -x)
      mkdir -p "$3/usr/lib/x86_64-linux-gnu"
      touch "$3/usr/lib/x86_64-linux-gnu/libatomic.so.1";;
  esac
}

curl(){
  local output='' url=''
  while (( $# )); do
    case "$1" in
      -o) output=$2; shift 2;;
      http*) url=$1; shift;;
      *) shift;;
    esac
  done
  case "$url" in
    */dist/index.json)
      printf '%s\n' '[{"version":"v27.0.0","lts":false},{"version":"v26.16.0","lts":false},{"version":"v26.15.1","lts":"Lithium"}]';;
    */api/auth/status) [[ "$health" == true ]] && echo '{"needsSetup":true}';;
    *) cp -- "$work/releases/${url##*/}" "$output";;
  esac
}
make_node(){
  local version=$1 name="node-$1-linux-x64" root="$work/node-$1-linux-x64"
  mkdir -p "$root/bin" "$root/lib/node_modules/npm/bin"
  printf '%s\n' "$version" > "$root/version"
  cat > "$root/bin/node" <<'NODE'
#!/bin/bash
set -euo pipefail
home=$(cd "$(dirname "$0")/.." && pwd -P)
library_path=${LD_LIBRARY_PATH:-}
if [[ -f "$home/needs-libatomic" && ! -f "${library_path%%:*}/libatomic.so.1" ]]; then
  echo 'error while loading shared libraries: libatomic.so.1: cannot open shared object file' >&2
  exit 127
fi
case "$1" in
  --version) cat "$home/version";;
  -p) cut -d. -f1 "$home/version" | tr -d v;;
  -e) echo 33333;;
  */npm-cli.js)
    shift
    if [[ "$1" == --version ]]; then echo 11.0.0; exit; fi
    target=$4
    version=${@: -1}
    version=${version##*@}
    if [[ "$version" == latest ]]; then version=$TEST_LATEST; fi
    package="$target/lib/node_modules/@cloudcli-ai/cloudcli"
    mkdir -p "$package/dist-server/server"
    printf '{"name":"@cloudcli-ai/cloudcli","version":"%s"}\n' "$version" > "$package/package.json"
    touch "$package/dist-server/server/index.js";;
  */index.js) exec /usr/bin/sleep 10;;
  *) exit 1;;
esac
NODE
  if [[ ${2:-} == missing-libatomic ]]; then touch "$root/needs-libatomic"; fi
  chmod +x "$root/bin/node"
  (cd "$work" && tar -cJf "releases/$name.tar.xz" "$name")
}

make_node v26.15.1
make_node v24.1.2
make_node v22.7.3
make_node v26.15.2 missing-libatomic
(cd "$work/releases" && sha256sum -- *.tar.xz | sed 's/ \*/  /' > SHASUMS256.txt)
export TEST_LATEST=$latest
runtime_job install node
[[ $("$selected_node/bin/node" --version) == v26.15.1 ]]
[[ ! -e "$work/apt-calls" ]]
runtime_job install cloudcli
[[ $(cloud_version "$selected_cloud") == 1.37.13 ]]
export TEST_LATEST=1.38.0
runtime_job update cloudcli
[[ $(cloud_version "$selected_cloud") == 1.38.0 ]]
[[ $("$selected_node/bin/node" --version) == v26.15.1 ]]
runtime_job select node v24.1.2
[[ $("$selected_node/bin/node" --version) == v24.1.2 ]]
[[ $(cloud_version "$selected_cloud") == 1.38.0 ]]
health=false
set +e
( set -e; runtime_job select node v22.7.3 )
result=$?
set -e
[[ "$result" != 0 ]]
[[ $("$selected_node/bin/node" --version) == v24.1.2 ]]
[[ $(cloud_version "$selected_cloud") == 1.38.0 ]]
runtime_job remove cloudcli
[[ ! -e "$selected_cloud" && -x "$selected_node/bin/node" ]]
health=true
mkdir -p "$fallback/$cloud_package" "$HOME/.cloudcli" "$HOME/project"
printf '{"name":"@cloudcli-ai/cloudcli","version":"1.37.13"}\n' > "$fallback/$cloud_package/package.json"
printf 'original login\n' > "$HOME/.cloudcli/auth.db"
printf 'original project\n' > "$HOME/project/readme"
install_location(){ echo "$fallback"; }
runtime_job migrate cloudcli
[[ $(cloud_version "$selected_cloud") == 1.37.13 ]]
[[ $(cloud_version "$fallback") == 1.37.13 ]]
[[ $(cat "$HOME/.cloudcli/auth.db") == 'original login' ]]
[[ $(cat "$HOME/project/readme") == 'original project' ]]
apt_available=false
set +e
( set -e; runtime_job select node v26.15.2 )
result=$?
set -e
[[ "$result" != 0 && $("$selected_node/bin/node" --version) == v24.1.2 ]]
apt_available=true
runtime_job select node v26.15.2
[[ $("$selected_node/bin/node" --version) == v26.15.2 ]]
[[ $(cloud_version "$selected_cloud") == 1.37.13 ]]
[[ -f "$selected_node/lib/stone-bridge/libatomic.so.1" ]]
[[ $(wc -l < "$work/apt-calls") == 1 ]]
echo 'PASS default LTS, pinned versions, independent updates, rollback, legacy migration and private libatomic'
