// Runs the attack and times Canary's response across chains.
//
//   node demo.mjs upgrade      The router is upgraded with a bug (CODE_CHANGED signal).
//   node demo.mjs drain [n]    The attacker drains the canary through the bug, n times (CANARY_DRAINED signal).
//
// Each run records: the origin transaction, the Lasna reactive transaction, the revoke callback on
// each chain, the attacker's follow-up drain attempts (which should revert), and two latency numbers:
//   wallclock_ms  time between seeing the origin receipt and seeing the Revoked log, from this machine,
//                 polling every POLL_MS (so each figure carries up to POLL_MS of noise)
//   block_s       revoke block timestamp minus origin block timestamp (whole seconds on each chain)
import { encodeFunctionData, maxUint256 } from 'viem';
import { privateKeyToAccount } from 'viem/accounts';
import { abi, demoKeys, hex32, link, loadDeployments, pub, saveEvidence, sleep, wallet } from './lib.mjs';

const POLL_MS = Number(process.env.POLL_MS ?? 150);
const TIMEOUT_MS = Number(process.env.TIMEOUT_MS ?? 60_000);
const keys = demoKeys();
const d = loadDeployments();
const pid = BigInt(d.pid ?? 1);
const addr = (k) => privateKeyToAccount(k).address;
const now = () => performance.now();

async function ensureArmed() {
  const lasna = pub('lasna');
  if (!(await lasna.readContract({ address: d.reactive, abi: abi.reactive, functionName: 'tripped', args: [pid] }))) return;
  const owner = wallet('lasna', keys.deployer);
  // Lasna rejects a zero priority tip, and some of its RPC upstreams estimate zero, so set fees explicitly.
  const hash = await owner.writeContract({
    address: d.reactive, abi: abi.reactive, functionName: 'rearm', args: [pid],
    maxPriorityFeePerGas: 1_000_000_000n, maxFeePerGas: 300_000_000_000n,
  });
  await lasna.waitForTransactionReceipt({ hash });
  console.log(`rearmed protocol ${pid}: ${link('lasna', 'tx', hash)}`);
}

/** Puts back the unlimited approvals a previous run revoked, so every run starts from the same state. */
async function ensureApprovals() {
  const canaryBalance = await pub('base').readContract({ address: d.base.token, abi: abi.token, functionName: 'balanceOf', args: [addr(keys.canary)] });
  if (canaryBalance === 0n) {
    const hash = await wallet('base', keys.deployer).writeContract({ address: d.base.token, abi: abi.token, functionName: 'mint', args: [addr(keys.canary), 5_000_000_000n] });
    await pub('base').waitForTransactionReceipt({ hash });
    console.log('refilled the canary with 5,000 tUSD');
  }
  for (const chainName of ['base', 'unichain']) {
    const { token, router } = d[chainName];
    const publicClient = pub(chainName);
    const victims = chainName === 'base' ? ['alice', 'bob', 'canary'] : ['alice', 'bob'];
    for (const name of victims) {
      const allowance = await publicClient.readContract({ address: token, abi: abi.token, functionName: 'allowance', args: [addr(keys[name]), router] });
      if (allowance > 0n) continue;
      const hash = await wallet(chainName, keys[name]).writeContract({ address: token, abi: abi.token, functionName: 'approve', args: [router, maxUint256] });
      await publicClient.waitForTransactionReceipt({ hash });
      console.log(`re-approved ${name} on ${chainName}`);
    }
  }
}

/** Watches both hubs for the Revoked logs answering one origin transaction. */
async function waitForRevokes(originTxHash, fromBlocks, tOrigin) {
  const pending = new Map([['base', null], ['unichain', null]]);
  const deadline = now() + TIMEOUT_MS;
  while ([...pending.values()].some((v) => v === null) && now() < deadline) {
    await Promise.all([...pending.keys()].filter((c) => pending.get(c) === null).map(async (chainName) => {
      const logs = await pub(chainName).getContractEvents({
        address: d[chainName].hub, abi: abi.hub, eventName: 'Revoked', fromBlock: fromBlocks[chainName],
      });
      const mine = logs.filter((l) => hex32(l.args.originTxHash) === originTxHash);
      if (mine.length) pending.set(chainName, { seenMs: now() - tOrigin, logs: mine });
    }));
    await sleep(POLL_MS);
  }
  const out = {};
  for (const [chainName, hit] of pending) {
    if (!hit) { out[chainName] = { error: 'no Revoked log before timeout' }; continue; }
    const callbackTx = hit.logs[0].transactionHash;
    const block = await pub(chainName).getBlock({ blockNumber: hit.logs[0].blockNumber });
    out[chainName] = {
      callbackTx,
      callbackUrl: link(chainName, 'tx', callbackTx),
      revokedUsers: hit.logs.map((l) => l.args.user),
      wallclockMs: Math.round(hit.seenMs),
      blockTimestamp: Number(block.timestamp),
    };
  }
  return out;
}

async function findReactiveTx(originTxHash) {
  const lasna = pub('lasna');
  const head = await lasna.getBlockNumber();
  const logs = await lasna.getContractEvents({ address: d.reactive, abi: abi.reactive, eventName: 'Tripped', fromBlock: head - 300n });
  const hit = logs.find((l) => hex32(l.args.originTxHash) === originTxHash);
  return hit ? { reactiveTx: hit.transactionHash, reactiveUrl: link('lasna', 'tx', hit.transactionHash), reason: hit.args.reason } : { error: 'Tripped log not found in the last 300 Lasna blocks' };
}

