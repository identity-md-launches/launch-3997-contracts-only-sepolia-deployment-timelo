// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {TimeLockMerkleDropH07} from "../src/TimeLockMerkleDropH07.sol";
import {DropFixture} from "./utils/DropFixture.sol";

/// @dev Placed at the owner's address to prove the guard: it is the only caller that passes the owner
/// check, so it is the only one that can reach the guard from inside a sweep.
contract ReentrantOwner {
    TimeLockMerkleDropH07 public drop;
    bool public swallow;
    bool public reentered;
    bytes4 public innerRevert;

    function arm(TimeLockMerkleDropH07 drop_, bool swallow_) external {
        drop = drop_;
        swallow = swallow_;
    }

    function attack() external {
        drop.sweepAfterExpiry(payable(address(this)));
    }

    receive() external payable {
        if (reentered) return;
        reentered = true;
        if (swallow) {
            try drop.sweepAfterExpiry(payable(address(this))) {}
            catch (bytes memory reason) {
                innerRevert = bytes4(reason);
            }
        } else {
            drop.sweepAfterExpiry(payable(address(this)));
        }
    }
}

contract RejectsEth {
    receive() external payable {
        revert("no thanks");
    }
}

/// @notice `sweepAfterExpiry` gating, accounting and reentrancy, and the `receive` function.
contract TimeLockMerkleDropH07SweepTest is DropFixture {
    address payable internal treasury = payable(makeAddr("treasury"));

    /*//////////////////////////////////////////////////////////////
                               TIME GATING
    //////////////////////////////////////////////////////////////*/

    function test_SweepRevertsBeforeExpiryAtEveryBoundary() public {
        _fund(address(drop), 3 ether);
        uint256[5] memory times = [uint256(1), UNLOCK_AT - 1, UNLOCK_AT, UNLOCK_AT + 43_200, EXPIRES_AT - 1];
        for (uint256 i; i < times.length; ++i) {
            vm.warp(times[i]);
            vm.expectRevert(TimeLockMerkleDropH07.NotExpired.selector);
            vm.prank(LAUNCH_OWNER);
            drop.sweepAfterExpiry(treasury);
        }
        assertEq(address(drop).balance, 3 ether);
        assertEq(treasury.balance, 0);
    }

    function test_SweepSucceedsExactlyAtExpiry() public {
        _fund(address(drop), 3 ether);
        vm.warp(EXPIRES_AT);

        vm.expectEmit(address(drop));
        emit TimeLockMerkleDropH07.SweptAfterExpiry(treasury, 3 ether);
        vm.prank(LAUNCH_OWNER);
        drop.sweepAfterExpiry(treasury);

        assertEq(address(drop).balance, 0);
        assertEq(treasury.balance, 3 ether);
    }

    function test_SweepSucceedsLongAfterExpiry() public {
        _fund(address(drop), 1 ether);
        vm.warp(EXPIRES_AT + 3650 days);
        vm.prank(LAUNCH_OWNER);
        drop.sweepAfterExpiry(treasury);
        assertEq(treasury.balance, 1 ether);
    }

    /*//////////////////////////////////////////////////////////////
                              ACCESS CONTROL
    //////////////////////////////////////////////////////////////*/

    function test_SweepRevertsForNonOwnerBeforeAndAfterExpiry() public {
        _fund(address(drop), 1 ether);

        vm.warp(EXPIRES_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH07.NotOwner.selector);
        vm.prank(stranger);
        drop.sweepAfterExpiry(payable(stranger));

        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH07.NotOwner.selector);
        vm.prank(stranger);
        drop.sweepAfterExpiry(payable(stranger));

        assertEq(address(drop).balance, 1 ether);
    }

    function test_DeployerCannotSweep() public {
        _fund(address(drop), 1 ether);
        vm.warp(EXPIRES_AT);
        // This test contract deployed `drop`, as the launch factory will.
        vm.expectRevert(TimeLockMerkleDropH07.NotOwner.selector);
        drop.sweepAfterExpiry(payable(address(this)));
        assertEq(address(drop).balance, 1 ether);
    }

    function test_ClaimantCannotSweep() public {
        _fund(address(testDrop), 1 ether);
        vm.warp(UNLOCK_AT);
        vm.prank(alice);
        testDrop.claim(0, leaves[0], proofFor(0));

        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH07.NotOwner.selector);
        vm.prank(alice);
        testDrop.sweepAfterExpiry(payable(alice));
    }

    /*//////////////////////////////////////////////////////////////
                           RECIPIENT AND AMOUNT
    //////////////////////////////////////////////////////////////*/

    function test_SweepToZeroAddressReverts() public {
        _fund(address(drop), 1 ether);
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH07.ZeroAddress.selector);
        vm.prank(LAUNCH_OWNER);
        drop.sweepAfterExpiry(payable(address(0)));
        assertEq(address(drop).balance, 1 ether);
    }

    function test_SweepToRejectingRecipientRevertsAndKeepsTheBalance() public {
        RejectsEth rejecter = new RejectsEth();
        _fund(address(drop), 1 ether);
        vm.warp(EXPIRES_AT);

        vm.expectRevert(TimeLockMerkleDropH07.SweepFailed.selector);
        vm.prank(LAUNCH_OWNER);
        drop.sweepAfterExpiry(payable(address(rejecter)));
        assertEq(address(drop).balance, 1 ether);

        // The owner can still sweep to an address that accepts ETH.
        vm.prank(LAUNCH_OWNER);
        drop.sweepAfterExpiry(treasury);
        assertEq(treasury.balance, 1 ether);
    }

    function test_SweepOfZeroBalanceSucceedsWithZeroAmount() public {
        vm.warp(EXPIRES_AT);
        vm.expectEmit(address(drop));
        emit TimeLockMerkleDropH07.SweptAfterExpiry(treasury, 0);
        vm.prank(LAUNCH_OWNER);
        drop.sweepAfterExpiry(treasury);
        assertEq(treasury.balance, 0);
    }

    function test_SweepCanBeRepeatedAsEthArrives() public {
        _fund(address(drop), 1 ether);
        vm.warp(EXPIRES_AT);
        vm.startPrank(LAUNCH_OWNER);
        drop.sweepAfterExpiry(treasury);
        drop.sweepAfterExpiry(treasury);
        vm.stopPrank();
        assertEq(treasury.balance, 1 ether);

        _fund(address(drop), 2 ether);
        vm.prank(LAUNCH_OWNER);
        drop.sweepAfterExpiry(treasury);
        assertEq(treasury.balance, 3 ether);
        assertEq(address(drop).balance, 0);
    }

    function test_SweepTakesEthThatArrivedWithoutReceive() public {
        // ETH can be forced in (block rewards, a self-destructing sender) without calling `receive`.
        vm.deal(address(drop), 5 ether);
        vm.warp(EXPIRES_AT);
        vm.prank(LAUNCH_OWNER);
        drop.sweepAfterExpiry(treasury);
        assertEq(treasury.balance, 5 ether);
    }

    function test_SweepLeavesClaimRecordsUntouched() public {
        _fund(address(testDrop), 1 ether);
        vm.warp(UNLOCK_AT + 7);
        vm.prank(alice);
        testDrop.claim(8, leaves[8], proofFor(8));

        vm.warp(EXPIRES_AT);
        vm.prank(LAUNCH_OWNER);
        testDrop.sweepAfterExpiry(treasury);

        _assertClaimed(testDrop, 8, alice, leaves[8], UNLOCK_AT + 7);
        _assertUnclaimed(testDrop, 9);
        assertEq(testDrop.totalSupply(), 0);
    }

    /*//////////////////////////////////////////////////////////////
                                REENTRANCY
    //////////////////////////////////////////////////////////////*/

    function _installReentrantOwner(bool swallow) internal returns (ReentrantOwner attacker) {
        vm.etch(LAUNCH_OWNER, address(new ReentrantOwner()).code);
        attacker = ReentrantOwner(payable(LAUNCH_OWNER));
        attacker.arm(drop, swallow);
    }

    function test_ReentrantSweepIsStoppedByTheGuard() public {
        ReentrantOwner attacker = _installReentrantOwner(true);
        _fund(address(drop), 4 ether);
        vm.warp(EXPIRES_AT);

        attacker.attack();

        assertTrue(attacker.reentered(), "recipient never re-entered");
        assertEq(attacker.innerRevert(), ReentrancyGuard.ReentrancyGuardReentrantCall.selector);
        assertEq(address(attacker).balance, 4 ether, "paid other than exactly once");
        assertEq(address(drop).balance, 0);
    }

    function test_ReentrantSweepThatBubblesItsFailureMovesNothing() public {
        ReentrantOwner attacker = _installReentrantOwner(false);
        _fund(address(drop), 4 ether);
        vm.warp(EXPIRES_AT);

        vm.expectRevert(TimeLockMerkleDropH07.SweepFailed.selector);
        attacker.attack();

        assertEq(address(attacker).balance, 0);
        assertEq(address(drop).balance, 4 ether);
    }

    function test_GuardIsReleasedAfterASweep() public {
        _fund(address(drop), 1 ether);
        vm.warp(EXPIRES_AT);
        vm.prank(LAUNCH_OWNER);
        drop.sweepAfterExpiry(treasury);

        // A second, separate sweep is not mistaken for a re-entrant one.
        _fund(address(drop), 1 ether);
        vm.prank(LAUNCH_OWNER);
        drop.sweepAfterExpiry(treasury);
        assertEq(treasury.balance, 2 ether);
    }

    /*//////////////////////////////////////////////////////////////
                                 RECEIVE
    //////////////////////////////////////////////////////////////*/

    function test_ReceiveAcceptsEthAtAnyTimeAndLogsIt() public {
        uint256[3] memory times = [UNLOCK_AT - 1, UNLOCK_AT, EXPIRES_AT + 1];
        vm.deal(alice, 3 ether);
        for (uint256 i; i < times.length; ++i) {
            vm.warp(times[i]);
            vm.expectEmit(address(drop));
            emit TimeLockMerkleDropH07.NativeReceived(alice, 1 ether);
            vm.prank(alice);
            (bool sent,) = address(drop).call{value: 1 ether}("");
            assertTrue(sent);
        }
        assertEq(address(drop).balance, 3 ether);
    }

    function test_EthSentWithCalldataIsRefused() public {
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        (bool sent,) = address(drop).call{value: 1 ether}(hex"deadbeef");
        assertFalse(sent, "fallback accepted ETH");
    }

    function test_ClaimNeverPaysOutEth() public {
        _fund(address(testDrop), 2 ether);
        vm.warp(UNLOCK_AT);
        vm.prank(alice);
        testDrop.claim(0, leaves[0], proofFor(0));
        assertEq(address(testDrop).balance, 2 ether);
        assertEq(alice.balance, 0);
    }
}
