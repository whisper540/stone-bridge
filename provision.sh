#!/bin/sh
# Runs on an Ubuntu VPS, from stdin, using the configured administrator.
set -eu

user=$1
port=$2
alias=$3
tunnel_public=$4
host_public=$5
client_address=$6
server_address=$7
server_port=$8

if ! /usr/sbin/sshd -T -C "user=$user,host=$client_address,addr=$client_address,laddr=$server_address,lport=$server_port" |
    awk '$1=="gatewayports" {local_only=($2=="no" || $2=="clientspecified")}
         $1=="allowtcpforwarding" {forward=($2=="yes" || $2=="all" || $2=="remote")}
         $1=="disableforwarding" {enabled=($2=="no")}
         END {exit !(local_only && forward && enabled)}'; then
    echo "OpenSSH must allow remote forwarding with loopback binding." >&2
    exit 1
fi

if ! id "$user" >/dev/null 2>&1; then
    adduser --disabled-password --gecos '' "$user" >&2
fi
if [ "$(id -u "$user")" -lt 1000 ] || sudo -n -l -U "$user" >/dev/null 2>&1; then
    echo "Use a regular account without sudo: $user" >&2
    exit 1
fi

home=$(getent passwd "$user" | cut -d: -f6)
runuser -u "$user" -- /bin/sh -s -- "$home" "$port" "$alias" "$tunnel_public" "$host_public" <<'USER_SCRIPT'
set -eu
umask 077
home=$1
port=$2
alias=$3
dir="$home/.ssh/stone-bridge/$alias"
mkdir -p "$dir"
chmod 700 "$home/.ssh" "$dir"

if [ ! -f "$dir/device" ]; then
    ssh-keygen -q -t ed25519 -N '' -C "stone-bridge-$alias" -f "$dir/device"
fi
printf '%s %s\n' "$alias" "$5" > "$dir/known_hosts"
cat > "$dir/config" <<EOF
Host $alias
    HostName 127.0.0.1
    Port $port
    HostKeyAlias $alias
    UserKnownHostsFile "$dir/known_hosts"
    StrictHostKeyChecking yes
    IdentityFile "$dir/device"
    IdentitiesOnly yes
    BatchMode yes
EOF
# This key can request the designated reverse port. Its only session command
# is the fixed login probe, so it cannot provide a shell on the VPS.
cat > "$dir/probe" <<EOF
#!/bin/sh
[ "\${SSH_ORIGINAL_COMMAND:-}" = "stone-bridge-check" ] || exit 126
ss -H -ltn "sport = :$port" | awk 'NF {if (\$4 != "127.0.0.1:$port") bad=1; else found=1} END {exit (bad || !found)}' || exit 125
exec ssh -T -o ConnectTimeout=5 -F "$dir/config" "$alias" whoami
EOF
chmod 700 "$dir/probe"

auth="$home/.ssh/authorized_keys"
touch "$auth"
chmod 600 "$auth"
line="restrict,port-forwarding,permitlisten=\"127.0.0.1:$port\",command=\"$dir/probe\" $4 stone-bridge-$alias-tunnel"
if ! grep -Fqx -- "$line" "$auth"; then
    printf '\n%s\n' "$line" >> "$auth"
fi
printf 'BRIDGE_PUBLIC %s\nBRIDGE_CONFIG %s\n' "$(cat "$dir/device.pub")" "$dir/config"
USER_SCRIPT
