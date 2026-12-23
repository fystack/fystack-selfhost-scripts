# Fystack self-hosted

Scripts to run the Fystack Community edition on your own machine with Docker Compose. Fystack is a crypto custody platform: you create wallets, receive deposits and send withdrawals. The keys of MPC wallets are split across nodes that you run.

The Community edition is free, needs no license key, and supports EVM networks and TRON.

> [!WARNING]
> This setup is for testing. The config templates contain passwords and keys that anyone can read in this repository, and all three key shares sit on one machine. Do not use it to hold real funds. For a production deployment, [talk to us](https://t.me/+IsRhPyWuOFxmNmM9).

![Fystack sign-in page](images/sign-in.png)

## Quick start

You need Docker with Compose v2, Bash, `jq`, `curl` and `openssl`, on a machine with 4 vCPUs and 4 GB of RAM. Linux and macOS work as they are. On Windows, use [WSL2](#windows).

```bash
git clone https://github.com/fystack/fystack-selfhost-scripts.git
cd fystack-selfhost-scripts
cp config.yaml.template config.yaml
cp config.indexer.yaml.template config.indexer.yaml
./fystack-ignite.sh
```

The first start takes a few minutes: Docker downloads the images, then the MPC nodes prepare their key material. When the script prints its summary, open <http://localhost:8015/auth/sign-up> and create an account. There is no default login. Email is off, so you do not have to verify your address.

You start with three testnets: Ethereum Sepolia, Base Sepolia and TRON Shasta.

> [!IMPORTANT]
> Two commands can cost you your wallets:
>
> - `docker compose down` deletes the database. Use `docker compose stop`.
> - `./fystack-ignite.sh` without `--skip-setup`, after the first start, replaces the MPC node passwords. The nodes can then no longer open their key shares.

## How it works

![Architecture: the browser talks to the UI and the Apex API; Apex and the indexer reach the MPC nodes and each other over NATS](images/architecture.png)

- **Apex** is the API. It stores wallets and transactions, sends transactions to the networks, and watches EVM networks for deposits.
- **MPC nodes** ([mpcium](https://github.com/fystack/mpcium)) each hold one share of every MPC wallet's key. They create keys and sign together, and the full key never exists in one place.
- **The indexer** ([multichain-indexer](https://github.com/fystack/multichain-indexer)) reads TRON blocks and reports deposits to Apex.
- **NATS** carries messages between Apex, the indexer and the nodes. **Consul** tracks which nodes are online.

With the default settings, all three nodes must be online to sign. If you lose one node's data, the wallets it helped create can no longer send funds.

| Service | Address |
| --- | --- |
| UI | <http://localhost:8015> |
| API | <http://localhost:8150> |
| PostgreSQL | `localhost:5433` |
| Redis | `localhost:6380` |
| NATS | `localhost:4223`, monitoring on <http://localhost:8223> |
| Consul | <http://localhost:8501> |
| MPC nodes | `localhost:8080`, `8081`, `8082` |

Every port listens on `127.0.0.1` only.

## Daily use

| Task | Command |
| --- | --- |
| Stop | `docker compose stop` |
| Start again | `./fystack-ignite.sh --skip-setup` |
| Check status | `docker compose ps` |
| Follow the API logs | `docker compose logs -f apex` |
| Follow a node's logs | `docker compose logs -f mpcium0` |

To check that wallet creation works, run `./e2e/create-wallet.sh`. It signs up a test user, creates a workspace and an MPC wallet, and waits until the nodes have made the keys. The test user's password is in the script, so run it only on a local setup, and only once per database.

### Back up

Keep these together. A database without the matching key shares cannot sign.

- The database: `docker exec postgres_fystack pg_dump -U postgres custody > custody.sql`
- `config.yaml` and `node-configs/`
- The Docker volumes `dev_mpcium-node0-db`, `dev_mpcium-node1-db` and `dev_mpcium-node2-db`, copied while the nodes are stopped

### Update

Read the [changelog](CHANGELOG.md), back up, change the image tags in `docker-compose.yaml`, then run:

```bash
docker compose pull migrate apex fystack-ui-community multichain-indexer mpcium0 mpcium1 mpcium2
docker compose up -d
```

Name the services as shown. A plain `docker compose pull` can also fetch a new major version of PostgreSQL, which cannot read the existing database.

## Configuration

Settings are in `config.yaml`. After a change, run `docker compose restart apex`.

- **Prices** come from Binance and need no API key. Binance blocks some countries, including the US; the template has an alternative address. For tokens Binance does not list, add a [CoinMarketCap](https://pro.coinmarketcap.com/login/) key under `price_providers`.
- **Email** is off. To turn it on, list a provider under `email.providers` and fill in its section.
- **Google sign-in** needs your own `client_id` and `client_secret` under `oauth2.google`. Leave the placeholders if you do not use it: Apex does not start with an empty secret.

### Add a network

This example adds BNB testnet.

1. In `.env`, list every network you want in the database:

   ```bash
   SEED_NETWORKS=ETHER_SEPOLIA_TESTNET,BASE_SEPOLIA_TESTNET,TRON_SHASTA_TESTNET,BSC_TESTNET
   ```

2. In `config.yaml`, add the same code under `networks`:

   ```yaml
   BSC_TESTNET:
     enabled: true
     wss_enabled: true
     providers:
       - name: "publicnode"
         http: "https://bsc-testnet-rpc.publicnode.com"
         wss: "wss://bsc-testnet-rpc.publicnode.com"
   ```

3. Apply it:

   ```bash
   docker compose up -d --force-recreate migrate apex
   ```

| | Codes |
| --- | --- |
| Testnets | `ETHER_SEPOLIA_TESTNET`, `BASE_SEPOLIA_TESTNET`, `POLYGON_TESTNET`, `BSC_TESTNET`, `TRON_SHASTA_TESTNET` |
| Mainnets | `ETHEREUM_MAINNET`, `BASE_MAINNET`, `POLYGON_MAINNET`, `BSC_MAINNET`, `TRON_MAINNET` |

TRON mainnet also needs an entry in `config.indexer.yaml`, or deposits are not detected. Copy the `tron_testnet` block to `tron_mainnet`, use a mainnet node URL, and set `network_id: "1c149355-0d62-4364-9a83-f21915bff50a"` and `internal_code: "TRON_MAINNET"`. Then set `CHAINS=tron_testnet,tron_mainnet` in `.env` and run `docker compose up -d --force-recreate multichain-indexer`.

### Run behind a reverse proxy

1. In `.env`, set the public address of the API:

   ```bash
   API_BASE_URL=https://api.example.com
   ```

2. In `config.yaml`, replace `http://localhost:8015` with the public address of the UI under `app`, `cors` and `webauthn`. `webauthn.rp_id` is the domain alone, such as `app.example.com`.
3. List your proxy's address under `http.trusted_proxy_cidrs`. Otherwise all users share one rate limit.
4. Apply it:

   ```bash
   docker compose up -d --force-recreate apex fystack-ui-community
   ```

## Community and paid plans

Community includes wallets, deposits, withdrawals, approvals, sweeps, gas station, API keys and the audit log.

Paid self-hosted plans add bridge, alerts, analytics, custom roles, policies, transaction screening (KYT), the transaction authorizer, TRON staking and fee saving, and support for Solana, Stellar and Bitcoin.

In the Community UI, a paid page shows what the feature does and which plan has it:

![The Analytics page in the Community edition](images/paid-feature.png)

## Windows

Run everything inside WSL2, not PowerShell.

1. In PowerShell as administrator, run `wsl --install`, then restart.
2. Install [Docker Desktop](https://www.docker.com/products/docker-desktop/) and turn on your distribution under **Settings > Resources > WSL Integration**.
3. In the WSL terminal, run `sudo apt update && sudo apt install -y jq curl openssl`, then follow the [quick start](#quick-start).

## Help

- Ask in the [Fystack Telegram group](https://t.me/+IsRhPyWuOFxmNmM9).
- Watch the [setup video](https://www.youtube.com/watch?v=AjY9t7orbs4). It shows an older version, so some paths and steps differ.
- Report a problem in [GitHub issues](https://github.com/fystack/fystack-selfhost-scripts/issues).
