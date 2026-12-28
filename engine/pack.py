"""Puts what Runbay installs inside WSL into `src/payload.blood`.

    python engine/pack.py [distro]     # with `distro`, relay.c is compiled in it first

That distro must be Alpine with `gcc`, `musl-dev` and `linux-headers`.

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
BUILD_RELAY = (
    "cat > /tmp/r.c && gcc -static -Os -s -Wall -Wextra -Wl,--gc-sections -ffunction-sections "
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


def compile_relay(distro: str) -> None:
    built = subprocess.run(
        ["wsl", "-d", distro, "--exec", "sh", "-c", BUILD_RELAY],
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
    if len(sys.argv) > 1:
        compile_relay(sys.argv[1])
    setup = (HERE / "setup.sh").read_text(encoding="utf-8").replace("#FILES#\n", files_script())
    version = hashlib.sha256(setup.encode()).hexdigest()[:12]
    setup = setup.replace("#VERSION#", version)
    assert '"' + RAW_STRING_HASHES not in setup and "\r" not in setup
    payload = f'''/// What is installed inside WSL. Written by `engine/pack.py`: do not edit it by hand.
namespace runbay.payload

pub const VERSION: str = "{version}"

pub const SETUP: str = r{RAW_STRING_HASHES}"{setup}"{RAW_STRING_HASHES}
'''
    PAYLOAD.write_text(payload, encoding="utf-8", newline="\n")
    print("version", version, "-", len(payload), "bytes, relay", RELAY.stat().st_size)


if __name__ == "__main__":
    main()
