# DoraHacks submission text

## BUIDL page

**Name:** Canary

**Tagline (one line):** Herd immunity for token approvals. When a router you approved gets hacked, the first drained wallet trips an alarm and Reactive revokes everyone else's approval on every chain, about a second later.

**Track:** Every Second Counts

**GitHub:** https://github.com/plutoski/canary

**Demo video:** <YouTube link>

**Description:**

Unlimited token approvals turn one bug in a router into a queue of victims. In July 2024 LI.FI shipped a buggy facet and the attacker drained about 150 wallets with roughly a hundred transferFrom calls over half an hour. Every victim after the first could have been saved by a revoke that landed in time.

Canary is that revoke. It watches two alarms for a spender: a canary wallet (it holds tokens and an unlimited approval to the spender and never moves) losing funds, and the spender emitting Upgraded, DiamondCut or OwnershipTransferred. A Reactive contract on Lasna trips once and requests a callback on every chain where the spender lives. Each chain's CanaryHub then revokes every enrolled user's approval through their EIP-7702 delegation to CanaryShield, a stateless contract that can only call token.approve(spender, 0) from the user's own address.

Live on Lasna, Base Sepolia and Unichain Sepolia: the revoke lands 0 to 1 s after the drain on Base (924 ms median wall clock) and 1 to 2 s on Unichain, and the attacker's next drain reverts on both chains. 26 Foundry tests, including regressions for the three issues an independent review found and we fixed. Canary moves no funds and needs no new token approval, only one EIP-7702 delegation. The worst it can do to a user is set an ERC-20 allowance they enrolled to zero.

## Organizer questions

**Deployed contract addresses, and which network (Reactive mainnet or Lasna)?**

Lasna testnet.
- CanaryReactive (Lasna 5318007): 0x916e386908e65eaeaa64c8db90ca20b529be57e3
- CanaryHub (Base Sepolia 84532): 0x08e40d9ccaf4745349e98f6c04b9e258c4c11d47
- CanaryHub (Unichain Sepolia 1301): 0x916e386908e65eaeaa64c8db90ca20b529be57e3
- Demo spender LeakyRouter: Base Sepolia 0x75a5ccf891ffc31807d7616104ee9c43c6e14d7f, Unichain Sepolia 0x5a28a05f0cbc28e04724ee9ad34ec16971260e47
- Demo token tUSD: Base Sepolia 0x5a28a05f0cbc28e04724ee9ad34ec16971260e47, Unichain Sepolia 0x08e40d9ccaf4745349e98f6c04b9e258c4c11d47
- Canary wallet (Base Sepolia): 0xb6B40568be0f65696a1eE7fE995CF0E999A243Ab

**Transaction hashes showing the full loop, from origin event to callback.**

Canary-drained alarm (drain run 2):
- Origin, attacker drains the canary (Base Sepolia): 0x89dddac3c157129d1dd6d7a6ec091b3dc827f51307a641aa538d8b02c50fc794
- Reactive transaction (Lasna): 0xaf5c7f122cc9503b923e718849e9f0faef0713bef6454d487d90e29b249f36d5
- Callback, revoke on Base Sepolia: 0x566aa74c6f3dc5107ba5a199c5c6a1b9494dce65e7108db482bc4e58230d2539
- Callback, revoke on Unichain Sepolia: 0x3ecd5ef5033e46c32863c12137216e2fe1b44b9b000888a2e87502558fda4386
- Attacker's next drain, reverted (Base Sepolia): 0x53fa04a4acece40ef6a8a4014dbfc1ee262f55b7f6e7eb7a27ae5fac1aacff52

Code-changed alarm (upgrade run):
- Origin, router upgraded (Base Sepolia): 0xdcef54e635994fcb6149dceba7775de3846006635cd16fb198b46c6bf733d156
- Reactive transaction (Lasna): 0x7892850a898dd38c6803b50bbcc213be0e5a2d17dc59b67c799dfcd5131d54e7
- Callback, revoke on Base Sepolia: 0x90e8b6788c1a2a2e4714361c8506662eed0d8f87bda1a3c256899bedc65b20b1
- Callback, revoke on Unichain Sepolia: 0x0ca53ec29065b99c798cbb5d608d037e2caf94fbbc98b4e4436080f54804754d

All four runs with every hash: README, Evidence section.

**For Every Second Counts: what full-loop latency did you measure, and how?**

Origin drain on Base Sepolia to revoke callback, over 3 drain runs plus 1 upgrade run:
- Base Sepolia (same chain): 0 to 1 s by block timestamp (0 s in 2 of 3 drains); wall-clock median 924 ms, range 905 to 1468 ms.
- Unichain Sepolia (cross-chain): 1 to 2 s by block timestamp; wall-clock median 3160 ms.

Method: scripts/demo.mjs sends the origin transaction, records when its receipt is seen, then polls both hubs every 150 ms for the Revoked log carrying the origin transaction hash (the hash travels through Reactive in the callback payload). Wall clock is the gap between those two sightings on one machine, with up to 150 ms of polling noise. The Unichain wall-clock figure is consistently about 2 s above its block-time figure, which is the public RPC answering eth_getLogs slowly, so block time is the fairer measure there. Raw JSON for every run is in evidence/.

**Was this your first time building with Reactive? Your first smart contract?**

<AJ answers>

**What was the hardest part of building with Reactive?**

Suggested (edit to match your experience): Getting the trust boundaries right across three chains. The callback has to be accepted only from the Reactive proxy carrying our reactive contract's address, and the EIP-7702 delegate has to accept calls only from its hub, so a compromised or spoofed caller can never do more than zero an approval. On the practical side, Lasna rejects transactions with a zero priority tip, which our viem scripts hit until we set one.
