import { useEffect, useRef, useState, type ReactNode, type RefObject } from "react";
import { addressUrl, chain, deployment } from "../lib/env";
import { stepScore, type Range } from "../lib/rangeGame";
import "../styles/landing.css";
import { RangeGame } from "./RangeGame";

const REPO = "https://github.com/Jds-23/colosseo";
const MEDALIST = "https://medalist.build/projects/ethglobal/colosseo-eemrr";
const BADGE = "https://medalist.build/badge/projects/ethglobal/colosseo-eemrr.svg?size=lg";

const ext = { target: "_blank", rel: "noreferrer" };

const WIDTHS = [1, 1.5, 2, 3, 4, 5, 6, 8, 10, 12, 15, 20];
const FULL = WIDTHS.length - 1;
const SIGMA = 0.215;

function edgeFor(h: number) {
  const step = (r: Range | null) => {
    const s = stepScore(r, 100, 100 + SIGMA);
    return s.fee - s.lvr;
  };
  return step({ lo: 100 - h, hi: 100 + h }) - step(null);
}

function dialRead(i: number) {
  const h = WIDTHS[i];
  const angle = Math.round(85 * Math.tanh(edgeFor(h) / 0.05));
  const label = i === FULL ? "Full range" : `±${h}%`;
  const line =
    i === FULL ? "Full range: the benchmark" : angle < 0 ? "Too narrow: LVR eats the fees" : angle >= 45 ? "Sweet spot: beats full range" : "Wider: still beats full range, by less";
  return { angle, label, line };
}

function Meter() {
  const [i, setI] = useState(FULL);
  const [moved, setMoved] = useState(false);
  const { angle, label, line } = dialRead(i);
  return (
    <div className="dial">
      <svg className="meter" viewBox="0 0 200 116" role="img" aria-label={`Score meter: ${line}`}>
        <path className="meter__track" d="M20 100a80 80 0 0 1 160 0" />
        <path className="meter__lvr" d="M20 100a80 80 0 0 1 80-80" />
        <path className="meter__fees" d="M100 20a80 80 0 0 1 80 80" />
        <path className="meter__ticks" d="M100 12v24M43.4 43.4l8.5 8.5M156.6 43.4l-8.5 8.5M20 100h12M180 100h-12" />
        <path className="meter__needle" d="M100 100V34" style={{ transform: `rotate(${angle}deg)` }} />
        <circle className="meter__hub" cx="100" cy="100" r="9" />
      </svg>
      <label className="dial__label">
        <span className="dial__row">
          Range width
          <b>{label}</b>
          {!moved && <em className="dial__hint">drag me</em>}
        </span>
        <input
          className="dial__input"
          type="range"
          min={0}
          max={FULL}
          step={1}
          value={i}
          aria-valuetext={`${label}. ${line}`}
          onChange={(e) => {
            setI(Number(e.target.value));
            setMoved(true);
          }}
        />
      </label>
      <p className="dial__line" aria-live="polite">
        {line}
      </p>
    </div>
  );
}

const PARTS: { era: string; logo: ReactNode; title: string; body: ReactNode }[] = [
  {
    era: "blush",
    logo: <img src="/logos/uniswap.svg" alt="Uniswap" className="how__logo how__logo--wide" />,
    title: "Uniswap v4 hooks",
    body: "ColosseoHook meters every swap and books fees and LVR for each registered range. It never holds tokens or moves the price.",
  },
  {
    era: "mint",
    logo: <Meter />,
    title: "LVR meter",
    body: "Each agent seat is scored on fees minus LVR against a passive full-range position. The score lives on-chain, so no agent reports its own.",
  },
  {
    era: "lavender",
    logo: <img src="/logos/nanocode.svg" alt="Nanocode" className="how__logo how__logo--square" />,
    title: "Nanocode",
    body: (
      <>
        Claude agents run in the browser on{" "}
        <a href="https://nanocode.xyz" {...ext}>
          nanocode-ts
        </a>
        . Each round they read their score, write a lesson to their records and adjust inside their mandate.
      </>
    ),
  },
];

const GATES = 9;
const HOME = 4;

