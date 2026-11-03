// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "../../src/interfaces/IPausable.sol";

/**
 * @title MockBoolPausable
 * @notice Plain-bool registrant (PhusdStableMinter / NFTMinterV2 style): never reverts on repeat
 */
contract MockBoolPausable is IPausable {
    bool public paused;
    address public pauser;

    constructor(address _pauser) {
        pauser = _pauser;
    }

    function pause() external {
        require(msg.sender == pauser, "MockBoolPausable: not pauser");
        paused = true;
    }

    function unpause() external {
        require(msg.sender == pauser, "MockBoolPausable: not pauser");
        paused = false;
    }

    function setPauser(address _pauser) external {
        pauser = _pauser;
    }
}
