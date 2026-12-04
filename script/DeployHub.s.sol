// SPDX-License-Identifier: MIT
pragma solidity 0.8.29;

import {Script, console2} from "forge-std/Script.sol";
import {IPayable} from "reactive-lib/interfaces/IPayable.sol";
import {CanaryHub} from "../src/CanaryHub.sol";
import {DemoToken} from "../src/demo/DemoToken.sol";
import {LeakyRouter} from "../src/demo/LeakyRouter.sol";

/// Run once per destination chain (Base Sepolia, Unichain Sepolia).
/// forge script script/DeployHub.s.sol --rpc-url base_sepolia --broadcast --private-key $PRIVATE_KEY
contract DeployHub is Script {
    function run() external {
        address reactive = vm.envAddress("REACTIVE");
        uint256 funding = vm.envOr("HUB_FUND_WEI", uint256(0.01 ether));
        address proxy;
        if (block.chainid == 84532) proxy = 0x476F44b11F5C942c58f4c8E3d0300E5710743585;
        else if (block.chainid == 1301) proxy = 0x775c9B990ADe401060B78D0e98684eEf8d2466C1;
        else revert("unsupported chain");

        vm.startBroadcast();
        CanaryHub hub = new CanaryHub{value: funding}(IPayable(payable(proxy)), reactive);
        DemoToken token = new DemoToken();
        LeakyRouter router = new LeakyRouter();
        vm.stopBroadcast();

        console2.log("chainId", block.chainid);
        console2.log("CanaryHub", address(hub));
        console2.log("CanaryShield", address(hub.SHIELD()));
        console2.log("DemoToken", address(token));
        console2.log("LeakyRouter", address(router));
    }
}
