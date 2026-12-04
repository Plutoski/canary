// Benchmark for Canary on the live testnets. Writes evidence/bench-<time>.json and evidence/BENCH.md.
//
//   node bench.mjs probes          20 ordinary transactions that must NOT trip the alarm
//   node bench.mjs latency [n]     n canary drains (default 20), timed hop by hop: origin -> Lasna -> each chain
//   node bench.mjs race            a racing attacker vs 8 victims on Base, guarded and then unguarded
//   node bench.mjs all [n]         probes, latency and race, in that order
//
// Timing sources, from most to least precise:
//   Base block number    Base Sepolia makes a block about every 200 ms, so block gaps give sub-second on-chain latency
//   wall clock           this machine sees the origin receipt, then polls for the Revoked log every POLL_MS
//   block timestamp      whole seconds on each chain (the only on-chain clock on Unichain and Lasna)
import { encodeFunctionData, maxUint256, parseAbi, parseUnits } from 'viem';
import { privateKeyToAccount } from 'viem/accounts';
import { abi, demoKeys, hex32, link, loadDeployments, pub, saveEvidence, sleep, wallet, RACE_VICTIMS } from './lib.mjs';

const POLL_MS = Number(process.env.POLL_MS ?? 150);
const TIMEOUT_MS = Number(process.env.TIMEOUT_MS ?? 60_000);
const CADENCE_MS = Number(process.env.CADENCE_MS ?? 1000);
const VICTIM_TUSD = parseUnits('1000', 6);
const CANARY_TUSD = parseUnits('5000', 6);
const LASNA_FEES = { maxPriorityFeePerGas: 1_000_000_000n, maxFeePerGas: 300_000_000_000n };

const keys = demoKeys();
const d = loadDeployments();
const pid = BigInt(d.pid ?? 1);
const addr = (k) => privateKeyToAccount(k).address;
const now = () => performance.now();
const base = pub('base');
const uni = pub('unichain');
const lasna = pub('lasna');
const extra = {
  token: parseAbi(['function transfer(address to, uint256 amount) returns (bool)']),
  router: parseAbi(['function deposit(address token, uint256 amount)']),
};
const victims = RACE_VICTIMS.filter((n) => keys[n]);

// ---------- shared helpers ----------

async function send(chainName, key, request) {
  const c = chainName === 'base' ? base : chainName === 'unichain' ? uni : lasna;
  const fees = chainName === 'lasna' ? LASNA_FEES : {};
  const hash = await wallet(chainName, key).writeContract({ ...fees, ...request });
  const receipt = await c.waitForTransactionReceipt({ hash, pollingInterval: POLL_MS });
  return { hash, receipt };
}

const isTripped = () => lasna.readContract({ address: d.reactive, abi: abi.reactive, functionName: 'tripped', args: [pid] });

async function arm() {
  if (!(await isTripped())) return;
  await send('lasna', keys.deployer, { address: d.reactive, abi: abi.reactive, functionName: 'rearm', args: [pid] });
}

/** Tops up balances and puts back unlimited approvals, so every run starts from the same state. */
async function resetVictims(chainName, names) {
  const { token, router } = d[chainName];
  const c = chainName === 'base' ? base : uni;
  for (const name of names) {
    const who = addr(keys[name]);
    const want = name === 'canary' ? CANARY_TUSD : VICTIM_TUSD;
    const bal = await c.readContract({ address: token, abi: abi.token, functionName: 'balanceOf', args: [who] });
    if (bal < want) await send(chainName, keys.deployer, { address: token, abi: abi.token, functionName: 'mint', args: [who, want - bal] });
    const allowance = await c.readContract({ address: token, abi: abi.token, functionName: 'allowance', args: [who, router] });
    if (allowance === 0n) await send(chainName, keys[name], { address: token, abi: abi.token, functionName: 'approve', args: [router, maxUint256] });
  }
}

function drainCall(chainName, victimName, amount) {
  const data = encodeFunctionData({ abi: abi.token, functionName: 'transferFrom', args: [addr(keys[victimName]), addr(keys.attacker), amount] });
  return { address: d[chainName].router, abi: abi.router, functionName: 'swapAndBridge', args: [d[chainName].token, data] };
}

