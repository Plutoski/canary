# DoraHacks submission text

## BUIDL page

**Name:** Canary

**Tagline (one line):** Herd immunity for token approvals. When a router you approved gets hacked, the first drained wallet trips an alarm and Reactive revokes everyone else's approval on every chain, about a second later.

**Track:** Every Second Counts

**GitHub:** https://github.com/Plutoski/canary

**Demo video:** <YouTube link>

**Live site:** https://canary-two-ochre.vercel.app

**Description:**

Unlimited token approvals turn one bug in a router into a queue of victims. In July 2024 LI.FI shipped a buggy facet and the attacker drained about 150 wallets with roughly a hundred transferFrom calls over half an hour. Every victim after the first could have been saved by a revoke that landed in time.

Canary is that revoke. It watches two alarms for a spender: a canary wallet (it holds tokens and an unlimited approval to the spender and never moves) losing funds, and the spender emitting Upgraded, DiamondCut or OwnershipTransferred. A Reactive contract on Lasna trips once and requests a callback on every chain where the spender lives. Each chain's CanaryHub then revokes every enrolled user's approval through their EIP-7702 delegation to CanaryShield, a stateless contract that can only call token.approve(spender, 0) from the user's own address.

Live on Lasna, Base Sepolia and Unichain Sepolia: the revoke lands 0 to 2 s after the drain on Base (1.3 s median wall clock, fastest 498 ms) and 2 to 3 s on Unichain, and the attacker's next drain reverts on both chains. 26 Foundry tests, including regressions for the three issues an independent review found and we fixed. Canary moves no funds and needs no new token approval, only one EIP-7702 delegation. The worst it can do to a user is set an ERC-20 allowance they enrolled to zero.

## Organizer questions

**Deployed contract addresses, and which network (Reactive mainnet or Lasna)?**

Lasna testnet.
- CanaryReactive (Lasna 5318007): 0x84ad765eD69a83C215eD6CFfd181fE22B6739271
- CanaryHub (Base Sepolia 84532): 0x1af4c7c7be386c028cb767331f06dc7ce88d5e01
- CanaryHub (Unichain Sepolia 1301): 0x04816fcdc19c3c2fba28e622528b30ace93485a5
- Demo spender LeakyRouter: Base Sepolia 0x63529031f15b8743eab8655d15f19e45a23eb81a, Unichain Sepolia 0x39c80fd540232b382f1d6f492cc9e60e827150b1
- Demo token tUSD: Base Sepolia 0x307408f2872315f47ee6cb7997d6baefe1cd5e92, Unichain Sepolia 0xb5d1b4c732d735aa7d5556fd256ff1965c1d1fdd
- Canary wallet (Base Sepolia): 0xb6B40568be0f65696a1eE7fE995CF0E999A243Ab

**Transaction hashes showing the full loop, from origin event to callback.**

Canary-drained alarm (drain run 1):
- Origin, attacker drains the canary (Base Sepolia): 0xc918f312cc989020697688b6da39dd35b99fd6fb0c13671318dce26c788a8bee
- Reactive transaction (Lasna): 0x8f268dfd2a12bceb8b02134517f501f0720002b8616c31af66e903377ca7ce03
- Callback, revoke on Base Sepolia: 0x791e5955282dca9d445b069ec065d961575e3105eab9378337165dbcf06a4519
- Callback, revoke on Unichain Sepolia: 0x0d636df81801979066e6a693f611bacbe6a8d5dc842e67b218fd05a6c1002da6
- Attacker's next drain, reverted (Base Sepolia): 0x3d920a32399aeb60652bbc651308bd6d4a92ead86583d32687362ba5ba7ffbcf
- Attacker's next drain, reverted (Unichain Sepolia): 0xa217a69c2cba3aac0aaa041cc584c4c9ab73ca6281373338d20a36d54d56b615

Code-changed alarm (upgrade run):
- Origin, router upgraded (Base Sepolia): 0x49d02d53b2b2818d0e0af0782f6a0df6ea27f06bcaff987efc8187ac6f55ac0c
- Reactive transaction (Lasna): 0xdd9a57a8b19d94da35e4835168c6e0aec45ae52cd5653cc91f03b5816445f571
- Callback, revoke on Base Sepolia: 0x5e4622014d27255cf3b1ed682fa6bb5ff4ec84f5f07e955f95160cb68bc16826
- Callback, revoke on Unichain Sepolia: 0xe541edb4ddbf11369c50352437843acb566fbe33f98cebff91da1600e4082a83

All four runs with every hash: README, Evidence section.

**For Every Second Counts: what full-loop latency did you measure, and how?**

Origin transaction on Base Sepolia to revoke callback, over 3 drain runs plus 1 upgrade run of the audited contracts:
- Base Sepolia (same chain): 0 to 2 s by block timestamp; wall-clock median 1304 ms, range 498 to 1338 ms.
- Unichain Sepolia (cross-chain): 2 to 3 s by block timestamp; wall-clock median 3884 ms.

Method: scripts/demo.mjs sends the origin transaction, records when its receipt is seen, then polls both hubs every 150 ms for the Revoked log carrying the origin transaction hash (the hash travels through Reactive in the callback payload). Wall clock is the gap between those two sightings on one machine, with up to 150 ms of polling noise. The Unichain wall-clock figure is consistently 1 to 2 s above its block-time figure, which is the public RPC answering eth_getLogs slowly. Raw JSON for every run is in evidence/.

**Was this your first time building with Reactive? Your first smart contract?**

<AJ answers>

**What was the hardest part of building with Reactive?**

Suggested (edit to match your experience): Getting the trust boundaries right across three chains. The callback has to be accepted only from the Reactive proxy carrying our reactive contract's address, and the EIP-7702 delegate has to accept calls only from its hub, so a compromised or spoofed caller can never do more than zero an approval. On the practical side, Lasna rejects transactions with a zero priority tip, which our viem scripts hit until we set one.
