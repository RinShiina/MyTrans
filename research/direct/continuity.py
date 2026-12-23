"""Compare Direct and an existing peer link with a single external HTTPS connection.

Opt-in only. Pass --join (changes Wi-Fi temporarily) or --peer (open Quick Share
when prompted). No address, response body or credentials are recorded.
"""
import http.client
import os
import re
import subprocess
import sys
import threading
from pathlib import Path

from observe import path, read


def counters():
    rows = (line.split() for line in read("netstat", "-ibn").splitlines())
    return {r[0]: int(r[6]) for r in rows if len(r) >= 10 and r[2].startswith("<Link") and r[6].isdigit()}


def main():
    if len(sys.argv) != 2 or sys.argv[1] not in ("--join", "--peer"):
        sys.exit("Choose --join (temporarily changes networks) or --peer.")
    original = path()
    if not original or not original[2]:
        sys.exit("Missing initial IPv4 route.")
    device, _, address = original
    conn = http.client.HTTPSConnection("github.com", timeout=7)
    try:
        conn.connect()
    except OSError as error:
        sys.exit("HTTPS baseline unavailable: " + type(error).__name__)
    sock = conn.sock
    conn.auto_open = False  # Never silently reconnect after a failed request.
    print("HTTPS source matches default IPv4:", sock.getsockname()[0] == address, flush=True)

    def request():
        try:
            if sock is not conn.sock or sock.fileno() < 0:
                return "closed"
            conn.request("HEAD", "/RinShiina/MyTrans", headers={"User-Agent": "MyTrans-continuity"})
            resp = conn.getresponse()
            resp.read()
            return str(resp.status) if conn.sock is sock else "closed"
        except (OSError, http.client.HTTPException) as error:
            return type(error).__name__

    if request() != "200" or path() != original:
        conn.close()
        sys.exit("Baseline failed. No transfer attempted.")
    sock.settimeout(2)
    print("First HEAD on original socket: 200", flush=True)
    before = counters()
    start = threading.Event()
    finish = threading.Event()
    samples = []
    attempts = []

    def addresses():
        while not finish.is_set():
            current = read("ifconfig", device)
            ips = re.findall(r"^\s+inet\s+(\S+)", current, re.M)
            if start.is_set() and not finish.is_set():
                samples.append("original" if address in ips else "missing" if current else "unknown")
            finish.wait(.1)

    def requests():
        start.wait()
        while not finish.is_set():
            result = request()
            attempts.append((result, not finish.is_set()))
            if result != "200":
                break
            finish.wait(.35)

    watch = threading.Thread(target=addresses)
    probe = threading.Thread(target=requests)
    command = [sys.executable, "-Bu", str(Path(__file__).with_name("observe.py")), sys.argv[1]]
    job = subprocess.Popen(command, stdout=subprocess.PIPE, text=True,
                           env=dict(os.environ, MONITOR_LINK="1"))
    watch.start()
    probe.start()
    try:
        for line in job.stdout:
            print(line, end="", flush=True)
            if "Round 1:" in line:
                start.set()
            if "phone -> Mac SHA256 OK" in line or "timed out" in line.lower():
                finish.set()
        code = job.wait()
    finally:
        finish.set()
        start.set()
        watch.join()
        probe.join()
    print("During payload, original IPv4 retained/missing/unknown:",
          *(samples.count(key) for key in ("original", "missing", "unknown")))
    print("HEAD begun during payload (asterisk if completed later):",
          " ".join(status + ("" if during else "*") for status, during in attempts) or "none")
    # A timed-out HTTP response leaves HTTPConnection in the middle of a
    # transaction. It cannot establish whether the underlying TCP socket died.
    if attempts and all(status == "200" for status, _ in attempts):
        print("Original socket after test:", request())
    conn.close()
    after = counters()
    for interface in (device, "awdl0"):
        if interface in after and interface in before:
            print(interface, "received MiB over full run:", round((after[interface] - before[interface]) / 2**20, 1))
    if path() != original:
        sys.exit("Original route not restored.")
    if not samples or not attempts:
        sys.exit("Insufficient samples.")
    sys.exit(code)


if __name__ == "__main__":
    main()
