"""A local TCP experiment. Python 3.9+, no packages, devices or external hosts."""
import argparse
import asyncio as aio
from collections import deque
from hashlib import sha256
from math import ceil
from random import Random
from statistics import median
from struct import Struct

BLOCK, N = 128 * 1024, 16
HEADER = Struct("!QI")  # offset in bytes, length
LINKS = ((35.93, .0008), (23.0, .002))  # MiB/s and delay per block
POLICIES = ("single", "pull", "guard", "hedge")
CASES = ("steady", "pause", "lose-slow", "lose-fast")


class Sink:
    def __init__(self, digest):
        self.data = bytearray(BLOCK * N)
        self.seen = set()
        self.digest = digest
        self.bytes = self.cuts = 0

    async def receive(self, reader, writer, cut):
        index = 0
        try:
            while True:
                try:
                    h = await reader.readexactly(HEADER.size)
                except aio.IncompleteReadError as e:
                    assert not e.partial
                    return
                pos, size = HEADER.unpack(h)
                assert size == BLOCK and pos % BLOCK == 0 and pos + size <= len(self.data)
                index += 1
                if index == cut:  # Close mid-frame so the sender must notice real EOF.
                    await reader.readexactly(BLOCK // 2)
                    self.bytes += BLOCK // 2
                    self.cuts += 1
                    return
                try:
                    chunk = await reader.readexactly(size)
                except aio.IncompleteReadError as e:  # cancelled redundant copy
                    self.bytes += len(e.partial)
                    return
                self.bytes += len(chunk)
                if pos in self.seen:
                    assert self.data[pos:pos+size] == chunk
                else:
                    self.data[pos:pos+size] = chunk
                    self.seen.add(pos)
                complete = len(self.seen) == N
                valid = not complete or sha256(self.data).digest() == self.digest
                writer.write(b"!" if not valid else b"Y" if complete else b"+")
                await writer.drain()
        finally:
            writer.close()


async def connect(sink, cut):
    # Use two independent loopback TCP connections in every two-path run.
    loop = aio.get_running_loop()
    accepted = loop.create_future()

    def accept(r, w):
        accepted.set_result(aio.create_task(sink.receive(r, w, cut)))

    async with await aio.start_server(accept, "127.0.0.1", 0) as server:
        r, w = await aio.open_connection(*server.sockets[0].getsockname())
        return r, w, await accepted


async def send(pair, source, pos, duration, pause):
    reader, writer, _ = pair
    writer.write(HEADER.pack(pos, BLOCK))
    writer.write(source[pos:pos+BLOCK//2])
    await writer.drain()
    # End each block at its shaped delivery time. During a stall service freezes.
    now = aio.get_running_loop().time()
    if pause:
        begin, end = pause
        if now < end and now + duration > begin:
            duration += end - max(begin, now)
    await aio.sleep(duration)
    writer.write(source[pos+BLOCK//2:pos+BLOCK])
    await writer.drain()
    ack = await reader.read(1)
    if ack == b"!":
        raise ValueError("receiver SHA-256 mismatch")
    if ack not in (b"+", b"Y"):
        raise ConnectionError("no block ACK")
    return ack == b"Y"


async def transfer(source, digest, policy, case, workload):
    delays, pause_at, pause_length = workload
    cut = {"lose-slow": 1, "lose-fast": 0}.get(case)
    lanes = set(range(1 if policy == "single" else 2))
    sink = Sink(digest)
    pairs = [await connect(sink, 3 if p == cut else 0) for p in sorted(lanes)]
    clock = aio.get_running_loop().time
    todo = deque(range(0, len(source), BLOCK))
    active, index = {}, [0, 0]
    estimate = [lag + BLOCK / 2**20 / rate for rate, lag in LINKS]
    hedged = False
    start = clock()
    pause = (start + pause_at, start + pause_at + pause_length)

    def launch(p, pos):
        job = send(pairs[p], source, pos, delays[p][index[p]],
                   pause if case == "pause" and p == 1 else None)
        active[p] = (aio.create_task(job), pos, clock())
        index[p] += 1

    elapsed = None
    try:
        while lanes:
            order = sorted(lanes, key=estimate.__getitem__)
            for p in order:
                if p in active or not todo:
                    continue
                if policy in ("guard", "hedge") and p != order[0]:
                    if len(todo) == 1 or estimate[p] > estimate[order[0]] * (len(todo) + 1):
                        continue
                launch(p, todo.popleft())
            assert active
            timeout = None
            if policy == "hedge" and not hedged and not todo and len(active) == 1 and len(lanes) == 2:
                slow, (job, pos, issued) = next(iter(active.items()))
                fast = 1 - slow
                if estimate[fast] < estimate[slow]:
                    timeout = issued + max(.015, 2 * estimate[slow]) - clock()
                    if timeout <= 0 and not job.done():
                        launch(fast, pos)
                        hedged, timeout = True, None
            await aio.wait([v[0] for v in active.values()], timeout=timeout,
                           return_when=aio.FIRST_COMPLETED)
            for p, (job, pos, issued) in list(active.items()):
                if not job.done():
                    continue
                del active[p]
                try:
                    complete = job.result()
                except ConnectionError:
                    if p != cut:
                        raise
                    lanes.remove(p)
                    if all(v[1] != pos for v in active.values()):
                        todo.appendleft(pos)
                    continue
                estimate[p] = .75 * estimate[p] + .25 * (clock() - issued)
                if complete:
                    elapsed = clock() - start
                    break
            if elapsed is not None:
                break
    finally:
        for job, _, _ in active.values():
            job.cancel()
        await aio.gather(*(v[0] for v in active.values()), return_exceptions=True)
        for _, w, _ in pairs:
            w.close()
        await aio.gather(*(v[2] for v in pairs))
    assert sink.cuts == int(cut is not None and cut < len(pairs))
    if elapsed is None:
        assert case == "lose-fast" and policy == "single" and len(sink.seen) < N
        return
    assert len(sink.seen) == N and sha256(sink.data).digest() == digest
    extra = sink.bytes - len(source)
    assert 0 <= extra <= BLOCK * (sink.cuts + int(hedged))
    return elapsed * 1000, extra, hedged


async def run(seed, runs):
    source = memoryview(Random(seed).randbytes(N * BLOCK))
    digest = sha256(source).digest()
    print(f"TCP loopback, seed={seed}, {runs} trials/case, 2 MiB, 128 KiB blocks")
    print("case        mode       OK   P50 ms   P95 ms  mean extra KiB  hedges")
    for case in CASES:
        rng = Random(seed)
        stats = {p: [] for p in POLICIES}
        for _ in range(runs):
            delays = [[lag + BLOCK / 2**20 / (rate * rng.uniform(.85, 1.15))
                       for _ in range(N + 1)] for rate, lag in LINKS]
            load = delays, rng.uniform(.005, .055), rng.uniform(.020, .085)
            for policy in rng.sample(POLICIES, len(POLICIES)):
                result = await aio.wait_for(transfer(source, digest, policy, case, load), 2)
                if result:
                    stats[policy].append(result)
        for p, results in stats.items():
            count = len(results)
            row = f"{case:11} {p:8} {count:4d}"
            if results:
                t, overhead, copies = zip(*results)
                p95 = sorted(t)[ceil(.95 * count) - 1]
                row += (f"{median(t):9.2f}{p95:9.2f}{sum(overhead)/1024/count:16.2f}"
                        f"{sum(copies):8d}")
            print(row, flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runs", type=int, default=40)
    parser.add_argument("--seed", type=int, default=20261223)
    args = parser.parse_args()
    if not (1 <= args.runs <= 50):
        parser.error("choose 1 to 50 runs")
    aio.run(run(args.seed, args.runs))
