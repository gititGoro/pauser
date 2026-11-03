// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "../src/PauserV2.sol";
import "../src/interfaces/IPauser.sol";
import "../src/interfaces/IPauserV2.sol";
import "../src/interfaces/IPausable.sol";
import "../src/interfaces/IPausedView.sol";
import "./mocks/MockEYE.sol";
import "./mocks/MockPausable.sol";
import "./mocks/MockOZPausable.sol";
import "./mocks/MockBoolPausable.sol";
import "./mocks/MockFlushingPausable.sol";
import "./mocks/MockRevertingPausable.sol";
import "./mocks/MockGasHeavyPausable.sol";

/**
 * @title PauserV2Test
 * @notice Test suite for PauserV2, the tolerant Global Pauser
 * @dev Trigger numbering (T1-T7) follows story pauser-RM:003 / the global-pauser-v2 design doc.
 */
contract PauserV2Test is Test {
    PauserV2 public pauser;
    MockEYE public eyeToken;

    // Default registrant set, registered in setUp
    MockOZPausable public ozOwnerCtl; // PhlimboV3-like: owner may pause and unpause
    MockOZPausable public ozPauserOnly; // NFTStaker / NFTBonfire-like: pauser-only
    MockBoolPausable public boolP; // PhusdStableMinter-like: no revert on repeat
    MockPausable public plain; // no paused() getter at all

    address public owner;
    address public user1;
    address public other;

    uint256 constant DEFAULT_BURN_AMOUNT = 1000 * 1e18;

    // ============ SETUP ============

    function setUp() public {
        owner = address(this);
        user1 = makeAddr("user1");
        other = makeAddr("other");

        eyeToken = new MockEYE();
        pauser = new PauserV2(address(eyeToken));

        ozOwnerCtl = new MockOZPausable(address(pauser), true);
        ozPauserOnly = new MockOZPausable(address(pauser), false);
        boolP = new MockBoolPausable(address(pauser));
        plain = new MockPausable(address(pauser));

        pauser.register(address(ozOwnerCtl));
        pauser.register(address(ozPauserOnly));
        pauser.register(address(boolP));
        pauser.register(address(plain));

        eyeToken.mint(user1, 10_000 * 1e18);
        vm.prank(user1);
        eyeToken.approve(address(pauser), type(uint256).max);
    }

    // ============ HELPERS ============

    function _pauseAsUser() internal {
        vm.prank(user1);
        pauser.pause();
    }

    /// @dev Reads pause state from either a paused() getter or MockPausable.isPaused
    function _isPaused(address c) internal view returns (bool) {
        try IPausedView(c).paused() returns (bool p) {
            return p;
        } catch {
            return MockPausable(c).isPaused();
        }
    }

    function _assertAllDefaultPaused(bool expected) internal view {
        assertEq(ozOwnerCtl.paused(), expected, "ozOwnerCtl");
        assertEq(ozPauserOnly.paused(), expected, "ozPauserOnly");
        assertEq(boolP.paused(), expected, "boolP");
        assertEq(plain.isPaused(), expected, "plain");
    }

    function _contains(address[] memory arr, address a) internal pure returns (bool) {
        for (uint256 i = 0; i < arr.length; i++) {
            if (arr[i] == a) return true;
        }
        return false;
    }

    // ============ CONSTRUCTOR ============

    function test_constructor_setsEyeToken() public view {
        assertEq(pauser.eyeToken(), address(eyeToken));
    }

    function test_constructor_setsDefaultBurnAmount() public view {
        assertEq(pauser.eyeBurnAmount(), DEFAULT_BURN_AMOUNT);
    }

    function test_constructor_setsOwner() public view {
        assertEq(pauser.owner(), owner);
    }

    function test_constructor_revertsOnZeroAddress() public {
        vm.expectRevert(bytes("PauserV2: EYE token cannot be zero address"));
        new PauserV2(address(0));
    }

    // ============ PAUSE: BASELINE ============

    function test_pause_pausesAllRegistrants() public {
        _pauseAsUser();
        _assertAllDefaultPaused(true);
    }

    function test_pause_burnsEyeTokens() public {
        uint256 supplyBefore = eyeToken.totalSupply();
        uint256 balBefore = eyeToken.balanceOf(user1);
        _pauseAsUser();
        assertEq(eyeToken.balanceOf(user1), balBefore - DEFAULT_BURN_AMOUNT, "caller debited");
        assertEq(eyeToken.totalSupply(), supplyBefore - DEFAULT_BURN_AMOUNT, "supply burned");
        assertEq(eyeToken.balanceOf(address(pauser)), 0, "nothing retained");
    }

    function test_pause_emitsPauseTriggered() public {
        vm.expectEmit(true, false, false, true, address(pauser));
        emit IPauser.PauseTriggered(user1, DEFAULT_BURN_AMOUNT);
        _pauseAsUser();
    }

    function test_pause_revertsIfNoContractsRegistered() public {
        PauserV2 empty = new PauserV2(address(eyeToken));
        vm.prank(user1);
        eyeToken.approve(address(empty), type(uint256).max);
        vm.prank(user1);
        vm.expectRevert(bytes("PauserV2: no contracts registered"));
        empty.pause();
    }

    function test_pause_revertsIfInsufficientEye() public {
        address poor = makeAddr("poor");
        vm.prank(poor);
        eyeToken.approve(address(pauser), type(uint256).max);
        vm.prank(poor);
        vm.expectRevert();
        pauser.pause();
        _assertAllDefaultPaused(false);
    }

    function test_pause_isPermissionless() public {
        address rando = makeAddr("rando");
        eyeToken.mint(rando, DEFAULT_BURN_AMOUNT);
        vm.startPrank(rando);
        eyeToken.approve(address(pauser), DEFAULT_BURN_AMOUNT);
        pauser.pause();
        vm.stopPrank();
        _assertAllDefaultPaused(true);
    }

    // ============ T1: setPauser(other) / setPauser(0) ============

    function test_pause_T1_skipsRegistrantPointingElsewhere() public {
        ozOwnerCtl.setPauser(other);

        vm.expectEmit(true, false, false, true, address(pauser));
        emit IPauserV2.PauseSkipped(address(ozOwnerCtl), IPauserV2.SkipReason.NOT_PAUSER);
        _pauseAsUser();

        assertFalse(ozOwnerCtl.paused(), "repointed registrant untouched");
        assertTrue(ozPauserOnly.paused());
        assertTrue(boolP.paused());
        assertTrue(plain.isPaused());
    }

    function test_pause_T1_skipsRegistrantPointingAtZero() public {
        ozPauserOnly.setPauser(address(0));

        vm.expectEmit(true, false, false, true, address(pauser));
        emit IPauserV2.PauseSkipped(address(ozPauserOnly), IPauserV2.SkipReason.NOT_PAUSER);
        _pauseAsUser();

        assertFalse(ozPauserOnly.paused());
        assertTrue(ozOwnerCtl.paused());
        assertTrue(boolP.paused());
        assertTrue(plain.isPaused());
    }

    function test_unpause_T1_skipsRegistrantPointingElsewhere() public {
        _pauseAsUser();
        boolP.setPauser(other);

        vm.expectEmit(true, false, false, true, address(pauser));
        emit IPauserV2.UnpauseSkipped(address(boolP), IPauserV2.SkipReason.NOT_PAUSER);
        pauser.unpause();

        assertTrue(boolP.paused(), "repointed registrant left alone");
        assertFalse(ozOwnerCtl.paused());
        assertFalse(ozPauserOnly.paused());
        assertFalse(plain.isPaused());
    }

    function test_unpause_T1_skipsRegistrantPointingAtZero() public {
        _pauseAsUser();
        ozPauserOnly.setPauser(address(0));

        vm.expectEmit(true, false, false, true, address(pauser));
        emit IPauserV2.UnpauseSkipped(address(ozPauserOnly), IPauserV2.SkipReason.NOT_PAUSER);
        pauser.unpause();

        assertTrue(ozPauserOnly.paused());
        assertFalse(ozOwnerCtl.paused());
        assertFalse(boolP.paused());
        assertFalse(plain.isPaused());
    }

    // ============ T2: owner paused a registrant directly ============

    function test_pause_T2_skipsOwnerPausedOZRegistrant() public {
        ozOwnerCtl.pause(); // test contract is the mock's owner
        assertTrue(ozOwnerCtl.paused());

        vm.expectEmit(true, false, false, true, address(pauser));
        emit IPauserV2.PauseSkipped(address(ozOwnerCtl), IPauserV2.SkipReason.ALREADY_PAUSED);
        _pauseAsUser();

        _assertAllDefaultPaused(true);
    }

    function test_pause_T2_skipsAlreadyPausedBoolRegistrant() public {
        vm.prank(address(pauser));
        boolP.pause();

        vm.expectEmit(true, false, false, true, address(pauser));
        emit IPauserV2.PauseSkipped(address(boolP), IPauserV2.SkipReason.ALREADY_PAUSED);
        _pauseAsUser();

        _assertAllDefaultPaused(true);
    }

    // ============ T3: owner unpaused a registrant early ============

    function test_unpause_T3_skipsRegistrantUnpausedEarly() public {
        _pauseAsUser();
        ozOwnerCtl.unpause(); // owner unpauses early

        vm.expectEmit(true, false, false, true, address(pauser));
        emit IPauserV2.UnpauseSkipped(address(ozOwnerCtl), IPauserV2.SkipReason.NOT_PAUSED);
        vm.expectEmit(true, false, false, true, address(pauser));
        emit IPauser.UnpauseTriggered(owner);
        pauser.unpause();

        _assertAllDefaultPaused(false);
    }

    // ============ T4: pauser-only registrants always recoverable ============

    function test_unpause_T4_pauserOnlyRecoverableAfterEarlyUnpause() public {
        _pauseAsUser();
        ozOwnerCtl.unpause();
        pauser.unpause();
        assertFalse(ozPauserOnly.paused(), "pauser-only registrant recovered");
    }

    function test_unpause_T4_pauserOnlyRecoverableDespiteFlushingSibling() public {
        MockFlushingPausable flusher = new MockFlushingPausable(address(pauser));
        pauser.register(address(flusher));
        _pauseAsUser();
        flusher.setFlushing(true);

        pauser.unpause();
        assertFalse(ozPauserOnly.paused(), "pauser-only unpaused despite stuck sibling");
        assertTrue(flusher.paused(), "flusher still paused");

        flusher.setFlushing(false);
        pauser.unpause();
        assertFalse(flusher.paused(), "flusher recovered on re-run");
        assertFalse(ozPauserOnly.paused());
    }

    // ============ T5: registrant refuses unpause while flushing ============

    function test_unpause_T5_emitsUnpauseFailedAndContinues() public {
        MockFlushingPausable flusher = new MockFlushingPausable(address(pauser));
        pauser.register(address(flusher));
        _pauseAsUser();
        flusher.setFlushing(true);

        vm.expectEmit(true, false, false, true, address(pauser));
        emit IPauserV2.UnpauseFailed(
            address(flusher), abi.encodeWithSignature("Error(string)", "MockFlushingPausable: flushing")
        );
        vm.expectEmit(true, false, false, true, address(pauser));
        emit IPauser.UnpauseTriggered(owner);
        pauser.unpause();

        assertTrue(flusher.paused());
        _assertAllDefaultPaused(false);
    }

    function test_unpause_T5_rerunSucceedsAfterFlushCleared() public {
        MockFlushingPausable flusher = new MockFlushingPausable(address(pauser));
        pauser.register(address(flusher));
        _pauseAsUser();
        flusher.setFlushing(true);
        pauser.unpause();

        flusher.setFlushing(false);
        vm.expectEmit(true, false, false, true, address(pauser));
        emit IPauserV2.UnpauseSkipped(address(ozOwnerCtl), IPauserV2.SkipReason.NOT_PAUSED);
        pauser.unpause();

        assertFalse(flusher.paused());
        _assertAllDefaultPaused(false);
    }

    function test_unpause_isIdempotent() public {
        _pauseAsUser();
        pauser.unpause();
        pauser.unpause(); // second run: everything NOT_PAUSED or tolerated
        _assertAllDefaultPaused(false);
    }

    // ============ T6: registrant registered while already paused ============

    function test_register_T6_allowsAlreadyPausedRegistrant() public {
        MockOZPausable late = new MockOZPausable(address(pauser), true);
        late.pause();
        pauser.register(address(late));
        assertTrue(pauser.isRegistered(address(late)));
    }

    function test_pause_T6_skipsRegistrantRegisteredWhilePaused() public {
        MockOZPausable late = new MockOZPausable(address(pauser), true);
        late.pause();
        pauser.register(address(late));

        vm.expectEmit(true, false, false, true, address(pauser));
        emit IPauserV2.PauseSkipped(address(late), IPauserV2.SkipReason.ALREADY_PAUSED);
        _pauseAsUser();

        assertTrue(late.paused());
        _assertAllDefaultPaused(true);
    }

    // ============ T7: registrant with no code ============

    function test_pause_T7_skipsRegistrantWithNoCode() public {
        vm.etch(address(boolP), "");

        vm.expectEmit(true, false, false, true, address(pauser));
        emit IPauserV2.PauseSkipped(address(boolP), IPauserV2.SkipReason.NO_CODE);
        _pauseAsUser();

        assertTrue(ozOwnerCtl.paused());
        assertTrue(ozPauserOnly.paused());
        assertTrue(plain.isPaused());
    }

    function test_unpause_T7_skipsRegistrantWithNoCode() public {
        _pauseAsUser();
        vm.etch(address(boolP), "");

        vm.expectEmit(true, false, false, true, address(pauser));
        emit IPauserV2.UnpauseSkipped(address(boolP), IPauserV2.SkipReason.NO_CODE);
        pauser.unpause();

        assertFalse(ozOwnerCtl.paused());
        assertFalse(ozPauserOnly.paused());
        assertFalse(plain.isPaused());
    }

    // ============ GENUINE FAILURE ============

    function test_pause_genuineFailureRevertsEverything() public {
        MockRevertingPausable bad = new MockRevertingPausable(address(pauser));
        pauser.register(address(bad));

        uint256 balBefore = eyeToken.balanceOf(user1);
        uint256 supplyBefore = eyeToken.totalSupply();

        vm.prank(user1);
        vm.expectRevert(bytes("MockRevertingPausable: pause failed"));
        pauser.pause();

        _assertAllDefaultPaused(false);
        assertEq(eyeToken.balanceOf(user1), balBefore, "no EYE taken");
        assertEq(eyeToken.totalSupply(), supplyBefore, "no EYE burned");
    }

    function test_pause_revertsWhenPauserProbeReverts() public {
        MockRevertingPausable bad = new MockRevertingPausable(address(pauser));
        pauser.register(address(bad));
        bad.setPauserReverts(true);

        uint256 balBefore = eyeToken.balanceOf(user1);

        vm.prank(user1);
        vm.expectRevert(bytes("PauserV2: pauser probe failed"));
        pauser.pause();

        _assertAllDefaultPaused(false);
        assertEq(eyeToken.balanceOf(user1), balBefore, "no EYE taken");
    }

    function test_unpause_skipsUnreachableWhenPauserProbeReverts() public {
        _pauseAsUser();
        MockRevertingPausable bad = new MockRevertingPausable(address(pauser));
        pauser.register(address(bad));
        bad.setPauserReverts(true);

        vm.expectEmit(true, false, false, true, address(pauser));
        emit IPauserV2.UnpauseSkipped(address(bad), IPauserV2.SkipReason.UNREACHABLE);
        pauser.unpause();

        _assertAllDefaultPaused(false);
    }

    function test_unpause_genuineUnpauseFailureIsCaught() public {
        MockRevertingPausable bad = new MockRevertingPausable(address(pauser));
        pauser.register(address(bad));
        // bad has no paused() getter, so unpause proceeds to the try/catch
        vm.expectEmit(true, false, false, true, address(pauser));
        emit IPauserV2.UnpauseFailed(
            address(bad), abi.encodeWithSignature("Error(string)", "MockRevertingPausable: unpause failed")
        );
        pauser.unpause();
    }

    // ============ GAS GRIEFING ============

    /// @dev Calls pause() with a caller-chosen gas limit and asserts never-partial.
    function _griefAt(uint256 g, address[] memory regs) internal returns (bool ok) {
        bool[] memory pre = new bool[](regs.length);
        for (uint256 i = 0; i < regs.length; i++) {
            pre[i] = _isPaused(regs[i]);
        }
        uint256 balBefore = eyeToken.balanceOf(user1);
        uint256 supplyBefore = eyeToken.totalSupply();

        vm.prank(user1);
        (ok,) = address(pauser).call{gas: g}(abi.encodeWithSelector(IPauser.pause.selector));

        if (ok) {
            for (uint256 i = 0; i < regs.length; i++) {
                assertTrue(_isPaused(regs[i]), "success => every eligible registrant paused");
            }
            assertEq(eyeToken.balanceOf(user1), balBefore - DEFAULT_BURN_AMOUNT);
        } else {
            for (uint256 i = 0; i < regs.length; i++) {
                assertEq(_isPaused(regs[i]), pre[i], "revert => registrant unchanged");
            }
            assertEq(eyeToken.balanceOf(user1), balBefore, "revert => EYE unchanged");
            assertEq(eyeToken.totalSupply(), supplyBefore, "revert => supply unchanged");
        }
    }

    function _griefSetup() internal returns (address[] memory regs) {
        MockGasHeavyPausable heavy = new MockGasHeavyPausable(address(pauser), 40);
        pauser.register(address(heavy));
        MockOZPausable tail = new MockOZPausable(address(pauser), false);
        pauser.register(address(tail));

        regs = new address[](6);
        regs[0] = address(ozOwnerCtl);
        regs[1] = address(ozPauserOnly);
        regs[2] = address(boolP);
        regs[3] = address(plain);
        regs[4] = address(heavy);
        regs[5] = address(tail);
    }

    function test_pause_gasGriefingNeverPartial() public {
        address[] memory regs = _griefSetup();
        bool sawRevert;
        bool sawSuccess;
        for (uint256 g = 5_000; g <= 2_000_000; g += 6_997) {
            uint256 snap = vm.snapshotState();
            bool ok = _griefAt(g, regs);
            if (ok) sawSuccess = true;
            else sawRevert = true;
            vm.revertToState(snap);
        }
        assertTrue(sawRevert, "range must include failing gas limits");
        assertTrue(sawSuccess, "range must include succeeding gas limits");
    }

    function testFuzz_pause_gasGriefingNeverPartial(uint256 g) public {
        address[] memory regs = _griefSetup();
        g = bound(g, 0, 3_000_000);
        _griefAt(g, regs);
    }

    // ============ NO paused() GETTER ============

    function test_register_allowsRegistrantWithoutPausedGetter() public view {
        assertTrue(pauser.isRegistered(address(plain)));
    }

    function test_pause_pausesRegistrantWithoutPausedGetter() public {
        _pauseAsUser();
        assertTrue(plain.isPaused());
        assertEq(plain.pauseCallCount(), 1);
    }

    function test_health_listsRegistrantWithoutPausedGetterUnderNoPausedGetterOnly() public view {
        (address[] memory np, address[] memory ap, address[] memory npg, address[] memory ur) = pauser.health();
        assertEq(np.length, 0);
        assertEq(ap.length, 0);
        assertEq(ur.length, 0);
        assertEq(npg.length, 1);
        assertEq(npg[0], address(plain));
    }

    // ============ NOTHING TO PAUSE ============

    function test_pause_revertsWhenEverythingSkipped() public {
        ozOwnerCtl.pause(); // ALREADY_PAUSED
        ozPauserOnly.setPauser(other); // NOT_PAUSER
        boolP.setPauser(address(0)); // NOT_PAUSER
        vm.etch(address(plain), ""); // NO_CODE

        uint256 balBefore = eyeToken.balanceOf(user1);
        uint256 supplyBefore = eyeToken.totalSupply();

        vm.prank(user1);
        vm.expectRevert(bytes("PauserV2: nothing to pause"));
        pauser.pause();

        assertEq(eyeToken.balanceOf(user1), balBefore, "no EYE taken");
        assertEq(eyeToken.totalSupply(), supplyBefore, "no EYE burned");
    }

    // ============ REGISTER ============

    function test_register_addsContractAndEmits() public {
        MockBoolPausable b = new MockBoolPausable(address(pauser));
        vm.expectEmit(true, false, false, false, address(pauser));
        emit IPauser.ContractRegistered(address(b));
        pauser.register(address(b));
        assertTrue(pauser.isRegistered(address(b)));
        address[] memory list = pauser.getPausableContracts();
        assertEq(list.length, 5);
        assertEq(list[4], address(b));
    }

    function test_register_revertsIfNotOwner() public {
        MockBoolPausable b = new MockBoolPausable(address(pauser));
        vm.prank(user1);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, user1));
        pauser.register(address(b));
    }

    function test_register_revertsIfZeroAddress() public {
        vm.expectRevert(bytes("PauserV2: cannot register zero address"));
        pauser.register(address(0));
    }

    function test_register_revertsIfAlreadyRegistered() public {
        vm.expectRevert(bytes("PauserV2: contract already registered"));
        pauser.register(address(boolP));
    }

    function test_register_revertsIfPauserIsAnotherAddress() public {
        MockBoolPausable b = new MockBoolPausable(other);
        vm.expectRevert(bytes("PauserV2: contract has not set this contract as its pauser"));
        pauser.register(address(b));
    }

    function test_register_revertsIfPauserGetterReverts() public {
        MockRevertingPausable bad = new MockRevertingPausable(address(pauser));
        bad.setPauserReverts(true);
        vm.expectRevert(bytes("PauserV2: unable to verify pauser"));
        pauser.register(address(bad));
    }

    function test_register_revertsIfNoCode() public {
        vm.expectRevert(bytes("PauserV2: unable to verify pauser"));
        pauser.register(other);
    }

    // ============ UNREGISTER ============

    function test_unregister_succeedsWhilePauserStillPointsAtV2() public {
        assertEq(boolP.pauser(), address(pauser));
        vm.expectEmit(true, false, false, false, address(pauser));
        emit IPauser.ContractUnregistered(address(boolP));
        pauser.unregister(address(boolP));
        assertFalse(pauser.isRegistered(address(boolP)));
    }

    function test_unregister_succeedsForNoCodeRegistrant() public {
        vm.etch(address(boolP), "");
        pauser.unregister(address(boolP));
        assertFalse(pauser.isRegistered(address(boolP)));
    }

    function test_unregister_swapAndPop() public {
        pauser.unregister(address(ozOwnerCtl)); // first element; last moves into slot 0
        address[] memory list = pauser.getPausableContracts();
        assertEq(list.length, 3);
        assertEq(list[0], address(plain));
        assertEq(list[1], address(ozPauserOnly));
        assertEq(list[2], address(boolP));

        // the moved element can still be unregistered correctly
        pauser.unregister(address(plain));
        list = pauser.getPausableContracts();
        assertEq(list.length, 2);
        assertEq(list[0], address(boolP));
        assertEq(list[1], address(ozPauserOnly));
    }

    function test_unregister_revertsIfNotRegistered() public {
        vm.expectRevert(bytes("PauserV2: contract not registered"));
        pauser.unregister(other);
    }

    function test_unregister_revertsIfNotOwner() public {
        vm.prank(user1);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, user1));
        pauser.unregister(address(boolP));
    }

    function test_unregister_thenPauseNoLongerTouchesIt() public {
        pauser.unregister(address(boolP));
        _pauseAsUser();
        assertFalse(boolP.paused());
        assertTrue(ozOwnerCtl.paused());
    }

    // ============ UNPAUSE ============

    function test_unpause_unpausesAll() public {
        _pauseAsUser();
        pauser.unpause();
        _assertAllDefaultPaused(false);
    }

    function test_unpause_revertsIfNotOwner() public {
        _pauseAsUser();
        vm.prank(user1);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, user1));
        pauser.unpause();
    }

    function test_unpause_emitsUnpauseTriggered() public {
        _pauseAsUser();
        vm.expectEmit(true, false, false, true, address(pauser));
        emit IPauser.UnpauseTriggered(owner);
        pauser.unpause();
    }

    // ============ HEALTH ============

    function test_health_emptyWhenAllHealthy() public {
        // drop the no-getter registrant so the report is fully empty
        pauser.unregister(address(plain));
        (address[] memory np, address[] memory ap, address[] memory npg, address[] memory ur) = pauser.health();
        assertEq(np.length + ap.length + npg.length + ur.length, 0);
    }

    function test_health_classifiesEachCategory() public {
        MockRevertingPausable probeFails = new MockRevertingPausable(address(pauser));
        pauser.register(address(probeFails));
        probeFails.setPauserReverts(true);
        MockBoolPausable gone = new MockBoolPausable(address(pauser));
        pauser.register(address(gone));
        vm.etch(address(gone), "");

        ozOwnerCtl.pause(); // alreadyPaused
        boolP.setPauser(other); // notPauser

        (address[] memory np, address[] memory ap, address[] memory npg, address[] memory ur) = pauser.health();

        assertEq(np.length, 1, "notPauser");
        assertEq(np[0], address(boolP));

        assertEq(ap.length, 1, "alreadyPaused");
        assertEq(ap[0], address(ozOwnerCtl));

        assertEq(npg.length, 1, "noPausedGetter");
        assertEq(npg[0], address(plain));

        assertEq(ur.length, 2, "unreachable");
        assertTrue(_contains(ur, address(probeFails)));
        assertTrue(_contains(ur, address(gone)));

        // healthy registrant appears nowhere
        assertFalse(_contains(np, address(ozPauserOnly)));
        assertFalse(_contains(ap, address(ozPauserOnly)));
        assertFalse(_contains(npg, address(ozPauserOnly)));
        assertFalse(_contains(ur, address(ozPauserOnly)));
    }

    function test_health_notPauserIncludesZeroPauser() public {
        ozPauserOnly.setPauser(address(0));
        (address[] memory np,,,) = pauser.health();
        assertEq(np.length, 1);
        assertEq(np[0], address(ozPauserOnly));
    }

    // ============ CONFIG ============

    function test_config_updatesBurnAmountAndToken() public {
        MockEYE newEye = new MockEYE();
        vm.expectEmit(false, false, false, true, address(pauser));
        emit IPauser.ConfigUpdated(5e18, address(newEye));
        pauser.config(5e18, address(newEye));
        assertEq(pauser.eyeBurnAmount(), 5e18);
        assertEq(pauser.eyeToken(), address(newEye));
    }

    function test_config_newAmountUsedByPause() public {
        pauser.config(7e18, address(eyeToken));
        uint256 balBefore = eyeToken.balanceOf(user1);
        _pauseAsUser();
        assertEq(eyeToken.balanceOf(user1), balBefore - 7e18);
    }

    function test_config_revertsIfNotOwner() public {
        vm.prank(user1);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, user1));
        pauser.config(1, address(eyeToken));
    }

    function test_config_revertsIfZeroAmount() public {
        vm.expectRevert(bytes("PauserV2: burn amount cannot be zero"));
        pauser.config(0, address(eyeToken));
    }

    function test_config_revertsIfZeroToken() public {
        vm.expectRevert(bytes("PauserV2: token address cannot be zero"));
        pauser.config(1, address(0));
    }

    // ============ V1 COMPATIBILITY ============

    function test_v1compat_usableThroughIPauser() public {
        IPauser v1View = IPauser(address(pauser));
        assertEq(v1View.eyeBurnAmount(), DEFAULT_BURN_AMOUNT);
        assertEq(v1View.eyeToken(), address(eyeToken));
        assertEq(v1View.getPausableContracts().length, 4);

        vm.prank(user1);
        v1View.pause();
        _assertAllDefaultPaused(true);

        v1View.unpause();
        _assertAllDefaultPaused(false);

        MockBoolPausable b = new MockBoolPausable(address(pauser));
        v1View.register(address(b));
        v1View.unregister(address(b));
    }

    function test_v1compat_eventTopicsUnchanged() public pure {
        assertEq(IPauser.PauseTriggered.selector, keccak256("PauseTriggered(address,uint256)"));
        assertEq(IPauser.UnpauseTriggered.selector, keccak256("UnpauseTriggered(address)"));
        assertEq(IPauser.ContractRegistered.selector, keccak256("ContractRegistered(address)"));
        assertEq(IPauser.ContractUnregistered.selector, keccak256("ContractUnregistered(address)"));
        assertEq(IPauser.ConfigUpdated.selector, keccak256("ConfigUpdated(uint256,address)"));
    }

    function test_v1compat_v1EventsEmittedFromPause() public {
        vm.recordLogs();
        _pauseAsUser();
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bool found;
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].emitter == address(pauser) && logs[i].topics[0] == keccak256("PauseTriggered(address,uint256)"))
            {
                found = true;
                assertEq(logs[i].topics[1], bytes32(uint256(uint160(user1))));
                assertEq(abi.decode(logs[i].data, (uint256)), DEFAULT_BURN_AMOUNT);
            }
        }
        assertTrue(found, "V1 PauseTriggered emitted");
    }

    function test_v1compat_isRegisteredMatchesV1Semantics() public {
        IPauserV2 v2 = IPauserV2(address(pauser));
        assertTrue(v2.isRegistered(address(boolP)));
        assertFalse(v2.isRegistered(other));
        pauser.unregister(address(boolP));
        assertFalse(v2.isRegistered(address(boolP)));
    }

    function test_v1compat_selectorsMatchV1() public pure {
        assertEq(IPauserV2.isRegistered.selector, bytes4(keccak256("isRegistered(address)")));
        assertEq(IPauserV2.config.selector, bytes4(keccak256("config(uint256,address)")));
        assertEq(IPauser.pause.selector, bytes4(keccak256("pause()")));
    }
}
