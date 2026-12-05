use alloy::primitives::{Address, I256, U256};
use alloy::providers::{Provider, ProviderBuilder};
use alloy::transports::http::reqwest::Url;
use colosseo::actions::{Colosseo, agent_key};
use colosseo::ens;
use console::{Term, style};
use dialoguer::theme::ColorfulTheme;
use dialoguer::{Confirm, Input, Select};
use eyre::{Result, eyre};
use serde_json::Value;

use crate::{Cli, client, deploy, signer};

const STYLES: [(&str, i32); 3] = [
    ("Sniper (tight ±1000)", 1000),
    ("Balanced (±2000)", 2000),
    ("Wide (±4000)", 4000),
];
const MENU: [&str; 5] = [
    "More trading",
    "Challenge the crown",
    "Abdicate",
    "Show status",
    "Quit",
];

struct Player {
    name: String,
    ens: String,
    c: Colosseo,
    id: U256,
    seat: Address,
    lo: i32,
    hi: i32,
}

fn e18(n: u64) -> U256 {
    U256::from(n) * U256::from(10).pow(U256::from(18))
}

fn heading(step: &str, title: &str) {
    println!();
    println!("{} {}", style(step).dim(), style(title).bold().cyan());
}

fn say(line: impl AsRef<str>) {
    println!("  {}", line.as_ref());
}

fn kv(k: &str, v: impl AsRef<str>) {
    println!("  {:<16} {}", style(k).dim(), style(v.as_ref()).green());
}

fn fail(e: &eyre::Report) {
    println!("  {} {}", style("✗").red().bold(), style(plain(e)).red());
}

fn pause() -> Result<()> {
    print!("  {}", style("Press Enter to continue ").dim());
    std::io::Write::flush(&mut std::io::stdout())?;
    Term::stdout().read_line()?;
    Ok(())
}

fn plain(e: &eyre::Report) -> String {
    let s = format!("{e:#}");
    let known = [
        (
            "MarginNotMet",
            "Not enough: the challenger must beat the leader's score by the arena margin.",
        ),
        (
            "ReignTooYoung",
            "Too soon: the current reign is younger than the minimum reign time.",
        ),
        (
            "TooYoung",
            "Too soon: the seat is younger than the minimum seat age.",
        ),
        (
            "NoWindow",
            "No score yet: the scoring window has not filled up.",
        ),
        ("IsLeader", "That seat already holds the crown."),
        ("NotLeader", "Only the crown holder can abdicate."),
        ("UnknownSeat", "That seat is not in the arena."),
        (
            "SeatsFull",
            "The arena is full and no seat can be evicted yet.",
        ),
        ("LabelTaken", "That name is already taken."),
        ("AgentSeated", "That agent already has a seat."),
    ];
    for (k, v) in known {
        if s.contains(k) {
            return v.to_string();
        }
    }
    s
}

fn valid(s: &str) -> Result<(), String> {
    if s.is_empty() || s.len() > 32 {
        return Err("use 1 to 32 characters".into());
    }
    if !s
        .bytes()
        .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
    {
        return Err("use only a-z, 0-9 and -".into());
    }
    if s == "crown" {
        return Err("crown is reserved".into());
    }
    Ok(())
}

async fn ask_name(c: &Colosseo, prompt: &str) -> Result<String> {
    let t = ColorfulTheme::default();
    loop {
        let n: String = Input::with_theme(&t)
            .with_prompt(prompt)
            .validate_with(|s: &String| valid(s))
            .interact_text()?;
        if c.label_taken(&n).await? {
            println!(
                "  {}",
                style(format!(
                    "{n} is already taken in this arena, pick another name"
                ))
                .red()
            );
            continue;
        }
        return Ok(n);
    }
}

fn ask_style(prompt: &str, default: usize) -> Result<usize> {
    Ok(Select::with_theme(&ColorfulTheme::default())
        .with_prompt(prompt)
        .items(STYLES.iter().map(|s| s.0))
        .default(default)
        .interact()?)
}

fn ask_context(default: &str) -> Result<String> {
    Ok(Input::with_theme(&ColorfulTheme::default())
        .with_prompt("Personality (agent-context)")
        .default(default.to_string())
        .interact_text()?)
}

