// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/**
 * @title IPausedView
 * @notice Optional pause-state getter probed by PauserV2
 * @dev Deliberately separate from IPausable: deployed and downstream registrants override
 *      IPausable, so it cannot grow. PauserV2 never requires this getter; it probes it with a
 *      low-level staticcall and treats any failure as "unknown".
 */
interface IPausedView {
    /**
     * @notice Whether the contract is currently paused
     * @return True if paused
     */
    function paused() external view returns (bool);
}
