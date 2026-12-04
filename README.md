# Canary

**Herd immunity for token approvals.** When a router or bridge you approved gets hacked, the first wallet it drains trips an alarm, and a Reactive contract revokes everyone else's approval for that spender on every chain, about a second later.

Reactive Omni Buildathon 2026 · Track: **Every Second Counts** · Reactive Lasna + Base Sepolia + Unichain Sepolia · Testnet demo

> **Live proof:** the attacker drains the canary on Base Sepolia ([`0xc918f3…`](https://sepolia.basescan.org/tx/0xc918f312cc989020697688b6da39dd35b99fd6fb0c13671318dce26c788a8bee)) → Canary trips on Lasna ([`0x8f268d…`](https://lasna.reactscan.net/tx/0x8f268dfd2a12bceb8b02134517f501f0720002b8616c31af66e903377ca7ce03)) → both users' approvals are revoked on Base Sepolia **498 ms** later, in the same block-second ([`0x791e59…`](https://sepolia.basescan.org/tx/0x791e5955282dca9d445b069ec065d961575e3105eab9378337165dbcf06a4519)), and on Unichain Sepolia ([`0x0d636d…`](https://sepolia.uniscan.xyz/tx/0x0d636df81801979066e6a693f611bacbe6a8d5dc842e67b218fd05a6c1002da6)) → the attacker's next drain reverts ([`0x3d920a…`](https://sepolia.basescan.org/tx/0x3d920a32399aeb60652bbc651308bd6d4a92ead86583d32687362ba5ba7ffbcf)). 26 Foundry tests pass. All runs: [Evidence](#evidence). Live board: [canary-two-ochre.vercel.app](https://canary-two-ochre.vercel.app/).

## The problem

Unlimited approvals turn one bug in a spender into a queue of victims. In July 2024, LI.FI deployed a new facet with an arbitrary-call bug. The attacker used it within minutes and sent about a hundred `transferFrom` calls over roughly 30 minutes, draining about $11.6M from the 150-odd wallets that had given LI.FI unlimited approvals ([LI.FI incident report](https://li.fi/knowledge-hub/incident-report-16th-july), [BlockSec fund-flow analysis](https://blocksec.com/blog/illicit-fund-flow-case-study-lifi-attack-metasleuth)). LI.FI had suffered the same kind of exploit in 2022.

The drain is sequential. Every victim after the first could have been saved by a revoke that landed in time. Nobody can revoke that fast by hand, and a keeper bot needs a hot key and a server that stays up.

Other wallet guards in this buildathon assume *your* wallet is compromised and sweep your funds to safety. Canary handles the other case: the *protocol you trusted* is compromised, and your wallet is fine. It moves no funds and needs no new token approval, only one EIP-7702 delegation per chain.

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
- [`CanaryHub`](src/CanaryHub.sol) (each destination chain): accepts `onTrip` only from the Reactive callback proxy carrying the `CanaryReactive` address, then revokes every enrolled approval for the spender. Each user's call is gas-capped, a token that answers `allowance()` badly is skipped, and the loop stops before it can run out of gas, so junk enrollments cannot block the honest users listed before them.
- [`CanaryShield`](src/CanaryShield.sol) (EIP-7702 delegate): the code each user's EOA points to. It can do exactly one thing, `token.approve(spender, 0)`, and only when its hub asks, for a (token, spender) pair the user enrolled. It is stateless and holds nothing.

Design notes and the full trust model: [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md).

## Why Reactive is the critical path

The alarm fires on one chain and the revokes must land on others. No contract on Base can see a canary drained on Unichain, and an off-chain watcher would need a hot key and a server. Remove `CanaryReactive` and nothing connects the alarm to the revokes. Omni's ~1 s blocks with instant finality are what make "revoke before the next drain" realistic.

## Evidence

Four live runs of the audited contracts on 4 December 2026. Each revoke callback revoked both enrolled users (alice and bob). Every follow-up drain by the attacker reverted.

| Run | Origin (Base Sepolia) | Reactive (Lasna) | Revoke on Base Sepolia · block time · wall clock | Revoke on Unichain Sepolia · block time · wall clock | Attacker's next drain (Base · Unichain) |
| --- | --- | --- | --- | --- | --- |
| Upgrade (code changed) | [`0x49d02d…`](https://sepolia.basescan.org/tx/0x49d02d53b2b2818d0e0af0782f6a0df6ea27f06bcaff987efc8187ac6f55ac0c) | [`0xdd9a57…`](https://lasna.reactscan.net/tx/0xdd9a57a8b19d94da35e4835168c6e0aec45ae52cd5653cc91f03b5816445f571) | [`0x5e4622…`](https://sepolia.basescan.org/tx/0x5e4622014d27255cf3b1ed682fa6bb5ff4ec84f5f07e955f95160cb68bc16826) 2 s · 1357 ms | [`0xe541ed…`](https://sepolia.uniscan.xyz/tx/0xe541edb4ddbf11369c50352437843acb566fbe33f98cebff91da1600e4082a83) 3 s · 4061 ms | [`0x9d98e9…`](https://sepolia.basescan.org/tx/0x9d98e9f1c5904f47e018170cc67e1d01f75cd05689925756c327578bf3dc0610) reverted · [`0xc71322…`](https://sepolia.uniscan.xyz/tx/0xc71322bdc6e89684974df2bbe6b187f0f76ef5f6c7697594d4ed38a386f83ee5) reverted |
| Drain 1 (canary) | [`0xc918f3…`](https://sepolia.basescan.org/tx/0xc918f312cc989020697688b6da39dd35b99fd6fb0c13671318dce26c788a8bee) | [`0x8f268d…`](https://lasna.reactscan.net/tx/0x8f268dfd2a12bceb8b02134517f501f0720002b8616c31af66e903377ca7ce03) | [`0x791e59…`](https://sepolia.basescan.org/tx/0x791e5955282dca9d445b069ec065d961575e3105eab9378337165dbcf06a4519) 0 s · 498 ms | [`0x0d636d…`](https://sepolia.uniscan.xyz/tx/0x0d636df81801979066e6a693f611bacbe6a8d5dc842e67b218fd05a6c1002da6) 2 s · 3783 ms | [`0x3d920a…`](https://sepolia.basescan.org/tx/0x3d920a32399aeb60652bbc651308bd6d4a92ead86583d32687362ba5ba7ffbcf) reverted · [`0xa217a6…`](https://sepolia.uniscan.xyz/tx/0xa217a69c2cba3aac0aaa041cc584c4c9ab73ca6281373338d20a36d54d56b615) reverted |
| Drain 2 (canary) | [`0x67833a…`](https://sepolia.basescan.org/tx/0x67833a6f84d8cb4a83c7afc0ef999dd6b95127503660bddc15e48d5c8b5ac42d) | [`0x131c3e…`](https://lasna.reactscan.net/tx/0x131c3e0810989ced092266af39d590dbe72c9b931a0af07ce57f197810891752) | [`0x89bc1e…`](https://sepolia.basescan.org/tx/0x89bc1e74c7e9582fc01787bd346233e712f83ffea55493a066749f56ce9d41ed) 1 s · 1338 ms | [`0x518c9d…`](https://sepolia.uniscan.xyz/tx/0x518c9d07b3843e2f503404a09ab8da3e74bd0ccb5920fa99c6cf5097905ba94a) 2 s · 4044 ms | [`0xca5613…`](https://sepolia.basescan.org/tx/0xca5613fc49b1a9198eb9f77b5527123c53a3b385d141210739dd239a517dd1b0) reverted · [`0xa9efc6…`](https://sepolia.uniscan.xyz/tx/0xa9efc6fd6770bdd508764448d1fa7506f712f34b7ec3a8fad02b8dc93ca7fe57) reverted |
| Drain 3 (canary) | [`0x276bb1…`](https://sepolia.basescan.org/tx/0x276bb152cfee1dabe21011204262e30964c8451f58becfa3cf6d081beab63baa) | [`0xb0328f…`](https://lasna.reactscan.net/tx/0xb0328f3596d5682a907cd45677980a47d7201ec1729e24db9ee4bcdb8a34adac) | [`0x99dcb2…`](https://sepolia.basescan.org/tx/0x99dcb296db11a69596eadf529d64ef3163868ca92bce822ecbe54cdde0f643b6) 2 s · 1304 ms | [`0x4ea4ee…`](https://sepolia.uniscan.xyz/tx/0x4ea4eedec2f42fe43f3ab1deca9f82393403f6d7b42dd8729d3b45b528fd1a92) 3 s · 3884 ms | [`0xbcc722…`](https://sepolia.basescan.org/tx/0xbcc7226833bff0d296be98ef4cbf69b8b7536d5b2902daa56fa41a33b866c79c) reverted · [`0xb52636…`](https://sepolia.uniscan.xyz/tx/0xb52636060c0aae8cfef66d1d220b2450825b7807597891b4c00ca3e03e06207d) reverted |

**Measured latency, origin to revoke (3 drain runs)**

| | Base Sepolia (same chain as the attack) | Unichain Sepolia (cross-chain) |
| --- | --- | --- |
| By block timestamp | 0–2 s | 2–3 s |
| Wall clock, median | 1304 ms (range 498–1338) | 3884 ms (range 3783–4044) |

How it was measured: [`scripts/demo.mjs`](scripts/demo.mjs) sends the origin transaction, notes when its receipt arrives, then polls both hubs every 150 ms for the `Revoked` log that carries the origin transaction hash (the hash travels through Reactive inside the callback payload). Wall clock is the time between those two sightings on one machine, with up to 150 ms of polling noise. Block timestamps are whole seconds on each chain. The Unichain wall-clock figure runs 1–2 s above its block-time figure in every run, which is the public Unichain RPC answering `eth_getLogs` slowly. Raw runs: [`evidence/`](evidence/). The runs against the first, pre-audit deployment are kept in [`evidence/pre-audit/`](evidence/pre-audit/); they showed the same loop at 905–1468 ms on Base.

## Contracts

| Contract | Network | Address |
| --- | --- | --- |
| CanaryReactive | Reactive Lasna (5318007) | [`0x84ad765eD69a83C215eD6CFfd181fE22B6739271`](https://lasna.reactscan.net/address/0x84ad765eD69a83C215eD6CFfd181fE22B6739271) |
| CanaryHub | Base Sepolia (84532) | [`0x1af4c7c7be386c028cb767331f06dc7ce88d5e01`](https://sepolia.basescan.org/address/0x1af4c7c7be386c028cb767331f06dc7ce88d5e01) |
| DemoToken (tUSD) | Base Sepolia | [`0x307408f2872315f47ee6cb7997d6baefe1cd5e92`](https://sepolia.basescan.org/address/0x307408f2872315f47ee6cb7997d6baefe1cd5e92) |
| LeakyRouter | Base Sepolia | [`0x63529031f15b8743eab8655d15f19e45a23eb81a`](https://sepolia.basescan.org/address/0x63529031f15b8743eab8655d15f19e45a23eb81a) |
| CanaryHub | Unichain Sepolia (1301) | [`0x04816fcdc19c3c2fba28e622528b30ace93485a5`](https://sepolia.uniscan.xyz/address/0x04816fcdc19c3c2fba28e622528b30ace93485a5) |
| DemoToken (tUSD) | Unichain Sepolia | [`0xb5d1b4c732d735aa7d5556fd256ff1965c1d1fdd`](https://sepolia.uniscan.xyz/address/0xb5d1b4c732d735aa7d5556fd256ff1965c1d1fdd) |
| LeakyRouter | Unichain Sepolia | [`0x39c80fd540232b382f1d6f492cc9e60e827150b1`](https://sepolia.uniscan.xyz/address/0x39c80fd540232b382f1d6f492cc9e60e827150b1) |
| Canary wallet | Base Sepolia | [`0xb6B40568be0f65696a1eE7fE995CF0E999A243Ab`](https://sepolia.basescan.org/address/0xb6B40568be0f65696a1eE7fE995CF0E999A243Ab) |

Each `CanaryHub` creates its own `CanaryShield`; read it with `SHIELD()` on the hub.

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

## Security review

An independent review of the three contracts found three issues before submission, all fixed and covered by tests:

| Finding | Fix | Test |
| --- | --- | --- |
| Anyone could trip the alarm with a zero-value `transferFrom` from the canary | Only a `Transfer` that moves value counts as a drain | `test_zeroValueCanaryTransferDoesNotTrip` |
| A token whose `allowance()` returns short data made the whole revoke callback revert | `allowance()` is read with a capped low-level call; failures are skipped | `test_shortReturnTokenIsSkippedAndOthersRevoked` |
| About 16 gas-burning enrollments could push the callback out of gas | The loop checks remaining gas and stops cleanly with a `Truncated` event | `test_manyGasBurnersCannotRevertTheCallback` |

The second fix also means Canary never calls `approve` on a contract that is not an ERC-20, such as an ERC-721 whose `approve` shares the same selector.

## Limits, stated plainly

- An attacker who drains one chosen wallet and skips the canary is not caught by the canary alarm. The code-change alarm still fires on the upgrade that shipped the bug.
- A legitimate upgrade also trips the code-change alarm. Users re-approve.
- Anyone can fill a spender's 50 enrollment slots with junk entries. `prune` frees slots held by users who are no longer delegated, but production needs paging and per-spender shards.
- After any trip, the protocol stays disarmed until the owner calls `rearm`. Production would rearm automatically once users re-approve.
- Enrolling replaces any EIP-7702 delegation the wallet already had, such as a smart-account delegation.
- ETH sent to a hub can only pay Reactive's callback fees. There is no withdraw.
- The hub and the reactive contract must stay funded (ETH and lREACT). If they run dry, Reactive stops delivering until the debt is paid.

## Built during the event

All code in `src/`, `test/`, `script/` and `scripts/` was written for this buildathon. Dependencies: `reactive-lib-omni` (vendored at commit `3ade0dcf`) and `forge-std` (vendored at `15b2df92`) under `lib/`, and `viem` for the scripts. Built with help from Claude.

MIT licence.
