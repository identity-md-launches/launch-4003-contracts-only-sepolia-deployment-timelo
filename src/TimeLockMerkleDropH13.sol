// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {BitMaps} from "@openzeppelin/contracts/utils/structs/BitMaps.sol";

/// @notice Hour 13 of the cee.wtf Secret Santa drop. Claims record submissions and pay nothing.
/// @dev Proofs check only the supplied hash. They do not authenticate the index or the sender.
/// A claim needs a nonempty proof, so the campaign tree must have at least two leaves.
contract TimeLockMerkleDropH13 is ReentrancyGuard {
    using BitMaps for BitMaps.BitMap;

    uint8 public constant DROP_HOUR = 13;
    uint64 public constant UNLOCK_AT = 1_798_696_800;
    uint64 public constant EXPIRES_AT = 1_798_783_200;
    bytes32 public constant MERKLE_ROOT = 0x5c1348f608ad4e65975bf3470277207c7f2d3b34fb323c57e49546129732a259;

    // Keep the address and timestamp in one slot.
    struct ClaimRecord {
        address claimant;
        uint64 claimedAt;
        bytes32 leaf;
    }

    BitMaps.BitMap private _claimed;
    mapping(uint256 index => ClaimRecord) private _records;

    error NotYetUnlocked();
    error DropExpired();
    error AlreadyClaimed();
    error InvalidProof();
    error NotOwner();
    error DropNotExpired();
    error InvalidRecipient();
    error SweepFailed();

    event DropClaimed(
        uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt
    );
    event Swept(address indexed to, uint256 amount);

    constructor() {}

    /// @notice Optional ETH is recoverable only by the owner after expiry.
    receive() external payable {}

    /// @notice Fixed Sepolia launch owner, independent of the deploying factory.
    function owner() public pure returns (address) {
        return 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    }

    function symbol() external pure returns (string memory) {
        return "TLMD13";
    }

    function totalSupply() external pure returns (uint256) {
        return 0;
    }

    function isWindowOpen() external view returns (bool) {
        return block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT;
    }

    function isClaimed(uint256 index) public view returns (bool) {
        return _claimed.get(index);
    }

    function claimRecord(uint256 index) external view returns (address claimant, bytes32 leaf, uint64 claimedAt) {
        ClaimRecord storage record = _records[index];
        return (record.claimant, record.leaf, record.claimedAt);
    }

    /// @dev As in MerkleProof.verify, an empty proof verifies exactly when leaf == MERKLE_ROOT.
    /// This view is informational: claim() refuses every empty proof, the public root included.
    function verifyLeaf(bytes32 leaf, bytes32[] calldata proof) public pure returns (bool) {
        return MerkleProof.verify(proof, MERKLE_ROOT, leaf);
    }

    /// @notice Record the first accepted submission for this index during the 24-hour window.
    function claim(uint256 index, bytes32 leaf, bytes32[] calldata proof) external {
        if (block.timestamp < UNLOCK_AT) revert NotYetUnlocked();
        if (block.timestamp >= EXPIRES_AT) revert DropExpired();
        if (isClaimed(index)) revert AlreadyClaimed();
        // An empty proof reduces the check to leaf == MERKLE_ROOT, a public constant, and proves no membership.
        if (proof.length == 0 || !verifyLeaf(leaf, proof)) revert InvalidProof();

        // The expiry check bounds the timestamp to less than EXPIRES_AT (a uint64).
        uint64 claimedAt = uint64(block.timestamp);
        _claimed.set(index);
        _records[index] = ClaimRecord({claimant: msg.sender, claimedAt: claimedAt, leaf: leaf});
        emit DropClaimed(DROP_HOUR, index, msg.sender, leaf, claimedAt);
    }

    /// @notice Send the full native balance, including any ETH received since an earlier sweep.
    function sweepAfterExpiry(address payable to) external nonReentrant {
        if (msg.sender != owner()) revert NotOwner();
        if (block.timestamp < EXPIRES_AT) revert DropNotExpired();
        if (to == address(0) || to == address(this)) revert InvalidRecipient();

        uint256 amount = address(this).balance;
        if (amount == 0) return;
        emit Swept(to, amount);
        (bool success,) = to.call{value: amount}("");
        if (!success) revert SweepFailed();
    }
}
