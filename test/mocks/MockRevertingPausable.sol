// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "../../src/interfaces/IPausable.sol";

/**
 * @title MockRevertingPausable
 * @notice Registrant whose pause() always reverts (a genuine failure)
 * @dev pauser() can also be made to revert, to test the pauser() probe failure path.
 */
contract MockRevertingPausable is IPausable {
    address internal _pauser;
    bool public pauserReverts;

    constructor(address pauser_) {
        _pauser = pauser_;
    }

    function pause() external pure {
        revert("MockRevertingPausable: pause failed");
    }

    function unpause() external pure {
        revert("MockRevertingPausable: unpause failed");
    }

    function pauser() external view returns (address) {
        require(!pauserReverts, "MockRevertingPausable: pauser() reverts");
        return _pauser;
    }

    function setPauserReverts(bool reverts) external {
        pauserReverts = reverts;
    }
}
