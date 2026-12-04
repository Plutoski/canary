# Runbook: from zero to submitted

Run everything from the project folder on your Mac. Copy one block at a time and check its output before moving on.

## 0. One-time tools

```bash
curl -L https://foundry.paradigm.xyz | bash
foundryup
node -v        # needs 18 or newer
```

## 1. Build and test (no money, no network)

```bash
forge build
forge test -vv
```

Every test should pass. If anything fails, paste the full output back to Claude.

## 2. Wallets

```bash
cd scripts
npm install
cp .env.example .env
```

Open `scripts/.env` and set `DEPLOYER_KEY` to the private key of your **testnet-only** wallet. It needs:

- Base Sepolia ETH (about 0.05)
- Unichain Sepolia ETH (about 0.05)
- Lasna lREACT (about 3). To get it, send 0.03 or more Base Sepolia ETH to `0x2afaFD298b23b62760711756088F75B7409f5967`. You get 100 lREACT per 1 ETH.

Then create the four demo wallets (alice, bob, canary, attacker):

```bash
npm run wallets
cd ..
```

## 3. Deploy (about 3 minutes)

```bash
./scripts/deploy.sh
```

It deploys on Lasna, Base Sepolia and Unichain Sepolia, configures the reactive contract, and writes `deployments/testnet.json`.

## 4. Prepare the demo state

```bash
cd scripts
npm run setup
```

This funds the demo wallets, gives alice and bob unlimited approvals to the router, delegates them to CanaryShield with EIP-7702, and enrolls them.

## 5. Run the attacks

```bash
node demo.mjs upgrade      # the router ships a bug: Canary revokes on the Upgraded event
node demo.mjs drain 5      # the attacker drains the canary 5 times: Canary revokes each time
```

Each run prints the origin transaction, the Lasna reactive transaction, the revoke on each chain, the latency, and the attacker's failed follow-up attempts. Everything is saved to `evidence/`.

Paste the output back to Claude. It goes into the README and the DoraHacks form.

## 6. Record the demo video (under 3 minutes)

Screen-record (QuickTime: File > New Screen Recording) while running `node demo.mjs drain 1`, then open the printed explorer links. The script for the narration is in `docs/VIDEO.md`.

## 7. Push

```bash
git remote add origin https://github.com/plutoski/canary.git
git push -u origin main
```

Make the repository public before submitting.

## If something goes wrong

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| `forge script` on Lasna fails on gas pricing | Lasna rejects type-2 transactions | Add `--legacy` to the `FORGE=` line in `scripts/deploy.sh` |
| `No Revoked log before timeout` | The hub ran out of ETH for callbacks, or the reactive contract ran out of lREACT | Send 0.01 ETH to the hub and run `cast send <hub> "coverDebt()"`. Send 1 lREACT to the reactive contract. |
| `NotDelegated` during setup | The 7702 delegation did not land | Re-run `npm run setup`. It is safe to repeat. |
| `Run node demo.mjs upgrade first` | The drain needs the buggy router | Run the upgrade scenario once. |
