// Prepares the demo on Base Sepolia and Unichain Sepolia:
//   1. funds alice, bob, canary and attacker with a little test ETH from the deployer
//   2. mints tUSD to alice and bob, who approve the router for an unlimited amount (the risky habit Canary protects)
//   3. delegates alice and bob to CanaryShield with EIP-7702 and enrolls them in the hub, in one type-4 transaction
//   4. on Base Sepolia, mints tUSD to the canary wallet and has it approve the router (it never moves again)
// Safe to re-run: every step checks state first.
import { maxUint256, parseEther, parseUnits } from 'viem';
import { privateKeyToAccount } from 'viem/accounts';
import { abi, demoKeys, loadDeployments, pub, wallet, RACE_VICTIMS } from './lib.mjs';

const keys = demoKeys();
const d = loadDeployments();
const GAS_TOPUP = parseEther(process.env.GAS_TOPUP_ETH ?? '0.0001');
const USER_TUSD = parseUnits('1000', 6);
const CANARY_TUSD = parseUnits('5000', 6);

async function send(client, publicClient, request, label) {
  const hash = await client.writeContract(request);
  const receipt = await publicClient.waitForTransactionReceipt({ hash });
  if (receipt.status !== 'success') throw new Error(`${label} reverted: ${hash}`);
  console.log(`  ${label}: ${hash}`);
  return hash;
}

async function fund(name, publicClient, deployer, address) {
  const balance = await publicClient.getBalance({ address });
  if (balance >= GAS_TOPUP / 2n) return;
  const hash = await deployer.sendTransaction({ to: address, value: GAS_TOPUP });
  await publicClient.waitForTransactionReceipt({ hash });
  console.log(`  funded ${name}: ${hash}`);
}

async function prepareUser(chainName, name, key, { hub, token, router }) {
  const publicClient = pub(chainName);
  const user = wallet(chainName, key);
  const address = user.account.address;

  if ((await publicClient.readContract({ address: token, abi: abi.token, functionName: 'balanceOf', args: [address] })) < USER_TUSD) {
    await send(user, publicClient, { address: token, abi: abi.token, functionName: 'mint', args: [address, USER_TUSD] }, `${name} mint tUSD`);
  }
  if ((await publicClient.readContract({ address: token, abi: abi.token, functionName: 'allowance', args: [address, router] })) === 0n) {
    await send(user, publicClient, { address: token, abi: abi.token, functionName: 'approve', args: [router, maxUint256] }, `${name} unlimited approval to router`);
  }
  if (!(await publicClient.readContract({ address: hub, abi: abi.hub, functionName: 'isShielded', args: [address] }))) {
    const shield = await publicClient.readContract({ address: hub, abi: abi.hub, functionName: 'SHIELD' });
    const authorization = await user.signAuthorization({ contractAddress: shield, executor: 'self' });
    await send(user, publicClient, {
      address: hub, abi: abi.hub, functionName: 'enroll', args: [token, router], authorizationList: [authorization],
    }, `${name} 7702 delegation + enroll`);
  } else {
    await send(user, publicClient, { address: hub, abi: abi.hub, functionName: 'enroll', args: [token, router] }, `${name} enroll (already delegated)`);
  }
}

async function prepareCanary(chainName, { token, router }) {
  const publicClient = pub(chainName);
  const deployer = wallet(chainName, keys.deployer);
  const canary = privateKeyToAccount(keys.canary).address;
  if ((await publicClient.readContract({ address: token, abi: abi.token, functionName: 'balanceOf', args: [canary] })) < CANARY_TUSD) {
    await send(deployer, publicClient, { address: token, abi: abi.token, functionName: 'mint', args: [canary, CANARY_TUSD] }, 'mint tUSD to canary');
  }
  if ((await publicClient.readContract({ address: token, abi: abi.token, functionName: 'allowance', args: [canary, router] })) === 0n) {
    await send(wallet(chainName, keys.canary), publicClient, { address: token, abi: abi.token, functionName: 'approve', args: [router, maxUint256] }, 'canary unlimited approval to router');
  }
}

for (const chainName of ['base', 'unichain']) {
  console.log(`\n== ${chainName} ==`);
  const publicClient = pub(chainName);
  const deployer = wallet(chainName, keys.deployer);
  // The race benchmark needs extra victims on Base only. Run `npm run wallets` again to create them.
  const users = chainName === 'base' ? RACE_VICTIMS.filter((n) => keys[n]) : ['alice', 'bob'];
  for (const name of [...users, 'canary', 'attacker']) {
    await fund(name, publicClient, deployer, privateKeyToAccount(keys[name]).address);
  }
  for (const name of users) await prepareUser(chainName, name, keys[name], d[chainName]);
  if (chainName === 'base') await prepareCanary(chainName, d[chainName]);
}
console.log('\nSetup complete.');