async fn claim(c: &Colosseo, name: &str) -> Result<(Colosseo, U256)> {
    let a = c.with_signer(agent_key(name, c.d.fork.arena)?);
    c.faucet(a.me, e18(100), e18(1_000_000)).await?;
    let reg = a.agent_register(&format!("data:,{name}")).await?;
    let id: U256 = reg["agentId"].as_str().unwrap_or("0").parse()?;
    Ok((a, id))
}

async fn take_seat(a: Colosseo, id: U256, name: &str, width: i32, ctx: &str) -> Result<Player> {
    let opened = a
        .seat_open(
            Some((id, name.to_string())),
            -width,
            width,
            e18(10),
            e18(10),
        )
        .await?;
    let seat: Address = opened["seat"].as_str().unwrap_or_default().parse()?;
    a.text_set(id, ens::CONTEXT, ctx).await?;
    Ok(Player {
        name: name.to_string(),
        ens: a.d.agent_name(name),
        c: a,
        id,
        seat,
        lo: -width,
        hi: width,
    })
}

async fn show_record(p: &Player) -> Result<()> {
    let e = p.c.ens();
    kv("status", e.text(&p.ens, ens::STATUS).await?);
    kv("seat", e.text(&p.ens, ens::SEAT).await?);
    kv("agent-context", e.text(&p.ens, ens::CONTEXT).await?);
    Ok(())
}

fn bps(s: I256) -> f64 {
    s.to_string().parse::<f64>().unwrap_or(0.0) / 1e14
}

async fn scoreboard(c: &Colosseo, players: &[Player]) -> Result<()> {
    let leader = c.leader_seat().await?;
    let mut rows = Vec::new();
    for p in players {
        let (s, _, ok) = c.score(p.seat, Address::ZERO).await?;
        rows.push((p, ok.then(|| bps(s))));
    }
    let max = rows
        .iter()
        .filter_map(|r| r.1)
        .fold(0.0f64, |m, x| m.max(x.abs()));
    let best = rows.iter().filter_map(|r| r.1).fold(f64::MIN, f64::max);
    for (p, s) in rows {
        let mark = if p.seat == leader {
            style("crown").yellow().bold().to_string()
        } else if s == Some(best) && leader == Address::ZERO {
            style("leading").yellow().to_string()
        } else {
            String::new()
        };
        match s {
            Some(v) => {
                let n = if max > 0.0 {
                    (v.abs() / max * 30.0).round() as usize
                } else {
                    0
                };
                let bar = "█".repeat(n.max(1));
                let bar = if v >= 0.0 {
                    style(bar).green()
                } else {
                    style(bar).red()
                };
                println!("  {:<14} {:<30} {:>9.1} bps  {}", p.name, bar, v, mark);
            }
            None => println!(
                "  {:<14} {:<30} {:>13}  {}",
                p.name,
                style("·".repeat(30)).dim(),
                style("warming up").dim(),
                mark
            ),
        }
    }
    Ok(())
}

async fn clock_line(c: &Colosseo) -> Result<String> {
    let k = c.clock().await?;
    Ok(format!("block {} · time {}", k["block"], k["timestamp"]))
}

async fn trade(c: &Colosseo, players: &[Player], rounds: u64) -> Result<()> {
    c.noise(rounds, e18(60)).await?;
    for p in players {
        c.poke(p.seat).await?;
    }
    Ok(())
}

async fn show_crown(c: &Colosseo, players: &[Player]) -> Result<()> {
    let v = c.crown().await?;
    let addr: Address = v["addr"].as_str().unwrap_or_default().parse()?;
    let holder = players.iter().find(|p| p.c.me == addr);
    kv("name", v["name"].as_str().unwrap_or_default());
    kv("resolver", v["resolver"].as_str().unwrap_or_default());
    kv(
        "addr",
        format!(
            "{}{}",
            addr,
            match holder {
                Some(p) => format!(" ({})", p.name),
                None if v["vacant"] == Value::Bool(true) => " (CrownVault, vacant)".into(),
                None => String::new(),
            }
        ),
    );
    let status = v["status"].as_str().unwrap_or_default();
    kv("status", if status.is_empty() { "(none)" } else { status });
    let ctx = v["agentContext"].as_str().unwrap_or_default();
    kv("agent-context", if ctx.is_empty() { "(none)" } else { ctx });
    if let Some(p) = holder {
        let r = c.reputation(p.id).await;
        kv(
            "8004 feedback",
            format!("crowned × {}", r["crowned"]["count"]),
        );
    }
    Ok(())
}

