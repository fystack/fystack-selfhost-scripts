# Fystack self-hosted

Scripts to run the Fystack Community edition on your own machine with Docker Compose. Fystack is a crypto custody platform: you create wallets, receive deposits and send withdrawals. The keys of MPC wallets are split across nodes that you run.

The Community edition is free, needs no license key, and supports EVM networks and TRON.

Full documentation: [selfhost.fystack.io/docs](https://selfhost.fystack.io/docs).

> [!WARNING]
> This setup is for testing. The config templates contain passwords and keys that anyone can read in this repository, and all three key shares sit on one machine. Do not use it to hold real funds. For a production deployment, [talk to us](https://t.me/+IsRhPyWuOFxmNmM9).

| Sign in | A paid feature in the Community edition |
| --- | --- |
| ![Fystack sign-in page](images/sign-in.png) | ![The Analytics page in the Community edition](images/paid-feature.png) |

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

Ethereum Sepolia, Base Sepolia and TRON Shasta work right away, with nothing to configure. To test a deposit, get free coins from a testnet faucet and send them to your wallet's address.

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
| Start again | `./fystack-ignite.sh` |
| Check status | `docker compose ps` |
| Follow the API logs | `docker compose logs -f apex` |
| Follow a node's logs | `docker compose logs -f mpcium0` |

To check that wallet creation works, run `./e2e/create-wallet.sh`. It signs up a test user, creates a workspace and an MPC wallet, and waits until the nodes have made the keys. The test user's password is in the script, so run it only on a local setup, and only once per database.

### Your data

Wallets, key shares and settings are in Docker volumes, `config.yaml` and `node-configs/`. They survive `docker compose down`, restarts and updates.

> [!WARNING]
> `docker compose down -v` deletes the volumes, and every wallet with them. Deleting `node-configs/` also loses your wallets: it holds the passwords of the key shares.

To back up, run `docker compose stop`, then copy these together. One without the others is not enough to sign.

- `config.yaml` and `node-configs/`
- The volumes `dev_postgres-data`, `dev_consul-data`, `dev_mpcium-node0-db`, `dev_mpcium-node1-db` and `dev_mpcium-node2-db`

### Update

Read the [changelog](CHANGELOG.md), back up, get the new version of this repository with `git pull`, then run:

```bash
docker compose pull
./fystack-ignite.sh
```

If your install is older than v0.2.0, follow the upgrade notes in the changelog first.

## Configuration

Settings are in `config.yaml`. After a change, run `docker compose restart apex`.

- **Prices** come from Binance and need no API key. Binance blocks some countries, including the US; the template has an alternative address. For tokens Binance does not list, add a [CoinMarketCap](https://pro.coinmarketcap.com/login/) key under `price_providers`.
- **Email** is off. To turn it on, list a provider under `email.providers` and fill in its section.
- **Google sign-in** needs your own `client_id` and `client_secret` under `oauth2.google`. Leave the placeholders if you do not use it: Apex does not start with an empty secret.

### Add a network

Each network has a code, such as `BSC_TESTNET`. Use the same code in `.env`, `config.yaml` and `config.indexer.yaml`. The networks below are already in `config.yaml` with a public RPC node, switched off. To turn one on, for example BNB testnet:

1. In `config.yaml`, under `networks`, set `enabled: true` for `BSC_TESTNET`.
2. In `.env`, list every network you want:

   ```bash
   SEED_NETWORKS=ETHER_SEPOLIA_TESTNET,BASE_SEPOLIA_TESTNET,TRON_SHASTA_TESTNET,BSC_TESTNET
   ```

3. Apply it:

   ```bash
   docker compose up -d --force-recreate migrate apex multichain-indexer
   ```

| Network | Testnet code | Mainnet code |
| --- | --- | --- |
| Ethereum | `ETHER_SEPOLIA_TESTNET` (on) | `ETHEREUM_MAINNET` |
| Base | `BASE_SEPOLIA_TESTNET` (on) | `BASE_MAINNET` |
| TRON | `TRON_SHASTA_TESTNET` (on) | `TRON_MAINNET` |
| BNB Chain | `BSC_TESTNET` | `BSC_MAINNET` |
| Polygon | `POLYGON_TESTNET` | `POLYGON_MAINNET` |

This table lists the Community networks. The [network codes page](https://selfhost.fystack.io/docs/configure/networks) lists the codes for every edition.

For TRON mainnet, also set `enabled: true` for `tron_mainnet` in `config.indexer.yaml`.

Public RPC nodes limit how many requests you can send. For steady use, replace them with your own provider.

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

In the Community UI, a paid page shows what the feature does and which plan has it.

## Windows

Run everything inside WSL2, not PowerShell.

1. In PowerShell as administrator, run `wsl --install`, then restart.
2. Install [Docker Desktop](https://www.docker.com/products/docker-desktop/) and turn on your distribution under **Settings > Resources > WSL Integration**.
3. In the WSL terminal, run `sudo apt update && sudo apt install -y jq curl openssl`, then follow the [quick start](#quick-start).

## Help

- Ask in the [Fystack Telegram group](https://t.me/+IsRhPyWuOFxmNmM9).
- Watch the [setup video](https://www.youtube.com/watch?v=AjY9t7orbs4). It shows an older version, so some paths and steps differ.
- Report a problem in [GitHub issues](https://github.com/fystack/fystack-selfhost-scripts/issues).
