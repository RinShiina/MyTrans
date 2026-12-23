"""Offline event simulation. Rates are MiB/s. Only Python 3's stdlib is needed."""
from argparse import ArgumentParser
from collections import deque
from math import inf, isclose, isfinite

# Approximate medians / sustained rates from single-path tests. Wi-Fi is synthetic.
USB, BT = 35.93, 0.116
POLICIES = ("usb", "equal", "pull3", "pull2", "tail3", "adaptive")


def simulate(rates, policy, mib=256, kib=256, changes=()):
    """Each event delivers one logical block or changes a path's goodput.

    rates and changes describe the environment. The adaptive scheduler sees
    only initial estimates, completed transfers and disconnect signals.
    """
    width = kib / 1024
    count = mib * 1024 // kib
    active = {p: r for p, r in rates.items() if r > 0}
    if policy == "usb":
        active = {p: r for p, r in active.items() if p == "usb"}
    if policy == "pull2":
        active.pop("bt", None)
    estimates = active.copy()
    events = deque(changes)
    pending = deque(range(count))
    jobs = {}  # path -> (block ID, remaining MiB, start time)
    completed = set()
    now = 0.0

    while len(completed) < count:
        if not active:
            return inf
        lanes = list(active)
        if policy in ("tail3", "adaptive"):
            best = max(estimates[p] for p in active)
            lanes = sorted(active, key=estimates.get, reverse=True)
            if policy == "adaptive":
                lanes = [p for p in lanes if estimates[p] >= 0.01 * best]

        for p in lanes:
            if p in jobs or not pending:
                continue
            if policy == "equal" and pending[0] % len(lanes) != lanes.index(p):
                continue
            if policy in ("tail3", "adaptive") and p != lanes[0]:
                # Compare a new block to the time all faster lanes would
                # need to drain their work and the remaining queue.
                faster = lanes[:lanes.index(p)]
                blocks = len(pending) + sum(q in jobs for q in faster)
                if estimates[p] * blocks < sum(estimates[q] for q in faster):
                    continue
            jobs[p] = (pending.popleft(), width, now)

        # Recalculate remaining service at every rate change. All lanes
        # advance in parallel. Discard only the incomplete block on loss.
        dt = min(left / active[p] for p, (_, left, _) in jobs.items())
        if events:
            dt = min(dt, events[0][0] - now)
        now += dt
        for p, (block, left, start) in list(jobs.items()):
            left -= dt * active[p]
            if left > 1e-10:
                jobs[p] = (block, left, start)
                continue
            assert block not in completed
            completed.add(block)
            estimates[p] = 0.75 * estimates[p] + 0.25 * width / (now - start)
            del jobs[p]
        while events and events[0][0] <= now + 1e-10:
            _, p, rate = events.popleft()
            if p not in active:
                continue
            if rate == 0:
                del active[p]
                if p in jobs:
                    pending.appendleft(jobs.pop(p)[0])
            else:
                active[p] = rate

    assert not pending and not jobs
    return now


def check():
    assert isclose(simulate({"usb": 4}, "usb", 1), 0.25)
    assert isclose(simulate({"usb": 4, "wifi": 4}, "pull2", 1), 0.125)
    assert isclose(simulate({"usb": 4}, "usb", 1, changes=[(.1, "usb", 2)]), .4)
    assert simulate({"usb": 4}, "usb", 1, changes=[(.1, "usb", 0)]) == inf
    for policy in ("adaptive", "pull3", "equal"):
        assert isfinite(simulate({"usb": 4, "bt": .1}, policy, 1, changes=[(.1, "usb", 0)]))


if __name__ == "__main__":
    check()
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("--wifi", type=float, default=24, help="Hypothetical Wi-Fi MiB/s")
    parser.add_argument("--mib", type=int, default=256, help="File size in MiB")
    parser.add_argument("--kib", type=int, default=256, choices=[32, 64, 128, 256])
    args = parser.parse_args()
    if args.mib < 1 or not isfinite(args.wifi) or args.wifi <= 0:
        parser.error("Choose a positive file size and positive finite Wi-Fi rate.")
    fluctuating = [(.75, "wifi", 2), (2, "wifi", args.wifi), (3, "wifi", 1),
                   (4, "wifi", args.wifi)]
    cases = [
        ("no-wifi", 0, []),
        ("steady", args.wifi, []),
        ("slow-wifi", 0.6, []),
        ("variable", args.wifi, fluctuating),
        ("usb-lost", args.wifi, [(2, "usb", 0)]),
        ("wifi-lost", args.wifi, [(2, "wifi", 0)]),
        ("bt-only-at-2s", args.wifi, [(2, "usb", 0), (2, "wifi", 0)]),
    ]
    print(f"Simulation: {args.mib} MiB, {args.kib} KiB blocks, times in seconds")
    print(f'{"case":16}' + "".join(f"{p:>11}" for p in POLICIES))
    for case, wifi, changes in cases:
        rates = dict(usb=USB, wifi=wifi, bt=BT)
        results = [simulate(rates, p, args.mib, args.kib, changes) for p in POLICIES]
        print(f"{case:16}" + "".join(f"{t:11.3f}" if isfinite(t) else "       fail" for t in results))
