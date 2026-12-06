import { zeroAddress, type Address, type BlockNumber, type BlockTag, type PublicClient } from "viem";
import {
  arenaAbi,
  arenaFactoryAbi,
  arenaNamerAbi,
  colosseoHookAbi,
  followVaultAbi,
  identityRegistryAbi,
  lpNamerAbi,
  reputationRegistryAbi,
  scorerAbi,
  seatAbi,
  stateViewAbi,
  vaultAbi,
} from "./abis";
import { poolIdOf } from "./calls";
import { crownName, arenaName, type Deployment, type PoolKey } from "./deployment";
import { AGENT_KEYS, CONTEXT, REIGNS, STATUS, dnsDecode, ensAddr, ensMandate, ensText } from "./ens";

const arena = (d: Deployment) => ({ address: d.arena, abi: arenaAbi }) as const;
const namer = (d: Deployment) => ({ address: d.namer, abi: arenaNamerAbi }) as const;
const scorer = (d: Deployment) => ({ address: d.scorer, abi: scorerAbi }) as const;

export async function clock(client: PublicClient) {
  const b = await client.getBlock();
  return { block: b.number, timestamp: b.timestamp };
}

export async function crown(client: PublicClient, d: Deployment) {
  const name = crownName(d);
  const [vacant, a, status, agentContext, reigns] = await Promise.all([
    client.readContract({ ...namer(d), functionName: "vacantResolver" }),
    ensAddr(client, d, name),
    ensText(client, d, name, STATUS),
    ensText(client, d, name, CONTEXT),
    ensText(client, d, name, REIGNS),
  ]);
  return {
    name,
    resolver: a?.resolver ?? null,
    vacant: a ? a.resolver === vacant : null,
    addr: a?.addr ?? null,
    status,
    agentContext,
    reigns,
  };
}

export async function arenaStatus(client: PublicClient, d: Deployment) {
  const [seatCount, p, leader, leaderSeat, reignStart, slot0, meter, crownCurator, crownLower, crownUpper, crownValue] =
    await client.multicall({
      allowFailure: false,
      contracts: [
        { ...arena(d), functionName: "seatCount" },
        { ...arena(d), functionName: "params" },
        { ...arena(d), functionName: "leader" },
        { ...arena(d), functionName: "leaderSeat" },
        { ...arena(d), functionName: "reignStart" },
        { address: d.sepolia.uniswap.stateView, abi: stateViewAbi, functionName: "getSlot0", args: [d.poolId] },
        { address: d.hook, abi: colosseoHookAbi, functionName: "meter", args: [d.poolId] },
        { address: d.crownVault, abi: vaultAbi, functionName: "curator" },
        { address: d.crownVault, abi: vaultAbi, functionName: "tickLower" },
        { address: d.crownVault, abi: vaultAbi, functionName: "tickUpper" },
        { address: d.crownVault, abi: vaultAbi, functionName: "totalValue" },
      ],
    });
  const [seatSize, maxSeats, window, minAge, minReign, marginBps, minHalfWidth, perfBps] = p;
  return {
    arena: d.arena,
    name: arenaName(d),
    clock: await clock(client),
    seatCount,
    seatSize,
    leader,
    leaderSeat,
    reignStart,
    params: { seatSize, maxSeats, window, minAge, minReign, marginBps, minHalfWidth, perfBps },
    pool: { sqrtPriceX96: slot0[0], tick: slot0[1], lpFee: slot0[3], meterTick: meter[2], meterWindow: meter[6] },
    crownVault: { vault: d.crownVault, curator: crownCurator, tickLower: crownLower, tickUpper: crownUpper, totalValue: crownValue },
    crown: await crown(client, d).catch(() => null),
  };
}

export async function seatAddresses(client: PublicClient, d: Deployment) {
  const n = await client.readContract({ ...arena(d), functionName: "seatCount" });
  if (n === 0n) return [];
  return client.multicall({
    allowFailure: false,
    contracts: Array.from({ length: Number(n) }, (_, i) => ({ ...arena(d), functionName: "seats", args: [BigInt(i)] }) as const),
  });
}

