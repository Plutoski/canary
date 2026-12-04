# Demo video script (target 2:30, hard limit 3:00)

Screen recording only. Captions or voice, either works.

**0:00–0:20 · The problem.** Show the README top. Say: "In 2024 LI.FI shipped a buggy upgrade. The attacker drained about 150 wallets with unlimited approvals, one transaction at a time, over half an hour. Everyone after the first victim could have been saved."

**0:20–0:45 · The idea.** Show the diagram in the README. Say: "Canary plants a wallet that never moves. When a spender drains it, or the spender's code changes, a Reactive contract on Lasna revokes every enrolled user's approval on every chain, about a second later. Users point their wallet to a tiny EIP-7702 contract that can only set an approval to zero."

**0:45–1:45 · Live run.** In the terminal run `node demo.mjs drain 1`. Let it print. Then click, in order:
1. the origin drain on Base Sepolia (the canary loses its tUSD),
2. the Lasna reactive transaction,
3. the revoke on Base Sepolia (`Revoked` events for alice and bob),
4. the revoke on Unichain Sepolia,
5. the attacker's next drain attempt, which failed.

**1:45–2:15 · The number.** Show the latency summary line and `evidence/`. Say the median and how it was measured.

**2:15–2:30 · Close.** "Canary moves no funds and needs no new approval. The worst it can ever do is revoke an approval. Every second it saves is the next wallet."