async function revokesFor(chainName, originTxHash, fromBlock) {
  const logs = await (chainName === 'base' ? base : uni).getContractEvents({ address: d[chainName].hub, abi: abi.hub, eventName: 'Revoked', fromBlock });
  return logs.filter((l) => hex32(l.args.originTxHash) === originTxHash);
}

async function lasnaTrip(originTxHash) {
  const head = await lasna.getBlockNumber();
  const logs = await lasna.getContractEvents({ address: d.reactive, abi: abi.reactive, eventName: 'Tripped', fromBlock: head - 300n });
  const hit = logs.find((l) => hex32(l.args.originTxHash) === originTxHash);
  if (!hit) return null;
  const block = await lasna.getBlock({ blockNumber: hit.blockNumber });
  return { tx: hit.transactionHash, block: Number(hit.blockNumber), timestamp: Number(block.timestamp) };
}

async function baseBlockMs() {
  const head = await base.getBlockNumber();
  const [a, b] = await Promise.all([base.getBlock({ blockNumber: head - 3000n }), base.getBlock({ blockNumber: head })]);
  return (Number(b.timestamp - a.timestamp) * 1000) / 3000;
}

const median = (xs) => { const s = [...xs].sort((a, b) => a - b); return s.length ? s[Math.floor((s.length - 1) / 2)] : null; };
const p95 = (xs) => { const s = [...xs].sort((a, b) => a - b); return s.length ? s[Math.min(s.length - 1, Math.ceil(s.length * 0.95) - 1)] : null; };

// ---------- probes: ordinary activity must not trip the alarm ----------

async function probes(rounds = 4) {
  console.log(`\n== probes: ${rounds * 5} ordinary transactions, expecting 0 trips`);
  await arm();
  await resetVictims('base', ['alice', 'bob', 'canary']);
  const startLasna = await lasna.getBlockNumber();
  const { token, router } = d.base;
  const canary = addr(keys.canary);
  const done = [];
  for (let r = 0; r < rounds; r++) {
    const steps = [
      ['mint to the canary', keys.deployer, { address: token, abi: abi.token, functionName: 'mint', args: [canary, 1_000_000n] }],
      ['alice pays the canary', keys.alice, { address: token, abi: extra.token, functionName: 'transfer', args: [canary, 1_000_000n] }],
      ['zero-value transferFrom out of the canary', keys.attacker, { address: token, abi: abi.token, functionName: 'transferFrom', args: [canary, addr(keys.attacker), 0n] }],
      ['alice uses the router normally (deposit)', keys.alice, { address: router, abi: extra.router, functionName: 'deposit', args: [token, 1_000_000n] }],
      ['bob pays alice', keys.bob, { address: token, abi: extra.token, functionName: 'transfer', args: [addr(keys.alice), 1_000_000n] }],
    ];
    for (const [label, key, req] of steps) {
      const { hash, receipt } = await send('base', key, req);
      done.push({ label, tx: hash, status: receipt.status });
    }
  }
  await sleep(12_000); // give Reactive time to react, if it were going to
  const trips = (await lasna.getContractEvents({ address: d.reactive, abi: abi.reactive, eventName: 'Tripped', fromBlock: startLasna })).length;
  const tripped = await isTripped();
  console.log(`  ${done.length} transactions, ${trips} trips, alarm ${tripped ? 'TRIPPED' : 'still armed'}`);
  return { transactions: done.length, trips, stillArmed: !tripped, done };
}

// ---------- latency: n canary drains, timed hop by hop ----------