export async function seat(client: PublicClient, d: Deployment, address: Address) {
  const s = { address, abi: seatAbi } as const;
  const [curator, tickLower, tickUpper, liquidity, totalSupply, totalValue, fundedAt, lastRebalance, openedAt, isAgent, agentId, sc] =
    await client.multicall({
      allowFailure: false,
      contracts: [
        { ...s, functionName: "curator" },
        { ...s, functionName: "tickLower" },
        { ...s, functionName: "tickUpper" },
        { ...s, functionName: "liquidity" },
        { ...s, functionName: "totalSupply" },
        { ...s, functionName: "totalValue" },
        { ...s, functionName: "fundedAt" },
        { ...s, functionName: "lastRebalance" },
        { ...arena(d), functionName: "openedAt", args: [address] },
        { ...arena(d), functionName: "isAgentSeat", args: [address] },
        { ...arena(d), functionName: "agentOf", args: [address] },
        { ...scorer(d), functionName: "scoreN", args: [address, zeroAddress] },
      ],
    });
  return {
    seat: address,
    curator,
    tickLower,
    tickUpper,
    liquidity,
    totalSupply,
    totalValue,
    fundedAt,
    lastRebalance,
    openedAt,
    agentId: isAgent ? agentId : null,
    score: sc[0],
    scoreOk: sc[2],
  };
}

export type SeatInfo = Awaited<ReturnType<typeof seat>>;

export async function seats(client: PublicClient, d: Deployment) {
  const addrs = await seatAddresses(client, d);
  return Promise.all(addrs.map((a) => seat(client, d, a)));
}

export async function score(client: PublicClient, d: Deployment, seat: Address, other: Address = zeroAddress) {
  const [s, o, ok] = await client.readContract({ ...scorer(d), functionName: "scoreN", args: [seat, other] });
  return { seat: s, other: o, ok };
}

export async function vaultInfo(client: PublicClient, vault: Address) {
  const v = { address: vault, abi: vaultAbi } as const;
  const [totalValue, liquidity, tickLower, tickUpper, totalSupply, curator, idle0, idle1] = await client.multicall({
    allowFailure: false,
    contracts: [
      { ...v, functionName: "totalValue" },
      { ...v, functionName: "liquidity" },
      { ...v, functionName: "tickLower" },
      { ...v, functionName: "tickUpper" },
      { ...v, functionName: "totalSupply" },
      { ...v, functionName: "curator" },
      { ...v, functionName: "idle0" },
      { ...v, functionName: "idle1" },
    ],
  });
  return { vault, totalValue, liquidity, tickLower, tickUpper, totalSupply, curator, idle0, idle1 };
}

export async function driftBps(client: PublicClient, d: Deployment, vault: Address) {
  const v = { address: vault, abi: vaultAbi } as const;
  const [id, cap] = await client.multicall({
    allowFailure: false,
    contracts: [
      { ...v, functionName: "id" },
      { ...v, functionName: "MAX_DRIFT_BPS" },
    ],
  });
  const [[h], [s]] = await client.multicall({
    allowFailure: false,
    contracts: [
      { address: d.hook, abi: colosseoHookAbi, functionName: "closeState", args: [id] },
      { address: d.sepolia.uniswap.stateView, abi: stateViewAbi, functionName: "getSlot0", args: [id] },
    ],
  });
  const diff = s > h ? s - h : h - s;
  if (h === 0n || diff > h) return { bps: Infinity, cap: Number(cap) };
  const num = ((diff * (s + h) + h - 1n) / h) * 10_000n * 100n;
  return { bps: Number((num + h - 1n) / h) / 100, cap: Number(cap) };
}

