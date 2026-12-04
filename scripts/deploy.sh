#!/usr/bin/env bash
# Deploys Canary end to end and writes deployments/testnet.json.
#   1. CanaryReactive on Reactive Lasna
#   2. CanaryHub + DemoToken + LeakyRouter on Base Sepolia and Unichain Sepolia
#   3. Configures CanaryReactive: targets, canary, Upgraded watches
# Needs: scripts/.env with DEPLOYER_KEY and CANARY_KEY (run `npm run wallets` first).
set -euo pipefail
cd "$(dirname "$0")/.."
set -a; source scripts/.env; set +a

CANARY=$(cast wallet address --private-key "$CANARY_KEY")
FORGE="forge script --broadcast --slow --private-key $DEPLOYER_KEY"

addr() { # addr <script file> <chain id> <contract name>
  node -e '
    const r = require(`./broadcast/${process.argv[1]}/${process.argv[2]}/run-latest.json`);
    const t = r.transactions.find((t) => t.contractName === process.argv[3] && t.transactionType === "CREATE");
    if (!t) { console.error(`no ${process.argv[3]} in ${process.argv[1]}`); process.exit(1); }
    console.log(t.contractAddress);
  ' "$1" "$2" "$3"
}

echo "== 1/3 CanaryReactive on Lasna"
if [ -n "${REACTIVE:-}" ]; then
  echo "reusing CanaryReactive $REACTIVE (unset REACTIVE to deploy a new one)"
else
  $FORGE script/DeployReactive.s.sol --rpc-url lasna
  export REACTIVE=$(addr DeployReactive.s.sol 5318007 CanaryReactive)
  echo "CanaryReactive $REACTIVE"
fi

echo "== 2/3 hubs on Base Sepolia and Unichain Sepolia"
$FORGE script/DeployHub.s.sol --rpc-url base_sepolia
$FORGE script/DeployHub.s.sol --rpc-url unichain_sepolia
export HUB_BASE=$(addr DeployHub.s.sol 84532 CanaryHub) TOKEN_BASE=$(addr DeployHub.s.sol 84532 DemoToken) ROUTER_BASE=$(addr DeployHub.s.sol 84532 LeakyRouter)
export HUB_UNI=$(addr DeployHub.s.sol 1301 CanaryHub) TOKEN_UNI=$(addr DeployHub.s.sol 1301 DemoToken) ROUTER_UNI=$(addr DeployHub.s.sol 1301 LeakyRouter)

echo "== 3/3 configure CanaryReactive (canary $CANARY)"
export CANARY
$FORGE script/ConfigureReactive.s.sol --rpc-url lasna

mkdir -p deployments
cat > deployments/testnet.json <<EOF
{
  "pid": 1,
  "reactive": "$REACTIVE",
  "canary": "$CANARY",
  "base": { "hub": "$HUB_BASE", "token": "$TOKEN_BASE", "router": "$ROUTER_BASE" },
  "unichain": { "hub": "$HUB_UNI", "token": "$TOKEN_UNI", "router": "$ROUTER_UNI" }
}
EOF
cat deployments/testnet.json
echo "Deployed. Next: cd scripts && npm run setup"
