mod play;

use std::path::PathBuf;
use std::process::Command;

use alloy::primitives::Address;
use alloy::signers::local::coins_bip39::English;
use alloy::signers::local::{MnemonicBuilder, PrivateKeySigner};
use alloy::transports::http::reqwest::Url;
use clap::{Args, Parser, Subcommand};
use colosseo::actions::{self, Colosseo};
use colosseo::deployment::{Deployment, parse_u256, repo_root};
use eyre::{Result, WrapErr, eyre};
use serde_json::{Value, json};

const REF: &str = "deployments/base-sepolia.json";
const FORK_OUT: &str = "deployments/fork.json";
const ANVIL_MNEMONIC: &str = "test test test test test test test test test test test junk";

#[derive(Parser)]
#[command(
    name = "colosseo",
    about = "Drive a Colosseo arena on a local Base Sepolia fork"
)]
struct Cli {
    #[arg(
        long,
        global = true,
        env = "COLOSSEO_RPC",
        default_value = "http://127.0.0.1:8545"
    )]
    rpc: String,
    #[arg(long, global = true, env = "PRIVATE_KEY", hide_env_values = true)]
    key: Option<String>,
    #[arg(long, global = true)]
    anvil_account: Option<u32>,
    #[arg(long, global = true, default_value = FORK_OUT)]
    deployment: PathBuf,
    #[arg(long, global = true)]
    json: bool,
    #[command(subcommand)]
    cmd: Cmd,
}

#[derive(Subcommand)]
enum Cmd {
    #[command(subcommand)]
    Fork(ForkCmd),
    Faucet {
        address: Address,
        #[arg(long, default_value = "100e18")]
        eth: String,
        #[arg(long, default_value = "1e24")]
        amount: String,
    },
    #[command(subcommand)]
    Agent(AgentCmd),
    #[command(subcommand)]
    Seat(SeatCmd),
    #[command(subcommand)]
    Mandate(MandateCmd),
    #[command(subcommand)]
    Text(TextCmd),
    Noise {
        #[arg(long, default_value_t = 10)]
        rounds: u64,
        #[arg(long, default_value = "6e19")]
        amount: String,
    },
    Align,
    #[command(subcommand)]
    Time(TimeCmd),
    Mine {
        #[arg(default_value_t = 1)]
        n: u64,
    },
    Poke {
        seat: Address,
    },
    #[command(subcommand)]
    Crown(CrownCmd),
    Sync {
        seat: Address,
    },
    #[command(subcommand)]
    Follow(FollowCmd),
    Status,
    Demo,
    Play,
}

#[derive(Subcommand)]
enum ForkCmd {
    Up {
        #[arg(
            long,
            env = "BASE_SEPOLIA_RPC_URL",
            default_value = "https://sepolia.base.org"
        )]
        fork_url: String,
        #[arg(long, default_value_t = 8545)]
        port: u16,
        #[arg(long)]
        hardfork: Option<String>,
        #[arg(long)]
        fork_block: Option<u64>,
    },
    Deploy,
}

#[derive(Subcommand)]
enum AgentCmd {
    Register { uri: String },
}

#[derive(Args)]
struct Range {
    #[arg(long, allow_hyphen_values = true)]
    lo: i32,
    #[arg(long, allow_hyphen_values = true)]
    hi: i32,
}

#[derive(Subcommand)]
enum SeatCmd {
    Open {
        #[arg(long, requires = "label")]
        agent: Option<String>,
        #[arg(long, requires = "agent")]
        label: Option<String>,
        #[command(flatten)]
        range: Range,
        #[arg(long, default_value = "1e19")]
        amt0: String,
        #[arg(long, default_value = "1e19")]
        amt1: String,
    },
    Rebalance {
        seat: Address,
        #[command(flatten)]
        range: Range,
    },
    Close {
        seat: Address,
    },
}

#[derive(Subcommand)]
enum MandateCmd {
    Set {
        #[arg(long)]
        agent: String,
        #[arg(long, default_value_t = 0, allow_hyphen_values = true)]
        min_width: i32,
        #[arg(long, default_value_t = 0, allow_hyphen_values = true)]
        max_width: i32,
        #[arg(long, default_value_t = 0, allow_hyphen_values = true)]
        max_tick_shift: i32,
        #[arg(long, default_value_t = 0)]
        max_rebalances: u8,
        #[arg(long, default_value_t = 0)]
        min_interval: u32,
        #[arg(long, default_value_t = 0)]
        epoch_length: u32,
    },
    Adopt {
        agent: String,
    },
}

