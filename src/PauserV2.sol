// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "./interfaces/IPauserV2.sol";
import "./interfaces/IPausable.sol";
import "./interfaces/IPausedView.sol";
import "./interfaces/IBurnable.sol";

/**
 * @title PauserV2
 * @notice Global emergency pause that tolerates registrants in known-benign states
 * @dev Keeps V1's external surface (see Pauser.sol). Differences from V1:
 *      - pause() skips a registrant only on positive evidence that it is in a benign state
 *        (no code, pauser() is another address, paused() is true); otherwise it calls pause()
 *        directly, so a genuine failure still reverts the whole transaction.
 *      - unpause() wraps each registrant's unpause() in try/catch, so one stuck registrant
 *        cannot strand the rest. Re-running unpause() is the recovery path.
 *      - unregister() is unconditional.
 *      - health() reports, before an emergency, whether pause() will reach every registrant.
 */
contract PauserV2 is Ownable, IPauserV2 {
    using SafeERC20 for IERC20;

    // ============ STATE VARIABLES ============

    /// @notice The EYE token used for burn mechanism
    IERC20 internal _eyeToken;

    /// @notice Amount of EYE tokens required to trigger pause
    uint256 public eyeBurnAmount;

    /// @notice Array of registered pausable contract addresses
    address[] internal _pausableContracts;

    /// @notice Mapping for O(1) registration status lookup
    mapping(address => bool) public isRegistered;

    /// @notice Mapping for efficient removal from array (swap-and-pop pattern)
    mapping(address => uint256) internal _contractIndex;

    // ============ CONSTRUCTOR ============

    /**
     * @notice Create a new Global Pauser V2
     * @param eyeTokenAddress Address of the EYE token contract
     */
    constructor(address eyeTokenAddress) Ownable(msg.sender) {
        require(eyeTokenAddress != address(0), "PauserV2: EYE token cannot be zero address");
        _eyeToken = IERC20(eyeTokenAddress);
        eyeBurnAmount = 1000 * 1e18; // Default: 1000 EYE tokens
    }

    // ============ PUBLIC FUNCTIONS ============

    /**
     * @notice Pause every eligible registered contract by burning EYE tokens
     * @dev Permissionless. Burns eyeBurnAmount EYE from the caller.
     *
     *      SAFETY INVARIANT: a registrant is skipped only on POSITIVE evidence that it is in a
     *      known-benign state:
     *        - it has no code (NO_CODE), or
     *        - a successful pauser() call returned an address other than this contract
     *          (NOT_PAUSER), or
     *        - a successful paused() call returned true (ALREADY_PAUSED).
     *      Every failed probe either proceeds to pause() (paused() probe) or reverts the whole
     *      transaction (pauser() probe). This includes probes forced to fail by a caller-chosen
     *      gas limit (EIP-150 63/64 forwarding). The registrant's pause() is called directly,
     *      never inside try/catch, so its failure reverts everything. Therefore a successful
     *      pause() never leaves an eligible registrant unpaused: the outcome is all-or-nothing.
     *
     *      Reverts with "PauserV2: nothing to pause" if every registrant was skipped, which also
     *      unwinds the EYE burn.
     */
    function pause() external {
        uint256 n = _pausableContracts.length;
        require(n > 0, "PauserV2: no contracts registered");

        // Transfer EYE tokens from caller to this contract, then burn them
        _eyeToken.safeTransferFrom(msg.sender, address(this), eyeBurnAmount);
        IBurnable(address(_eyeToken)).burn(eyeBurnAmount);

        uint256 pausedCount;
        for (uint256 i = 0; i < n; i++) {
            address c = _pausableContracts[i];

            if (c.code.length == 0) {
                emit PauseSkipped(c, SkipReason.NO_CODE);
                continue;
            }

            (bool pauserOk, address currentPauser) = _probePauser(c);
            require(pauserOk, "PauserV2: pauser probe failed");
            if (currentPauser != address(this)) {
                emit PauseSkipped(c, SkipReason.NOT_PAUSER);
                continue;
            }

            (bool pausedOk, bool isPaused) = _probePaused(c);
            if (pausedOk && isPaused) {
                emit PauseSkipped(c, SkipReason.ALREADY_PAUSED);
                continue;
            }

            // Deliberately NOT wrapped in try/catch: a genuine failure reverts everything.
            IPausable(c).pause();
            pausedCount++;
        }

        require(pausedCount > 0, "PauserV2: nothing to pause");

        emit PauseTriggered(msg.sender, eyeBurnAmount);
    }

    /**
     * @notice Unpause every registered contract that this contract paused
     * @dev Owner only. Tolerant: skips registrants with no code (NO_CODE), an unreachable
     *      pauser() (UNREACHABLE), another pauser (NOT_PAUSER), or paused() == false
     *      (NOT_PAUSED). Every other registrant's unpause() is wrapped in try/catch; a revert
     *      emits UnpauseFailed and the loop continues. Re-running unpause() retries failures
     *      and is idempotent thanks to the NOT_PAUSED skip.
     */
    function unpause() external onlyOwner {
        uint256 n = _pausableContracts.length;
        for (uint256 i = 0; i < n; i++) {
            address c = _pausableContracts[i];

            if (c.code.length == 0) {
                emit UnpauseSkipped(c, SkipReason.NO_CODE);
                continue;
            }

            (bool pauserOk, address currentPauser) = _probePauser(c);
            if (!pauserOk) {
                emit UnpauseSkipped(c, SkipReason.UNREACHABLE);
                continue;
            }
            if (currentPauser != address(this)) {
                emit UnpauseSkipped(c, SkipReason.NOT_PAUSER);
                continue;
            }

            (bool pausedOk, bool isPaused) = _probePaused(c);
            if (pausedOk && !isPaused) {
                emit UnpauseSkipped(c, SkipReason.NOT_PAUSED);
                continue;
            }

            try IPausable(c).unpause() {}
            catch (bytes memory reason) {
                emit UnpauseFailed(c, reason);
            }
        }

        emit UnpauseTriggered(msg.sender);
    }

    // ============ OWNER FUNCTIONS ============

    /**
     * @notice Register a pausable contract
     * @param pausableContract Address of the contract to register
     * @dev The contract's pauser() must already return this contract. Registering a contract
     *      that is already paused is allowed. A paused() getter is NOT required.
     */
    function register(address pausableContract) external onlyOwner {
        require(pausableContract != address(0), "PauserV2: cannot register zero address");
        require(!isRegistered[pausableContract], "PauserV2: contract already registered");

        // Low-level probe rather than try/catch: a high-level call to an address with no code
        // reverts before try/catch can catch it, so V1 gave an empty revert for EOAs.
        (bool pauserOk, address currentPauser) = _probePauser(pausableContract);
        require(pauserOk, "PauserV2: unable to verify pauser");
        require(currentPauser == address(this), "PauserV2: contract has not set this contract as its pauser");

        _pausableContracts.push(pausableContract);
        _contractIndex[pausableContract] = _pausableContracts.length - 1;
        isRegistered[pausableContract] = true;

        emit ContractRegistered(pausableContract);
    }

    /**
     * @notice Unregister a pausable contract
     * @param pausableContract Address of the contract to unregister
     * @dev Unconditional (unlike V1, which required pauser() to no longer be this contract).
     *      Uses swap-and-pop for O(1) removal.
     */
    function unregister(address pausableContract) external onlyOwner {
        require(isRegistered[pausableContract], "PauserV2: contract not registered");

        uint256 index = _contractIndex[pausableContract];
        uint256 lastIndex = _pausableContracts.length - 1;

        if (index != lastIndex) {
            address lastContract = _pausableContracts[lastIndex];
            _pausableContracts[index] = lastContract;
            _contractIndex[lastContract] = index;
        }

        _pausableContracts.pop();
        delete _contractIndex[pausableContract];
        isRegistered[pausableContract] = false;

        emit ContractUnregistered(pausableContract);
    }

    /**
     * @notice Configure the Pauser parameters
     * @param newBurnAmount New amount of EYE tokens required to pause
     * @param newTokenAddress New EYE token address
     */
    function config(uint256 newBurnAmount, address newTokenAddress) external onlyOwner {
        require(newBurnAmount > 0, "PauserV2: burn amount cannot be zero");
        require(newTokenAddress != address(0), "PauserV2: token address cannot be zero");

        eyeBurnAmount = newBurnAmount;
        _eyeToken = IERC20(newTokenAddress);

        emit ConfigUpdated(newBurnAmount, newTokenAddress);
    }

    // ============ VIEW FUNCTIONS ============

    /**
     * @notice Get all registered pausable contracts
     * @return A copy of the array of registered pausable contract addresses
     */
    function getPausableContracts() external view returns (address[] memory) {
        return _pausableContracts;
    }

    /**
     * @notice Get the EYE token address
     * @return Address of the EYE token contract
     */
    function eyeToken() external view returns (address) {
        return address(_eyeToken);
    }

    /**
     * @inheritdoc IPauserV2
     * @dev A registrant is in `unreachable` exclusively (no code, or pauser() probe fails).
     *      Otherwise it may appear in `notPauser` and, independently, in `alreadyPaused` or
     *      `noPausedGetter` depending on its paused() probe.
     */
    function health()
        external
        view
        returns (
            address[] memory notPauser,
            address[] memory alreadyPaused,
            address[] memory noPausedGetter,
            address[] memory unreachable
        )
    {
        uint256 n = _pausableContracts.length;
        notPauser = new address[](n);
        alreadyPaused = new address[](n);
        noPausedGetter = new address[](n);
        unreachable = new address[](n);
        uint256 nNotPauser;
        uint256 nAlreadyPaused;
        uint256 nNoPausedGetter;
        uint256 nUnreachable;

        for (uint256 i = 0; i < n; i++) {
            address c = _pausableContracts[i];

            if (c.code.length == 0) {
                unreachable[nUnreachable++] = c;
                continue;
            }

            (bool pauserOk, address currentPauser) = _probePauser(c);
            if (!pauserOk) {
                unreachable[nUnreachable++] = c;
                continue;
            }
            if (currentPauser != address(this)) {
                notPauser[nNotPauser++] = c;
            }

            (bool pausedOk, bool isPaused) = _probePaused(c);
            if (!pausedOk) {
                noPausedGetter[nNoPausedGetter++] = c;
            } else if (isPaused) {
                alreadyPaused[nAlreadyPaused++] = c;
            }
        }

        _shrink(notPauser, nNotPauser);
        _shrink(alreadyPaused, nAlreadyPaused);
        _shrink(noPausedGetter, nNoPausedGetter);
        _shrink(unreachable, nUnreachable);
    }

    // ============ INTERNAL ============

    /**
     * @dev Low-level probe of pauser(). ok is false if the call fails, returns fewer than 32
     *      bytes, or returns a word that is not a clean address (non-zero upper 12 bytes).
     */
    function _probePauser(address c) internal view returns (bool ok, address currentPauser) {
        (bool success, bytes memory data) = c.staticcall(abi.encodeWithSelector(IPausable.pauser.selector));
        if (!success || data.length < 32) return (false, address(0));
        uint256 word = abi.decode(data, (uint256));
        if (word >> 160 != 0) return (false, address(0));
        return (true, address(uint160(word)));
    }

    /**
     * @dev Low-level probe of paused(). ok is false if the call fails, returns fewer than 32
     *      bytes, or returns a word that is not a clean bool (0 or 1).
     */
    function _probePaused(address c) internal view returns (bool ok, bool isPaused) {
        (bool success, bytes memory data) = c.staticcall(abi.encodeWithSelector(IPausedView.paused.selector));
        if (!success || data.length < 32) return (false, false);
        uint256 word = abi.decode(data, (uint256));
        if (word > 1) return (false, false);
        return (true, word == 1);
    }

    /// @dev Truncate a memory array's length in place (len <= arr.length)
    function _shrink(address[] memory arr, uint256 len) internal pure {
        assembly {
            mstore(arr, len)
        }
    }
}
