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

    // Four-leaf sorted-pair tree used for the success paths. The campaign's own leaves were not supplied.
    bytes32 private constant LEAF_A = keccak256("leaf A");
    bytes32 private constant LEAF_B = keccak256("leaf B");
    bytes32 private constant LEAF_C = keccak256("leaf C");
    bytes32 private constant LEAF_D = keccak256("leaf D");

    /// The unmodified vault with the pinned campaign root.
    TimeLockMerkleDropH13 private drop;
    /// The same runtime with only the 32-byte root constant replaced by the test tree's root.
    TimeLockMerkleDropH13 private tree;
    bytes32 private treeRoot;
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

        treeRoot = _pair(_pair(LEAF_A, LEAF_B), _pair(LEAF_C, LEAF_D));
        tree = new TimeLockMerkleDropH13();
        (bytes memory patched, uint256 replaced) = _swapWord(address(tree).code, ROOT, treeRoot);
        assertGt(replaced, 0);
        vm.etch(address(tree), patched);
    }

    function testTreeVaultIsTheProductionRuntimeWithOnlyTheRootReplaced() public view {
        assertEq(tree.MERKLE_ROOT(), treeRoot);
        assertEq(address(tree).code.length, address(drop).code.length);
        assertTrue(address(tree).codehash != address(drop).codehash);
        (bytes memory restored,) = _swapWord(address(tree).code, treeRoot, ROOT);
        assertEq(keccak256(restored), address(drop).codehash);
        assertEq(tree.owner(), OWNER);
        assertEq(tree.UNLOCK_AT(), OPEN);
        assertEq(tree.EXPIRES_AT(), END);
        assertTrue(tree.verifyLeaf(LEAF_A, _proof(LEAF_B, _pair(LEAF_C, LEAF_D))));
        assertFalse(tree.verifyLeaf(LEAF_A, _proof(LEAF_C, _pair(LEAF_C, LEAF_D))));
        // The pinned root means nothing to the test tree, and the reverse.
        assertFalse(tree.verifyLeaf(ROOT, new bytes32[](0)));
        assertFalse(drop.verifyLeaf(LEAF_A, _proof(LEAF_B, _pair(LEAF_C, LEAF_D))));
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
        _assertUnused(drop, 0);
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

    // The lock applies before the proof is looked at, to a genuine proof and to a bad one alike.
    function testOneSecondBeforeUnlock() public {
        vm.warp(OPEN - 1);
        assertFalse(drop.isWindowOpen());
        assertFalse(tree.isWindowOpen());
        bytes32[] memory proof = _proofA();
        assertTrue(tree.verifyLeaf(LEAF_A, proof));
        vm.expectRevert(TimeLockMerkleDropH13.NotYetUnlocked.selector);
        tree.claim(0, LEAF_A, proof);
        vm.expectRevert(TimeLockMerkleDropH13.NotYetUnlocked.selector);
        tree.claim(0, bytes32(0), new bytes32[](0));
        vm.expectRevert(TimeLockMerkleDropH13.NotYetUnlocked.selector);
        drop.claim(0, ROOT, new bytes32[](0));
        vm.expectRevert(TimeLockMerkleDropH13.NotYetUnlocked.selector);
        drop.claim(0, LEAF_A, proof);
        _assertUnused(tree, 0);
        _assertUnused(drop, 0);
    }

    function testClaimAtUnlockEmitsAndMovesNoFunds() public {
        _fund(tree, 1 ether);
        vm.warp(OPEN);
        assertTrue(tree.isWindowOpen());
        vm.expectEmit(true, true, true, true, address(tree));
        emit DropClaimed(13, 0, alice, LEAF_A, OPEN);
        _claim(0, alice);
        _assertClaim(0, alice, OPEN);
        assertEq(tree.totalSupply(), 0);
        assertEq(address(tree).balance, 1 ether);
        assertEq(alice.balance, 0);
    }

    function testClaimRejectsPayment() public {
        vm.warp(OPEN);
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        (bool success,) = address(tree).call{value: 1 ether}(abi.encodeCall(tree.claim, (1, LEAF_A, _proofA())));
        assertFalse(success);
        assertEq(alice.balance, 1 ether);
        assertEq(address(tree).balance, 0);
        _assertUnused(tree, 1);
        // The same call without value is accepted.
        _claim(1, alice);
        _assertClaim(1, alice, OPEN);
    }

    function testLastSecondAndExactExpiry() public {
        vm.warp(END - 1);
        assertTrue(drop.isWindowOpen());
        assertTrue(tree.isWindowOpen());
        _claim(1, bob);
        _assertClaim(1, bob, END - 1);

        vm.warp(END);
        assertFalse(drop.isWindowOpen());
        assertFalse(tree.isWindowOpen());
        bytes32[] memory proof = _proofA();
        assertTrue(tree.verifyLeaf(LEAF_A, proof));
        vm.expectRevert(TimeLockMerkleDropH13.DropExpired.selector);
        tree.claim(2, LEAF_A, proof);
        // Expiry takes priority over both a duplicate and a bad proof.
        vm.expectRevert(TimeLockMerkleDropH13.DropExpired.selector);
        tree.claim(1, bytes32(0), new bytes32[](0));
        vm.expectRevert(TimeLockMerkleDropH13.DropExpired.selector);
        drop.claim(2, ROOT, new bytes32[](0));
        _assertUnused(tree, 2);
        _assertUnused(drop, 2);
        _assertClaim(1, bob, END - 1);
    }

    function testDuplicateFromAnotherCallerCannotOverwriteRecord() public {
        vm.warp(OPEN);
        _claim(7, alice);
        vm.warp(OPEN + 1);
        bytes32[] memory proofA = _proofA();
        bytes32[] memory proofB = _proof(LEAF_A, _pair(LEAF_C, LEAF_D));
        vm.startPrank(bob);
        vm.expectRevert(TimeLockMerkleDropH13.AlreadyClaimed.selector);
        tree.claim(7, LEAF_A, proofA);
        // Another genuine leaf cannot take the index either.
        vm.expectRevert(TimeLockMerkleDropH13.AlreadyClaimed.selector);
        tree.claim(7, LEAF_B, proofB);
        // A duplicate is reported before the proof is checked.
        vm.expectRevert(TimeLockMerkleDropH13.AlreadyClaimed.selector);
        tree.claim(7, bytes32(0), new bytes32[](0));
        vm.stopPrank();
        vm.prank(alice);
        vm.expectRevert(TimeLockMerkleDropH13.AlreadyClaimed.selector);
        tree.claim(7, LEAF_A, proofA);
        _assertClaim(7, alice, OPEN);
    }

    // The root is public, so presenting it with an empty proof shows no knowledge of the tree.
    function testPublicRootWithEmptyProofIsNotAClaim() public {
        bytes32[] memory none = new bytes32[](0);
        uint256[4] memory indices = [uint256(0), 13, 256, type(uint256).max];
        uint64[3] memory times = [OPEN, OPEN + 12 hours, END - 1];
        for (uint256 t; t < times.length; ++t) {
            vm.warp(times[t]);
            // verifyLeaf keeps OpenZeppelin's answer. claim() does not accept it.
            assertTrue(drop.verifyLeaf(ROOT, none));
            assertTrue(tree.verifyLeaf(treeRoot, none));
            for (uint256 i; i < indices.length; ++i) {
                vm.startPrank(alice);
                vm.expectRevert(TimeLockMerkleDropH13.InvalidProof.selector);
                drop.claim(indices[i], ROOT, none);
                vm.expectRevert(TimeLockMerkleDropH13.InvalidProof.selector);
                tree.claim(indices[i], treeRoot, none);
                vm.stopPrank();
                _assertUnused(drop, indices[i]);
                _assertUnused(tree, indices[i]);
            }
        }
        // The owner has no exemption.
        vm.prank(OWNER);
        vm.expectRevert(TimeLockMerkleDropH13.InvalidProof.selector);
        drop.claim(0, ROOT, none);
    }

    function testFuzz_PublicRootWithEmptyProofIsNotAClaim(address caller, uint256 index, uint64 offset) public {
        vm.warp(OPEN + (offset % 1 days));
        vm.startPrank(caller);
        vm.expectRevert(TimeLockMerkleDropH13.InvalidProof.selector);
        drop.claim(index, ROOT, new bytes32[](0));
        vm.expectRevert(TimeLockMerkleDropH13.InvalidProof.selector);
        tree.claim(index, treeRoot, new bytes32[](0));
        vm.stopPrank();
        _assertUnused(drop, index);
        _assertUnused(tree, index);
    }

    function testFuzz_EmptyProofNeverClaims(uint256 index, bytes32 leaf) public {
        vm.warp(OPEN);
        assertEq(drop.verifyLeaf(leaf, new bytes32[](0)), leaf == ROOT);
        vm.expectRevert(TimeLockMerkleDropH13.InvalidProof.selector);
        drop.claim(index, leaf, new bytes32[](0));
        vm.expectRevert(TimeLockMerkleDropH13.InvalidProof.selector);
        tree.claim(index, leaf, new bytes32[](0));
        _assertUnused(drop, index);
        _assertUnused(tree, index);
    }

    function testNonemptyProofIsCheckedEvenWhenLeafEqualsRoot() public {
        vm.warp(OPEN);
        bytes32[] memory proof = new bytes32[](1);
        proof[0] = keccak256("unrelated sibling");
        assertFalse(drop.verifyLeaf(ROOT, proof));
        vm.expectRevert(TimeLockMerkleDropH13.InvalidProof.selector);
        drop.claim(13, ROOT, proof);
        assertFalse(tree.verifyLeaf(treeRoot, proof));
        vm.expectRevert(TimeLockMerkleDropH13.InvalidProof.selector);
        tree.claim(13, treeRoot, proof);
        _assertUnused(drop, 13);
        _assertUnused(tree, 13);
        _claim(13, alice);
        _assertClaim(13, alice, OPEN);
    }

    function testEveryLeafClaimsWithItsOwnProofOnly() public {
        vm.warp(OPEN);
        bytes32 ab = _pair(LEAF_A, LEAF_B);
        bytes32 cd = _pair(LEAF_C, LEAF_D);
        bytes32[4] memory leaves = [LEAF_A, LEAF_B, LEAF_C, LEAF_D];
        bytes32[4] memory siblings = [LEAF_B, LEAF_A, LEAF_D, LEAF_C];
        bytes32[4] memory uncles = [cd, cd, ab, ab];
        for (uint256 i; i < 4; ++i) {
            // A genuine leaf with another leaf's path, a truncated path and a path that is too long.
            bytes32[] memory wrong = _proof(siblings[(i + 2) % 4], uncles[i]);
            bytes32[] memory tooShort = new bytes32[](1);
            tooShort[0] = siblings[i];
            bytes32[] memory tooLong = new bytes32[](3);
            (tooLong[0], tooLong[1], tooLong[2]) = (siblings[i], uncles[i], bytes32(0));
            vm.startPrank(alice);
            vm.expectRevert(TimeLockMerkleDropH13.InvalidProof.selector);
            tree.claim(i, leaves[i], wrong);
            vm.expectRevert(TimeLockMerkleDropH13.InvalidProof.selector);
            tree.claim(i, leaves[i], tooShort);
            vm.expectRevert(TimeLockMerkleDropH13.InvalidProof.selector);
            tree.claim(i, leaves[i], tooLong);
            vm.stopPrank();
            _assertUnused(tree, i);

            bytes32[] memory proof = _proof(siblings[i], uncles[i]);
            vm.expectEmit(true, true, true, true, address(tree));
            emit DropClaimed(13, i, bob, leaves[i], OPEN);
            vm.prank(bob);
            tree.claim(i, leaves[i], proof);
            _assertRecord(i, bob, leaves[i], OPEN);
            // A proof against the test tree is worthless to the pinned root.
            vm.expectRevert(TimeLockMerkleDropH13.InvalidProof.selector);
            drop.claim(i, leaves[i], proof);
        }
    }

    function testFuzz_ForgedLeafOrPath(uint256 index, bytes32 leaf, bytes32[4] memory nodes, uint8 length) public {
        bytes32[] memory path = new bytes32[](length % 5);
        for (uint256 i; i < path.length; ++i) {
            path[i] = nodes[i];
        }
        vm.warp(OPEN);
        // Finding a second path to either root would take a keccak256 preimage.
        vm.expectRevert(TimeLockMerkleDropH13.InvalidProof.selector);
        drop.claim(index, leaf, path);
        vm.expectRevert(TimeLockMerkleDropH13.InvalidProof.selector);
        tree.claim(index, leaf, path);
        vm.expectRevert(TimeLockMerkleDropH13.InvalidProof.selector);
        tree.claim(index, LEAF_A, path);
        _assertUnused(drop, index);
        _assertUnused(tree, index);
    }

    // Known limit of the requested interface, see the README: the vault is handed a hash, so a proof
    // shown once on chain works again at any other unused index, for any sender, and so does a
    // node inside the tree with the rest of its path.
    function testVerifiedHashIsBoundToNeitherIndexNorSender() public {
        vm.warp(OPEN);
        _claim(0, alice);
        _claim(1, bob);
        _assertClaim(0, alice, OPEN);
        _assertClaim(1, bob, OPEN);
        bytes32[] memory tail = new bytes32[](1);
        tail[0] = _pair(LEAF_C, LEAF_D);
        vm.prank(bob);
        tree.claim(2, _pair(LEAF_A, LEAF_B), tail);
        _assertRecord(2, bob, _pair(LEAF_A, LEAF_B), OPEN);
    }

    function testBitmapBoundariesAndProofReuse() public {
        vm.warp(OPEN);
        _claim(255, alice);
        _assertUnused(tree, 0);
        _assertUnused(tree, 254);
        _assertUnused(tree, 256);
        _assertUnused(tree, type(uint256).max);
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
        assertTrue(tree.isWindowOpen());
        _claim(index, alice);
        // Toggle a bit within the same bitmap word, then the same position in a different word.
        _assertUnused(tree, index ^ 1);
        _assertUnused(tree, index ^ 256);
        _claim(index ^ 1, bob);
        _claim(index ^ 256, bob);
        _assertClaim(index, alice, timestamp);
        _assertClaim(index ^ 1, bob, timestamp);
        _assertClaim(index ^ 256, bob, timestamp);
        bytes32[] memory proof = _proofA();
        vm.expectRevert(TimeLockMerkleDropH13.AlreadyClaimed.selector);
        tree.claim(index, LEAF_A, proof);
        // Claims on one vault leave the other untouched.
        _assertUnused(drop, index);
    }

    function testSweepGatesAndFullBalanceAtExpiry() public {
        _fund(tree, 2 ether);
        vm.warp(END - 1);
        _claim(3, alice);
        vm.prank(OWNER);
        vm.expectRevert(TimeLockMerkleDropH13.DropNotExpired.selector);
        tree.sweepAfterExpiry(bob);
        vm.warp(END);
        // The deploying contract has no authority.
        vm.expectRevert(TimeLockMerkleDropH13.NotOwner.selector);
        tree.sweepAfterExpiry(bob);
        assertEq(address(tree).balance, 2 ether);
        assertEq(bob.balance, 0);

        vm.expectEmit(true, false, false, true, address(tree));
        emit Swept(bob, 2 ether);
        vm.prank(OWNER);
        tree.sweepAfterExpiry(bob);
        assertEq(address(tree).balance, 0);
        assertEq(bob.balance, 2 ether);
        _assertClaim(3, alice, END - 1);
    }

    function testSweepInvalidAndRejectingRecipientsLeaveBalanceRecoverable() public {
        _fund(drop, 1 ether);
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
        _fund(drop, 1 ether);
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
        _fund(drop, amount);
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
        _fund(drop, 1);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(bob);
        assertEq(bob.balance, uint256(amount) + 1);
        assertEq(address(drop).balance, 0);
    }

    /// Claims on the test tree with leaf A and its genuine two-node proof.
    function _claim(uint256 index, address claimant) private {
        bytes32[] memory proof = _proofA();
        vm.prank(claimant);
        tree.claim(index, LEAF_A, proof);
    }

    function _proofA() private pure returns (bytes32[] memory) {
        return _proof(LEAF_B, _pair(LEAF_C, LEAF_D));
    }

    function _proof(bytes32 sibling, bytes32 uncle) private pure returns (bytes32[] memory proof) {
        proof = new bytes32[](2);
        proof[0] = sibling;
        proof[1] = uncle;
    }

    /// Sorted-pair node hash, as OpenZeppelin's MerkleProof computes it.
    function _pair(bytes32 a, bytes32 b) private pure returns (bytes32) {
        return a < b ? keccak256(abi.encode(a, b)) : keccak256(abi.encode(b, a));
    }

    /// Replaces every occurrence of one 32-byte word in a copy of `code`.
    function _swapWord(bytes memory code, bytes32 from, bytes32 to)
        private
        pure
        returns (bytes memory patched, uint256 replaced)
    {
        patched = bytes.concat(code);
        for (uint256 i; i + 32 <= patched.length; ++i) {
            bytes32 word;
            assembly ("memory-safe") {
                word := mload(add(add(patched, 32), i))
            }
            if (word == from) {
                assembly ("memory-safe") {
                    mstore(add(add(patched, 32), i), to)
                }
                ++replaced;
                i += 31;
            }
        }
    }

    function _assertUnused(TimeLockMerkleDropH13 vault, uint256 index) private view {
        assertFalse(vault.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = vault.claimRecord(index);
        assertEq(claimant, address(0));
        assertEq(leaf, bytes32(0));
        assertEq(claimedAt, 0);
    }

    function _assertClaim(uint256 index, address expected, uint64 timestamp) private view {
        _assertRecord(index, expected, LEAF_A, timestamp);
    }

    function _assertRecord(uint256 index, address expected, bytes32 expectedLeaf, uint64 timestamp) private view {
        assertTrue(tree.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = tree.claimRecord(index);
        assertEq(claimant, expected);
        assertEq(leaf, expectedLeaf);
        assertEq(claimedAt, timestamp);
    }

    function _fund(TimeLockMerkleDropH13 vault, uint256 amount) private {
        vm.deal(address(this), amount);
        (bool funded,) = address(vault).call{value: amount}("");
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