#[derive(Subcommand)]
enum TextCmd {
    Set {
        #[arg(long)]
        agent: String,
        #[arg(value_name = "KEY")]
        record: String,
        value: String,
    },
}

#[derive(Subcommand)]
enum TimeCmd {
    Skip { secs: u64 },
}

#[derive(Subcommand)]
enum CrownCmd {
    Claim { seat: Address },
    Abdicate,
}

#[derive(Subcommand)]
enum FollowCmd {
    Create {
        #[arg(long)]
        agent: String,
    },
    Sync {
        vault: Address,
    },
}

fn signer(cli: &Cli) -> Result<PrivateKeySigner> {
    if let Some(n) = cli.anvil_account {
        return Ok(MnemonicBuilder::<English>::default()
            .phrase(ANVIL_MNEMONIC)
            .index(n)?
            .build()?);
    }
    match &cli.key {
        Some(k) => k.trim().parse().wrap_err("invalid private key"),
        None => Ok(MnemonicBuilder::<English>::default()
            .phrase(ANVIL_MNEMONIC)
            .index(0)?
            .build()?),
    }
}

fn client(cli: &Cli) -> Result<Colosseo> {
    let root = repo_root()?;
    let path = if cli.deployment.is_absolute() {
        cli.deployment.clone()
    } else {
        root.join(&cli.deployment)
    };
    let d = Deployment::load(&path, &root.join(REF))?;
    let rpc: Url = cli.rpc.parse()?;
    Ok(Colosseo::new(rpc, signer(cli)?, d))
}

fn print(json_mode: bool, v: &Value) {
    if json_mode {
        println!("{v}");
    } else {
        human(v, 0);
    }
}

fn human(v: &Value, depth: usize) {
    let pad = "  ".repeat(depth);
    match v {
        Value::Object(m) => {
            for (k, x) in m {
                match x {
                    Value::Object(_) | Value::Array(_) if !is_empty(x) => {
                        println!("{pad}{k}:");
                        human(x, depth + 1);
                    }
                    _ => println!("{pad}{k}: {}", scalar(x)),
                }
            }
        }
        Value::Array(a) => {
            for (i, x) in a.iter().enumerate() {
                println!("{pad}[{i}]");
                human(x, depth + 1);
            }
        }
        x => println!("{pad}{}", scalar(x)),
    }
}

fn is_empty(v: &Value) -> bool {
    match v {
        Value::Object(m) => m.is_empty(),
        Value::Array(a) => a.is_empty(),
        _ => false,
    }
}

fn scalar(v: &Value) -> String {
    match v {
        Value::String(s) => s.clone(),
        Value::Null => "-".into(),
        x => x.to_string(),
    }
}

fn deploy(rpc: &str, key: &PrivateKeySigner, quiet: bool) -> Result<()> {
    let mut c = Command::new("forge");
    c.current_dir(repo_root()?)
        .args([
            "script",
            "script/Deploy.s.sol",
            "--rpc-url",
            rpc,
            "--broadcast",
        ])
        .env("PRIVATE_KEY", key.to_bytes().to_string())
        .env("REF", REF)
        .env("DEPLOY_OUT", FORK_OUT);
    if quiet {
        c.stdout(std::process::Stdio::null());
    }
    run(c)?;
    Ok(())
}

fn run(mut cmd: Command) -> Result<Value> {
    let status = cmd.status()?;
    if !status.success() {
        return Err(eyre!("command exited with {status}"));
    }
    Ok(json!({ "ok": true }))
}

#[tokio::main]
async fn main() {
    let cli = Cli::parse();
    let json_mode = cli.json;
    if let Err(e) = dispatch(cli).await {
        if json_mode {
            println!("{}", json!({ "error": format!("{e:#}") }));
        } else {
            eprintln!("error: {e:#}");
        }
        std::process::exit(1);
    }
}