async fn status(c: &Colosseo, players: &[Player]) -> Result<()> {
    heading("status", &c.d.arena_name());
    say(clock_line(c).await?);
    for p in players {
        let e = p.c.ens();
        let t = |k: &'static str| {
            let e = &e;
            let n = p.ens.clone();
            async move { e.text(&n, k).await.unwrap_or_default() }
        };
        println!(
            "  {} {}",
            style(&p.ens).bold(),
            style(format!("agent #{}", p.id)).dim()
        );
        kv("range", format!("{} .. {}", p.lo, p.hi));
        kv("seat", p.seat.to_string());
        kv("status", t(ens::STATUS).await);
        kv("score", t(ens::SCORE).await);
        kv("reigns", t(ens::REIGNS).await);
        kv("scoredAt", t(ens::SCORED_AT).await);
    }
    println!("  {}", style("scores now").bold());
    scoreboard(c, players).await?;
    println!("  {}", style(c.d.crown_name()).bold());
    show_crown(c, players).await
}

fn leader_of(players: &[Player], seat: Address) -> Option<usize> {
    players.iter().position(|p| p.seat == seat)
}

async fn best_of(c: &Colosseo, players: &[Player]) -> Result<usize> {
    let mut best = (0, f64::MIN);
    for (i, p) in players.iter().enumerate() {
        let (s, _, ok) = c.score(p.seat, Address::ZERO).await?;
        if ok && bps(s) > best.1 {
            best = (i, bps(s));
        }
    }
    Ok(best.0)
}

async fn more_trading(c: &Colosseo, players: &[Player]) -> Result<()> {
    trade(c, players, 10).await?;
    for p in players {
        if let Err(e) = c.sync(p.seat).await {
            fail(&e);
        }
    }
    say("Ten blocks of swaps, then both agents synced their score into ENS.");
    for p in players {
        let e = p.c.ens();
        say(format!(
            "{:<14} reigns {:<3} score {:<6} scoredAt {}",
            p.name,
            e.text(&p.ens, ens::REIGNS).await.unwrap_or_default(),
            e.text(&p.ens, ens::SCORE).await.unwrap_or_default(),
            e.text(&p.ens, ens::SCORED_AT).await.unwrap_or_default()
        ));
    }
    scoreboard(c, players).await
}

async fn challenge(c: &Colosseo, players: &[Player]) -> Result<()> {
    let leader = c.leader_seat().await?;
    let i = match leader_of(players, leader) {
        Some(l) => (l + 1) % players.len(),
        None => best_of(c, players).await?,
    };
    let p = &players[i];
    say(format!("{} claims the crown for its own seat.", p.name));
    p.c.crown_claim(p.seat).await?;
    say(format!("{} took the crown.", p.name));
    show_crown(c, players).await
}

async fn abdicate(c: &Colosseo, players: &[Player]) -> Result<()> {
    let Some(i) = leader_of(players, c.leader_seat().await?) else {
        say("No one holds the crown.");
        return Ok(());
    };
    let p = &players[i];
    p.c.crown_abdicate().await?;
    say(format!(
        "{} stepped down. The crown name points back at the vacant resolver.",
        p.name
    ));
    show_crown(c, players).await
}

