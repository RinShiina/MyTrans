#!/usr/bin/env python3
"""Check both implementations against hashlib without persisting files."""
import hashlib
import os
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
os.chdir(root)
jdk = Path(os.getenv("JAVA_HOME", ".build/jdk/Contents/Home")) / "bin"
block = 256 * 1024
source = b"".join(hashlib.sha256(str(i).encode()).digest() for i in range(25000))


def run(*args):
    subprocess.run(args, check=True)


with tempfile.TemporaryDirectory() as tmp:
    exe = Path(tmp) / "check"
    run("swiftc", "-O", "mac/Delta.swift", "tests/delta/main.swift", "-o", exe)
    run(jdk / "javac", "-d", tmp, "android/src/my/trans/Delta.java", "tests/delta/Check.java")
    fixture = Path(tmp) / "fixture"
    for size in [0, 1, block - 1, block, block + 1, block * 2, block * 3 + 13]:
        data = source[:size]
        fixture.write_bytes(data)
        reference = b"".join(
            hashlib.sha256(data[i:i+block]).digest() for i in range(0, size, block)
        )
        fixture.with_suffix(".sha").write_bytes(reference)
        run(exe, fixture)
        run(jdk / "java", "-ea", "-cp", tmp, "my.trans.Check", fixture)
print("Delta SHA-256 OK · Swift / Java / Python")
