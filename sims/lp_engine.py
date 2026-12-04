import numpy as np

BLOCKS_PER_DAY = 7200


def amounts(L, a, b, p):
    s = np.sqrt(np.clip(p, a, b))
    return L * (1 / s - 1 / np.sqrt(b)), L * (s - np.sqrt(a))


def value(L, a, b, p):
    x, y = amounts(L, a, b, p)
    return x * p + y


def unit_L(a, b, p):
    return 1.0 / value(1.0, a, b, p)


def paths(days, sigma_ann, seed, noise_sd=0.00025, noise_p=0.4, fee=0.0005, attacks=0, delta=0.01, self_revert=True, every=50, aim=True):
    rng = np.random.default_rng(seed)
    n = days * BLOCKS_PER_DAY
    sig_b = sigma_ann / np.sqrt(365 * BLOCKS_PER_DAY)
    cex = 2000 * np.exp(np.cumsum(rng.normal(-sig_b**2 / 2, sig_b, n)))
    boundary = np.arange(every - 1, n - 2, every)
    pool = boundary if aim else np.arange(n - 2)
    attack_at = set(rng.choice(pool, attacks, replace=False)) if attacks else set()
    p, blocks, starts, pending_revert = cex[0], [], [], None
    for k in range(n):
        starts.append(p)
        swaps, c = [], cex[k]
        if pending_revert is not None:
            swaps.append((p, pending_revert, c)); p = pending_revert; pending_revert = None
        if rng.random() < noise_p:
            p1 = p * np.exp(rng.normal(0, noise_sd)); swaps.append((p, p1, c)); p = p1
        lo, hi = c * (1 - fee), c * (1 + fee)
        if p < lo or p > hi:
            p1 = min(max(p, lo), hi); swaps.append((p, p1, c)); p = p1
        if k in attack_at:
            pending_revert = p if self_revert else None; p1 = p * (1 + delta); swaps.append((p, p1, c)); p = p1
        blocks.append(swaps)
    return blocks, np.array(starts), cex


def measure(blocks, starts, a, b, fee=0.0005, k0=0, k1=None, clip=None, every=50, rand=None):
    k1 = len(blocks) if k1 is None else k1
    L = unit_L(a, b, starts[k0])
    fees = markout = lvr_hat = 0.0
    for k in range(k0, k1):
        for p0, p1, c in blocks[k]:
            x0, y0 = amounts(L, a, b, p0); x1, y1 = amounts(L, a, b, p1)
            dx, dy = x1 - x0, y1 - y0
            fees += fee * (dy if dy > 0 else dx * c)
            markout += dx * c + dy
    end = min(k1, len(starts) - 1)
    if rand is None:
        idx = np.arange(k0, end + 1, every)
    else:
        hit = np.random.default_rng(rand).random(len(starts)) < 1 / every
        idx = np.concatenate(([k0], np.flatnonzero(hit[k0 + 1:end + 1]) + k0 + 1))
    ew, hl = None, max(1, 7200 // every)
    for n_seen, (i, j) in enumerate(zip(idx[:-1], idx[1:]), 1):
        s0, s1 = starts[i], starts[j]
        r2 = np.log(s1 / s0) ** 2
        if clip is not None:
            if n_seen <= 20:
                ew = r2 if ew is None else ew + (r2 - ew) / n_seen
            else:
                r2 = min(r2, clip**2 * ew)
                ew += (r2 - ew) / hl
        if a <= s0 <= b:
            lvr_hat += L * np.sqrt(s0) * r2 / 4
    return fees, markout, lvr_hat
