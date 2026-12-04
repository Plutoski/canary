# Canary

**Herd immunity for token approvals.** When a router or bridge you approved gets hacked, the first wallet it drains trips an alarm, and a Reactive contract revokes everyone else's approval for that spender on every chain, about a second later.

Reactive Omni Buildathon 2026 · Track: **Every Second Counts** · Reactive Lasna + Base Sepolia + Unichain Sepolia · Testnet demo

> **Live proof:** the attacker drains the canary on Base Sepolia ([`0x89dddac3…`](https://sepolia.basescan.org/tx/0x89dddac3c157129d1dd6d7a6ec091b3dc827f51307a641aa538d8b02c50fc794)) → Canary trips on Lasna ([`0xaf5c7f12…`](https://lasna.reactscan.net/tx/0xaf5c7f122cc9503b923e718849e9f0faef0713bef6454d487d90e29b249f36d5)) → both users' approvals are revoked on Base Sepolia in **924 ms** ([`0x566aa74c…`](https://sepolia.basescan.org/tx/0x566aa74c6f3dc5107ba5a199c5c6a1b9494dce65e7108db482bc4e58230d2539)) and on Unichain Sepolia within 1 s by block time ([`0x3ecd5ef5…`](https://sepolia.uniscan.xyz/tx/0x3ecd5ef5033e46c32863c12137216e2fe1b44b9b000888a2e87502558fda4386)) → the attacker's next drain reverts ([`0x53fa04a4…`](https://sepolia.basescan.org/tx/0x53fa04a4acece40ef6a8a4014dbfc1ee262f55b7f6e7eb7a27ae5fac1aacff52)). 26 Foundry tests pass. All four live runs: [Evidence](#evidence).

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

Four live runs on 4 December 2026. Each revoke callback revoked both enrolled users (alice and bob). Every follow-up drain by the attacker reverted.

| Run | Origin (Base Sepolia) | Reactive (Lasna) | Revoke on Base Sepolia · latency | Revoke on Unichain Sepolia · latency | Attacker's next drain (Base · Unichain) |
| --- | --- | --- | --- | --- | --- |
| Upgrade (code changed) | [`0xdcef54…`](https://sepolia.basescan.org/tx/0xdcef54e635994fcb6149dceba7775de3846006635cd16fb198b46c6bf733d156) | [`0x789285…`](https://lasna.reactscan.net/tx/0x7892850a898dd38c6803b50bbcc213be0e5a2d17dc59b67c799dfcd5131d54e7) | [`0x90e8b6…`](https://sepolia.basescan.org/tx/0x90e8b6788c1a2a2e4714361c8506662eed0d8f87bda1a3c256899bedc65b20b1) 929 ms · 1 s | [`0x0ca53e…`](https://sepolia.uniscan.xyz/tx/0x0ca53ec29065b99c798cbb5d608d037e2caf94fbbc98b4e4436080f54804754d) 3244 ms · 2 s | [`0x05e691…`](https://sepolia.basescan.org/tx/0x05e6918af7764e38474ec35208d927c317f4e03d078b303f9b885970f773c6fa) reverted · [`0xd97c67…`](https://sepolia.uniscan.xyz/tx/0xd97c67b84c4ede57916fcda0ec8bdcc7d0b07b6b87e9ce7d350d47d8ae1d6eeb) reverted |
| Drain 1 (canary) | [`0x107154…`](https://sepolia.basescan.org/tx/0x107154df71e94401bd72afdd9ead5908e4fdd6d3633613fb4502d3e70d7b6f68) | [`0x8a7d34…`](https://lasna.reactscan.net/tx/0x8a7d340fcd24365cde48c974da75c1890e94c616692c2bb7c453fb91d7a728d7) | [`0xc319fb…`](https://sepolia.basescan.org/tx/0xc319fb17bb42b284cf629e1dba550d2728024caa4c1663da56292693fbf82648) 1468 ms · 1 s | [`0x65ba2c…`](https://sepolia.uniscan.xyz/tx/0x65ba2cb7566190da7d53bb2eaf64d36c006079ed65d9a988728f6c099b9cc34a) 4137 ms · 2 s | [`0x836607…`](https://sepolia.basescan.org/tx/0x8366070224a0029a725e39ff626c942d76b2bbae17b4f0f79358cba278f2d015) reverted · [`0xb008ab…`](https://sepolia.uniscan.xyz/tx/0xb008abfab5108c973d2c36c600f4c89f216bdd420971152d0623bf84fc31f6e0) reverted |
| Drain 2 (canary) | [`0x89ddda…`](https://sepolia.basescan.org/tx/0x89dddac3c157129d1dd6d7a6ec091b3dc827f51307a641aa538d8b02c50fc794) | [`0xaf5c7f…`](https://lasna.reactscan.net/tx/0xaf5c7f122cc9503b923e718849e9f0faef0713bef6454d487d90e29b249f36d5) | [`0x566aa7…`](https://sepolia.basescan.org/tx/0x566aa74c6f3dc5107ba5a199c5c6a1b9494dce65e7108db482bc4e58230d2539) 924 ms · 0 s | [`0x3ecd5e…`](https://sepolia.uniscan.xyz/tx/0x3ecd5ef5033e46c32863c12137216e2fe1b44b9b000888a2e87502558fda4386) 3129 ms · 1 s | [`0x53fa04…`](https://sepolia.basescan.org/tx/0x53fa04a4acece40ef6a8a4014dbfc1ee262f55b7f6e7eb7a27ae5fac1aacff52) reverted · [`0x03aaa7…`](https://sepolia.uniscan.xyz/tx/0x03aaa730c5cbb714e3cbb59b6a19eea6703eec55e03666e4447e9b3f6ff11968) reverted |
| Drain 3 (canary) | [`0xc17924…`](https://sepolia.basescan.org/tx/0xc179246b48c1244620d05ccc8b3ba417f580cf49a5def56a8a22460458631eca) | [`0xec3e6b…`](https://lasna.reactscan.net/tx/0xec3e6b637400eb0a87796a2ce3eada231d6f8a9391851c587db6ceab0f1c238d) | [`0xbd4072…`](https://sepolia.basescan.org/tx/0xbd40722f4fef950486afce827853f594d65206af6a820c8125bb0600c8c61df2) 905 ms · 0 s | [`0x8d105c…`](https://sepolia.uniscan.xyz/tx/0x8d105c3a0bd56e113e9a535d26aaf915a8c70920717904f837d534176101a9ae) 3160 ms · 1 s | [`0xed7174…`](https://sepolia.basescan.org/tx/0xed717404582859541d927763dbe020500e5c58bc84717b698cdffc3e5a1399ed) reverted · [`0x6d98b9…`](https://sepolia.uniscan.xyz/tx/0x6d98b99a6ba7ae289191db58267ec8638a4f8bc7116718d9dd626763fe6005e9) reverted |

**Measured latency, origin to revoke**

| | Base Sepolia (same chain as the attack) | Unichain Sepolia (cross-chain) |
| --- | --- | --- |
| By block timestamp | 0–1 s (0 s in 2 of 3 drains) | 1–2 s |
| Wall clock, median of the 3 drains | 924 ms (range 905–1468) | 3160 ms (range 3129–4137) |

How it was measured: [`scripts/demo.mjs`](scripts/demo.mjs) sends the origin transaction, notes when its receipt arrives, then polls both hubs every 150 ms for the `Revoked` log that carries the origin transaction hash. Wall clock is the time between those two sightings on one machine, so each figure carries up to 150 ms of polling noise. Block timestamps are whole seconds. The Unichain wall-clock figure runs about 2 s above its block-time figure in every run. That gap is the public Unichain RPC answering `eth_getLogs` slowly, not Canary, so the block-time figure is the fairer one. Raw runs: [`evidence/`](evidence/).

## Contracts

| Contract | Network | Address |
| --- | --- | --- |
| CanaryReactive | Reactive Lasna (5318007) | [`0x916e386908e65eaeaa64c8db90ca20b529be57e3`](https://lasna.reactscan.net/address/0x916e386908e65eaeaa64c8db90ca20b529be57e3) |
| CanaryHub | Base Sepolia (84532) | [`0x08e40d9ccaf4745349e98f6c04b9e258c4c11d47`](https://sepolia.basescan.org/address/0x08e40d9ccaf4745349e98f6c04b9e258c4c11d47) |
| DemoToken (tUSD) | Base Sepolia | [`0x5a28a05f0cbc28e04724ee9ad34ec16971260e47`](https://sepolia.basescan.org/address/0x5a28a05f0cbc28e04724ee9ad34ec16971260e47) |
| LeakyRouter | Base Sepolia | [`0x75a5ccf891ffc31807d7616104ee9c43c6e14d7f`](https://sepolia.basescan.org/address/0x75a5ccf891ffc31807d7616104ee9c43c6e14d7f) |
| CanaryHub | Unichain Sepolia (1301) | [`0x916e386908e65eaeaa64c8db90ca20b529be57e3`](https://sepolia.uniscan.xyz/address/0x916e386908e65eaeaa64c8db90ca20b529be57e3) |
| DemoToken (tUSD) | Unichain Sepolia | [`0x08e40d9ccaf4745349e98f6c04b9e258c4c11d47`](https://sepolia.uniscan.xyz/address/0x08e40d9ccaf4745349e98f6c04b9e258c4c11d47) |
| LeakyRouter | Unichain Sepolia | [`0x5a28a05f0cbc28e04724ee9ad34ec16971260e47`](https://sepolia.uniscan.xyz/address/0x5a28a05f0cbc28e04724ee9ad34ec16971260e47) |
| Canary wallet | Base Sepolia | [`0xb6B40568be0f65696a1eE7fE995CF0E999A243Ab`](https://sepolia.basescan.org/address/0xb6B40568be0f65696a1eE7fE995CF0E999A243Ab) |

The Lasna reactive contract and the Unichain hub share an address because each was the deployer's first transaction on its chain (same sender, same nonce).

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
