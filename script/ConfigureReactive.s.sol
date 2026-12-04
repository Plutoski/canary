// SPDX-License-Identifier: MIT
pragma solidity 0.8.29;

import {Script, console2} from "forge-std/Script.sol";
import {CanaryReactive} from "../src/CanaryReactive.sol";

/// Run on Lasna after both hubs are deployed.
/// forge script script/ConfigureReactive.s.sol --rpc-url lasna --broadcast --private-key $PRIVATE_KEY
contract ConfigureReactive is Script {
    uint256 constant BASE = 84532;
    uint256 constant UNI = 1301;
    uint256 constant UPGRADED = uint256(keccak256("Upgraded(address)"));

    function run() external {
        CanaryReactive r = CanaryReactive(payable(vm.envAddress("REACTIVE")));
        // A reused reactive contract keeps its old targets, so each new set of hubs gets a fresh protocol id.
        uint256 PID = vm.envOr("PID", uint256(1));
        address hubBase = vm.envAddress("HUB_BASE");
        address hubUni = vm.envAddress("HUB_UNI");
        address routerBase = vm.envAddress("ROUTER_BASE");
        address routerUni = vm.envAddress("ROUTER_UNI");
        address tokenBase = vm.envAddress("TOKEN_BASE");
        address canary = vm.envAddress("CANARY");

        vm.startBroadcast();
        r.addTarget(PID, BASE, hubBase, routerBase);
        r.addTarget(PID, UNI, hubUni, routerUni);
        r.addCanary(PID, BASE, tokenBase, canary);
        r.watchEvent(PID, BASE, routerBase, UPGRADED);
        r.watchEvent(PID, UNI, routerUni, UPGRADED);
        vm.stopBroadcast();

        console2.log("configured protocol", PID, "on", address(r));
    }
}
