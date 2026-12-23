"""Seeded offline stress test of final-block hedging. Python 3 stdlib only."""
import argparse
from bisect import bisect_left
from math import ceil, isclose
from random import Random

USB, WIFI, BT = 35.93, 24.0, 0.116  # MiB/s. Wi-Fi is a scenario assumption.
BLOCK, COUNT = 0.25, 128           # 32 MiB per transfer
SLOT, SLOTS = 0.025, 100
POLICIES = ("usb", "pull3", "pull2", "eager", "guarded")


def percentile(values, p):
    return sorted(values)[ceil(p * len(values) / 100) - 1]


class Trace:
    """Cumulative possible service in MiB. Read-only and shared by all policies."""
    def __init__(self, speeds):
        self.capacity = [0.0]
        for speed in speeds:
            self.capacity.append(self.capacity[-1] + speed * SLOT)

    def finish(self, start, amount=BLOCK):
        c = self.capacity
        i = int(start / SLOT)
        goal = c[i] + (start / SLOT - i) * (c[i + 1] - c[i]) + amount
        j = bisect_left(c, goal, i + 1)
        assert j < len(c), "increase the trace horizon"
        return SLOT * (j - 1 + (goal - c[j - 1]) / (c[j] - c[j - 1]))


def traces(rng, case):
    usb = [USB * rng.uniform(.94, 1.06) for _ in range(SLOTS)]
    wifi = [WIFI * rng.uniform(.45, 1.55) for _ in range(SLOTS)]
    # Use the same random draws for every scenario, including the control.
    begin, duration = rng.randrange(0, 36), rng.randint(4, 24)
    if case != "jitter":
        for i in range(begin, begin + duration):
            wifi[i] = 0
            if case == "shared":
                usb[i] = 0
    return Trace(usb), Trace(wifi), BT * rng.uniform(.85, 1.15)


def pull(paths, count):
    """First free lane takes the next block. Return state with just two in flight."""
    until = [p.finish(0) for p in paths]
    started = [0.0, 0.0]
    history = [[], []]
    for _ in range(count - 2):
        i = 0 if until[0] <= until[1] else 1
        history[i].append(until[i] - started[i])
        started[i] = until[i]
        until[i] = paths[i].finish(started[i])
    return until, started, history


def trial(usb, wifi, bt):
    paths = usb, wifi
    # Even if Wi-Fi never completes, USB drains 127 blocks before BT finishes one.
    # With these bounded rates the three-lane policy assigns exactly one to BT.
    alone = usb.finish(0, COUNT * BLOCK)
    assert alone < BLOCK / bt
    yield "usb", alone, False, False
    yield "pull3", BLOCK / bt, False, False
    until, started, history = pull(paths, COUNT)
    idle = 0 if until[0] <= until[1] else 1
    last = 1 - idle
    now, original = until[idle], until[last]
    history[idle].append(now - started[idle])
    yield "pull2", original, False, False

    def hedge(at):
        # At timer expiry ask only whether the original already arrived.
        # Count a full extra block whenever dispatched, even if cancelled.
        if original <= at:
            return original, False, False
        second = paths[idle].finish(at)
        return min(original, second), True, second < original

    yield "eager", *hedge(now)
    a, b = history[idle][-32:], history[last][-32:]
    # Require samples on the idle lane. A slower or unknown backup waits.
    # If the other lane has too few samples, use a 50 ms initial timeout.
    if len(a) < 8 or (len(b) >= 8 and percentile(a, 50) > percentile(b, 50)):
        yield "guarded", original, False, False
    else:
        delay = max(.020, percentile(b, 95)) if len(b) >= 8 else .050
        yield "guarded", *hedge(max(now, started[last] + delay))


def check():
    constant = Trace([32] * SLOTS)
    assert isclose(constant.finish(.5, 32), 1.5)
    paused = Trace([0] * 4 + [32] * (SLOTS - 4))
    assert isclose(paused.finish(.01, 1), .13125)
    assert isclose(max(pull([constant, constant], COUNT)[0]), .5)
    # An early total Wi-Fi stall should trigger the cold-start rule.
    frozen = Trace([0] * 48 + [24] * (SLOTS - 48))
    results = list(trial(constant, frozen, BT))
    assert results[-1][2:] == (True, True)
    assert isclose(results[-1][1], 1)


def run(seed, runs):
    print(f"Simulation   seed={seed}   paired trials={runs}/case   32 MiB")
    print("scenario  policy    P50(ms)  P95(ms)  P99(ms)  copies  wins  avg extra cap")
    for case in ("jitter", "wifi-pause", "shared"):
        rng = Random(seed)
        samples = {p: [] for p in POLICIES}
        for _ in range(runs):
            for policy, t, sent, win in trial(*traces(rng, case)):
                samples[policy].append((t * 1000, sent, win))
        for p in POLICIES:
            times, sent, wins = zip(*samples[p])
            quantiles = "".join(f"{percentile(times, q):9.2f}" for q in (50, 95, 99))
            print(f"{case:11}{p:7}{quantiles} {sum(sent):7d} {sum(wins):5d}"
                  f" {100 * sum(sent) / (runs * COUNT):10.4f}%")


if __name__ == "__main__":
    check()
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seed", type=int, default=20261223)
    parser.add_argument("--runs", type=int, default=2000,
                        metavar="100..5000")
    args = parser.parse_args()
    if not 100 <= args.runs <= 5000:
        parser.error("--runs must be between 100 and 5000")
    run(args.seed, args.runs)
