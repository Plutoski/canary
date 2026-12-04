#!/usr/bin/env bash
# Deploys Canary end to end and writes deployments/testnet.json.
#   1. CanaryReactive on Reactive Lasna (or reuses REACTIVE if set)
#   2. CanaryHub + DemoToken + LeakyRouter on Base Sepolia and Unichain Sepolia
#   3. Configures CanaryReactive under protocol id PID: targets, canary, Upgraded watches
#   4. Verifies sources on Sourcify, so explorers decode Revoked and Tripped events
# Needs: scripts/.env with DEPLOYER_KEY and CANARY_KEY (run `npm run wallets` first).
# Optional: REACTIVE=0x... to reuse a reactive contract (then PID must be new), HUB_FUND_WEI (default 0.01 ETH).
set -euo pipefail
cd "$(dirname "$0")/.."
set -a; source scripts/.env; set +a

CANARY=$(cast wallet address --private-key "$CANARY_KEY")
FORGE="forge script --broadcast --slow --private-key $DEPLOYER_KEY"
BASE_PROXY=0x476F44b11F5C942c58f4c8E3d0300E5710743585
UNI_PROXY=0x775c9B990ADe401060B78D0e98684eEf8d2466C1

addr() { # addr <script file> <chain id> <contract name>
  node -e '
    const r = require(`./broadcast/${process.argv[1]}/${process.argv[2]}/run-latest.json`);
    const t = r.transactions.find((t) => t.contractName === process.argv[3] && t.transactionType === "CREATE");
    if (!t) { console.error(`no ${process.argv[3]} in ${process.argv[1]}`); process.exit(1); }
    console.log(t.contractAddress);
  ' "$1" "$2" "$3"
}

echo "== 1/4 CanaryReactive on Lasna"
if [ -n "${REACTIVE:-}" ]; then
  if [ -z "${PID:-}" ]; then echo "REACTIVE is reused: set PID to a protocol id it has not used yet (e.g. PID=2)"; exit 1; fi
  echo "reusing CanaryReactive $REACTIVE as protocol $PID"
else
  $FORGE script/DeployReactive.s.sol --rpc-url lasna
  export REACTIVE=$(addr DeployReactive.s.sol 5318007 CanaryReactive)
  echo "CanaryReactive $REACTIVE"
fi
export PID=${PID:-1}

echo "== 2/4 hubs on Base Sepolia and Unichain Sepolia"
$FORGE script/DeployHub.s.sol --rpc-url base_sepolia
$FORGE script/DeployHub.s.sol --rpc-url unichain_sepolia
export HUB_BASE=$(addr DeployHub.s.sol 84532 CanaryHub) TOKEN_BASE=$(addr DeployHub.s.sol 84532 DemoToken) ROUTER_BASE=$(addr DeployHub.s.sol 84532 LeakyRouter)
export HUB_UNI=$(addr DeployHub.s.sol 1301 CanaryHub) TOKEN_UNI=$(addr DeployHub.s.sol 1301 DemoToken) ROUTER_UNI=$(addr DeployHub.s.sol 1301 LeakyRouter)

echo "== 3/4 configure CanaryReactive (protocol $PID, canary $CANARY)"
export CANARY
$FORGE script/ConfigureReactive.s.sol --rpc-url lasna

mkdir -p deployments
cat > deployments/testnet.json <<JSON
{
  "pid": $PID,
  "reactive": "$REACTIVE",
  "canary": "$CANARY",
  "base": { "hub": "$HUB_BASE", "token": "$TOKEN_BASE", "router": "$ROUTER_BASE" },
  "unichain": { "hub": "$HUB_UNI", "token": "$TOKEN_UNI", "router": "$ROUTER_UNI" }
}
JSON
cat deployments/testnet.json

echo "== 4/4 verify sources on Sourcify (failures here do not undo the deploy)"
verify() { # verify <chain id> <address> <contract> [constructor args]
  forge verify-contract --verifier sourcify --chain "$1" "$2" "$3" ${4:+--constructor-args $4} >/dev/null 2>&1 \
    && echo "  verified $3 on $1" || echo "  could not verify $3 on $1 (deploy is fine; retry later)"
}
verify 5318007 "$REACTIVE" src/CanaryReactive.sol:CanaryReactive
for chain in 84532 1301; do
  if [ "$chain" = 84532 ]; then hub=$HUB_BASE token=$TOKEN_BASE router=$ROUTER_BASE proxy=$BASE_PROXY rpc=base_sepolia
  else hub=$HUB_UNI token=$TOKEN_UNI router=$ROUTER_UNI proxy=$UNI_PROXY rpc=unichain_sepolia; fi
  shield=$(cast call "$hub" "SHIELD()(address)" --rpc-url $rpc)
  verify $chain "$hub" src/CanaryHub.sol:CanaryHub "$(cast abi-encode 'c(address,address)' $proxy $REACTIVE)"
  verify $chain "$shield" src/CanaryShield.sol:CanaryShield "$(cast abi-encode 'c(address)' $hub)"
  verify $chain "$token" src/demo/DemoToken.sol:DemoToken
  verify $chain "$router" src/demo/LeakyRouter.sol:LeakyRouter
done
echo "Deployed. Next: cd scripts && npm run setup"
