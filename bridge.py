"""Two independent reverse SSH links from a Windows or macOS workstation."""
import argparse
import base64
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import time
import uuid


HERE = Path(__file__).resolve().parent
DATA = Path.home() / ".stone-bridge"
CONFIG = DATA / "config.json"
USER = re.compile(r"[a-z_][a-z0-9_-]{0,31}")
HOST = re.compile(r"[A-Za-z0-9][A-Za-z0-9.:-]{0,252}")
RETRY_SECONDS = 10


def public_key(text):
    fields = text.strip().split()
    if len(fields) < 2 or fields[0] != "ssh-ed25519":
        raise ValueError("Expected an Ed25519 SSH public key")
    blob = base64.b64decode(fields[1], validate=True)
    if len(blob) != 51 or blob[:19] != b"\0\0\0\x0bssh-ed25519\0\0\0\x20":
        raise ValueError("Invalid SSH public key")
    return " ".join(fields[:2])


def load():
    data = json.loads(CONFIG.read_text(encoding="utf-8-sig"))
    if not re.fullmatch(r"[0-9a-f]{10}", data["id"]):
        raise ValueError("Invalid installation ID")
    for name in ("c", "d"):
        item = data[name]
        if not HOST.fullmatch(item["host"]):
            raise ValueError(f"{name}: expected DNS name or IP address")
        for field in ("admin_user", "user"):
            if not USER.fullmatch(item[field]):
                raise ValueError(f"{name}: invalid {field}")
        if item["admin_user"] == item["user"]:
            raise ValueError(f"{name}: administrator and ordinary user must differ")
        for field in ("ssh_port", "reverse_port"):
            port = item[field]
            if type(port) is not int or not 1 <= port <= 65535:
                raise ValueError(f"{name}: invalid {field}")
        if item["reverse_port"] < 1024:
            raise ValueError(f"{name}: use an unprivileged reverse port")
    return data


def local_paths(name):
    return DATA / f"{name}-tunnel", DATA / f"{name}-remote.json"


def ssh(item, *, admin=False, key=None, interactive=False):
    args = ["ssh", "-T", "-o", "ConnectTimeout=8", "-o", "ClearAllForwardings=yes"]
    args += ["-o", f"StrictHostKeyChecking={'ask' if interactive else 'yes'}"]
    if not interactive:
        args += ["-o", "BatchMode=yes"]
    if key:
        args += ["-i", str(key), "-o", "IdentitiesOnly=yes"]
    user = item["admin_user"] if admin else item["user"]
    return args + ["-p", str(item["ssh_port"]), "-l", user, item["host"]]


def prepared(item, name):
    key, record = local_paths(name)
    info = json.loads(record.read_text(encoding="utf-8"))
    if info["endpoint"] != target_id(item) or not key.is_file():
        raise ValueError(f"{name}: connection settings changed; run prepare again")
    return key, info


def target_id(item):
    return [item[field] for field in ("host", "ssh_port", "user", "reverse_port")]


def allow_local_user_key(key, alias):
    path = Path.home() / ".ssh" / "authorized_keys"
    path.parent.mkdir(mode=0o700, exist_ok=True)
    line = f"restrict,pty {key} {alias}\n"
    existing = path.read_text(encoding="utf-8") if path.exists() else ""
    if line.strip() not in existing.splitlines():
        with path.open("a", encoding="utf-8", newline="\n") as stream:
            if existing and not existing.endswith("\n"):
                stream.write("\n")
            stream.write(line)
    if os.name != "nt":
        path.chmod(0o600)


