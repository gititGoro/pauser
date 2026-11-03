// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "../../src/interfaces/IPausable.sol";

/**
 * @title MockGasHeavyPausable
 * @notice Registrant whose pause() consumes a lot of gas (griefing tests)
 * @dev Writes `heaviness` fresh storage slots per pause(), so a caller-chosen gas limit can run it
 *      out of gas partway through the global pause.
 */
contract MockGasHeavyPausable is IPausable {
    bool public paused;
    address public pauser;
    uint256 public heaviness;
    uint256 internal _nonce;
    mapping(uint256 => uint256) internal _sink;

    constructor(address _pauser, uint256 _heaviness) {
        pauser = _pauser;
        heaviness = _heaviness;
    }

    function pause() external {
        require(msg.sender == pauser, "MockGasHeavyPausable: not pauser");
        uint256 base = _nonce;
        for (uint256 i = 0; i < heaviness; i++) {
            _sink[base + i] = i + 1;
        }
        _nonce = base + heaviness;
        paused = true;
    }

    function unpause() external {
        require(msg.sender == pauser, "MockGasHeavyPausable: not pauser");
        paused = false;
    }
}
