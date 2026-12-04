# Canary

**Herd immunity for token approvals.** When a router or bridge you approved gets hacked, the first wallet it drains trips an alarm. A Reactive contract then revokes every enrolled user's approval for that router, on the chain under attack in about a second and on the other chain in two to three.

Reactive Omni Buildathon 2026 · Track: **Every Second Counts** · Testnet: Reactive Lasna, Base Sepolia, Unichain Sepolia

| | Result |
| --- | --- |
| **Racing attacker, 8 victims** | Canary armed: **8 saved, 0 tUSD lost**. Canary off: **0 saved, 8,000 tUSD lost**. [Details](#1-a-racing-attacker-guarded-vs-unguarded) |
| **Latency over 20 drains** | Revoked in 20/20 runs on both chains. Base Sepolia median **1.2 s** (p95 2.6 s), Unichain Sepolia median **2 s** (p95 3 s). [Details](#2-latency-hop-by-hop-20-runs) |
| **False alarms** | 20 ordinary transactions, **0 trips**. [Details](#3-false-alarms) |
| **Code** | 29 Foundry tests. All contracts source-verified on Sourcify. |

Live board, reading the contracts on-chain: **[canary-two-ochre.vercel.app](https://canary-two-ochre.vercel.app/)** · Full benchmark: [`evidence/BENCH.md`](evidence/BENCH.md)

## The problem

Unlimited approvals turn one bug in a router into a queue of victims. In July 2024, LI.FI deployed a new contract facet with an arbitrary-call bug. Within minutes the attacker began calling `transferFrom` on wallets that had approved LI.FI, about a hundred times over roughly 30 minutes, one drain every 18 seconds on average. About 150 wallets lost around $11.6M ([LI.FI incident report](https://li.fi/knowledge-hub/incident-report-16th-july), [BlockSec analysis](https://blocksec.com/blog/illicit-fund-flow-case-study-lifi-attack-metasleuth)).

The drain was sequential, so every victim after the first could have been saved by a revoke that landed in time. Nobody revokes that fast by hand, and a keeper bot needs a hot key and a server that stays up.

Wallet guards usually assume *your* wallet is compromised and sweep your funds somewhere safe. Canary covers the other case: the *protocol you trusted* is compromised and your wallet is fine. It moves no funds and needs no new token approval.

## How it works

```
Base Sepolia / Unichain Sepolia                   Reactive Lasna (Reactive's testnet)
LeakyRouter  --Upgraded(address)------------->    CanaryReactive
DemoToken    --Transfer(from = canary)------->      trips the protocol once
                                                    requests one callback per chain
CanaryHub   <------------ onTrip -------------
  for each enrolled user of that router:
  user's wallet (EIP-7702 -> CanaryShield).revoke(token, router)
     -> token.approve(router, 0), sent from the user's own address
```

**Two alarms.** A *canary* is a decoy wallet that holds tokens and an unlimited approval to the router, then never moves. If tokens leave it, the router was used against an approver. The second alarm is the router's own code changing (`Upgraded`, `DiamondCut`, `OwnershipTransferred`), which in LI.FI's case came minutes before the first drain.

**Three contracts.**
- [`CanaryReactive`](src/CanaryReactive.sol) on Lasna subscribes to both alarms, trips each protocol once, and requests one callback for every chain where the router lives. A burst of drains costs one set of callbacks.
- [`CanaryHub`](src/CanaryHub.sol) on each chain accepts the callback only from Reactive's callback proxy carrying the `CanaryReactive` address, then revokes every enrolled approval for that router.
- [`CanaryShield`](src/CanaryShield.sol) is the code each user's wallet points to through [EIP-7702](https://eips.ethereum.org/EIPS/eip-7702), which lets an ordinary wallet run contract code. It can do one thing: call `token.approve(router, 0)`, and only when its hub asks. It stores nothing and holds nothing.

**Why Reactive is the critical path.** The alarm fires on one chain and the revokes must land on others. No contract on Base can see a canary drained on Unichain, and an off-chain watcher needs a hot key and a server. Remove `CanaryReactive` and nothing connects the alarm to the revokes. On the chain under attack, Reactive replaces a keeper per chain with one rule, and Omni's one-second finality is what gets the revoke in before the attacker's next transaction.

Design and trust model: [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md).

## Evidence

All runs on 4 December 2026 against the contracts listed under [Contracts](#contracts). Revoke transactions on the explorers are addressed to Reactive's callback proxy, which calls the hub; the internal calls show the hub calling each user's wallet.

### 1. A racing attacker, guarded vs unguarded

The attacker drains the canary, then fires a drain at the next victim every second without waiting for anything. On-chain they landed about 2 seconds apart, roughly nine times LI.FI's pace. Eight victims each hold 1,000 tUSD with an unlimited approval to the router.

- **Canary armed.** Canary drained in block 67402996 ([`0x5d4a48…`](https://sepolia.basescan.org/tx/0x5d4a483904e0b6ebe5fc9b28f4f0c69b8a522577fa475d6a977b11a82da3d490)). Canary's revoke landed in block **67403001**, 5 blocks (about 1 s) later ([`0x7f774d…`](https://sepolia.basescan.org/tx/0x7f774de08dbf59679e1e539f139bc1498f5a36b7aa55e9b01a6a33bf90715560)), revoking all 8 victims in one transaction. The attacker's first victim drain arrived in block 67403005 and reverted, as did all the rest. **8 saved, 0 lost.**
- **Canary off.** The same attack with the alarm already spent: every drain succeeded. **0 saved, 8,000 tUSD lost.**

| Victim | Canary armed | Canary off |
| --- | --- | --- |
| Alice | block 67403005 · [`0x33c98a…`](https://sepolia.basescan.org/tx/0x33c98abaa4a1d7d26554497e55c113dc32deeaad8f353786a7540890e2e2c2d0) reverted | block 67403204 · [`0x3cb279…`](https://sepolia.basescan.org/tx/0x3cb279e7e6c62cd00180c0b9ff766043ee297ec5a80e8f56f87e87383059d807) drained |
| Bob | block 67403014 · [`0xf8104b…`](https://sepolia.basescan.org/tx/0xf8104b4917e706bb368a2729f53a0a6e5e0b4316ae562336f78e1a85aa86cf23) reverted | block 67403213 · [`0x7f9e1c…`](https://sepolia.basescan.org/tx/0x7f9e1ccc30191d5f1d6bc6021ff400bb99c77a45745bc73f944230f60a9425c2) drained |
| Carol | block 67403023 · [`0xee2b7b…`](https://sepolia.basescan.org/tx/0xee2b7bc7f4528b13e084f8dd64aeb2ddf0741a29d4213646ba9299db513a52fb) reverted | block 67403223 · [`0x8df144…`](https://sepolia.basescan.org/tx/0x8df144bb16f0e8133479eb293c71f578f5d058ca8915e3c31b8e52c19fa97e52) drained |
| Dave | block 67403032 · [`0xa1d251…`](https://sepolia.basescan.org/tx/0xa1d251767f8d59dda34a6f25094c5e47070a3343f268c1911c8012309d24a96d) reverted | block 67403232 · [`0xdfcb64…`](https://sepolia.basescan.org/tx/0xdfcb6494b2d11dc8b6f188bc99867516e499f78a523cb3cf5dd02f976b4f779c) drained |
| Erin | block 67403041 · [`0x4487dc…`](https://sepolia.basescan.org/tx/0x4487dc805114e1c5daf664e09fec301ce485bc7603f5b62b38ae67ff4059feae) reverted | block 67403241 · [`0xec379c…`](https://sepolia.basescan.org/tx/0xec379cb550f7bc172c97c880971a2aa327ae5ee168ed5771ac5a0fbe76042609) drained |
| Frank | block 67403051 · [`0x706730…`](https://sepolia.basescan.org/tx/0x706730e5daf007696c54921d911469f7165cf56026a3874542ab464744cfd513) reverted | block 67403250 · [`0xc58812…`](https://sepolia.basescan.org/tx/0xc58812aece556c643c770874464414228a754a328b9252f764cd35b52f8c129b) drained |
| Grace | block 67403059 · [`0x931354…`](https://sepolia.basescan.org/tx/0x931354731b3805e5ee6ba4c9f4749e427ad638ba4fa8aa34383d70b60c671f2a) reverted | block 67403259 · [`0x251c62…`](https://sepolia.basescan.org/tx/0x251c62a465da5e3103fc56b63806272dce0412e869b9ef78b45744616fcf9734) drained |
| Heidi | block 67403069 · [`0x0cc8f3…`](https://sepolia.basescan.org/tx/0x0cc8f35c1e0c45d1c25b6727bfa9e90b7b0acbf72634784cf15ed522facfd63e) reverted | block 67403268 · [`0xfd4b59…`](https://sepolia.basescan.org/tx/0xfd4b59c524491fa8ca1d01d47534249cf0a5e00bf67af0cb58eb53d200e92375) drained |

An attacker who sends several drains within the first second would still get the wallets hit before the revoke lands. Canary limits the loss to that first second.

### 2. Latency, hop by hop (20 runs)

| Hop, origin drain to revoke | median | p95 |
| --- | --- | --- |
| Base Sepolia (same chain), by block number | **1.2 s** | 2.6 s |
| Base Sepolia, wall clock | 1.2 s | 3.0 s |
| Unichain Sepolia (cross-chain), by block timestamp | **2 s** | 3 s |
| Unichain Sepolia, wall clock | 3.7 s | 4.3 s |

Revoked in 20 of 20 runs on both chains. Base Sepolia makes a block every 200 ms (measured over 3,000 blocks), so the block-number gap between the drain and the revoke gives sub-second resolution on-chain. Unichain and Lasna only offer whole-second timestamps. Wall clock is one machine seeing the drain's receipt and then polling for the `Revoked` log every 150 ms; on Unichain it runs about 1 to 2 s above block time because the public RPC answers slowly. Lasna's timestamps agree with Base's only to the second, so the Lasna hop is reported as "same second" rather than in milliseconds.

One run in full (run 12): drain on Base in block 67401985 ([`0x0c9717…`](https://sepolia.basescan.org/tx/0x0c9717528b25b65146d8a058c19d2a1a90f7f7e5348e8a4fef6ce915eaa6772b)) → Canary trips on Lasna in the same second ([`0x7f8be3…`](https://lasna.reactscan.net/tx/0x7f8be3439664f773896f5102ef2b0e2a53626fb08b8c1c3ea9f3c48e5c986b26)) → revoke on Base in block 67401991, 6 blocks later ([`0x91db51…`](https://sepolia.basescan.org/tx/0x91db51e9b4f0c649baefc9148123a95dde69eb6dfd5c863c0e3290b99002d0d5)) → revoke on Unichain 3 s later ([`0x4a1ea1…`](https://sepolia.uniscan.xyz/tx/0x4a1ea17c9a50c3602149ae0985cf75ca1647fc6e3b7811943dc3e8d8891bc2b8)).

### 3. False alarms

Twenty ordinary transactions, four rounds of five kinds: minting to the canary, paying the canary, a zero-value `transferFrom` out of the canary (which anyone can send), using the router normally, and an unrelated payment. **0 trips**, and the alarm stayed armed.

### 4. The code-change alarm

The router's upgrade ([`0xa8fe1e…`](https://sepolia.basescan.org/tx/0xa8fe1ee2846997290ce3389414e03156a72a821647e978a41e7e167e5538a28b)) tripped Canary on Lasna ([`0x8d7307…`](https://lasna.reactscan.net/tx/0x8d7307ec9535ce29fc5a87dcb334972ee3857a20869de025e58ab645b4c0030b)). It revoked all 8 users on Base Sepolia 2 s later by block time ([`0xf3093b…`](https://sepolia.basescan.org/tx/0xf3093bc99acde63f80e781efc268caa6075fdeac66ddd3499f345029a7e61908)) and both users on Unichain Sepolia 3 s later ([`0x624184…`](https://sepolia.uniscan.xyz/tx/0x62418415fc61d08e2dd138921c0eda9577fce8debe66449943561ec3857598d5)). This happened before any drain.

Raw data for every run: [`evidence/`](evidence/). Benchmark script: [`scripts/bench.mjs`](scripts/bench.mjs). Runs against earlier deployments, before the security fixes, are kept in [`evidence/`](evidence/) and [`evidence/pre-audit/`](evidence/pre-audit/).

## Contracts

All verified on Sourcify; the explorers show source and decoded events.

| Contract | Network | Address |
| --- | --- | --- |
| CanaryReactive (protocol 2) | Reactive Lasna (5318007) | [`0x84ad765eD69a83C215eD6CFfd181fE22B6739271`](https://lasna.reactscan.net/address/0x84ad765eD69a83C215eD6CFfd181fE22B6739271) |
| CanaryHub | Base Sepolia (84532) | [`0xfb01b61979e6c1c02d974f44f3994a2678e5508d`](https://sepolia.basescan.org/address/0xfb01b61979e6c1c02d974f44f3994a2678e5508d) |
| DemoToken (tUSD) | Base Sepolia | [`0xca229644c2802f8737b80965bfc5319f63b9a8da`](https://sepolia.basescan.org/address/0xca229644c2802f8737b80965bfc5319f63b9a8da) |
| LeakyRouter | Base Sepolia | [`0x1c13e2345a564d081f9a946f251de70266ab4259`](https://sepolia.basescan.org/address/0x1c13e2345a564d081f9a946f251de70266ab4259) |
| CanaryHub | Unichain Sepolia (1301) | [`0x84ad765ed69a83c215ed6cffd181fe22b6739271`](https://sepolia.uniscan.xyz/address/0x84ad765ed69a83c215ed6cffd181fe22b6739271) |
| DemoToken (tUSD) | Unichain Sepolia | [`0xf5a43ef6cf52d7d21a840046dcd5d00521c4958d`](https://sepolia.uniscan.xyz/address/0xf5a43ef6cf52d7d21a840046dcd5d00521c4958d) |
| LeakyRouter | Unichain Sepolia | [`0xd2cf6b4dd0aed793a6109ce28050210cc7d79f06`](https://sepolia.uniscan.xyz/address/0xd2cf6b4dd0aed793a6109ce28050210cc7d79f06) |
| Canary wallet | Base Sepolia | [`0xb6B40568be0f65696a1eE7fE995CF0E999A243Ab`](https://sepolia.basescan.org/address/0xb6B40568be0f65696a1eE7fE995CF0E999A243Ab) |

Each hub creates its own `CanaryShield`; read it with `SHIELD()` on the hub. The Lasna contract and the Unichain hub share an address by coincidence: same deployer, same nonce, different chains.

## Security review

Two AI-assisted review passes, each by a reviewer that had not written the code, found four issues. All are fixed and covered by tests:

| Finding | Fix | Test |
| --- | --- | --- |
| A hostile token's `approve()` could call `prune()` mid-revoke, shrink the list and revert every revoke | The list is locked (transient storage) while a revoke runs or can still resume | `test_tokenCannotPruneDuringRevoke` |
| Anyone could trip the alarm with a zero-value transfer out of the canary | Only a transfer that moves value counts as a drain | `test_zeroValueCanaryTransferDoesNotTrip` |
| A token whose `allowance()` returns short data made the callback revert | `allowance()` is read with a capped low-level call; failures are skipped, so Canary never calls `approve` on a non-ERC-20 such as an ERC-721 | `test_shortReturnTokenIsSkippedAndOthersRevoked` |
| Junk enrollments could exhaust the callback's gas | The loop stops cleanly (`Truncated`); anyone can call `resume()` within an hour to finish | `test_manyGasBurnersCannotRevertTheCallback`, `test_resumeFinishesATruncatedRevoke` |

## Real, simplified, and not built

| Piece | Status |
| --- | --- |
| Reactive subscriptions, `react()`, cross-chain callbacks | Real, on Lasna |
| EIP-7702 delegation and revoke from the user's own address | Real, on Base Sepolia and Unichain Sepolia |
| The compromised router | Simplified: `LeakyRouter` models the LI.FI arbitrary-call bug |
| Enrollment UI | Not built. A script delegates and enrolls, because most browser wallets do not yet let a website set a 7702 delegation to arbitrary code. |
| Scale | One callback revokes up to 50 users per router; `resume()` finishes a longer list |

## Limits

- **The canary is public.** Its address is on-chain, so an attacker can skip it. The code-change alarm still fires on the upgrade that ships the bug, which is the LI.FI pattern; the canary is the backstop.
- **The first second is not protected.** Drains sent before the revoke lands still succeed.
- **One transaction, many drains.** A single multicall that drains many wallets at once finishes before any revoke.
- **Re-arming is manual.** After a trip the owner calls `rearm`; production would re-arm once users re-approve.
- **Enrolling replaces any existing 7702 delegation**, such as a smart-account one.
- **Routers that pull through Permit2** are not covered: their ERC-20 allowance reads zero, so the entry is skipped.
- **Zero-value transfers out of the canary** no longer trip the alarm, but each still costs the Reactive contract a little lREACT (Lasna's test REACT). It must stay funded, as must each hub's ETH for callback fees.
- **Slots can be squatted.** Anyone with a delegated wallet can take enrollment slots with junk entries; `prune` frees those whose owner left the delegation.

## Run it

```bash
forge build && forge test                  # 29 tests; via_ir makes the first build slow
cd scripts && npm install && cp .env.example .env && npm run wallets && cd ..
./scripts/deploy.sh                        # Lasna + Base Sepolia + Unichain Sepolia, verified on Sourcify
cd scripts && npm run setup                # approvals, 7702 delegation, enrollment
node demo.mjs upgrade                      # the code-change alarm
node bench.mjs all 20                      # false alarms, 20 timed drains, the racing attacker
```

Step by step, with fixes for common errors: [`docs/RUNBOOK.md`](docs/RUNBOOK.md).

## Built during the event

All code in `src/`, `test/`, `script/` and `scripts/` was written on 4 December 2026, inside the buildathon window, with Claude as a coding assistant. Dependencies: `reactive-lib-omni` (vendored at commit `3ade0dcf`), `forge-std` (vendored at `15b2df92`) and `viem`.

MIT licence.
