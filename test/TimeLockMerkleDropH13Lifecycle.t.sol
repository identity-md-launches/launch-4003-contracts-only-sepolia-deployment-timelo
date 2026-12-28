// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TimeLockMerkleDropH13 as Drop} from "src/TimeLockMerkleDropH13.sol";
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
    bytes32 private root;

    event DropClaimed(
        uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt
    );

    function setUp() public {
        vm.chainId(11155111);
        vm.warp(OPEN - 1);
        drop = new Drop();
        owner = drop.owner();
        claimant = makeAddr("claimant");
        root = drop.MERKLE_ROOT();
    }

    function testSameSenderAcrossBothDeadlinesAndOwnerAsOrigin() public {
        _fund(1 wei);
        bytes32[] memory proof = new bytes32[](0);
        uint256 index = type(uint256).max;
        vm.expectRevert(Drop.NotYetUnlocked.selector);
        vm.prank(claimant);
        drop.claim(index, root, proof);
        vm.expectRevert(Drop.DropNotExpired.selector);
        vm.prank(owner);
        drop.sweepAfterExpiry(payable(claimant));

        vm.warp(OPEN);
        vm.prank(claimant, owner);
        drop.claim(index, root, proof);

        vm.warp(END - 1);
        vm.expectRevert(Drop.AlreadyClaimed.selector);
        vm.prank(claimant);
        drop.claim(index, root, proof);
        vm.expectEmit(true, true, true, true, address(drop));
        emit DropClaimed(13, index - 1, claimant, root, END - 1);
        vm.prank(claimant);
        drop.claim(index - 1, root, proof);
        assertEq(address(drop).balance, 1 wei);

        vm.warp(END);
        vm.expectRevert(Drop.DropExpired.selector);
        vm.prank(claimant);
        drop.claim(index - 2, root, proof);
        // A forwarding contract cannot use the owner's transaction origin to sweep.
        vm.expectRevert(Drop.NotOwner.selector);
        vm.prank(claimant, owner);
        drop.sweepAfterExpiry(payable(claimant));
        vm.prank(owner, claimant);
        drop.sweepAfterExpiry(payable(claimant));

        assertEq(claimant.balance, 1 wei);
        assertEq(address(drop).balance, 0);
        _checkRecord(index, OPEN);
        _checkRecord(index - 1, END - 1);
        assertFalse(drop.isClaimed(index - 2));
    }

    function testLateDeploymentCannotWrapTimeBackIntoTheWindow() public {
        // The low 64 bits alone would put this timestamp exactly at unlock.
        vm.warp((uint256(1) << 64) + OPEN);
        Drop late = new Drop();
        assertFalse(late.isWindowOpen());
        vm.expectRevert(Drop.DropExpired.selector);
        late.claim(0, root, new bytes32[](0));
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
        assertEq(drop.MERKLE_ROOT(), root);
        assertEq(drop.totalSupply(), 0);
        vm.prank(claimant);
        drop.claim(0, root, new bytes32[](0));
        _checkRecord(0, OPEN);
    }

    function testPackedWordsAcrossIndex255() public {
        vm.warp(OPEN);
        bytes32 first = _bitmapSlot(0);
        assertEq(_bitmapSlot(255), first);
        bytes32 second = _bitmapSlot(256);
        assertNotEq(first, second);

        bytes32[] memory proof = new bytes32[](0);
        drop.claim(255, root, proof);
        drop.claim(256, root, proof);
        drop.claim(0, root, proof);
        assertEq(uint256(vm.load(address(drop), first)), (uint256(1) << 255) | 1);
        assertEq(uint256(vm.load(address(drop), second)), 1);
    }

    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_InvalidPathCannotReserveAnIndex(uint256 index, uint64 timestamp, bytes32[] memory proof) public {
        uint64 at = uint64(bound(timestamp, OPEN, END - 1));
        vm.warp(at);
        // The only supplied tree datum is the root. Appending siblings to its
        // empty path must not be treated as another empty path.
        if (proof.length == 0) proof = new bytes32[](1);
        assertFalse(drop.verifyLeaf(root, proof));
        vm.expectRevert(Drop.InvalidProof.selector);
        vm.prank(owner);
        drop.claim(index, root, proof);
        assertFalse(drop.isClaimed(index));
        (address sender, bytes32 leaf, uint64 recordedAt) = drop.claimRecord(index);
        assertEq(sender, address(0));
        assertEq(leaf, bytes32(0));
        assertEq(recordedAt, 0);

        vm.expectEmit(true, true, true, true, address(drop));
        emit DropClaimed(13, index, claimant, root, at);
        vm.prank(claimant);
        drop.claim(index, root, new bytes32[](0));
        _checkRecord(index, at);
    }

    function testClaimAtWalletGas() public {
        vm.warp(OPEN);
        bytes memory data = abi.encodeCall(drop.claim, (255, root, new bytes32[](0)));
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

    function _checkRecord(uint256 index, uint64 at) private view {
        assertTrue(drop.isClaimed(index));
        (address sender, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(sender, claimant);
        assertEq(leaf, root);
        assertEq(claimedAt, at);
    }

    function _fund(uint256 amount) private {
        (bool ok,) = address(drop).call{value: amount}("");
        assertTrue(ok);
    }
}
