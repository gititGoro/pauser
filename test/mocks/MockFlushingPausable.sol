// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/utils/Pausable.sol";
import "../../src/interfaces/IPausable.sol";

/**
 * @title MockFlushingPausable
 * @notice Registrant whose unpause() reverts while a flush is in progress
 * @dev Models PhlimboV3 refusing unpause() while promoPhase == Flushing. Pauser-only.
 */
contract MockFlushingPausable is Pausable, IPausable {
    address public pauser;
    bool public flushing;

    constructor(address _pauser) {
        pauser = _pauser;
    }

    function pause() external {
        require(msg.sender == pauser, "MockFlushingPausable: not pauser");
        _pause();
    }

    function unpause() external {
        require(msg.sender == pauser, "MockFlushingPausable: not pauser");
        require(!flushing, "MockFlushingPausable: flushing");
        _unpause();
    }

    function setFlushing(bool _flushing) external {
        flushing = _flushing;
    }

    function setPauser(address _pauser) external {
        pauser = _pauser;
    }
}