/** After the revoke, the attacker tries the same trick on a real user. It should revert. */
async function attemptDrain(chainName, victimName) {
  const { token, router } = d[chainName];
  const publicClient = pub(chainName);
  const attacker = wallet(chainName, keys.attacker);
  const amount = await publicClient.readContract({ address: token, abi: abi.token, functionName: 'balanceOf', args: [addr(keys[victimName])] });
  const data = encodeFunctionData({ abi: abi.token, functionName: 'transferFrom', args: [addr(keys[victimName]), attacker.account.address, amount] });
  try {
    // A fixed gas limit skips estimation, so the doomed attempt lands on-chain as evidence.
    const hash = await attacker.writeContract({ address: router, abi: abi.router, functionName: 'swapAndBridge', args: [token, data], gas: 200_000n });
    const receipt = await publicClient.waitForTransactionReceipt({ hash });
    return { victim: victimName, chain: chainName, tx: hash, url: link(chainName, 'tx', hash), status: receipt.status };
  } catch (e) {
    return { victim: victimName, chain: chainName, status: 'rejected before broadcast', error: e.shortMessage ?? String(e) };
  }
}

async function trigger(scenario) {
  const base = pub('base');
  const attacker = wallet('base', keys.attacker);
  const { token, router } = d.base;
  if (scenario === 'upgrade') {
    const owner = wallet('base', keys.deployer);
    return owner.writeContract({ address: router, abi: abi.router, functionName: 'upgradeTo', args: [owner.account.address] });
  }
  if (!(await base.readContract({ address: router, abi: abi.router, functionName: 'bugLive' }))) {
    throw new Error('Run `node demo.mjs upgrade` first: the drain needs the buggy router.');
  }
  const canary = addr(keys.canary);
  const amount = await base.readContract({ address: token, abi: abi.token, functionName: 'balanceOf', args: [canary] });
  const data = encodeFunctionData({ abi: abi.token, functionName: 'transferFrom', args: [canary, attacker.account.address, amount] });
  return attacker.writeContract({ address: router, abi: abi.router, functionName: 'swapAndBridge', args: [token, data] });
}

async function run(scenario, i) {
  await ensureArmed();
  await ensureApprovals();
  const fromBlocks = { base: await pub('base').getBlockNumber(), unichain: await pub('unichain').getBlockNumber() };

  console.log(`\n[run ${i}] ${scenario}: sending origin transaction on Base Sepolia`);
  const originTx = await trigger(scenario);
  const receipt = await pub('base').waitForTransactionReceipt({ hash: originTx, pollingInterval: POLL_MS });
  const tOrigin = now();
  const originBlock = await pub('base').getBlock({ blockNumber: receipt.blockNumber });
  console.log(`  origin ${link('base', 'tx', originTx)}`);

  const revokes = await waitForRevokes(originTx.toLowerCase(), fromBlocks, tOrigin);
  for (const [c, r] of Object.entries(revokes)) {
    console.log(r.error ? `  ${c}: ${r.error}` : `  ${c}: revoked ${r.revokedUsers.length} in ${r.wallclockMs} ms (${r.blockTimestamp - Number(originBlock.timestamp)} s by block time) ${r.callbackUrl}`);
  }
  const reactive = await findReactiveTx(originTx.toLowerCase());
  console.log(reactive.error ? `  lasna: ${reactive.error}` : `  lasna ${reactive.reactiveUrl}`);

  // For the upgrade scenario, also turn on the bug on Unichain. Canary is already tripped, so this is ignored.
  if (scenario === 'upgrade' && !(await pub('unichain').readContract({ address: d.unichain.router, abi: abi.router, functionName: 'bugLive' }))) {
    const hash = await wallet('unichain', keys.deployer).writeContract({ address: d.unichain.router, abi: abi.router, functionName: 'upgradeTo', args: [addr(keys.deployer)] });
    await pub('unichain').waitForTransactionReceipt({ hash });
  }
  const attempts = [await attemptDrain('base', 'alice'), await attemptDrain('unichain', 'bob')];
  for (const a of attempts) console.log(`  attacker vs ${a.victim} on ${a.chain}: ${a.status} ${a.url ?? a.error}`);

  return {
    run: i, scenario, at: new Date().toISOString(), pollMs: POLL_MS,
    origin: { tx: originTx, url: link('base', 'tx', originTx), block: Number(receipt.blockNumber), blockTimestamp: Number(originBlock.timestamp) },
    reactive,
    revokes: Object.fromEntries(Object.entries(revokes).map(([c, r]) => [c, r.error ? r : { ...r, blockSeconds: r.blockTimestamp - Number(originBlock.timestamp) }])),
    attackerAttempts: attempts,
  };
}

function median(xs) {
  const s = [...xs].sort((a, b) => a - b);
  return s.length ? s[Math.floor((s.length - 1) / 2)] : null;
}

const scenario = process.argv[2] ?? 'drain';
const runs = scenario === 'upgrade' ? 1 : Number(process.argv[3] ?? 5);
if (!['upgrade', 'drain'].includes(scenario)) throw new Error('Usage: node demo.mjs upgrade | drain [runs]');

const results = [];
for (let i = 1; i <= runs; i++) results.push(await run(scenario, i));

const stamp = new Date().toISOString().replace(/[:.]/g, '-');
saveEvidence(`${scenario}-${stamp}.json`, JSON.stringify(results, null, 2));
const ok = (c) => results.map((r) => r.revokes[c]).filter((r) => !r.error);
for (const c of ['base', 'unichain']) {
  const xs = ok(c).map((r) => r.wallclockMs);
  console.log(`\n${c}: ${xs.length}/${runs} runs revoked, median ${median(xs)} ms, range ${Math.min(...xs)}-${Math.max(...xs)} ms`);
}
console.log(`Evidence saved to evidence/${scenario}-${stamp}.json`);
