// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "./IPauser.sol";

/**
 * @title IPauserV2
 * @notice Interface for the tolerant Global Pauser (V2)
 * @dev Extends IPauser, so every V1 event and function keeps its signature. V2 adds skip/failure
 *      events, a health() view, and declares the V1 owner surface (isRegistered, config) that
 *      downstream UIs already call.
 */
interface IPauserV2 is IPauser {
    // ============ TYPES ============

    /// @notice Why a registrant was skipped during pause() or unpause()
    enum SkipReason {
        NO_CODE, // the registrant address has no code
        NOT_PAUSER, // pauser() returned an address other than this contract
        ALREADY_PAUSED, // paused() returned true (pause only)
        NOT_PAUSED, // paused() returned false (unpause only)
        UNREACHABLE // pauser() probe failed (unpause only; pause reverts instead)
    }

    // ============ EVENTS ============

    /**
     * @notice Emitted when pause() skips a registrant in a known-benign state
     * @param c The skipped registrant
     * @param reason Why it was skipped
     */
    event PauseSkipped(address indexed c, SkipReason reason);

    /**
     * @notice Emitted when unpause() skips a registrant
     * @param c The skipped registrant
     * @param reason Why it was skipped
     */
    event UnpauseSkipped(address indexed c, SkipReason reason);

    /**
     * @notice Emitted when a registrant's unpause() reverts; re-run unpause() to retry
     * @param c The registrant whose unpause() reverted
     * @param reason The raw revert data
     */
    event UnpauseFailed(address indexed c, bytes reason);

    // ============ FUNCTIONS ============

    /**
     * @notice Report, before an emergency, whether pause() will reach every registrant
     * @dev Healthy iff notPauser, alreadyPaused and unreachable are all empty.
     * @return notPauser Registrants whose pauser() returns another address
     * @return alreadyPaused Registrants whose paused() returns true
     * @return noPausedGetter Registrants whose paused() probe fails (informational only)
     * @return unreachable Registrants with no code, or whose pauser() probe fails
     */
    function health()
        external
        view
        returns (
            address[] memory notPauser,
            address[] memory alreadyPaused,
            address[] memory noPausedGetter,
            address[] memory unreachable
        );

    /**
     * @notice Whether an address is registered
     * @param pausableContract The address to check
     * @return True if registered
     */
    function isRegistered(address pausableContract) external view returns (bool);

    /**
     * @notice Configure the burn amount and EYE token address (owner only)
     * @param newBurnAmount New amount of EYE required to pause
     * @param newTokenAddress New EYE token address
     */
    function config(uint256 newBurnAmount, address newTokenAddress) external;
}
