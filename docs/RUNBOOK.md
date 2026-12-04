# Reproduce the demo

Everything runs on testnets: Reactive Lasna, Base Sepolia and Unichain Sepolia. Run commands from the repository root unless a step says `cd scripts`.

## 0. Tools

- [Foundry](https://getfoundry.sh): `curl -L https://foundry.paradigm.xyz | bash && foundryup`
- Node.js 18 or newer

## 1. Build and test

```bash
forge build
forge test
```

29 tests should pass. `foundry.toml` sets `via_ir = true`, so the first build takes a minute or two. Keep it on: without it the compiler hits "stack too deep".

## 2. Wallets and test funds

```bash
cd scripts
npm install
cp .env.example .env
```

Set `DEPLOYER_KEY` in `scripts/.env` to a **testnet-only** wallet holding:

- about 0.02 Base Sepolia ETH and 0.02 Unichain Sepolia ETH (faucets: Coinbase Developer Platform, QuickNode, Superchain)
- about 2 lREACT on Lasna. Send Base Sepolia ETH to the Reactive faucet contract `0x2afaFD298b23b62760711756088F75B7409f5967`; it returns 100 lREACT per ETH.

Then create the demo wallets (alice, bob, canary, attacker, and carol to heidi for the race):

```bash
npm run wallets
cd ..
```

## 3. Deploy

```bash
./scripts/deploy.sh
```

It deploys `CanaryReactive` on Lasna, then a hub, demo token and leaky router on each test chain, configures the reactive contract, writes `deployments/testnet.json` and verifies every contract on Sourcify.

Optional environment variables:

| Variable | Default | Use |
| --- | --- | --- |
| `HUB_FUND_WEI` | 0.01 ETH | ETH each hub keeps for Reactive's callback fees |
| `REACTIVE_FUND_WEI` | 1 lREACT | lREACT the reactive contract starts with |
| `REACTIVE` and `PID` | new contract, protocol 1 | Reuse an existing reactive contract. Each reuse needs a protocol id it has not used, because old targets stay registered. |

## 4. Set up the demo state

```bash
cd scripts
npm run setup
```

This funds the demo wallets with a little test ETH, gives the router unlimited approvals, delegates each victim to `CanaryShield` with EIP-7702 and enrolls them. It is safe to re-run.

## 5. Run it

```bash
node demo.mjs upgrade        # the code-change alarm; also switches on the router's bug
node demo.mjs drain 3        # three canary drains, with timing and the attacker's failed retries
node bench.mjs all 20        # false alarms, 20 timed drains, and the racing attacker (about 20 minutes)
```

Results go to `evidence/`, and `bench.mjs` writes `evidence/BENCH.md`.

## If something goes wrong

| Symptom | Cause | Fix |
| --- | --- | --- |
| `gas tip cap 0, minimum needed 1` | Lasna rejects a zero priority tip | The scripts already set a 1 gwei tip. For your own `cast send` to Lasna, add `--priority-gas-price 1gwei`. |
| `forge script` for `DeployHub` reverts with no reason | The deployer has less ETH than `HUB_FUND_WEI` | Top up, or set a smaller `HUB_FUND_WEI` |
| `No Revoked log before timeout` | A hub ran out of ETH, or the reactive contract ran out of lREACT | Send the hub some ETH and call `coverDebt()`; send the reactive contract lREACT |
| `NotDelegated` during setup | The 7702 delegation did not land | Re-run `npm run setup` |
| `Run node demo.mjs upgrade first` | The drain needs the router's bug switched on | Run the upgrade scenario once |