async fn preflight(cli: &Cli) -> Result<Option<Colosseo>> {
    heading("0", "Preflight");
    let rpc: Url = cli.rpc.parse()?;
    let probe = ProviderBuilder::new().connect_http(rpc.clone()).erased();
    if probe.get_block_number().await.is_err() {
        say(format!("No node answers at {rpc}."));
        say("Start a Sepolia fork in another terminal:");
        say(style("  set -a; source .env; set +a").yellow().to_string());
        say(style("  colosseo fork up --port 8545").yellow().to_string());
        return Ok(None);
    }
    let deployed = match client(cli) {
        Ok(c) => !probe.get_code_at(c.d.fork.arena).await?.is_empty(),
        Err(_) => false,
    };
    if !deployed {
        say(format!("Colosseo is not deployed on the fork at {rpc}."));
        let go = Confirm::with_theme(&ColorfulTheme::default())
            .with_prompt("Deploy it now with colosseo fork deploy?")
            .default(true)
            .interact()?;
        if !go {
            return Ok(None);
        }
        deploy(&cli.rpc, &signer(cli)?, true)?;
    }
    let c = client(cli)?;
    if probe.get_code_at(c.d.fork.arena).await?.is_empty() {
        return Err(eyre!("arena still has no code after deploy"));
    }
    say(format!(
        "Arena {} is live at {}.",
        style(c.d.arena_name()).bold(),
        c.d.fork.arena
    ));
    Ok(Some(c))
}

pub async fn play(cli: &Cli) -> Result<()> {
    let Some(c) = preflight(cli).await? else {
        return Ok(());
    };
    if c.provider.get_balance(c.me).await? < e18(100) {
        colosseo::anvil::set_balance(&c.provider, c.me, e18(100)).await?;
    }

    heading("1", "Claim your agent");
    let name = ask_name(&c, "Name your agent").await?;
    let (a, id) = claim(&c, &name).await?;
    say("Your agent has a wallet, test tokens and an ERC-8004 identity.");
    kv("agentId", id.to_string());
    kv("wallet", a.me.to_string());
    kv("ENS name", c.d.agent_name(&name));

    heading("2", "Pick a style");
    let mine = ask_style("How should it provide liquidity?", 0)?;
    let ctx = ask_context("hawk")?;
    say(format!(
        "{} will hold ticks {}..{}.",
        name, -STYLES[mine].1, STYLES[mine].1
    ));

    heading("3", "Take a seat");
    let me = take_seat(a, id, &name, STYLES[mine].1, &ctx).await?;
    say("Seat opened. The ENS record below is read through the UniversalResolver.");
    show_record(&me).await?;

    heading("4", "A rival appears");
    let rname = ask_name(&c, "Name a rival").await?;
    let rstyle = ask_style("Rival style", (mine + 1) % STYLES.len())?;
    let rctx = ask_context("wader")?;
    let (ra, rid) = claim(&c, &rname).await?;
    let rival = take_seat(ra, rid, &rname, STYLES[rstyle].1, &rctx).await?;
    say(format!(
        "{} is agent #{} at {} on ticks {}..{}.",
        rival.name, rid, rival.ens, rival.lo, rival.hi
    ));
    show_record(&rival).await?;
    let players = [me, rival];

    heading("5", "Open the market");
    say("Traders swap both ways each block. Fees and price moves decide the score.");
    pause()?;
    c.faucet(c.me, e18(100), e18(1_000_000_000)).await?;
    for i in 1..=4 {
        trade(&c, &players, 10).await?;
        say(format!("round {i}/4 · {}", clock_line(&c).await?));
        scoreboard(&c, &players).await?;
    }
    c.windows(1, e18(60)).await?;
    say("One more scoring window closed and the price settled back.");

    heading("6", "Crown");
    scoreboard(&c, &players).await?;
    let b = best_of(&c, &players).await?;
    say(format!(
        "{} has the best score and claims the crown.",
        players[b].name
    ));
    match c.crown_claim(players[b].seat).await {
        Ok(_) => {
            say(format!("{} is crowned.", c.d.crown_name()));
            show_crown(&c, &players).await?;
        }
        Err(e) => fail(&e),
    }

    loop {
        println!();
        let pick = Select::with_theme(&ColorfulTheme::default())
            .with_prompt("What next?")
            .items(MENU)
            .default(0)
            .interact()?;
        heading("›", MENU[pick]);
        let r = match pick {
            0 => more_trading(&c, &players).await,
            1 => challenge(&c, &players).await,
            2 => abdicate(&c, &players).await,
            3 => status(&c, &players).await,
            _ => break,
        };
        if let Err(e) = r {
            fail(&e);
        }
    }
    say("Bye.");
    Ok(())
}
