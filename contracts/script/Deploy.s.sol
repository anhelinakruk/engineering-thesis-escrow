// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Script, console} from "forge-std/Script.sol";
import {Escrow} from "../src/Escrow.sol";

// ARBITER_ADDRESS from env, deployer key passed to forge (--account).
contract Deploy is Script {
    function run() external returns (Escrow escrow) {
        address arbiter = vm.envAddress("ARBITER_ADDRESS");

        vm.startBroadcast();
        escrow = new Escrow(arbiter);
        vm.stopBroadcast();

        console.log("Escrow deployed at", address(escrow));
        console.log("Arbiter", arbiter);
    }
}
