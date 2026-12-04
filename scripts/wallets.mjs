// Creates the four throwaway demo wallets (alice, bob, canary, attacker) and appends their keys to scripts/.env.
// They only ever hold testnet funds sent by setup.mjs.
import 'dotenv/config';
import { appendFileSync } from 'node:fs';
import { generatePrivateKey, privateKeyToAccount } from 'viem/accounts';

// alice and bob are enrolled on both chains; carol..heidi join them on Base for the race benchmark.
const names = ['ALICE', 'BOB', 'CANARY', 'ATTACKER', 'CAROL', 'DAVE', 'ERIN', 'FRANK', 'GRACE', 'HEIDI'];
const lines = [];
for (const name of names) {
  const key = process.env[`${name}_KEY`] ?? generatePrivateKey();
  if (!process.env[`${name}_KEY`]) lines.push(`${name}_KEY=${key}`);
  console.log(`${name.toLowerCase().padEnd(9)} ${privateKeyToAccount(key).address}`);
}
if (lines.length) appendFileSync(new URL('./.env', import.meta.url), `\n${lines.join('\n')}\n`);
console.log(lines.length ? `\nAdded ${lines.length} keys to scripts/.env` : '\nAll demo keys already present.');
