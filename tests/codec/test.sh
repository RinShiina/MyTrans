#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export PATH="${JAVA_HOME:-"$PWD/.build/jdk/Contents/Home"}/bin:$PATH"
mkdir "$work/fixtures"
python3 - "$work/fixtures" <<'PY'
import random, struct, sys, zlib
from pathlib import Path
out = Path(sys.argv[1])
rng = random.Random(23)
for n in [256, 257, 1024, 32767, 32768]:
    b = ('蓝牙传输 · 检查中文和 emoji 🎶\n'.encode() * 1500)[:n]
    (out / f'{n}.raw').write_bytes(b)
    (out / f'{n}.skip').write_bytes(bytes(rng.randrange(256) for _ in range(n)))
(out/'small.skip').write_bytes(bytes(255))
(out/'large.skip').write_bytes(bytes(32769))
(out/'empty.skip').write_bytes(b'')
def header(n): return struct.pack('>I', n)
def raw(n): return zlib.compress(bytes(n))[2:-4]
good = header(2048) + raw(2048)
bad = [b'', bytes(4), good[:-1], good + b'X', header(1) + raw(2048),
       header(2049) + raw(2048), header(32769) + raw(32769),
       header(32768) + raw(2**20), header(2**32-1)+raw(1), bytes(32769)]
for i, data in enumerate(bad):
    (out/f'{i}.bad').write_bytes(data)
PY
javac -d "$work" android/src/my/trans/BlockCodec.java tests/codec/Check.java
java -cp "$work" my.trans.Check "$work/fixtures"
swiftc -O mac/BlockCodec.swift tests/codec/main.swift -o "$work/check"
"$work/check" "$work/fixtures"
java -cp "$work" my.trans.Check "$work/fixtures" verify
echo "Swift ↔ Java raw DEFLATE OK"
