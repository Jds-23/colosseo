// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script} from "forge-std/Script.sol";
import {stdJson} from "forge-std/StdJson.sol";

import {LpNamer} from "../src/LpNamer.sol";
import {IPermissionedRegistry, IVerifiableFactory, RegistryRoles} from "../src/interfaces/IENSv2.sol";
import {DnsName} from "../src/libraries/DnsName.sol";

interface IEthRegistry {
    function findExpiry(string calldata label) external view returns (uint64);
}

contract DeployLpNamer is Script {
    using stdJson for string;

    function run() external {
        string memory ens = vm.readFile(string.concat(vm.projectRoot(), "/deployments/sepolia.json"));
        string memory path = string.concat(vm.projectRoot(), "/", vm.envOr("DEPLOY_OUT", string("deployments/fork.json")));
        string memory j = vm.readFile(path);
        IPermissionedRegistry parent = IPermissionedRegistry(ens.readAddress(".ens.colosseoRegistry"));
        uint64 expiry = IEthRegistry(ens.readAddress(".ens.ethRegistry")).findExpiry("colosseo");
        uint256 pk = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(pk);

        vm.startBroadcast(pk);
        LpNamer lp = new LpNamer(
            IVerifiableFactory(ens.readAddress(".ens.verifiableFactory")),
            ens.readAddress(".ens.userRegistryImpl"),
            ens.readAddress(".ens.permissionedResolverImpl"),
            expiry,
            DnsName.prepend("lp", DnsName.prepend("colosseo", DnsName.prepend("eth", hex"00")))
        );
        parent.grantRootRoles(RegistryRoles.REGISTRAR, deployer);
        parent.register("lp", deployer, address(lp.registry()), address(0), 0, expiry);
        vm.stopBroadcast();

        string memory o = "root";
        vm.serializeJson(o, j);
        vm.writeJson(vm.serializeAddress(o, "lpNamer", address(lp)), path);
    }
}
