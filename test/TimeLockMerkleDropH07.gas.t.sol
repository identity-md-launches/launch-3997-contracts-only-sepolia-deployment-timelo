// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TimeLockMerkleDropH07} from "../src/TimeLockMerkleDropH07.sol";
import {DropFixture} from "./utils/DropFixture.sol";
import {WalletGas} from "./utils/WalletGas.sol";

/// @dev A recipient whose `receive` is expensive: a sweep that forwards too little gas to it must
/// revert, never report success with the ETH left behind.
contract HungryRecipient {
    uint256[8] public slots;
    uint256 public received;

    event Banked(uint256 amount);

    receive() external payable {
        for (uint256 i; i < slots.length; ++i) {
            slots[i] = block.timestamp + i;
        }
        received += msg.value;
        emit Banked(msg.value);
    }
}

/// @notice `sweepAfterExpiry` catches a failed call, so it is checked at the gas a wallet sends: the
/// lowest limit at which the call does not revert. `claim` and `receive` are checked alongside it.
contract TimeLockMerkleDropH07GasTest is DropFixture, WalletGas {
    HungryRecipient internal hungry;
    address payable internal treasury = payable(makeAddr("treasury"));

    function setUp() public override {
        super.setUp();
        hungry = new HungryRecipient();
    }

    function _sweepData(address to) internal view returns (bytes memory) {
        return abi.encodeCall(drop.sweepAfterExpiry, (payable(to)));
    }

    function test_SweepToAFreshAccountDoesTheSameAtAWalletsGas() public {
        _fund(address(drop), 3 ether);
        vm.warp(EXPIRES_AT);
        assertSameAtWalletGas(LAUNCH_OWNER, address(drop), _sweepData(treasury));
    }

    function test_SweepToAnExpensiveContractDoesTheSameAtAWalletsGas() public {
        _fund(address(drop), 3 ether);
        vm.warp(EXPIRES_AT);
        assertSameAtWalletGas(LAUNCH_OWNER, address(drop), _sweepData(address(hungry)));
    }

    function test_SweepOfNothingDoesTheSameAtAWalletsGas() public {
        vm.warp(EXPIRES_AT);
        assertSameAtWalletGas(LAUNCH_OWNER, address(drop), _sweepData(address(hungry)));
    }

    function test_ClaimDoesTheSameAtAWalletsGas() public {
        vm.warp(UNLOCK_AT);
        assertSameAtWalletGas(alice, address(testDrop), abi.encodeCall(testDrop.claim, (3, leaves[3], proofFor(3))));
    }

    function test_ReceiveDoesTheSameAtAWalletsGas() public {
        vm.deal(alice, 1 ether);
        assertSameAtWalletGas(alice, address(drop), 1 ether, "");
    }

    /// @dev Whatever gas is sent, a sweep either pays the whole balance or changes nothing.
    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_SweepAtAnyGasIsAllOrNothing(uint256 gasLimit, uint96 amount) public {
        gasLimit = bound(gasLimit, 21_000, 400_000);
        vm.deal(address(drop), amount);
        vm.warp(EXPIRES_AT);

        bytes memory data = _sweepData(address(hungry));
        vm.prank(LAUNCH_OWNER);
        (bool ok,) = address(drop).call{gas: gasLimit}(data);

        assertEq(address(drop).balance, ok ? 0 : amount, "drop balance");
        assertEq(address(hungry).balance, ok ? amount : 0, "recipient balance");
        assertEq(hungry.received(), ok ? amount : 0, "recipient's work was skipped");

        // Running short leaves nothing locked: the same sweep works with enough gas.
        if (!ok) {
            vm.prank(LAUNCH_OWNER);
            drop.sweepAfterExpiry(payable(address(hungry)));
            assertEq(hungry.received(), amount);
        }
    }

    /// @dev Whatever gas is sent, a claim either writes the bit and the whole record or neither.
    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_ClaimAtAnyGasIsAllOrNothing(uint256 gasLimit, uint256 index) public {
        gasLimit = bound(gasLimit, 21_000, 200_000);
        vm.warp(UNLOCK_AT);

        bytes memory data = abi.encodeCall(testDrop.claim, (index, leaves[4], proofFor(4)));
        vm.prank(alice);
        (bool ok,) = address(testDrop).call{gas: gasLimit}(data);

        if (ok) _assertClaimed(testDrop, index, alice, leaves[4], UNLOCK_AT);
        else _assertUnclaimed(testDrop, index);
    }
}
