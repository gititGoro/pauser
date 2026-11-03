// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/utils/Pausable.sol";
import "../../src/interfaces/IPausable.sol";

/**
 * @title MockOZPausable
 * @notice OZ-Pausable registrant: reverts EnforcedPause / ExpectedPause on repeat
 * @dev Models the OZ family of registrants. With ownerControls = true it behaves like PhlimboV3
 *      (owner may pause and unpause); with false it is pauser-only for both, like NFTStaker /
 *      NFTBonfire. setPauser is unrestricted so tests can move the pauser (including to zero).
 */
contract MockOZPausable is Pausable, IPausable {
    address public pauser;
    address public owner;
    bool public ownerControls;

    constructor(address _pauser, bool _ownerControls) {
        pauser = _pauser;
        owner = msg.sender;
        ownerControls = _ownerControls;
    }

    function _authorized() internal view returns (bool) {
        return msg.sender == pauser || (ownerControls && msg.sender == owner);
    }

    function pause() external {
        require(_authorized(), "MockOZPausable: not authorized");
        _pause();
    }

    function unpause() external {
        require(_authorized(), "MockOZPausable: not authorized");
        _unpause();
    }

    function setPauser(address _pauser) external {
        pauser = _pauser;
    }
}
