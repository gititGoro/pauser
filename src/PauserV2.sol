// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/access/Ownable.sol";
import "./interfaces/IPauserV2.sol";

/**
 * @title PauserV2 (RED-phase stub)
 * @notice Surface-only stub so the V2 tests compile and fail. Replaced in the green commit.
 */
contract PauserV2 is Ownable, IPauserV2 {
    uint256 public eyeBurnAmount;
    mapping(address => bool) public isRegistered;

    constructor(address) Ownable(msg.sender) {}

    function pause() external pure {
        revert("PauserV2: not implemented");
    }

    function unpause() external pure {
        revert("PauserV2: not implemented");
    }

    function register(address) external pure {
        revert("PauserV2: not implemented");
    }

    function unregister(address) external pure {
        revert("PauserV2: not implemented");
    }

    function config(uint256, address) external pure {
        revert("PauserV2: not implemented");
    }

    function getPausableContracts() external pure returns (address[] memory) {
        revert("PauserV2: not implemented");
    }

    function eyeToken() external pure returns (address) {
        revert("PauserV2: not implemented");
    }

    function health() external pure returns (address[] memory, address[] memory, address[] memory, address[] memory) {
        revert("PauserV2: not implemented");
    }
}
