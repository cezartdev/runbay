"""Puts what Runbay installs inside WSL into `src/payload.blood`.

    python engine/pack.py              # after changing anything but relay.c
    python engine/pack.py --relay      # compiles relay.c first, in an Alpine container: it needs Docker

The same source gives the same bytes, so anyone can check that `relay.bin` comes from `relay.c`.

Blood does not embed files, so the installer goes as text and the compiled relay as base64. The version is
a hash of the contents: a distro with another one is brought up to date. The relay is written aside and
moved into place because the previous one may be in use.
"""
import base64
import hashlib
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).parent
RELAY = HERE / "relay.bin"
PAYLOAD = HERE.parent / "src" / "payload.blood"
ALPINE = "alpine:3.25.1@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e"
BUILD_RELAY = (
    "apk add -q --no-progress gcc musl-dev linux-headers 1>&2 && cat > /tmp/r.c && gcc -static -Os -s -Wall -Wextra -Wl,--gc-sections -ffunction-sections "
    "-o /tmp/r /tmp/r.c 1>&2 && cat /tmp/r"
)
DESTINATIONS = {
    "init.sh": "/sbin/runbay-init",
    "stop.sh": "/sbin/runbay-stop",
    "idle.sh": "/sbin/runbay-idle",
    "import.sh": "/sbin/runbay-import",
    "daemon.json": "/etc/docker/daemon.json",
    "wsl.conf": "/etc/wsl.conf",
}
RAW_STRING_HASHES = "#" * 3


def compile_relay() -> None:
    built = subprocess.run(
        ["docker", "run", "--rm", "-i", "--platform", "linux/amd64", ALPINE, "sh", "-c", BUILD_RELAY],
        input=(HERE / "relay.c").read_bytes(), stdout=subprocess.PIPE, check=True)
    RELAY.write_bytes(built.stdout)


def files_script() -> str:
    script = ""
    for name, destination in DESTINATIONS.items():
        text = (HERE / name).read_text(encoding="utf-8")
        script += f"cat > {destination} <<'RUNBAY_EOF'\n{text}RUNBAY_EOF\n"
    relay = base64.encodebytes(RELAY.read_bytes()).decode()
    script += f"base64 -d > /sbin/runbay-relay.new <<'RUNBAY_EOF'\n{relay}RUNBAY_EOF\n"
    return script + "mv -f /sbin/runbay-relay.new /sbin/runbay-relay\n"


def main() -> None:
    if "--relay" in sys.argv[1:]:
        compile_relay()
    setup = (HERE / "setup.sh").read_text(encoding="utf-8").replace("#FILES#\n", files_script())
    version = hashlib.sha256(setup.encode()).hexdigest()[:12]
    setup = setup.replace("#VERSION#", version)
    compare = (HERE / "compare.sh").read_text(encoding="utf-8")
    volumes = (HERE / "volumes.sh").read_text(encoding="utf-8")
    upgrade = (HERE / "upgrade.sh").read_text(encoding="utf-8")
    for text in (setup, compare, volumes, upgrade):
        assert '"' + RAW_STRING_HASHES not in text and "\r" not in text
    payload = f'''/// What is installed inside WSL. Written by `engine/pack.py`: do not edit it by hand.
namespace runbay.payload

pub const VERSION: str = "{version}"

pub const SETUP: str = r{RAW_STRING_HASHES}"{setup}"{RAW_STRING_HASHES}

pub const COMPARE: str = r{RAW_STRING_HASHES}"{compare}"{RAW_STRING_HASHES}

pub const VOLUMES: str = r{RAW_STRING_HASHES}"{volumes}"{RAW_STRING_HASHES}

pub const UPGRADE: str = r{RAW_STRING_HASHES}"{upgrade}"{RAW_STRING_HASHES}
'''
    PAYLOAD.write_text(payload, encoding="utf-8", newline="\n")
    print("version", version, "-", len(payload), "bytes, relay", RELAY.stat().st_size)


if __name__ == "__main__":
    main()
