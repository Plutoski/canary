# Canary

**Herd immunity for token approvals.** When a router or bridge you approved gets hacked, the first wallet it drains trips an alarm, and a Reactive contract revokes everyone else's approval for that spender on every chain, about a second later.

Reactive Omni Buildathon 2026 · Track: **Every Second Counts** · Reactive Lasna + Base Sepolia + Unichain Sepolia · Testnet demo

> **Proof** (filled from the live run): origin drain on Base Sepolia → reactive transaction on Lasna → revoke callbacks on Base Sepolia and Unichain Sepolia → the attacker's next drain reverts. See [Evidence](#evidence).

## The problem

Unlimited approvals turn one bug in a spender into a queue of victims. In July 2024, LI.FI deployed a new facet with an arbitrary-call bug. The attacker used it within minutes and sent about a hundred `transferFrom` calls over roughly 30 minutes, draining about $11.6M from the 150-odd wallets that had given LI.FI unlimited approvals ([LI.FI incident report](https://li.fi/knowledge-hub/incident-report-16th-july), [BlockSec fund-flow analysis](https://blocksec.com/blog/illicit-fund-flow-case-study-lifi-attack-metasleuth)). LI.FI had suffered the same kind of exploit in 2022.

The drain is sequential. Every victim after the first could have been saved by a revoke that landed in time. Nobody can revoke that fast by hand, and a keeper bot needs a hot key and a server that stays up.

Other wallet guards in this buildathon assume *your* wallet is compromised and sweep your funds to safety. Canary handles the other case: the *protocol you trusted* is compromised, and your wallet is fine. It moves no funds and needs no new approval.

## How it works

```
Base Sepolia / Unichain Sepolia                   Reactive Lasna
LeakyRouter  --Upgraded(address)------------->    CanaryReactive
DemoToken    --Transfer(from = canary)------->      trips the protocol once
                                                    requests one callback per chain
CanaryHub   <------------ onTrip -------------
  for each enrolled user of that spender:
  user EOA (EIP-7702 -> CanaryShield).revoke(token, spender)
     -> token.approve(spender, 0), sent from the user's own address
```

**Two alarms**

| Signal | Watched event | Why it means trouble |
| --- | --- | --- |
| Canary drained | `Transfer` out of a canary wallet | The canary holds tokens and an unlimited approval to the spender, and never moves on its own. If tokens leave it, the spender was used against an approver. |
| Code changed | `Upgraded`, `DiamondCut`, `OwnershipTransferred` on the spender | LI.FI was drained minutes after such a change. Revoking first and re-approving later is cheap. |

**Three contracts**

- [`CanaryReactive`](src/CanaryReactive.sol) (Lasna): subscribes to the alarms, trips each protocol once, and calls `requestCallbackV_1_0` for every chain where the spender lives. A burst of drain transactions costs one set of callbacks.
- [`CanaryHub`](src/CanaryHub.sol) (each destination chain): accepts `onTrip` only from the Reactive callback proxy carrying the `CanaryReactive` address, then revokes every enrolled approval for the spender. Each user's call is gas-capped, so one hostile token cannot starve the loop.
- [`CanaryShield`](src/CanaryShield.sol) (EIP-7702 delegate): the code each user's EOA points to. It can do exactly one thing, `token.approve(spender, 0)`, and only when its hub asks. It is stateless and holds nothing.

Design notes and the full trust model: [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md).

## Why Reactive is the critical path

The alarm fires on one chain and the revokes must land on others. No contract on Base can see a canary drained on Unichain, and an off-chain watcher would need a hot key and a server. Remove `CanaryReactive` and nothing connects the alarm to the revokes. Omni's ~1 s blocks with instant finality are what make "revoke before the next drain" realistic.

## Evidence

_Filled from `node scripts/demo.mjs` runs. Every row links to an explorer._

| Run | Origin (Base Sepolia) | Reactive (Lasna) | Revoke on Base Sepolia | Revoke on Unichain Sepolia | Attacker's next drain |
| --- | --- | --- | --- | --- | --- |
| pending | | | | | |

**Measured latency:** pending. Measured as the time between this machine seeing the origin receipt and seeing the `Revoked` log, polling every 150 ms, plus the difference in block timestamps. Raw runs: [`evidence/`](evidence/).

## Contracts

| Contract | Network | Address |
| --- | --- | --- |
| CanaryReactive | Reactive Lasna (5318007) | pending |
| CanaryHub | Base Sepolia (84532) | pending |
| CanaryHub | Unichain Sepolia (1301) | pending |

## Run it

```bash
forge build && forge test -vv            # contracts and tests
cd scripts && npm install && cp .env.example .env && npm run wallets && cd ..
./scripts/deploy.sh                      # Lasna + Base Sepolia + Unichain Sepolia
cd scripts && npm run setup              # approvals, 7702 delegation, enrollment
node demo.mjs upgrade && node demo.mjs drain 5
```

Step by step, with fixes for common errors: [`docs/RUNBOOK.md`](docs/RUNBOOK.md).

## Real, simplified, and not built

| Piece | Status |
| --- | --- |
| Reactive subscriptions, `react()`, cross-chain callbacks | Real, on Lasna |
| EIP-7702 delegation and revoke from the user's own address | Real, on Base Sepolia and Unichain Sepolia |
| The compromised spender | Simplified: `LeakyRouter` models the LI.FI arbitrary-call bug |
| Enrollment UI | Not built. The demo delegates and enrolls with a script, because most browser wallets do not yet let a dApp set a 7702 delegation to arbitrary code. |
| Scale | One callback revokes up to 50 users per spender. Production would page across callbacks. |

## Limits, stated plainly

- An attacker who drains one chosen wallet and skips the canary is not caught by the canary alarm. The code-change alarm still fires on the upgrade that shipped the bug.
- A legitimate upgrade also trips the code-change alarm. Users re-approve.
- Anyone can fill a spender's 50 enrollment slots with junk entries. Production needs paging and per-spender shards.
- The hub and the reactive contract must stay funded (ETH and lREACT). If they run dry, Reactive stops delivering until the debt is paid.

## Built during the event

All code in `src/`, `test/`, `script/` and `scripts/` was written for this buildathon. Dependencies: `reactive-lib-omni` (vendored at commit `3ade0dcf`) and `forge-std` (vendored at `15b2df92`) under `lib/`, and `viem` for the scripts. Built with help from Claude.

MIT licence.
