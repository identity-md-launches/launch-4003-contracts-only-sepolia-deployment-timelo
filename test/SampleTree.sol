// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Vm} from "forge-std/Vm.sol";
import {TimeLockMerkleDropH13 as Drop} from "src/TimeLockMerkleDropH13.sol";

/// @notice An eight-leaf sorted-pair tree, and the production runtime with that tree's root in place
/// of the pinned one. No leaf of the campaign tree was supplied, so nothing else can be claimed.
/// @dev Node hashing is written out here rather than taken from the library the vault verifies with.
library SampleTree {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 internal constant LEAVES = 8;
    uint256 internal constant LEVELS = 3;

    function leaf(uint256 position) internal pure returns (bytes32) {
        return keccak256(abi.encode("sample leaf", position % LEAVES));
    }

    function root() internal pure returns (bytes32 top) {
        (top,) = _climb(0);
    }

    function proof(uint256 position) internal pure returns (bytes32[] memory path) {
        (, path) = _climb(position % LEAVES);
    }

    /// @dev The constructor runs first, so the storage it sets is kept.
    function deployVault() internal returns (Drop vault) {
        vault = new Drop();
        bytes32 pinned = vault.MERKLE_ROOT();
        bytes32 sample = root();
        bytes memory code = address(vault).code;
        for (uint256 i = 32; i <= code.length; ++i) {
            assembly ("memory-safe") {
                if eq(mload(add(code, i)), pinned) { mstore(add(code, i), sample) }
            }
        }
        vm.etch(address(vault), code);
        require(vault.MERKLE_ROOT() == sample, "root not replaced");
        require(!vault.verifyLeaf(pinned, new bytes32[](0)), "pinned root left in the verifier");
    }

    function _climb(uint256 position) private pure returns (bytes32, bytes32[] memory path) {
        bytes32[] memory nodes = new bytes32[](LEAVES);
        for (uint256 i; i < LEAVES; ++i) {
            nodes[i] = leaf(i);
        }
        path = new bytes32[](LEVELS);
        for (uint256 level; level < LEVELS; ++level) {
            path[level] = nodes[position ^ 1];
            for (uint256 i; i < LEAVES >> (level + 1); ++i) {
                (bytes32 a, bytes32 b) = (nodes[2 * i], nodes[2 * i + 1]);
                nodes[i] = a < b ? keccak256(bytes.concat(a, b)) : keccak256(bytes.concat(b, a));
            }
            position >>= 1;
        }
        return (nodes[0], path);
    }
}
