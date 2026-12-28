// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH07} from "../src/TimeLockMerkleDropH07.sol";

/// @dev Stands in for the launch factory: deploys init code exactly as given, with CREATE2.
contract Create2Deployer {
    function deploy(bytes memory code, bytes32 salt) external payable returns (address created) {
        assembly ("memory-safe") {
            created := create2(callvalue(), add(code, 32), mload(code), salt)
        }
    }
}

/// @notice Deployment properties the launch relies on: no constructor arguments, no dependence on the
/// clock or on who deploys, bounded size and no escape opcodes.
contract TimeLockMerkleDropH07DeployTest is Test {
    uint256 internal constant UNLOCK_AT = 1_798_675_200;
    uint256 internal constant EXPIRES_AT = 1_798_761_600;
    address internal constant LAUNCH_OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    Create2Deployer internal factory;

    function setUp() public {
        factory = new Create2Deployer();
    }

    function test_DeploysFromBareCreationCodeThroughAFactory() public {
        bytes memory code = type(TimeLockMerkleDropH07).creationCode;
        bytes32 salt = keccak256("hour-07");

        address predicted = vm.computeCreate2Address(salt, keccak256(code), address(factory));
        address created = factory.deploy(code, salt);

        assertEq(created, predicted);
        assertGt(created.code.length, 0);

        TimeLockMerkleDropH07 deployed = TimeLockMerkleDropH07(payable(created));
        assertEq(deployed.owner(), LAUNCH_OWNER);
        assertTrue(deployed.owner() != address(factory), "factory owns the drop");
        assertTrue(deployed.owner() != address(this), "caller of the factory owns the drop");
        assertTrue(deployed.owner() != tx.origin, "tx.origin owns the drop");
        assertEq(created.balance, 0);
    }

    function test_FactoryHasNoPowerOverTheDrop() public {
        address created = factory.deploy(type(TimeLockMerkleDropH07).creationCode, bytes32(0));
        TimeLockMerkleDropH07 deployed = TimeLockMerkleDropH07(payable(created));
        vm.deal(created, 1 ether);
        vm.warp(EXPIRES_AT);

        vm.expectRevert(TimeLockMerkleDropH07.NotOwner.selector);
        vm.prank(address(factory));
        deployed.sweepAfterExpiry(payable(address(factory)));
    }

    function test_ConstructorIsNotPayable() public {
        vm.deal(address(this), 1 ether);
        address created = factory.deploy{value: 1}(type(TimeLockMerkleDropH07).creationCode, bytes32(0));
        assertEq(created, address(0), "constructor accepted ETH");
    }

    function test_DeploysBeforeDuringAndAfterTheWindow() public {
        uint256[7] memory times =
            [uint256(0), 1, UNLOCK_AT - 1, UNLOCK_AT, EXPIRES_AT - 1, EXPIRES_AT, uint256(type(uint64).max)];
        for (uint256 i; i < times.length; ++i) {
            vm.warp(times[i]);
            TimeLockMerkleDropH07 deployed = new TimeLockMerkleDropH07();
            assertEq(deployed.isWindowOpen(), times[i] >= UNLOCK_AT && times[i] < EXPIRES_AT);
            assertFalse(deployed.isClaimed(0));
        }
    }

    function testFuzz_ConstructorNeverRevertsOnTimestamp(uint256 timestamp, bytes32 salt) public {
        vm.warp(timestamp);
        address created = factory.deploy(type(TimeLockMerkleDropH07).creationCode, salt);
        assertTrue(created != address(0), "constructor reverted");

        TimeLockMerkleDropH07 deployed = TimeLockMerkleDropH07(payable(created));
        assertEq(deployed.owner(), LAUNCH_OWNER);
        assertEq(deployed.totalSupply(), 0);
        assertEq(deployed.isWindowOpen(), timestamp >= UNLOCK_AT && timestamp < EXPIRES_AT);
    }

    /// @dev The same scan the launch's protected floor runs: only bytes execution can reach count.
    function test_RuntimeIsBoundedAndHasNoEscapeOpcodes() public {
        bytes memory initCode = type(TimeLockMerkleDropH07).creationCode;
        assertLe(initCode.length, 49_152, "init code exceeds EIP-3860");

        bytes memory code = address(new TimeLockMerkleDropH07()).code;
        assertGt(code.length, 0, "missing runtime");
        assertLe(code.length, 24_576, "runtime exceeds EIP-170");

        bool reachable = true;
        for (uint256 j; j < code.length; ++j) {
            uint8 op = uint8(code[j]);
            if (op == 0x5b) reachable = true;
            if (op >= 0x60 && op <= 0x7f) {
                j += op - 0x5f;
                continue;
            }
            if (reachable) {
                assertTrue(op != 0xf4, "DELEGATECALL");
                assertTrue(op != 0xf2, "CALLCODE");
                assertTrue(op != 0xff, "SELFDESTRUCT");
            }
            if (op == 0x00 || op == 0x56 || op == 0xf3 || op == 0xfd || op == 0xfe || op == 0xff) reachable = false;
        }
    }
}