async function latency(n) {
  const blockMs = await baseBlockMs();
  console.log(`\n== latency: ${n} drains (Base block time measured at ${blockMs.toFixed(0)} ms)`);
  const runs = [];
  for (let i = 1; i <= n; i++) {
    await arm();
    await resetVictims('base', ['alice', 'bob', 'canary']);
    await resetVictims('unichain', ['alice', 'bob']);
    const fromBlocks = { base: await base.getBlockNumber(), unichain: await uni.getBlockNumber() };
    const canaryBal = await base.readContract({ address: d.base.token, abi: abi.token, functionName: 'balanceOf', args: [addr(keys.canary)] });
    const { hash: origin, receipt } = await send('base', keys.attacker, drainCall('base', 'canary', canaryBal));
    const tOrigin = now();
    const originBlock = await base.getBlock({ blockNumber: receipt.blockNumber });
    const seen = {};
    const deadline = now() + TIMEOUT_MS;
    while ((!seen.base || !seen.unichain) && now() < deadline) {
      for (const c of ['base', 'unichain']) {
        if (seen[c]) continue;
        const logs = await revokesFor(c, origin, fromBlocks[c]);
        if (logs.length) seen[c] = { ms: Math.round(now() - tOrigin), log: logs[0], users: logs.length };
      }
      await sleep(POLL_MS);
    }
    const run = { run: i, origin: { tx: origin, block: Number(receipt.blockNumber), timestamp: Number(originBlock.timestamp) } };
    run.lasna = await lasnaTrip(origin);
    for (const c of ['base', 'unichain']) {
      if (!seen[c]) { run[c] = { error: 'no Revoked log before timeout' }; continue; }
      const blk = await (c === 'base' ? base : uni).getBlock({ blockNumber: seen[c].log.blockNumber });
      run[c] = { tx: seen[c].log.transactionHash, block: Number(seen[c].log.blockNumber), timestamp: Number(blk.timestamp), usersRevoked: seen[c].users, wallclockMs: seen[c].ms, blockSeconds: Number(blk.timestamp) - run.origin.timestamp };
    }
    if (run.base.block) {
      run.base.blocksAfterOrigin = run.base.block - run.origin.block;
      run.base.blockMs = Math.round(run.base.blocksAfterOrigin * blockMs);
    }
    if (run.lasna) run.lasna.secondsAfterOrigin = run.lasna.timestamp - run.origin.timestamp;
    console.log(`  [${i}/${n}] base ${run.base.blockMs ?? '-'} ms (${run.base.blocksAfterOrigin ?? '-'} blocks, ${run.base.wallclockMs ?? '-'} ms wall) · unichain ${run.unichain.blockSeconds ?? '-'} s (${run.unichain.wallclockMs ?? '-'} ms wall) · lasna +${run.lasna?.secondsAfterOrigin ?? '?'} s`);
    runs.push(run);
  }
  const ok = (c, f) => runs.map((r) => r[c]?.[f]).filter((x) => typeof x === 'number');
  const summary = {
    runs: n,
    revoked: { base: runs.filter((r) => r.base.tx).length, unichain: runs.filter((r) => r.unichain.tx).length },
    baseBlockMsEstimate: Math.round(blockMs),
    base: { blockMs: { median: median(ok('base', 'blockMs')), p95: p95(ok('base', 'blockMs')) }, wallclockMs: { median: median(ok('base', 'wallclockMs')), p95: p95(ok('base', 'wallclockMs')) } },
    unichain: { blockSeconds: { median: median(ok('unichain', 'blockSeconds')), p95: p95(ok('unichain', 'blockSeconds')) }, wallclockMs: { median: median(ok('unichain', 'wallclockMs')), p95: p95(ok('unichain', 'wallclockMs')) } },
    lasnaSecondsAfterOrigin: { median: median(runs.map((r) => r.lasna?.secondsAfterOrigin).filter((x) => typeof x === 'number')) },
  };
  return { summary, runs };
}

// ---------- race: an attacker who does not wait ----------

async function raceOnce(label) {
  await resetVictims('base', [...victims, 'canary']);
  const startBlock = await base.getBlockNumber();
  const attacker = wallet('base', keys.attacker);
  let nonce = await base.getTransactionCount({ address: attacker.account.address, blockTag: 'pending' });
  const order = ['canary', ...victims];
  const sent = [];
  console.log(`  ${label}: draining ${order.length} wallets, one every ${CADENCE_MS} ms, without waiting`);
  for (const [i, name] of order.entries()) {
    const amount = name === 'canary' ? CANARY_TUSD : VICTIM_TUSD;
    // Fixed gas skips estimation, so drains that are going to fail still land on-chain as evidence.
    const hash = await attacker.writeContract({ ...drainCall('base', name, amount), gas: 150_000n, nonce: nonce++ });
    sent.push({ victim: name, tx: hash });
    if (i < order.length - 1) await sleep(CADENCE_MS);
  }
  for (const s of sent) {
    const r = await base.waitForTransactionReceipt({ hash: s.tx });
    s.status = r.status;
    s.block = Number(r.blockNumber);
  }
  const revoke = (await revokesFor('base', sent[0].tx, startBlock))[0];
  const results = sent.slice(1);
  const drained = results.filter((s) => s.status === 'success').length;
  const out = {
    label, cadenceMs: CADENCE_MS, canaryDrain: sent[0],
    revokeTx: revoke?.transactionHash ?? null, revokeBlock: revoke ? Number(revoke.blockNumber) : null,
    victims: results.length, drained, saved: results.length - drained,
    tUSDLost: drained * 1000, tUSDSaved: (results.length - drained) * 1000, attempts: results,
  };
  console.log(`    ${out.saved}/${out.victims} victims saved, ${out.drained} drained${out.revokeTx ? `, revoke in block ${out.revokeBlock} ${link('base', 'tx', out.revokeTx)}` : ''}`);
  return out;
}

