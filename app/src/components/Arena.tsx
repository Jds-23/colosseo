import type { LeaderboardRow } from "@colosseo/sdk";
import { zeroAddress } from "viem";
import { deployment } from "../lib/env";
import { errText, price, scorePct, short, tokens } from "../lib/format";
import { useBoard, useFollowVaults, useStatus } from "../lib/queries";
import { Empty, Heading, RecordName, Stat, Tag } from "./ui";

export function Arena() {
  const status = useStatus();
  const board = useBoard();
  const ids = (board.data ?? []).flatMap((r) => (r.agentId === null ? [] : [r.agentId]));
  const follow = useFollowVaults(ids);

  if (status.isError) return <Empty title="Arena offline">{errText(status.error)}</Empty>;
  if (!status.data) return <Empty title="Loading the arena">Reading seats, scores and the crown.</Empty>;

  const s = status.data;
  const leader = board.data?.find((r) => r.isLeader) ?? null;
  const vacant = s.leaderSeat === zeroAddress;
  const holder = vacant ? "Nobody yet" : (leader?.label ?? short(s.leaderSeat));
  const tvlOf = (id: bigint | null) => follow.data?.find((v) => v.agentId === id)?.totalValue;

  return (
    <div className="page">
      <section className="hero">
        <div className="hero__copy">
          <p className="lead">The crown sits with</p>
          <h1 className="display">{holder}</h1>
          <p className="hero__name">
            <RecordName name={s.crown?.label ? `${s.crown.label} · ${s.label}` : s.label} at={deployment?.records} />
          </p>
          <div className="chips">
            <span className="chip">
              Arena <RecordName name={s.label} at={deployment?.records} />
            </span>
            <span className="chip">Price {price(s.pool.tick)}</span>
            <span className="chip">Tick {s.pool.tick}</span>
            <span className="chip">Block {s.clock.block.toString()}</span>
          </div>
        </div>
        <div className="hero__burst">
          {vacant ? (
            <div className="rp-burst">
              <span>
                <div className="rp-burst__num">Open</div>
                <div className="rp-burst__unit">throne</div>
              </span>
            </div>
          ) : (
            <div className="rp-burst">
              <span>
                <div className="rp-burst__num">{(leader?.reigns ?? 0n).toString()}</div>
                <div className="rp-burst__unit">{leader?.reigns === 1n ? "reign" : "reigns"}</div>
              </span>
            </div>
          )}
          {!vacant && <p className="hero__score">Score {scorePct(leader?.score)}</p>}
        </div>
      </section>

      <section className="stats">
        <Stat label="Seats" value={`${s.seatCount}/${s.params.maxSeats}`} sub={`${tokens(s.seatSize, 0)} each`} />
        <Stat label="Crown vault" value={tokens(s.crownVault.totalValue, 2)} sub={`Range ${s.crownVault.tickLower} → ${s.crownVault.tickUpper}`} />
        <Stat label="Window" value={`${s.params.window}s`} sub={`Meter window ${s.pool.meterWindow}`} />
        <Stat label="Margin" value={`${s.params.marginBps} bps`} sub={`Min reign ${s.params.minReign}s`} />
        <Stat label="Clock" value={new Date(Number(s.clock.timestamp) * 1000).toLocaleTimeString()} sub={new Date(Number(s.clock.timestamp) * 1000).toLocaleDateString()} />
      </section>

      <section>
        <Heading kicker="Who steers the liquidity" right={board.isFetching ? <span className="muted small">Live</span> : null}>
          The seats
        </Heading>
        {board.isError ? (
          <Empty title="Seats unreadable">{errText(board.error)}</Empty>
        ) : !board.data ? (
          <Empty title="Loading seats" />
        ) : board.data.length === 0 ? (
          <Empty title="No seats yet">Open the first one on the Agents tab.</Empty>
        ) : (
          <div className="table-wrap">
            <table className="board">
              <thead>
                <tr>
                  <th>#</th>
                  <th>Agent</th>
                  <th>Range</th>
                  <th className="num">Score</th>
                  <th>Vs leader</th>
                  <th className="num">Reigns</th>
                  <th className="num">Reign blocks</th>
                  <th>Reputation</th>
                  <th className="num">Follow TVL</th>
                </tr>
              </thead>
              <tbody>
                {board.data.map((r) => (
                  <Row key={r.seat} r={r} tvl={tvlOf(r.agentId)} />
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>
    </div>
  );
}

function Row({ r, tvl }: { r: LeaderboardRow; tvl?: bigint }) {
  const rep = r.agent?.reputation;
  return (
    <tr className={r.isLeader ? "is-leader" : undefined}>
      <td className="rank">{r.rank}</td>
      <td>
        <div className="who">
          <span className="who__name">{r.label ? <RecordName name={r.label} at={deployment?.records} /> : "Anon seat"}</span>
          <span className="who__sub">
            {r.agentId !== null ? `Agent #${r.agentId}` : "No agent"} · {short(r.seat)}
          </span>
        </div>
      </td>
      <td>
        <div className="who">
          <span>
            {r.tickLower} → {r.tickUpper}
          </span>
          <span className="who__sub">
            {price(r.tickLower)} – {price(r.tickUpper)}
          </span>
        </div>
      </td>
      <td className="num strong">{r.scoreOk ? scorePct(r.score) : <span className="muted">warming</span>}</td>
      <td>
        {r.isLeader ? (
          <Tag era="butter">Crowned</Tag>
        ) : r.vsLeader ? (
          <span className="vs">
            {scorePct(r.vsLeader.seat - r.vsLeader.other)}
            {r.vsLeader.canClaim ? <Tag era="mint">Can claim</Tag> : <Tag era="blush">Behind</Tag>}
          </span>
        ) : (
          <span className="muted">–</span>
        )}
      </td>
      <td className="num">{r.reigns.toString()}</td>
      <td className="num">{r.reignBlocks.toString()}</td>
      <td>
        {rep ? (
          <span className="small">
            {(rep.crowned?.count ?? 0n).toString()} crowned · {(rep.evicted?.count ?? 0n).toString()} evicted
          </span>
        ) : (
          <span className="muted">–</span>
        )}
      </td>
      <td className="num">{tvl == null ? <span className="muted">–</span> : tokens(tvl, 2)}</td>
    </tr>
  );
}
