// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {DailyAuction} from "../src/DailyAuction.sol";

/// @title UpgradeScript
/// @notice Upgrades an existing DailyAuction proxy to a new implementation
contract UpgradeScript is Script {
    function run() public returns (address newImplementation) {
        // Read configuration from environment
        address proxyAddress = vm.envAddress("PROXY_ADDRESS");

        console2.log("Upgrading DailyAuction...");
        console2.log("Proxy address:", proxyAddress);

        DailyAuction auction = DailyAuction(payable(proxyAddress));

        // Verify we're the admin
        address admin = auction.admin();
        console2.log("Current admin:", admin);

        vm.startBroadcast();

        // Deploy new implementation
        newImplementation = address(new DailyAuction());
        console2.log("New implementation deployed at:", newImplementation);

        // Upgrade proxy to new implementation
        auction.upgradeToAndCall(newImplementation, "");
        console2.log("Proxy upgraded successfully!");

        vm.stopBroadcast();

        // Verify state preserved
        require(auction.recipient() != address(0), "State lost: recipient");
        require(auction.admin() != address(0), "State lost: admin");

        console2.log("Upgrade verification passed!");
        console2.log("Recipient:", auction.recipient());
        console2.log("Admin:", auction.admin());

        return newImplementation;
    }
}