async fn dispatch(cli: Cli) -> Result<()> {
    let j = cli.json;
    let out = match &cli.cmd {
        Cmd::Fork(ForkCmd::Up {
            fork_url,
            port,
            hardfork,
            fork_block,
        }) => {
            let mut c = Command::new("anvil");
            c.args([
                "--fork-url",
                fork_url,
                "--port",
                &port.to_string(),
                "--chain-id",
                "9984532",
            ]);
            if let Some(h) = hardfork {
                c.args(["--hardfork", h]);
            }
            if let Some(b) = fork_block {
                c.args(["--fork-block-number", &b.to_string()]);
            }
            run(c)?
        }
        Cmd::Fork(ForkCmd::Deploy) => {
            let root = repo_root()?;
            deploy(&cli.rpc, &signer(&cli)?, j)?;
            let d: Value = serde_json::from_str(&std::fs::read_to_string(root.join(FORK_OUT))?)?;
            json!({ "ok": true, "deployment": d })
        }
        Cmd::Faucet {
            address,
            eth,
            amount,
        } => {
            client(&cli)?
                .faucet(*address, parse_u256(eth)?, parse_u256(amount)?)
                .await?
        }
        Cmd::Agent(AgentCmd::Register { uri }) => client(&cli)?.agent_register(uri).await?,
        Cmd::Seat(SeatCmd::Open {
            agent,
            label,
            range,
            amt0,
            amt1,
        }) => {
            let agent = match (agent, label) {
                (Some(a), Some(l)) => Some((parse_u256(a)?, l.clone())),
                _ => None,
            };
            client(&cli)?
                .seat_open(
                    agent,
                    range.lo,
                    range.hi,
                    parse_u256(amt0)?,
                    parse_u256(amt1)?,
                )
                .await?
        }
        Cmd::Seat(SeatCmd::Rebalance { seat, range }) => {
            client(&cli)?
                .seat_rebalance(*seat, range.lo, range.hi)
                .await?
        }
        Cmd::Seat(SeatCmd::Close { seat }) => client(&cli)?.seat_close(*seat).await?,
        Cmd::Mandate(MandateCmd::Set {
            agent,
            min_width,
            max_width,
            max_tick_shift,
            max_rebalances,
            min_interval,
            epoch_length,
        }) => {
            let m = actions::mandate(
                *min_width,
                *max_width,
                *max_tick_shift,
                *max_rebalances,
                *min_interval,
                *epoch_length,
            )?;
            client(&cli)?.mandate_set(parse_u256(agent)?, m).await?
        }
        Cmd::Mandate(MandateCmd::Adopt { agent }) => {
            client(&cli)?.mandate_adopt(parse_u256(agent)?).await?
        }
        Cmd::Text(TextCmd::Set {
            agent,
            record,
            value,
        }) => {
            client(&cli)?
                .text_set(parse_u256(agent)?, record, value)
                .await?
        }
        Cmd::Noise { rounds, amount } => client(&cli)?.noise(*rounds, parse_u256(amount)?).await?,
        Cmd::Align => client(&cli)?.align().await?,
        Cmd::Time(TimeCmd::Skip { secs }) => client(&cli)?.time_skip(*secs).await?,
        Cmd::Mine { n } => client(&cli)?.mine(*n).await?,
        Cmd::Poke { seat } => client(&cli)?.poke(*seat).await?,
        Cmd::Crown(CrownCmd::Claim { seat }) => client(&cli)?.crown_claim(*seat).await?,
        Cmd::Crown(CrownCmd::Abdicate) => client(&cli)?.crown_abdicate().await?,
        Cmd::Sync { seat } => client(&cli)?.sync(*seat).await?,
        Cmd::Follow(FollowCmd::Create { agent }) => {
            client(&cli)?.follow_create(parse_u256(agent)?).await?
        }
        Cmd::Follow(FollowCmd::Sync { vault }) => client(&cli)?.follow_sync(*vault).await?,
        Cmd::Status => client(&cli)?.status().await?,
        Cmd::Play => return play::play(&cli).await,
        Cmd::Demo => {
            let c = client(&cli)?;
            actions::demo(&c, |phase, v| {
                if j {
                    println!("{}", json!({ "phase": phase, "data": v }));
                } else {
                    println!("== {phase}");
                    human(&v, 1);
                }
            })
            .await?;
            json!({ "phase": "done", "ok": true })
        }
    };
    print(j, &out);
    Ok(())
}