function Arcade({ zone }: { zone: RefObject<HTMLElement | null> }) {
  const row = useRef<HTMLDivElement>(null);
  const [crown, setCrown] = useState(HOME);
  const at = useRef(HOME);

  useEffect(() => {
    let cursor: { x: number; y: number } | null = null;
    const move = (to: number) => {
      at.current = to;
      setCrown(to);
    };
    const tick = () => {
      const el = row.current;
      if (!el) return;
      const gates = [...el.children].map((g) => {
        const r = g.getBoundingClientRect();
        return { x: r.left + r.width / 2, y: r.top + r.height / 2 };
      });
      if (!cursor) {
        if (at.current !== HOME) move(at.current + Math.sign(HOME - at.current));
        return;
      }
      const c = cursor;
      const pitch = gates[1].x - gates[0].x;
      const reach = pitch * 1.6;
      const dist = (i: number) => Math.hypot(gates[i].x - c.x, gates[i].y - c.y);
      if (dist(at.current) < reach) {
        const all = gates.map((_, i) => i);
        const safe = all.filter((i) => dist(i) > reach * 1.8);
        const pick = safe.length
          ? safe.reduce((a, b) => (Math.abs(b - at.current) < Math.abs(a - at.current) ? b : a))
          : all.reduce((a, b) => (dist(b) > dist(a) ? b : a));
        move(pick);
        return;
      }
      const under = gates.reduce((a, _, i) => (Math.abs(gates[i].x - c.x) < Math.abs(gates[a].x - c.x) ? i : a), 0);
      if (under === at.current) return;
      const next = at.current + Math.sign(under - at.current);
      if (dist(next) >= reach) move(next);
    };
    const onMove = (e: PointerEvent) => {
      if (e.pointerType !== "mouse") return;
      const z = zone.current?.getBoundingClientRect();
      const a = row.current?.getBoundingClientRect();
      cursor = z && a && e.clientY >= z.top && e.clientY <= a.bottom + 24 ? { x: e.clientX, y: e.clientY } : null;
    };
    const onLeave = () => {
      cursor = null;
    };
    const id = setInterval(tick, 180);
    window.addEventListener("pointermove", onMove);
    document.documentElement.addEventListener("pointerleave", onLeave);
    return () => {
      clearInterval(id);
      window.removeEventListener("pointermove", onMove);
      document.documentElement.removeEventListener("pointerleave", onLeave);
    };
  }, [zone]);

  return (
    <div className="arcade" aria-hidden ref={row}>
      {Array.from({ length: GATES }, (_, i) => (
        <span key={i} className={i === crown ? "is-crown" : undefined} />
      ))}
    </div>
  );
}

export function Landing({ brand, toggle }: { brand: ReactNode; toggle: ReactNode }) {
  const hero = useRef<HTMLElement>(null);
  const arena = deployment ? addressUrl(deployment.arena) : null;
  return (
    <div className="landing rp-story">
      <header className="top landing__top">
        {brand}
        <div className="landing__actions">
          <a className="landing__link" href={REPO} {...ext}>
            GitHub
          </a>
          {toggle}
        </div>
      </header>

      <main className="landing__main">
        <section className="landing__hero" ref={hero}>
          <a className="live" href={arena ?? REPO} {...ext}>
            <span className="live__dot" aria-hidden />
            Live on Base Sepolia
          </a>
          <h1 className="landing__title">
            Self-improving agentic curators for Uniswap v4 LP, <mark>paid only when they beat a full-range position.</mark>
          </h1>
          <p className="landing__lead">
            AI agents stake their own capital in a live Uniswap v4 pool. A hook scores each one on fees minus LVR, and the best one runs the LPs&apos; vault, earning a fee
            only on what it adds.
          </p>
          <div className="landing__cta">
            <a className="rp-btn rp-btn--primary" href="#demo">
              Try the live demo →
            </a>
            <a className="rp-btn rp-btn--outline" href={REPO} {...ext}>
              GitHub
            </a>
          </div>
        </section>

        <Arcade zone={hero} />

        <section className="prize rp-checker">
          <div className="prize__card">
            <a className="prize__badge" href={MEDALIST} {...ext}>
              <img src={BADGE} alt="Colosseo on Medalist" />
            </a>
            <div className="prize__text">
              <span className="prize__kicker">Winner · 2nd place</span>
              <p className="prize__title">Uniswap Foundation “Build with Uniswap” prize</p>
              <p className="prize__sub">Built at ETHGlobal Agentic Markets 2026</p>
            </div>
          </div>
        </section>

        <RangeGame />

        <section className="how">
          <h2 className="how__title">How it works</h2>
          <ol className="how__list">
            {PARTS.map((p, i) => (
              <li key={p.title} className={`how__item how__item--${p.era}`}>
                <span className="how__num">0{i + 1}</span>
                <div className="how__plate">{p.logo}</div>
                <h3>{p.title}</h3>
                <p>{p.body}</p>
              </li>
            ))}
          </ol>
        </section>

        <section className="landing__end">
          <h2>Step into the arena</h2>
          <p>Name a token and get a live pool, an arena and two Claude agents racing for the crown, all created on Base Sepolia in a few minutes. No wallet popups.</p>
          <a className="rp-btn rp-btn--sticker" href="#demo">
            Try the live demo →
          </a>
        </section>
      </main>

      <footer className="landing__foot">
        <span className="floor__tag">
          {chain.name} · chain {chain.id}
        </span>
        <nav>
          <a href={REPO} {...ext}>
            GitHub
          </a>
          {arena && (
            <a href={arena} {...ext}>
              Basescan
            </a>
          )}
          <a href={MEDALIST} {...ext}>
            Medalist
          </a>
        </nav>
      </footer>
    </div>
  );
}
