// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {DailyAuction} from "../src/DailyAuction.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

/// @title DeployScript
/// @notice Deploys the DailyAuction contract with a UUPS proxy
contract DeployScript is Script {
    function run() public returns (address proxy, address implementation) {
        // Read configuration from environment
        address recipient = vm.envAddress("RECIPIENT_ADDRESS");
        address admin = vm.envAddress("ADMIN_ADDRESS");

        console2.log("Deploying DailyAuction...");
        console2.log("Recipient:", recipient);
        console2.log("Admin:", admin);

        vm.startBroadcast();

        // Deploy implementation
        implementation = address(new DailyAuction());
        console2.log("Implementation deployed at:", implementation);

        // Prepare initialization data
        bytes memory initData = abi.encodeWithSelector(
            DailyAuction.initialize.selector,
            recipient,
            admin
        );

        // Deploy proxy
        proxy = address(new ERC1967Proxy(implementation, initData));
        console2.log("Proxy deployed at:", proxy);

        vm.stopBroadcast();

        // Verify deployment
        DailyAuction auction = DailyAuction(payable(proxy));
        require(auction.recipient() == recipient, "Recipient mismatch");
        require(auction.admin() == admin, "Admin mismatch");

        console2.log("Deployment successful!");
        console2.log("Current day:", auction.getCurrentDay());

        return (proxy, implementation);
    }
}

/// @title DeployTestnetScript
/// @notice Deploys to testnet with hardcoded test addresses
contract DeployTestnetScript is Script {
    function run() public returns (address proxy, address implementation) {
        // For testnet, use the deployer as both recipient and admin
        address deployer = vm.addr(vm.envUint("PRIVATE_KEY"));

        console2.log("Deploying DailyAuction to testnet...");
        console2.log("Deployer (recipient & admin):", deployer);

        vm.startBroadcast();

        // Deploy implementation
        implementation = address(new DailyAuction());
        console2.log("Implementation deployed at:", implementation);

        // Prepare initialization data
        bytes memory initData = abi.encodeWithSelector(
            DailyAuction.initialize.selector,
            deployer, // recipient
            deployer  // admin
        );

        // Deploy proxy
        proxy = address(new ERC1967Proxy(implementation, initData));
        console2.log("Proxy deployed at:", proxy);

        vm.stopBroadcast();

        console2.log("Testnet deployment successful!");

        return (proxy, implementation);
    }
}