def prepare(name, item, installation):
    if os.name == "nt":
        groups = subprocess.check_output(["whoami", "/groups", "/fo", "csv"])
        if b"S-1-5-32-544" in groups:
            raise ValueError("Run as the ordinary Windows account the AI will use, not an administrator.")
        host_key = Path(os.environ["ProgramData"]) / "ssh" / "ssh_host_ed25519_key.pub"
    else:
        host_key = Path("/etc/ssh/ssh_host_ed25519_key.pub")
    host_public = public_key(host_key.read_text(encoding="ascii"))
    if input(f"{name}: authorize setup of {item['user']} on {item['host']}? [y/N] ").lower() != "y":
        return

    key, record = local_paths(name)
    alias = f"office-{installation}-{name}"
    if not key.exists():
        subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", alias, "-f", str(key)], check=True)
    tunnel_public = public_key(key.with_suffix(".pub").read_text(encoding="ascii"))
    arguments = shlex.join([item["user"], str(item["reverse_port"]), alias, tunnel_public, host_public])
    promote = "" if item["admin_user"] == "root" else "sudo -n "
    remote_command = f'set -- $SSH_CONNECTION; {promote}/bin/sh -s -- {arguments} "$1" "$3" "$4"'
    identity = item.get("admin_identity") or None
    if identity:
        identity = Path(identity).expanduser()
    result = subprocess.run(
        ssh(item, admin=True, key=identity, interactive=True) + [remote_command],
        input=(HERE / "provision.sh").read_text(encoding="utf-8").encode(),
        stdout=subprocess.PIPE, check=True,
    )
    output = result.stdout.decode("utf-8").splitlines()
    cloud_public = next((line.split(" ", 1)[1] for line in output if line.startswith("BRIDGE_PUBLIC ")), "")
    cloud_config = next((line.split(" ", 1)[1] for line in output if line.startswith("BRIDGE_CONFIG ")), "")
    if not cloud_config.startswith("/") or Path(cloud_config).name != "config":
        raise ValueError("Missing VPS SSH configuration path")
    allow_local_user_key(public_key(cloud_public), alias)
    record.write_text(json.dumps({"endpoint": target_id(item), "alias": alias, "config": cloud_config}), encoding="utf-8")
    print(f"{name}: setup saved. Run the bridge to validate login.")


def launch(item, key):
    args = ssh(item, key=key)
    # ClearAllForwardings would also clear the explicit -R below.
    args.remove("ClearAllForwardings=yes")
    index = args.index("-o", args.index("ConnectTimeout=8") + 1)
    del args[index]
    return subprocess.Popen(args[:-1] + [
        "-N", "-o", "ExitOnForwardFailure=yes", "-o", "ServerAliveInterval=25",
        "-o", "ServerAliveCountMax=2", "-R", f"127.0.0.1:{item['reverse_port']}:127.0.0.1:22",
        args[-1],
    ], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL)


def verify(item, key):
    result = subprocess.run(
        ssh(item, key=key) + ["stone-bridge-check"], timeout=15,
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, text=True,
    )
    return result.stdout.strip() if result.returncode == 0 else ""


def run(data, names):
    retry = {}
    active = {}
    prepared_links = {name: prepared(data[name], name) for name in names}
    try:
        while True:
            for name in names:
                if name in active and active[name].poll() is None:
                    continue
                if retry.get(name, 0) > time.monotonic():
                    continue
                item = data[name]
                key, info = prepared_links[name]
                print(f"{name}: connecting to {item['host']}...", flush=True)
                process = active[name] = launch(item, key)
                try:
                    time.sleep(1)
                    identity = verify(item, key) if process.poll() is None else ""
                except subprocess.TimeoutExpired:
                    identity = ""
                if identity:
                    command = shlex.join(["ssh", "-F", info["config"], "-l", data["local_user"], info["alias"]])
                    print(f"{name}: verified as {identity}\n  On {name}, as {item['user']}: {command}", flush=True)
                else:
                    if process.poll() is None:
                        process.terminate()
                        process.wait(timeout=5)
                    retry[name] = time.monotonic() + RETRY_SECONDS
                    print(f"{name}: login verification failed; retrying in {RETRY_SECONDS}s.", flush=True)
            time.sleep(1)
    finally:
        for process in active.values():
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["init", "prepare", "run"])
    parser.add_argument("target", nargs="?", choices=["c", "d", "all"], default="all")
    args = parser.parse_args()
    DATA.mkdir(mode=0o700, exist_ok=True)
    if args.action == "init":
        if not CONFIG.exists():
            data = json.loads((HERE / "config.example.json").read_text(encoding="utf-8"))
            data["id"] = uuid.uuid4().hex[:10]
            with CONFIG.open("x", encoding="utf-8") as stream:
                json.dump(data, stream, indent=2)
        print(CONFIG)
        return
    data = load()
    targets = ["c", "d"] if args.target == "all" else [args.target]
    if args.action == "prepare":
        for name in targets:
            prepare(name, data[name], data["id"])
    else:
        run(data, targets)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        sys.exit(f"stone-bridge: {error}")
