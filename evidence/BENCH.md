# Canary benchmark

Run 2026-12-04T16:42:03.134Z on Reactive Lasna, Base Sepolia and Unichain Sepolia. Raw data: the matching bench-*.json.

## False alarms

20 ordinary transactions (mints and payments to the canary, zero-value transfers out of it, normal router deposits, unrelated payments): **0 trips**.

## Latency, origin to revoke

20 canary drains. Base Sepolia revoked in 20/20, Unichain Sepolia in 20/20.

| | median | p95 |
| --- | --- | --- |
| Base Sepolia, by block number (≈200 ms blocks) | 1200 ms | 2600 ms |
| Base Sepolia, wall clock | 1210 ms | 3006 ms |
| Unichain Sepolia, block timestamp | 2 s | 3 s |
| Unichain Sepolia, wall clock | 3707 ms | 4336 ms |

Lasna's block timestamps agree with Base's only to the whole second (the raw data shows Lasna up to 1 s *before* the Base drain), so the Lasna hop is not reported in milliseconds.

## Racing attacker

The attacker drains the canary, then the next victim every 1000 ms without waiting (LI.FI's attacker averaged about one drain every 18 s).

| | victims | drained | saved | tUSD lost |
| --- | --- | --- | --- | --- |
| Canary armed | 8 | 0 | 8 | 0 |
| Canary already spent (no protection) | 8 | 8 | 0 | 8000 |