async function race() {
  if (victims.length < 8) console.log(`  note: only ${victims.length} race victims have keys; run npm run wallets and npm run setup for all 8`);
  console.log('\n== race');
  await arm();
  const guarded = await raceOnce('guarded (Canary armed)');
  // The guarded run left the alarm tripped, so Canary now ignores this spender: the same attack, unprotected.
  const unguarded = await raceOnce('unguarded (alarm already spent)');
  return { guarded, unguarded };
}

// ---------- report ----------

function markdown({ probes: pr, latency: lt, race: rc }) {
  const lines = ['# Canary benchmark', '', `Run ${new Date().toISOString()} on Reactive Lasna, Base Sepolia and Unichain Sepolia. Raw data: the matching bench-*.json.`, ''];
  if (pr) lines.push('## False alarms', '', `${pr.transactions} ordinary transactions (mints and payments to the canary, zero-value transfers out of it, normal router deposits, unrelated payments): **${pr.trips} trips**.`, '');
  if (lt) {
    const s = lt.summary;
    lines.push('## Latency, origin to revoke', '', `${s.runs} canary drains. Base Sepolia revoked in ${s.revoked.base}/${s.runs}, Unichain Sepolia in ${s.revoked.unichain}/${s.runs}.`, '',
      '| | median | p95 |', '| --- | --- | --- |',
      `| Base Sepolia, by block number (≈${s.baseBlockMsEstimate} ms blocks) | ${s.base.blockMs.median} ms | ${s.base.blockMs.p95} ms |`,
      `| Base Sepolia, wall clock | ${s.base.wallclockMs.median} ms | ${s.base.wallclockMs.p95} ms |`,
      `| Unichain Sepolia, block timestamp | ${s.unichain.blockSeconds.median} s | ${s.unichain.blockSeconds.p95} s |`,
      `| Unichain Sepolia, wall clock | ${s.unichain.wallclockMs.median} ms | ${s.unichain.wallclockMs.p95} ms |`, '',
      "Lasna's block timestamps agree with Base's only to the whole second, so the Lasna hop is not reported in milliseconds.", '');
  }
  if (rc) {
    lines.push('## Racing attacker', '', `The attacker drains the canary, then the next victim every ${rc.guarded.cadenceMs} ms without waiting (LI.FI's attacker averaged about one drain every 18 s).`, '',
      '| | victims | drained | saved | tUSD lost |', '| --- | --- | --- | --- | --- |',
      `| Canary armed | ${rc.guarded.victims} | ${rc.guarded.drained} | ${rc.guarded.saved} | ${rc.guarded.tUSDLost} |`,
      `| Canary already spent (no protection) | ${rc.unguarded.victims} | ${rc.unguarded.drained} | ${rc.unguarded.saved} | ${rc.unguarded.tUSDLost} |`, '');
  }
  return lines.join('\n');
}

const mode = process.argv[2] ?? 'all';
const n = Number(process.argv[3] ?? 20);
if (!['probes', 'latency', 'race', 'all'].includes(mode)) throw new Error('Usage: node bench.mjs probes | latency [n] | race | all [n]');
const result = {};
if (mode === 'probes' || mode === 'all') result.probes = await probes();
if (mode === 'latency' || mode === 'all') result.latency = await latency(n);
if (mode === 'race' || mode === 'all') result.race = await race();
const stamp = new Date().toISOString().replace(/[:.]/g, '-');
saveEvidence(`bench-${mode}-${stamp}.json`, JSON.stringify(result, null, 2));
saveEvidence('BENCH.md', markdown(result));
console.log(`\n${markdown(result)}\nSaved evidence/bench-${mode}-${stamp}.json and evidence/BENCH.md`);
