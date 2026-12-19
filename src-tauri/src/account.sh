set -eu
# Only the account and public pairing identifiers are supplied as arguments.
user=$1
brand=$2
key_id=$3
expected=$4
deny(){ printf '\nSB_DENIED\n'; exit 1; }
case "$user" in root|''|-*|*[!a-z0-9_-]*) deny;; esac
case "$brand" in stone-bridge|office-bridge) ;; *) deny;; esac
case "$key_id" in ''|-*|*[!a-z0-9_-]*) deny;; esac
entry=$(getent -s files passwd "$user") || deny
IFS=: read -r name _ uid gid _ home shell <<< "$entry"
[ "$name" = "$user" ] && [ "$uid" -ge 1000 ] && [ "$uid" -lt 60000 ] && [ "$(id -u "$user")" = "$uid" ] || deny
groups=$(id -nG "$user") || deny
case " $groups " in *' sudo '*|*' root '*|*' admin '*) deny;; esac
case "$shell" in */false|*/nologin) deny;; esac
# Read the public marker without giving root access to a user-supplied symlink.
actual=$(runuser -u "$user" -- cut -d' ' -f1,2 "$home/.ssh/$brand/$key_id/device.pub" </dev/null) || deny
[ "$actual" = "$expected" ] || deny
[ -x /usr/sbin/chpasswd ] || deny
printf '\nSB_READY\n'
set +x
# Require a complete input line before updating the account.
IFS= read -r secret || exit 1
[ -n "$secret" ] || exit 1
builtin printf '%s:%s\n' "$user" "$secret" | /usr/sbin/chpasswd
unset secret
printf '\nSB_CHANGED\n'
