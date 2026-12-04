import math, os, sys
from multiprocessing import Pool
import numpy as np
from lp_engine import amounts, unit_L, BLOCKS_PER_DAY

FEE, DAYS, SEEDS, EVERY = 0.0005, 56, 12, 50
NOISE_SD, NOISE_P = 0.00025, 0.4
SIGMAS = (0.3, 0.6, 1.2)
DAILY_W = (0.01, 0.02, 0.05, 0.10, 0.20, 0.50)
LAZY_W = (0.02, 0.05, 0.10)
BASES = [("d", w) for w in DAILY_W] + [("l", w) for w in LAZY_W] + [("fr", 0)]
FR = len(BASES) - 1
CACHE = os.environ.get("COLOSSEO_CACHE", os.path.join(os.path.dirname(__file__), ".colosseo_cache.npz"))


def gen(seed):
    rng = np.random.default_rng(seed)
    n = DAYS * BLOCKS_PER_DAY
    sig = np.repeat(rng.choice(SIGMAS, DAYS // 7 + 1), 7 * BLOCKS_PER_DAY)[:n] / math.sqrt(365 * BLOCKS_PER_DAY)
    cex = 2000 * np.exp(np.cumsum(rng.normal(-sig**2 / 2, sig)))
    u, z = rng.random(n), rng.normal(0, NOISE_SD, n)
    p, starts = float(cex[0]), np.empty(n)
    P0, P1, C, NZ, BK = [], [], [], [], []
    for k in range(n):
        starts[k] = p
        c = float(cex[k])
        if u[k] < NOISE_P:
            p1 = p * math.exp(z[k]); P0.append(p); P1.append(p1); C.append(c); NZ.append(True); BK.append(k); p = p1
        lo, hi = c * (1 - FEE), c * (1 + FEE)
        if p < lo or p > hi:
            p1 = min(max(p, lo), hi); P0.append(p); P1.append(p1); C.append(c); NZ.append(False); BK.append(k); p = p1
    return starts, np.array(P0), np.array(P1), np.array(C), np.array(NZ), np.array(BK)


def ranges_for_day(p, prev):
    out = []
    for i, (kind, w) in enumerate(BASES):
        if kind == "fr":
            out.append((p * 1e-6, p * 1e6))
        elif kind == "l" and prev is not None and prev[i][0] <= p <= prev[i][1]:
            out.append(prev[i])
        else:
            out.append((p * (1 - w), p * (1 + w)))
    return out


def day_stats(seed):
    starts, P0, P1, C, NZ, BK = gen(seed)
    nb = len(BASES)
    F_ARB, F_NZ, MO, LVR = (np.zeros((DAYS, nb)) for _ in range(4))
    NF_IN = np.zeros((DAYS, nb, nb))
    RNG, PS = np.zeros((DAYS, nb, 2)), np.zeros(DAYS)
    prev = None
    for d in range(DAYS):
        k0, k1 = d * BLOCKS_PER_DAY, (d + 1) * BLOCKS_PER_DAY
        p = starts[k0]; PS[d] = p
        rg = ranges_for_day(p, prev); prev = rg
        s0 = np.searchsorted(BK, k0); s1 = np.searchsorted(BK, k1)
        p0, p1, c, nz = P0[s0:s1], P1[s0:s1], C[s0:s1], NZ[s0:s1]
        smp = starts[np.arange(k0, min(k1, len(starts) - 1) + 1, EVERY)]
        r2, sp0 = np.log(smp[1:] / smp[:-1]) ** 2, smp[:-1]
        masks = [(p0 >= a) & (p0 <= b) for a, b in rg]
        for i, (a, b) in enumerate(rg):
            RNG[d, i] = (a, b)
            L = unit_L(a, b, p)
            x0, y0 = amounts(L, a, b, p0); x1, y1 = amounts(L, a, b, p1)
            dx, dy = x1 - x0, y1 - y0
            fee = FEE * np.where(dy > 0, dy, np.maximum(dx, 0) * c)
            F_ARB[d, i], F_NZ[d, i] = fee[~nz].sum(), fee[nz].sum()
            MO[d, i] = (dx * c + dy).sum()
            inr = (sp0 >= a) & (sp0 <= b)
            LVR[d, i] = (L * np.sqrt(sp0[inr]) * r2[inr] / 4).sum()
            for j in range(nb):
                NF_IN[d, i, j] = fee[nz & masks[j]].sum()
    return F_ARB, F_NZ, NF_IN, MO, LVR, RNG, PS


def load():
    if os.path.exists(CACHE):
        z = np.load(CACHE)
        if z["meta"].tolist() == [DAYS, SEEDS, len(BASES)]:
            return [tuple(z[f"{k}{s}"] for k in ("fa", "fn", "ni", "mo", "lv", "rg", "ps")) for s in range(SEEDS)]
    with Pool() as pool:
        out = pool.map(day_stats, range(SEEDS))
    np.savez_compressed(CACHE, meta=np.array([DAYS, SEEDS, len(BASES)]),
                        **{f"{k}{s}": v for s, t in enumerate(out) for k, v in zip(("fa", "fn", "ni", "mo", "lv", "rg", "ps"), t)})
    return out


def switch_cost(r_old, r_new, p):
    if r_old is None or tuple(r_old) == tuple(r_new):
        return 0.0
    x = [amounts(unit_L(a, b, p), a, b, p)[0] for a, b in (r_old, r_new)]
    return FEE * abs(x[0] - x[1]) * p


class Seeded:

    def __init__(self, st, rho, rng):
        self.fa, self.fn, self.ni, self.mo, self.lv, self.rg, self.ps = st
        u_ref = np.array([unit_L(0.5 * p, 1.5 * p, p) for p in self.ps])
        u = np.array([[unit_L(a, b, p) for a, b in self.rg[d]] for d, p in enumerate(self.ps)])
        self.delta = 1 / (1 + rho * u / u_ref[:, None])
        self.true_undiluted = self.fa + self.fn + self.mo
        self.rng = rng

    def cost_seq(self, seq):
        c, prev = np.zeros(DAYS), None
        for d, i in enumerate(seq):
            c[d] = switch_cost(prev, self.rg[d, i], self.ps[d]); prev = self.rg[d, i]
        return c

    def skilled(self, q):
        seq, cur = [], 3
        for d in range(DAYS):
            if self.rng.random() < q:
                cur = int(np.argmax(self.true_undiluted[d, :len(DAILY_W)]))
            seq.append(cur)
        return seq

    def random_seat(self):
        return list(self.rng.integers(0, len(DAILY_W), DAYS))


def replay(sd, seats, N, m, rmin, rule):
    seqs = [np.array(s) for s in seats]
    costs = [sd.cost_seq(s) for s in seqs]
    fr_seq = np.full(DAYS, FR)
    scores = np.zeros((DAYS, len(seats) + 1))
    leader, reign_start, changes = None, 0, 0
    held = np.zeros(len(seats))
    vault_pnl, vault_prev = np.zeros(DAYS), None
    for d in range(DAYS):
        v = FR if leader is None else seqs[leader][d]
        dv = sd.delta[d, v]
        vault_pnl[d] = sd.fa[d, v] + sd.fn[d, v] * dv + sd.mo[d, v] - switch_cost(vault_prev, sd.rg[d, v], sd.ps[d])
        vault_prev = sd.rg[d, v]
        if leader is not None:
            held[leader] += 1
        for k, (seq, cst) in enumerate(zip(seqs + [fr_seq], costs + [np.zeros(DAYS)])):
            i = seq[d]
            if rule == "actual":
                nf = sd.fn[d, i] - sd.ni[d, i, v] * (1 - dv)
            else:
                nf = sd.fn[d, i] * sd.delta[d, i]
            scores[d, k] = sd.fa[d, i] + nf - sd.lv[d, i] - cst[d]
        if d + 1 >= N:
            w = scores[d + 1 - N:d + 1].sum(0)
            best = int(np.argmax(w[:-1]))
            if leader is None:
                ok = w[best] - w[-1] > m
            else:
                ok = best != leader and d + 1 - reign_start >= rmin and w[best] > w[leader] + m
            if ok:
                leader, reign_start, changes = best, d + 1, changes + 1
    return vault_pnl, changes, held


def fixed_vault(sd, seq):
    pnl, prev = np.zeros(DAYS), None
    for d, i in enumerate(seq):
        pnl[d] = sd.fa[d, i] + sd.fn[d, i] * sd.delta[d, i] + sd.mo[d, i] - switch_cost(prev, sd.rg[d, i], sd.ps[d])
        prev = sd.rg[d, i]
    return pnl.sum()


def bps(x):
    return x * 1e4


def main():
    data = load()
    per30 = 30 / DAYS
    fixed_seats = [[i] * DAYS for i in range(FR)]

    print(f"Colosseo sim: {SEEDS} seeds x {DAYS} d, 5 bp pool, weekly sigma from {SIGMAS}; P&L in bps of capital over the run\n")


    print("1. Fixed curators (9) + one skilled curator (q = 0.3); counterfactual scoring; rho = 1")
    print(f"   {'N':>3} {'m bps':>6} {'Rmin':>4} | {'LP vault':>9} {'full rng':>9} {'fixed ±10%':>10} {'best fixed':>10} | {'crowns/30d':>10} {'skilled held':>12}")
    for N, m, rmin in [(3, 0, 1), (3, 25, 1), (7, 0, 1), (7, 10, 2), (7, 25, 2), (7, 50, 2), (14, 25, 3), (14, 50, 7)]:
        r = []
        for s in range(SEEDS):
            sd = Seeded(data[s], 1.0, np.random.default_rng(1000 + s))
            seats = fixed_seats + [sd.skilled(0.3)]
            pnl, ch, held = replay(sd, seats, N, m / 1e4, rmin, "counterfactual")
            fixed = [fixed_vault(sd, s_) for s_ in fixed_seats]
            r.append((pnl.sum(), fixed_vault(sd, [FR] * DAYS), fixed_vault(sd, [3] * DAYS), max(fixed), ch * per30, held[-1] / max(1, held.sum())))
        a = np.array(r).mean(0)
        print(f"   {N:>3} {m:>6} {rmin:>4} | {bps(a[0]):>9.1f} {bps(a[1]):>9.1f} {bps(a[2]):>10.1f} {bps(a[3]):>10.1f} | {a[4]:>10.2f} {a[5]:>11.0%}")


    print("\n2. Null: K random seats (each day a random width), no skill; counterfactual; rho = 1; R_min = 2")
    print(f"   {'K':>3} {'N':>3} | " + " ".join(f"m={m:>3}bps" for m in (0, 10, 25, 50, 100)) + "   (crown changes per 30 d)")
    for K in (4, 8, 16):
        for N in (7, 14):
            row = []
            for m in (0, 10, 25, 50, 100):
                ch = []
                for s in range(SEEDS):
                    sd = Seeded(data[s], 1.0, np.random.default_rng(2000 + s))
                    ch.append(replay(sd, [sd.random_seat() for _ in range(K)], N, m / 1e4, 2, "counterfactual")[1] * per30)
                row.append(np.mean(ch))
            print(f"   {K:>3} {N:>3} | " + " ".join(f"{x:>9.2f}" for x in row))


    print("\n3. Dilution: 9 fixed curators + skilled; N = 7, m = 25 bps, R_min = 2")
    print(f"   {'rho':>4} {'rule':>14} | {'LP vault':>9} {'crowns/30d':>10} {'skilled held':>12}")
    for rho in (0.0, 1.0, 5.0, 20.0):
        for rule in ("actual", "counterfactual"):
            r = []
            for s in range(SEEDS):
                sd = Seeded(data[s], rho, np.random.default_rng(1000 + s))
                seats = fixed_seats + [sd.skilled(0.3)]
                pnl, ch, held = replay(sd, seats, 7, 25 / 1e4, 2, rule)
                r.append((pnl.sum(), ch * per30, held[-1] / max(1, held.sum())))
            a = np.array(r).mean(0)
            print(f"   {rho:>4} {rule:>14} | {bps(a[0]):>9.1f} {a[1]:>10.2f} {a[2]:>11.0%}")


    print("\n4. Wash trade: attack cost / crown prize (> 1 = unprofitable); vault ±10%, rho = 1")
    lv = lambda w: unit_L(1 - w, 1 + w, 1.0)
    print(f"   {'seat ±':>7} {'V/S':>5} | {'share':>6} {'actual':>8} {'cf':>8}")
    for ws in (0.0005, 0.002, 0.01, 0.02, 0.05):
        for vs in (10, 100, 1000):
            ls, lvault, lbg = lv(ws), vs * lv(0.10), vs * lv(0.50)
            share = ls / (ls + lvault + lbg)
            cost_actual = (1 - share) / share
            cost_cf = (1 - share) * (ls + lvault + lbg + vs * ls) / ls
            prize = 0.2 * vs
            print(f"   {ws:>7.2%} {vs:>5} | {share:>6.3f} {cost_actual / prize:>8.2f} {cost_cf / prize:>8.2f}")


if __name__ == "__main__":
    main()
