// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Script, console} from "forge-std/Script.sol";
import {Escrow} from "../src/Escrow.sol";

// env: ESCROW_CONTRACT, ESCROW_ID, RULING (seller | buyer | split + TO_SELLER_WEI).
contract Resolve is Script {
    function run() external {
        Escrow escrow = Escrow(vm.envAddress("ESCROW_CONTRACT"));
        uint256 id = vm.envUint("ESCROW_ID");
        bytes32 ruling = keccak256(bytes(vm.envString("RULING")));

        vm.startBroadcast();
        if (ruling == keccak256("seller")) {
            escrow.resolveForSeller(id);
        } else if (ruling == keccak256("buyer")) {
            escrow.resolveForBuyer(id);
        } else if (ruling == keccak256("split")) {
            escrow.resolveSplit(id, vm.envUint("TO_SELLER_WEI"));
        } else {
            revert("RULING must be seller, buyer or split");
        }
        vm.stopBroadcast();

        console.log("Escrow", id, "resolved for", vm.envString("RULING"));
    }
}
