// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "forge-std/Script.sol";
import {EscrowMarket} from "../src/EscrowMarket.sol";

contract Deploy is Script {
    function run() external {
        address admin = vm.envAddress("ADMIN_ADDRESS"); // from env
        vm.startBroadcast();
        new EscrowMarket(admin);
        vm.stopBroadcast();
    }
}
