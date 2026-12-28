// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {TimeLockMerkleDropH13} from "../src/TimeLockMerkleDropH13.sol";

contract TimeLockMerkleDropH13Test is Test {
    uint64 private constant OPEN = 1_798_696_800;
    uint64 private constant END = 1_798_783_200;
    bytes32 private constant ROOT = 0x5c1348f608ad4e65975bf3470277207c7f2d3b34fb323c57e49546129732a259;
    address private constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    TimeLockMerkleDropH13 private drop;
    address private alice;
    address payable private bob;

    event DropClaimed(
        uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt
    );
    event Swept(address indexed to, uint256 amount);

    function setUp() public {
        drop = new TimeLockMerkleDropH13();
        alice = makeAddr("Alice");
        bob = payable(makeAddr("Bob"));
    }

    function testConfiguration() public view {
        assertEq(drop.DROP_HOUR(), 13);
        assertEq(drop.UNLOCK_AT(), OPEN);
        assertEq(drop.EXPIRES_AT(), END);
        assertEq(drop.EXPIRES_AT() - drop.UNLOCK_AT(), 1 days);
        assertEq(drop.MERKLE_ROOT(), ROOT);
        assertEq(drop.owner(), OWNER);
        assertEq(drop.symbol(), "TLMD13");
        assertEq(drop.totalSupply(), 0);
        _assertUnused(0);
    }

    function testFuzz_Create2AtAnyTime(uint256 timestamp) public {
        vm.warp(timestamp);
        TimeLockMerkleDropH13 fresh = new TimeLockMerkleDropH13{salt: bytes32(timestamp)}();
        assertEq(address(fresh).codehash, address(drop).codehash);
        assertEq(fresh.owner(), OWNER);
        assertEq(fresh.isWindowOpen(), timestamp >= OPEN && timestamp < END);
        if (timestamp < END) {
            vm.prank(OWNER);
            vm.expectRevert(TimeLockMerkleDropH13.DropNotExpired.selector);
            fresh.sweepAfterExpiry(bob);
        }
    }

    // The pinned root is the only supplied tree datum. OpenZeppelin accepts it with
    // an empty path. These calls use the production verifier without a mock root.
    function testOneSecondBeforeUnlock() public {
        vm.warp(OPEN - 1);
        assertFalse(drop.isWindowOpen());
        assertTrue(drop.verifyLeaf(ROOT, new bytes32[](0)));
        vm.expectRevert(TimeLockMerkleDropH13.NotYetUnlocked.selector);
        drop.claim(0, ROOT, new bytes32[](0));
        vm.expectRevert(TimeLockMerkleDropH13.NotYetUnlocked.selector);
        drop.claim(0, bytes32(0), new bytes32[](0));
        _assertUnused(0);
    }

    function testClaimAtUnlockEmitsAndMovesNoFunds() public {
        _fund(1 ether);
        vm.warp(OPEN);
        assertTrue(drop.isWindowOpen());
        vm.expectEmit(true, true, true, true, address(drop));
        emit DropClaimed(13, 0, alice, ROOT, OPEN);
        _claim(0, alice);
        _assertClaim(0, alice, OPEN);
        assertEq(drop.totalSupply(), 0);
        assertEq(address(drop).balance, 1 ether);
        assertEq(alice.balance, 0);
    }

    function testClaimRejectsPayment() public {
        vm.warp(OPEN);
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        (bool success,) = address(drop).call{value: 1 ether}(abi.encodeCall(drop.claim, (1, ROOT, new bytes32[](0))));
        assertFalse(success);
        assertEq(alice.balance, 1 ether);
        assertEq(address(drop).balance, 0);
        _assertUnused(1);
    }

    function testLastSecondAndExactExpiry() public {
        vm.warp(END - 1);
        assertTrue(drop.isWindowOpen());
        _claim(1, bob);
        _assertClaim(1, bob, END - 1);

        vm.warp(END);
        assertFalse(drop.isWindowOpen());
        assertTrue(drop.verifyLeaf(ROOT, new bytes32[](0)));
        vm.expectRevert(TimeLockMerkleDropH13.DropExpired.selector);
        drop.claim(2, ROOT, new bytes32[](0));
        // Expiry takes priority over both a duplicate and a bad proof.
        vm.expectRevert(TimeLockMerkleDropH13.DropExpired.selector);
        drop.claim(1, bytes32(0), new bytes32[](0));
        _assertUnused(2);
        _assertClaim(1, bob, END - 1);
    }

    function testDuplicateFromAnotherCallerCannotOverwriteRecord() public {
        vm.warp(OPEN);
        _claim(7, alice);
        vm.warp(OPEN + 1);
        vm.startPrank(bob);
        vm.expectRevert(TimeLockMerkleDropH13.AlreadyClaimed.selector);
        drop.claim(7, ROOT, new bytes32[](0));
        vm.expectRevert(TimeLockMerkleDropH13.AlreadyClaimed.selector);
        drop.claim(7, bytes32(0), new bytes32[](0));
        vm.stopPrank();
        _assertClaim(7, alice, OPEN);
    }

    function testNonemptyProofIsCheckedEvenWhenLeafEqualsRoot() public {
        vm.warp(OPEN);
        bytes32[] memory proof = new bytes32[](1);
        proof[0] = keccak256("unrelated sibling");
        assertFalse(drop.verifyLeaf(ROOT, proof));
        vm.expectRevert(TimeLockMerkleDropH13.InvalidProof.selector);
        drop.claim(13, ROOT, proof);
        _assertUnused(13);
        _claim(13, alice);
        _assertClaim(13, alice, OPEN);
    }

    function testFuzz_WrongLeafWithEmptyProof(uint256 index, bytes32 leaf) public {
        vm.assume(leaf != ROOT);
        vm.warp(OPEN);
        assertFalse(drop.verifyLeaf(leaf, new bytes32[](0)));
        vm.expectRevert(TimeLockMerkleDropH13.InvalidProof.selector);
        drop.claim(index, leaf, new bytes32[](0));
        _assertUnused(index);
    }

    function testBitmapBoundariesAndProofReuse() public {
        vm.warp(OPEN);
        _claim(255, alice);
        _assertUnused(0);
        _assertUnused(254);
        _assertUnused(256);
        _assertUnused(type(uint256).max);
        _claim(0, bob);
        _claim(256, alice);
        _claim(type(uint256).max, bob);
        _assertClaim(0, bob, OPEN);
        _assertClaim(255, alice, OPEN);
        _assertClaim(256, alice, OPEN);
        _assertClaim(type(uint256).max, bob, OPEN);
    }

    function testFuzz_IndependentBitsAndRecords(uint256 index, uint64 offset) public {
        uint64 timestamp = OPEN + (offset % 1 days);
        vm.warp(timestamp);
        assertTrue(drop.isWindowOpen());
        _claim(index, alice);
        // Toggle a bit within the same bitmap word, then the same position in a different word.
        _assertUnused(index ^ 1);
        _assertUnused(index ^ 256);
        _claim(index ^ 1, bob);
        _claim(index ^ 256, bob);
        _assertClaim(index, alice, timestamp);
        _assertClaim(index ^ 1, bob, timestamp);
        _assertClaim(index ^ 256, bob, timestamp);
        vm.expectRevert(TimeLockMerkleDropH13.AlreadyClaimed.selector);
        drop.claim(index, ROOT, new bytes32[](0));
    }

    function testSweepGatesAndFullBalanceAtExpiry() public {
        _fund(2 ether);
        vm.warp(END - 1);
        _claim(3, alice);
        vm.prank(OWNER);
        vm.expectRevert(TimeLockMerkleDropH13.DropNotExpired.selector);
        drop.sweepAfterExpiry(bob);
        vm.warp(END);
        // The deploying contract has no authority.
        vm.expectRevert(TimeLockMerkleDropH13.NotOwner.selector);
        drop.sweepAfterExpiry(bob);
        assertEq(address(drop).balance, 2 ether);
        assertEq(bob.balance, 0);

        vm.expectEmit(true, false, false, true, address(drop));
        emit Swept(bob, 2 ether);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(bob);
        assertEq(address(drop).balance, 0);
        assertEq(bob.balance, 2 ether);
        _assertClaim(3, alice, END - 1);
    }

    function testSweepInvalidAndRejectingRecipientsLeaveBalanceRecoverable() public {
        _fund(1 ether);
        vm.warp(END);
        vm.startPrank(OWNER);
        vm.expectRevert(TimeLockMerkleDropH13.InvalidRecipient.selector);
        drop.sweepAfterExpiry(payable(address(0)));
        vm.expectRevert(TimeLockMerkleDropH13.InvalidRecipient.selector);
        drop.sweepAfterExpiry(payable(address(drop)));
        // This test contract has no payable receive function.
        vm.expectRevert(TimeLockMerkleDropH13.SweepFailed.selector);
        drop.sweepAfterExpiry(payable(address(this)));
        assertEq(address(drop).balance, 1 ether);
        drop.sweepAfterExpiry(bob);
        vm.stopPrank();
        assertEq(address(drop).balance, 0);
        assertEq(bob.balance, 1 ether);
    }

    function testReentrantSweepFromAuthorizedReceiverIsBlocked() public {
        _fund(1 ether);
        vm.warp(END);
        // Model an owner with a callback so authorization alone cannot stop the nested sweep.
        vm.etch(OWNER, type(OwnerReceiver).runtimeCode);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(OWNER));
        assertEq(OwnerReceiver(payable(OWNER)).nestedError(), ReentrancyGuard.ReentrancyGuardReentrantCall.selector);
        assertEq(OWNER.balance, 1 ether);
        assertEq(address(drop).balance, 0);
    }

    function testFuzz_SweepAfterExpiryAndRefill(address caller, uint96 amount, uint32 delay) public {
        vm.assume(caller != OWNER);
        vm.warp(END + uint256(delay));
        _fund(amount);
        vm.prank(caller);
        vm.expectRevert(TimeLockMerkleDropH13.NotOwner.selector);
        drop.sweepAfterExpiry(bob);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(bob);
        assertEq(bob.balance, amount);
        assertEq(address(drop).balance, 0);

        // An empty sweep does not call the recipient or disable future withdrawals.
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(address(this)));
        _fund(1);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(bob);
        assertEq(bob.balance, uint256(amount) + 1);
        assertEq(address(drop).balance, 0);
    }

    function _claim(uint256 index, address claimant) private {
        vm.prank(claimant);
        drop.claim(index, ROOT, new bytes32[](0));
    }

    function _assertUnused(uint256 index) private view {
        assertFalse(drop.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, address(0));
        assertEq(leaf, bytes32(0));
        assertEq(claimedAt, 0);
    }

    function _assertClaim(uint256 index, address expected, uint64 timestamp) private view {
        assertTrue(drop.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, expected);
        assertEq(leaf, ROOT);
        assertEq(claimedAt, timestamp);
    }

    function _fund(uint256 amount) private {
        vm.deal(address(this), amount);
        (bool funded,) = address(drop).call{value: amount}("");
        assertTrue(funded);
    }
}

contract OwnerReceiver {
    bytes4 public nestedError;

    receive() external payable {
        TimeLockMerkleDropH13 drop = TimeLockMerkleDropH13(payable(msg.sender));
        try drop.sweepAfterExpiry(payable(address(this))) {}
        catch (bytes memory reason) {
            nestedError = bytes4(reason);
        }
    }
}
