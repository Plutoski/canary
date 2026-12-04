# Canary architecture

## The problem

Users give DeFi routers and bridges unlimited token approvals. When the router is compromised, the attacker calls `transferFrom` on every approver, one transaction at a time. The 2024 LI.FI exploit drained 153–156 wallets with roughly one hundred transactions over about 30 minutes, minutes after a new facet was deployed. Every victim after the first could have been saved by a revoke that landed in time.

Canary is that revoke. It watches for two signals that a spender has gone bad and sets every enrolled user's approval for that spender to zero on every chain where the spender exists: in the benchmark, a median 1.2 s later on the chain under attack and 2 s later cross-chain.

## Signals

| Reason | Code | Subscription | Meaning |
| --- | --- | --- | --- |
| `CANARY_DRAINED` | 1 | `Transfer(from = canary)` on a token the canary approved to the spender | A wallet that never moves its own tokens just lost tokens. Almost always that is the approved spender; a token admin's clawback or a leaked canary key would also trip it. |
| `CODE_CHANGED` | 2 | A chosen event on the spender itself: `Upgraded(address)`, `DiamondCut`, `OwnershipTransferred` | The spender's code or control changed. LI.FI was drained minutes after such a change. |

A canary is a wallet that holds a token balance and an unlimited approval to the watched spender and never transacts again. An attacker draining approvers sees it as one more victim.

## Contracts

```
Base Sepolia / Unichain Sepolia                 Reactive Lasna
-------------------------------                 --------------
LeakyRouter (demo spender)   --Upgraded------>  CanaryReactive
DemoToken  (canary Transfer) --Transfer------>    react(): look up protocol, trip once
                                                  requestCallbackV_1_0 per target
CanaryHub   <----------- onTrip callback -------
  loops enrollments for the spender
  -> user EOA (EIP-7702 delegated to CanaryShield)
       CanaryShield.revoke(token, spender)
         token.approve(spender, 0)   // msg.sender is the user
```

### CanaryShield (EIP-7702 delegate, one per chain, deployed by CanaryHub)

Stateless. Uses no storage, so it cannot collide with anything else in the EOA's storage.

- `HUB` (immutable): the only caller allowed to revoke.
- `revoke(address token, address spender)`: `msg.sender == HUB`, then a low-level `token.approve(spender, 0)`. It can only ever lower an allowance to zero. It moves no funds and grants nothing.
- `receive()` plus `onERC721Received`, `onERC1155Received`, `onERC1155BatchReceived`: a delegated EOA has code, so senders that check for code would otherwise revert when paying it.

### CanaryHub (callback contract, one per chain)

`AbstractCallback(proxy, reactive)`.

```solidity
struct Enrollment { address user; address token; }
mapping(address spender => Enrollment[]) _enrolled;
mapping(bytes32 key => uint256 indexPlusOne) _index;   // key = keccak256(user, token, spender)
CanaryShield public immutable SHIELD;                  // created in the constructor
uint256 public constant MAX_PER_SPENDER = 50;
```

- `enroll(token, spender)`: the caller must already be delegated to `SHIELD` (code == `0xef0100 ‖ SHIELD`). Idempotent.
- `unenroll(token, spender)`: swap-and-pop.
- `prune(spender, index)`: anyone may remove an entry whose user is no longer delegated to `SHIELD`.
- A transient-storage lock (`_revoking`) blocks `enroll`, `unenroll` and `prune` while a revoke loop runs, so a hostile token cannot reshape the list mid-loop. Removals also wait while a truncated revoke can still resume.
- `onTrip(address reactive, address spender, uint8 reason, uint256 originChainId, uint256 originTxHash, uint256 originBlock)`: `onlyServiceProvider` and `onlyCallbackSender(reactive)`. For each enrollment of `spender`: stop with `Truncated` if less than `GAS_PER_ENTRY` gas remains; skip if the user is no longer delegated, or if a gas-capped low-level `allowance()` read fails, returns short data or returns zero; otherwise `try CanaryShield(user).revoke{gas: REVOKE_GAS}(token, spender)`. If the loop stops early, `resumeAt` records where, and anyone may call `resume(spender)` within `RESUME_WINDOW` (1 hour) to finish. Emits `Tripped` once and `Revoked` or `RevokeFailed` per user.
- `coverDebt()`: settles debt to the callback proxy from the hub's ETH.

The hub pays for callbacks in the destination chain's ETH. Users pay nothing after enrolling.

### CanaryReactive (Lasna)

`AbstractReactive` with an immutable `OWNER`.

```solidity
struct Target { uint256 chainId; address hub; address spender; }
mapping(uint256 pid => Target[]) _targets;
mapping(uint256 pid => bool) public tripped;
mapping(bytes32 => uint256) _canaryPid;   // keccak256(chainId, token, canary)  -> pid
mapping(bytes32 => uint256) _watchPid;    // keccak256(chainId, emitter, topic0) -> pid
```

`pid` is a protocol id, starting at 1. Zero means unknown.

- Owner: `addTarget`, `addCanary` (subscribes to `Transfer` with `topic1 = canary`), `watchEvent` (subscribes to `topic0` on the spender), `rearm`, `setCallbackGasLimit`, `coverDebt`.
- `react(log)`: `onlySystem`. A canary `Transfer` counts only if it moves a non-zero amount, because anyone can emit a zero-value transfer. Resolve the pid from the canary table first, then the watch table. Unknown logs return without reverting. If the protocol is already tripped, return. Otherwise mark it tripped, emit `Tripped`, and request one `onTrip` callback per target, with the origin chain, tx hash and block in the payload.

Tripping once and returning on every later log is what makes a burst of drain transactions cost one set of callbacks, not one per drain.

## Trust model

- The worst a compromised Canary can do to a user is set one of their allowances to zero.
- The hub only accepts `onTrip` from the Reactive callback proxy carrying the `CanaryReactive` address.
- The shield only accepts `revoke` from its hub.
- Users opt out with `unenroll`, or by clearing their 7702 delegation.

## Known limits

- An attacker who drains one chosen wallet and skips the canary is not caught by `CANARY_DRAINED`. `CODE_CHANGED` still fires on the upgrade that introduced the bug.
- A legitimate upgrade also trips `CODE_CHANGED`. Users re-approve. Re-approving is cheap. Being drained is not.
- `MAX_PER_SPENDER` caps a spender's list at 50; `resume()` finishes a list that one callback's gas cannot cover.
- Most browser wallets do not yet let a dApp delegate an EOA to arbitrary code. The demo delegates with a script.
- The README's Limits section lists the rest: public canary, the unprotected first second, single-transaction drains, manual rearm, Permit2 routers.
