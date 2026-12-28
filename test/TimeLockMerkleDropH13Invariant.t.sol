// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH13 as Drop} from "src/TimeLockMerkleDropH13.sol";
import {SampleTree} from "./SampleTree.sol";

uint256 constant OPEN = 1_798_696_800;
uint256 constant END = OPEN + 1 days;
address constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
uint256 constant ACTORS = 3;
uint256 constant INDICES = 9;

contract DropHandler is Test {
    struct Submission {
        address claimant;
        uint256 timestamp;
        bytes32 leaf;
    }

    Drop private immutable drop;
    address[ACTORS] public actors;
    // Revisit indices often, including adjacent bits in the first, second and last words and
    // indices that agree with 0 in their low bits.
    uint256[INDICES] public indices =
        [uint256(0), 254, 255, 256, 257, 1 << 16, 1 << 128, type(uint256).max - 1, type(uint256).max];
    mapping(uint256 => Submission) public firstClaim;
    mapping(address => uint256) public expectedBalance;
    uint256 public deposited;
    uint256 public swept;

    // Keep unexpected outcomes visible to invariants even when Forge ignores handler reverts.
    bool public depositFailed;
    bool public wrongClaimOutcome;
    bool public wrongSweepOutcome;

    constructor(Drop vault) {
        drop = vault;
        actors = [OWNER, makeAddr("donor"), makeAddr("participant")];
        for (uint256 i; i < actors.length; ++i) {
            expectedBalance[actors[i]] = 100 ether;
            vm.deal(actors[i], 100 ether);
        }
    }

    function advance(uint256 secondsSeed) external {
        // Move only forward. Visit both sides of each boundary before moving past it.
        uint256 time = vm.getBlockTimestamp();
        if (time == OPEN - 1 || time == END - 1) {
            vm.warp(time + 1);
        } else {
            uint256 next = time + bound(secondsSeed, 4 hours, 8 hours);
            if (time < OPEN && next >= OPEN) next = OPEN - 1;
            else if (time < END && next >= END) next = END - 1;
            vm.warp(next);
        }
    }

    function deposit(uint8 actorSeed, uint256 amount) external {
        address sender = actors[actorSeed % actors.length];
        amount = bound(amount, 0, expectedBalance[sender]);
        vm.prank(sender);
        (bool ok,) = address(drop).call{value: amount}("");
        if (!ok) {
            depositFailed = true;
            return;
        }
        expectedBalance[sender] -= amount;
        deposited += amount;
    }

    /// Half the attempts carry a genuine leaf and path, the rest a damaged path or the public root alone.
    function claim(uint8 actorSeed, uint8 indexSeed, uint8 leafSeed, uint8 kind) external {
        address sender = actors[actorSeed % actors.length];
        uint256 index = indices[indexSeed % indices.length];
        bytes32 leaf = SampleTree.leaf(leafSeed);
        bytes32[] memory proof = SampleTree.proof(leafSeed);
        if (kind % 4 == 1) proof[kind % SampleTree.LEVELS] ^= bytes32(uint256(1));
        if (kind % 4 == 3) (leaf, proof) = (SampleTree.root(), new bytes32[](0));
        bool eligible =
            kind % 2 == 0 && block.timestamp >= OPEN && block.timestamp < END && firstClaim[index].timestamp == 0;
        vm.prank(sender);
        (bool ok,) = address(drop).call(abi.encodeCall(drop.claim, (index, leaf, proof)));
        if (ok != eligible) wrongClaimOutcome = true;
        if (ok && eligible) firstClaim[index] = Submission(sender, block.timestamp, leaf);
    }

    function sweep(uint8 actorSeed, uint8 recipientSeed) external {
        address sender = actors[actorSeed % actors.length];
        uint256 choice = recipientSeed % (actors.length + 1);
        // The handler has no receive function. With nothing to sweep, it need never be called.
        address payable to = payable(choice == actors.length ? address(this) : actors[choice]);
        uint256 owed = deposited - swept;
        bool allowed = sender == OWNER && block.timestamp >= END && (owed == 0 || to != address(this));
        vm.prank(sender);
        (bool ok,) = address(drop).call(abi.encodeCall(drop.sweepAfterExpiry, (to)));
        if (ok != allowed) wrongSweepOutcome = true;
        if (ok && allowed) {
            expectedBalance[to] += owed;
            swept += owed;
        }
    }
}

/// forge-config: default.invariant.runs = 256
/// forge-config: default.invariant.depth = 64
contract TimeLockMerkleDropH13InvariantTest is Test {
    Drop private drop;
    DropHandler private handler;

    function setUp() public {
        vm.chainId(11155111);
        vm.warp(OPEN - 4 hours);
        drop = SampleTree.deployVault();
        handler = new DropHandler(drop);
        targetContract(address(handler));
    }

    function invariant_OnlyAuthorizedSweepsMoveDepositedEther() public view {
        assertFalse(handler.depositFailed(), "plain ETH transfer rejected");
        assertFalse(handler.wrongSweepOutcome(), "unexpected sweep result");
        assertEq(address(drop).balance + handler.swept(), handler.deposited(), "unaccounted ETH");
        if (block.timestamp < END) assertEq(handler.swept(), 0);
        for (uint256 i; i < ACTORS; ++i) {
            address actor = handler.actors(i);
            assertEq(actor.balance, handler.expectedBalance(actor), "wrong account credited or debited");
        }
    }

    function invariant_BitmapAndRecordsMatchFirstValidClaims() public view {
        assertFalse(handler.wrongClaimOutcome(), "unexpected claim result");
        assertEq(drop.isWindowOpen(), block.timestamp >= OPEN && block.timestamp < END);
        assertEq(drop.totalSupply(), 0);
        for (uint256 i; i < INDICES; ++i) {
            uint256 index = handler.indices(i);
            (address expected, uint256 at, bytes32 expectedLeaf) = handler.firstClaim(index);
            (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
            assertEq(drop.isClaimed(index), at != 0);
            assertEq(claimant, expected);
            assertEq(leaf, expectedLeaf);
            assertEq(claimedAt, at);
        }
    }

    // Whatever the final mix of failed transfers, refills and claims, every wei must be recoverable.
    function afterInvariant() public {
        if (vm.getBlockTimestamp() < END) vm.warp(END);
        handler.sweep(0, 1);
        assertEq(address(drop).balance, 0);
        invariant_OnlyAuthorizedSweepsMoveDepositedEther();
        invariant_BitmapAndRecordsMatchFirstValidClaims();
    }
}
