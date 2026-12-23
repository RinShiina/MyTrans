"""Measure default route changes without recording network names or addresses."""
import re
import subprocess
import sys
import time
from pathlib import Path


def read(*args):
    return subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                          text=True).stdout.strip()


def path():
    route = read("route", "-n", "get", "default")
    device = re.search(r"interface: (\w+)", route)
    gateway = re.search(r"gateway: (\S+)", route)
    if not (device and gateway):
        return None
    return device[1], gateway[1], read("ipconfig", "getifaddr", device[1])


def main():
    if sys.argv[1:] != ["--join"]:
        sys.exit("Pass --join to allow a temporary Wi-Fi change.")
    original = path()
    if not original or not original[2]:
        sys.exit("No default IPv4 path for comparison.")
    start = time.monotonic()
    job = subprocess.Popen([str(Path(__file__).resolve().with_name("run.sh")), "--join"])
    left = back = None
    while time.monotonic() - start < 105:
        current = path()
        now = time.monotonic()
        if current != original:
            if left is None:
                left = now
            back = None
        elif left and not back:
            back = now
        if job.poll() is not None and (not left or (back and now - back > 1)):
            break
        time.sleep(0.25)
    if left and back:
        print(f"Original interface, gateway, IPv4 restored after {back-left:.2f}s")
    elif not left:
        print("No change in default IPv4 path observed")
    if path() != original:
        sys.exit("Check your network. Original IPv4 path not observed.")
    sys.exit(job.poll() if job.poll() is not None else 1)


if __name__ == "__main__":
    main()
