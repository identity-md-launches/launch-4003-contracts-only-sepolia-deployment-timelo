// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TimeLockMerkleDropH13 as Drop} from "src/TimeLockMerkleDropH13.sol";
import {SampleTree} from "./SampleTree.sol";
import {WalletGas} from "./WalletGas.sol";

contract SweepReceiver {
    uint256 private immutable redeposit;
    uint256 public received;

    event Payment(address indexed sender, uint256 amount);

    constructor(uint256 amountToReturn) {
        redeposit = amountToReturn;
    }

    receive() external payable {
        received += msg.value;
        if (redeposit != 0) {
            (bool ok,) = msg.sender.call{value: redeposit}("");
            require(ok, "redeposit failed");
        }
        emit Payment(msg.sender, msg.value);
    }
}

contract TimeLockMerkleDropH13LifecycleTest is WalletGas {
    uint64 private constant OPEN = 1_798_696_800;
    uint64 private constant END = OPEN + 1 days;

    Drop private drop;
    address private owner;
    address private claimant;
    bytes32 private leaf;
    bytes32[] private proof;

    event DropClaimed(
        uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt
    );

    function setUp() public {
        vm.chainId(11155111);
        vm.warp(OPEN - 1);
        drop = SampleTree.deployVault();
        owner = drop.owner();
        claimant = makeAddr("claimant");
        leaf = SampleTree.leaf(0);
        proof = SampleTree.proof(0);
    }

    function testSameSenderAcrossBothDeadlinesAndOwnerAsOrigin() public {
        _fund(1 wei);
        uint256 index = type(uint256).max;
        vm.expectRevert(Drop.NotYetUnlocked.selector);
        vm.prank(claimant);
        drop.claim(index, leaf, proof);
        vm.expectRevert(Drop.DropNotExpired.selector);
        vm.prank(owner);
        drop.sweepAfterExpiry(payable(claimant));

        vm.warp(OPEN);
        vm.prank(claimant, owner);
        drop.claim(index, leaf, proof);

        vm.warp(END - 1);
        vm.expectRevert(Drop.AlreadyClaimed.selector);
        vm.prank(claimant);
        drop.claim(index, leaf, proof);
        vm.expectEmit(true, true, true, true, address(drop));
        emit DropClaimed(13, index - 1, claimant, SampleTree.leaf(5), END - 1);
        vm.prank(claimant);
        drop.claim(index - 1, SampleTree.leaf(5), SampleTree.proof(5));
        assertEq(address(drop).balance, 1 wei);

        vm.warp(END);
        vm.expectRevert(Drop.DropExpired.selector);
        vm.prank(claimant);
        drop.claim(index - 2, leaf, proof);
        // A forwarding contract cannot use the owner's transaction origin to sweep.
        vm.expectRevert(Drop.NotOwner.selector);
        vm.prank(claimant, owner);
        drop.sweepAfterExpiry(payable(claimant));
        vm.prank(owner, claimant);
        drop.sweepAfterExpiry(payable(claimant));

        assertEq(claimant.balance, 1 wei);
        assertEq(address(drop).balance, 0);
        _checkRecord(index, leaf, OPEN);
        _checkRecord(index - 1, SampleTree.leaf(5), END - 1);
        assertFalse(drop.isClaimed(index - 2));
    }

    function testLateDeploymentCannotWrapTimeBackIntoTheWindow() public {
        // The low 64 bits alone would put this timestamp exactly at unlock.
        vm.warp((uint256(1) << 64) + OPEN);
        Drop late = SampleTree.deployVault();
        assertFalse(late.isWindowOpen());
        vm.expectRevert(Drop.DropExpired.selector);
        late.claim(0, leaf, proof);
        assertFalse(late.isClaimed(0));
        vm.deal(address(late), 1 wei);
        vm.prank(owner);
        late.sweepAfterExpiry(payable(claimant));
        assertEq(claimant.balance, 1 wei);
    }

    function testCommonAdminCallsAreUnavailableEvenToOwner() public {
        vm.warp(OPEN);
        _rejectOwnerCall(abi.encodeWithSignature("pause()"));
        _rejectOwnerCall(abi.encodeWithSignature("mint(address,uint256)", claimant, 1));
        _rejectOwnerCall(abi.encodeWithSignature("transferOwnership(address)", claimant));
        _rejectOwnerCall(abi.encodeWithSignature("setMerkleRoot(bytes32)", keccak256("replacement")));
        _rejectOwnerCall(abi.encodeWithSignature("upgradeToAndCall(address,bytes)", address(new Drop()), bytes("")));

        assertEq(drop.owner(), owner);
        assertEq(drop.MERKLE_ROOT(), SampleTree.root());
        assertEq(drop.totalSupply(), 0);
        vm.prank(claimant);
        drop.claim(0, leaf, proof);
        _checkRecord(0, leaf, OPEN);
    }

    function testPackedWordsAcrossIndex255() public {
        vm.warp(OPEN);
        bytes32 first = _bitmapSlot(0);
        assertEq(_bitmapSlot(255), first);
        bytes32 second = _bitmapSlot(256);
        assertNotEq(first, second);

        drop.claim(255, leaf, proof);
        drop.claim(256, leaf, proof);
        drop.claim(0, leaf, proof);
        assertEq(uint256(vm.load(address(drop), first)), (uint256(1) << 255) | 1);
        assertEq(uint256(vm.load(address(drop), second)), 1);
    }

    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_InvalidPathCannotReserveAnIndex(
        uint256 index,
        uint64 timestamp,
        uint8 position,
        uint8 bit,
        uint8 level,
        bytes32[] memory extra
    ) public {
        uint64 at = uint64(bound(timestamp, OPEN, END - 1));
        vm.warp(at);
        bytes32 good = SampleTree.leaf(position);
        bytes32[] memory path = SampleTree.proof(position);
        if (extra.length == 0) extra = new bytes32[](1);

        // One wrong bit in one sibling, nodes appended to a full path, and nodes above the root.
        bytes32[] memory tampered = SampleTree.proof(position);
        tampered[level % tampered.length] ^= bytes32(uint256(1) << bit);
        _rejectPath(index, good, tampered);
        bytes32[] memory longer = new bytes32[](path.length + extra.length);
        for (uint256 i; i < longer.length; ++i) {
            longer[i] = i < path.length ? path[i] : extra[i - path.length];
        }
        _rejectPath(index, good, longer);
        _rejectPath(index, SampleTree.root(), extra);

        vm.expectEmit(true, true, true, true, address(drop));
        emit DropClaimed(13, index, claimant, good, at);
        vm.prank(claimant);
        drop.claim(index, good, path);
        _checkRecord(index, good, at);
    }

    function testClaimsLongBeforeUnlockAreRefused() public {
        _claimFailsAt(0, 0, Drop.NotYetUnlocked.selector);
        _claimFailsAt(1, 0, Drop.NotYetUnlocked.selector);
        _claimFailsAt(OPEN - 1 days, 0, Drop.NotYetUnlocked.selector);
        _claimFailsAt(OPEN - 2, 0, Drop.NotYetUnlocked.selector);
        _claimFailsAt(type(uint256).max, 0, Drop.DropExpired.selector);
    }

    /// Each run tries a moment before, inside and after the window. A single uint256 would
    /// almost always land after it.
    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_TimeAloneDecidesAGenuineClaim(uint256 early, uint256 inside, uint256 late, uint256 index) public {
        _claimFailsAt(bound(early, 0, OPEN - 1), index, Drop.NotYetUnlocked.selector);
        _claimFailsAt(bound(late, END, type(uint256).max), index, Drop.DropExpired.selector);

        uint64 at = uint64(bound(inside, OPEN, END - 1));
        vm.warp(at);
        assertTrue(drop.isWindowOpen());
        vm.prank(claimant);
        drop.claim(index, leaf, proof);
        _checkRecord(index, leaf, at);
    }

    /// Every index one bit away stays free, so no part of the 256-bit index is dropped.
    function testFuzz_ClaimTakesNoOtherIndex(uint256 index, uint256 unrelated, uint8 bit) public {
        vm.warp(OPEN);
        vm.prank(claimant);
        drop.claim(index, leaf, proof);
        for (uint256 i; i < 256; ++i) {
            _checkUnused(index ^ (uint256(1) << i));
        }
        if (unrelated != index) _checkUnused(unrelated);

        uint256 neighbor = index ^ (uint256(1) << bit);
        vm.warp(OPEN + 1);
        vm.prank(claimant);
        drop.claim(neighbor, SampleTree.leaf(3), SampleTree.proof(3));
        _checkRecord(neighbor, SampleTree.leaf(3), OPEN + 1);
        _checkRecord(index, leaf, OPEN);
    }

    function testClaimAtWalletGas() public {
        vm.warp(OPEN);
        bytes memory data = abi.encodeCall(drop.claim, (255, leaf, proof));
        assertSameAtWalletGas(claimant, address(drop), data);
    }

    function testFundedSweepAtWalletGasIncludesReceiverWork() public {
        SweepReceiver recipient = new SweepReceiver(0);
        _fund(1 ether);
        vm.warp(END);
        bytes memory data = abi.encodeCall(drop.sweepAfterExpiry, (payable(address(recipient))));
        // The receiver logs after writing storage, so a skipped callback changes the observed events.
        assertSameAtWalletGas(owner, address(drop), data);
        assertEq(address(drop).balance, 1 ether);
        assertEq(recipient.received(), 0);

        vm.prank(owner);
        drop.sweepAfterExpiry(payable(address(recipient)));
        assertEq(recipient.received(), 1 ether);
        assertEq(address(recipient).balance, 1 ether);
        assertEq(address(drop).balance, 0);
    }

    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_EtherReturnedDuringSweepIsRecoverable(uint64 amountSeed, uint64 returnSeed) public {
        uint256 amount = uint256(amountSeed) + 1;
        uint256 returned = bound(returnSeed, 1, amount);
        SweepReceiver recipient = new SweepReceiver(returned);
        _fund(amount);
        vm.warp(END);

        vm.expectEmit(true, false, false, true, address(drop));
        emit Drop.Swept(address(recipient), amount);
        vm.prank(owner);
        drop.sweepAfterExpiry(payable(address(recipient)));
        assertEq(recipient.received(), amount);
        assertEq(address(recipient).balance, amount - returned);
        assertEq(address(drop).balance, returned);

        vm.expectEmit(true, false, false, true, address(drop));
        emit Drop.Swept(claimant, returned);
        vm.prank(owner);
        drop.sweepAfterExpiry(payable(claimant));
        assertEq(claimant.balance, returned);
        assertEq(address(drop).balance, 0);
    }

    function _rejectPath(uint256 index, bytes32 submitted, bytes32[] memory path) private {
        assertFalse(drop.verifyLeaf(submitted, path));
        vm.expectRevert(Drop.InvalidProof.selector);
        vm.prank(owner);
        drop.claim(index, submitted, path);
        _checkUnused(index);
    }

    function _rejectOwnerCall(bytes memory data) private {
        vm.prank(owner);
        (bool ok,) = address(drop).call(data);
        assertFalse(ok, "unexpected owner privilege");
    }

    function _bitmapSlot(uint256 index) private returns (bytes32) {
        vm.record();
        drop.isClaimed(index);
        (bytes32[] memory reads,) = vm.accesses(address(drop));
        assertEq(reads.length, 1);
        return reads[0];
    }

    function _checkRecord(uint256 index, bytes32 expectedLeaf, uint64 at) private view {
        assertTrue(drop.isClaimed(index));
        (address sender, bytes32 recordedLeaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(sender, claimant);
        assertEq(recordedLeaf, expectedLeaf);
        assertEq(claimedAt, at);
    }

    function _checkUnused(uint256 index) private view {
        assertFalse(drop.isClaimed(index));
        (address sender, bytes32 recordedLeaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(sender, address(0));
        assertEq(recordedLeaf, bytes32(0));
        assertEq(claimedAt, 0);
    }

    /// Submits a genuine leaf and path, which only the time can make the vault refuse.
    function _claimFailsAt(uint256 at, uint256 index, bytes4 reason) private {
        vm.warp(at);
        assertFalse(drop.isWindowOpen());
        vm.expectRevert(reason);
        vm.prank(claimant);
        drop.claim(index, leaf, proof);
        _checkUnused(index);
    }

    function _fund(uint256 amount) private {
        (bool ok,) = address(drop).call{value: amount}("");
        assertTrue(ok);
    }
}