export async function position(client: PublicClient, vault: Address, user: Address) {
  const v = { address: vault, abi: vaultAbi } as const;
  const [shares, totalSupply, totalValue] = await client.multicall({
    allowFailure: false,
    contracts: [
      { ...v, functionName: "balanceOf", args: [user] },
      { ...v, functionName: "totalSupply" },
      { ...v, functionName: "totalValue" },
    ],
  });
  return { vault, user, shares, totalSupply, totalValue, value: totalSupply === 0n ? 0n : (shares * totalValue) / totalSupply };
}

export async function balances(client: PublicClient, d: Deployment, user: Address) {
  const [eth, token0, token1] = await Promise.all([
    client.getBalance({ address: user }),
    client.readContract({ address: d.tokens.currency0, abi: vaultAbi, functionName: "balanceOf", args: [user] }),
    client.readContract({ address: d.tokens.currency1, abi: vaultAbi, functionName: "balanceOf", args: [user] }),
  ]);
  return { eth, token0, token1 };
}

export async function reputation(client: PublicClient, d: Deployment, agentId: bigint) {
  const tags = ["crowned", "reignBlocks", "evicted"] as const;
  const r = await Promise.all(
    tags.map((tag) =>
      client
        .readContract({
          address: d.sepolia.erc8004.reputation,
          abi: reputationRegistryAbi,
          functionName: "getSummary",
          args: [agentId, [d.arena], tag, ""],
        })
        .then(([count, value, decimals]) => ({ count, value, decimals }))
        .catch(() => null),
    ),
  );
  return { crowned: r[0], reignBlocks: r[1], evicted: r[2] };
}

export async function arenaDeployment(client: PublicClient, d: Deployment, key: PoolKey, label: string): Promise<Deployment | null> {
  const poolId = poolIdOf(key);
  const a = await client.readContract({ address: d.factory, abi: arenaFactoryAbi, functionName: "arenaOf", args: [poolId] });
  if (a === zeroAddress) return null;
  const [crownVault, scorer, namer, p] = await Promise.all([
    client.readContract({ address: a, abi: arenaAbi, functionName: "crownVault" }),
    client.readContract({ address: a, abi: arenaAbi, functionName: "scorer" }),
    client.readContract({ address: d.factory, abi: arenaFactoryAbi, functionName: "namerOf", args: [a] }),
    client.readContract({ address: a, abi: arenaAbi, functionName: "params" }),
  ]);
  const [seatSize, maxSeats, window, minAge, minReign, marginBps, minHalfWidth, perfBps] = p;
  const params = { ...d.params, seatSize, maxSeats, window, minAge, minReign, marginBps, minHalfWidth, perfBps };
  return { ...d, tokens: { ...d.tokens, currency0: key.currency0, currency1: key.currency1 }, poolKey: key, poolId, arena: a, crownVault, scorer, namer, arenaLabel: label, params };
}

export async function agent(client: PublicClient, d: Deployment, agentId: bigint) {
  const [nameBytes, wallet, resolver, seatOf, pin, tally, owner] = await client.multicall({
    contracts: [
      { ...namer(d), functionName: "nameOf", args: [agentId] },
      { ...namer(d), functionName: "walletOf", args: [agentId] },
      { ...namer(d), functionName: "resolverOf", args: [agentId] },
      { ...arena(d), functionName: "seatOfAgent", args: [agentId] },
      { ...arena(d), functionName: "mandateOf", args: [agentId] },
      { ...arena(d), functionName: "tallyOf", args: [agentId] },
      { address: d.sepolia.erc8004.identity, abi: identityRegistryAbi, functionName: "ownerOf", args: [agentId] },
    ],
  });
  const res = resolver.result ?? zeroAddress;
  const name = nameBytes.result && nameBytes.result !== "0x" ? dnsDecode(nameBytes.result) : null;
  const base = {
    agentId,
    owner: owner.result ?? null,
    wallet: wallet.result ?? null,
    resolver: res,
    entered: res !== zeroAddress,
    name,
    seat: seatOf.result && seatOf.result !== zeroAddress ? seatOf.result : null,
    mandatePin: pin.result ? { hash: pin.result[0], activeAt: pin.result[1] } : null,
    tally: tally.result ? { reigns: tally.result[0], reignBlocks: tally.result[1] } : null,
  };
  if (!name || !base.entered) return { ...base, addr: null, texts: {} as Record<string, string | null>, mandate: null, reputation: await reputation(client, d, agentId) };
  const [a, texts, mandate, rep] = await Promise.all([
    ensAddr(client, d, name),
    Promise.all(AGENT_KEYS.map(async (k) => [k, await ensText(client, d, name, k)] as const)),
    ensMandate(client, d, name),
    reputation(client, d, agentId),
  ]);
  return { ...base, addr: a?.addr ?? null, texts: Object.fromEntries(texts) as Record<string, string | null>, mandate, reputation: rep };
}

