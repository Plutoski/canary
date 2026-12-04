// SPDX-License-Identifier: MIT
pragma solidity 0.8.29;

import {Script, console2} from "forge-std/Script.sol";
import {CanaryReactive} from "../src/CanaryReactive.sol";

/// forge script script/DeployReactive.s.sol --rpc-url lasna --broadcast --private-key $PRIVATE_KEY
contract DeployReactive is Script {
    function run() external {
        uint256 funding = vm.envOr("REACTIVE_FUND_WEI", uint256(1 ether));
        vm.startBroadcast();
        CanaryReactive reactive = new CanaryReactive{value: funding}();
        vm.stopBroadcast();
        console2.log("CanaryReactive", address(reactive));
    }
}
