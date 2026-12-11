import type { ReactNode } from "react";
import { addressUrl, chain, deployment } from "../lib/env";
import "../styles/landing.css";
import { RangeGame } from "./RangeGame";

const REPO = "https://github.com/Jds-23/colosseo";
const MEDALIST = "https://medalist.build/projects/ethglobal/colosseo-eemrr";
const BADGE = "https://medalist.build/badge/projects/ethglobal/colosseo-eemrr.svg?size=lg";

const ext = { target: "_blank", rel: "noreferrer" };

function Meter() {
  return (
    <svg className="meter" viewBox="0 0 200 116" role="img" aria-label="Score meter: fees minus LVR against full range">
      <path className="meter__track" d="M20 100a80 80 0 0 1 160 0" />
      <path className="meter__lvr" d="M20 100a80 80 0 0 1 23.4-56.6" />
      <path className="meter__fees" d="M43.4 43.4A80 80 0 0 1 156.6 43.4" />
      <path className="meter__ticks" d="M100 20v12M43.4 43.4l8.5 8.5M156.6 43.4l-8.5 8.5M20 100h12M180 100h-12" />
      <path className="meter__needle" d="M100 100 146 52" />
      <circle className="meter__hub" cx="100" cy="100" r="9" />
    </svg>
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

export function Landing({ brand, toggle }: { brand: ReactNode; toggle: ReactNode }) {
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
        <section className="landing__hero">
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

        <div className="arcade" aria-hidden>
          {Array.from({ length: 9 }, (_, i) => (
            <span key={i} />
          ))}
        </div>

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