export type AgentInfo = Awaited<ReturnType<typeof agent>>;

export async function followVaultOf(client: PublicClient, d: Deployment, agentId: bigint) {
  const v = await client.readContract({ address: d.factory, abi: arenaFactoryAbi, functionName: "followVaultOf", args: [d.poolId, agentId] });
  return v === zeroAddress ? null : v;
}

export async function followVaults(client: PublicClient, d: Deployment, fromBlock: BlockNumber | BlockTag = d.deployBlock ?? "earliest") {
  const logs = await client.getContractEvents({
    address: d.factory,
    abi: arenaFactoryAbi,
    eventName: "FollowVaultCreated",
    args: { id: d.poolId },
    fromBlock,
  });
  return Promise.all(
    logs.map(async (l) => {
      const v = l.args.vault!;
      const [info, target, followed] = await Promise.all([
        vaultInfo(client, v),
        client.readContract({ address: v, abi: followVaultAbi, functionName: "target" }),
        client.readContract({ address: v, abi: followVaultAbi, functionName: "seat" }),
      ]);
      return { ...info, agentId: l.args.agentId!, target, seat: followed, block: l.blockNumber };
    }),
  );
}

export async function leaderboard(client: PublicClient, d: Deployment) {
  const [all, leaderSeat, p] = await Promise.all([
    seats(client, d),
    client.readContract({ ...arena(d), functionName: "leaderSeat" }),
    client.readContract({ ...arena(d), functionName: "params" }),
  ]);
  const margin = BigInt(p[5]) * 10n ** 14n;
  const rows = await Promise.all(
    all.map(async (s) => {
      const isLeader = s.seat === leaderSeat;
      const [meta, vs] = await Promise.all([
        s.agentId === null ? null : agent(client, d, s.agentId),
        !isLeader && leaderSeat !== zeroAddress ? score(client, d, s.seat, leaderSeat) : null,
      ]);
      return {
        ...s,
        isLeader,
        agent: meta,
        name: meta?.name ?? null,
        reigns: meta?.tally?.reigns ?? 0n,
        reignBlocks: meta?.tally?.reignBlocks ?? 0n,
        vsLeader: vs ? { ...vs, canClaim: vs.ok && vs.seat > vs.other + margin } : null,
      };
    }),
  );
  return rows
    .sort((a, b) => Number(b.scoreOk) - Number(a.scoreOk) || (b.score > a.score ? 1 : b.score < a.score ? -1 : 0))
    .map((r, i) => ({ rank: i + 1, ...r }));
}

export type LeaderboardRow = Awaited<ReturnType<typeof leaderboard>>[number];

export async function lpRecord(client: PublicClient, d: Deployment, lp: Address) {
  if (!d.lpNamer) return null;
  const [resolver, name] = await Promise.all([
    client.readContract({ address: d.lpNamer, abi: lpNamerAbi, functionName: "resolverOf", args: [lp] }),
    client.readContract({ address: d.lpNamer, abi: lpNamerAbi, functionName: "nameOf", args: [lp] }),
  ]);
  if (resolver === zeroAddress) return null;
  return { resolver, name, ens: dnsDecode(name) };
}
