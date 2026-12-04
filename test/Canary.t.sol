// SPDX-License-Identifier: MIT
pragma solidity 0.8.29;

import {Test} from "forge-std/Test.sol";
import {IPayable} from "reactive-lib/interfaces/IPayable.sol";
import {IReactive} from "reactive-lib/interfaces/IReactive.sol";
import {ISystemContract} from "reactive-lib/interfaces/ISystemContract.sol";
import {CanaryHub} from "../src/CanaryHub.sol";
import {CanaryShield} from "../src/CanaryShield.sol";
import {CanaryReactive} from "../src/CanaryReactive.sol";
import {DemoToken} from "../src/demo/DemoToken.sol";
import {LeakyRouter} from "../src/demo/LeakyRouter.sol";

/// @dev Stands in for both the Lasna system contract and the destination callback proxy.
contract MockSystem {
    struct Sub {
        uint256 chainId;
        address target;
        uint256 topic0;
        uint256 topic1;
        uint256 topic2;
        uint256 topic3;
    }

    struct Cb {
        uint256 chainId;
        address recipient;
        uint64 gasLimit;
        bytes payload;
    }

    Sub[] public subs;
    Cb[] private _cbs;
    mapping(address => uint256) public debt;

    receive() external payable {}

    function setDebt(address who, uint256 amount) external {
        debt[who] = amount;
    }

    function subscribe(uint256 c, address t, uint256 t0, uint256 t1, uint256 t2, uint256 t3) external {
        subs.push(Sub(c, t, t0, t1, t2, t3));
    }

    function requestCallbackV_1_0(ISystemContract.CallbackConfiguration_V_1_0 memory cfg) external {
        _cbs.push(Cb(cfg.chainId, cfg.recipient, cfg.gasLimit, cfg.payload));
    }

    function subCount() external view returns (uint256) {
        return subs.length;
    }

    function cbCount() external view returns (uint256) {
        return _cbs.length;
    }

    function cbAt(uint256 i) external view returns (Cb memory) {
        return _cbs[i];
    }
}

/// @dev approve always reverts; allowance reports non-zero so the hub tries to revoke.
contract StubbornToken {
    function allowance(address, address) external pure returns (uint256) {
        return 1;
    }

    function approve(address, uint256) external pure returns (bool) {
        revert("nope");
    }
}

/// @dev approve burns every unit of gas it is given; models a griefing enrollment.
contract GasBurnerToken {
    function allowance(address, address) external pure returns (uint256) {
        return 1;
    }

    function approve(address, uint256) external pure returns (bool) {
        while (true) {}
        return true;
    }
}

/// @dev allowance() succeeds but returns no data: Solidity try/catch would revert on decoding it.
contract ShortReturnToken {
    fallback() external {
        assembly {
            return(0, 0)
        }
    }
}

/// @dev approve() tries to reshape the hub's list mid-revoke by pruning another entry.
contract PruningToken {
    CanaryHub hub;
    address spender;
    uint256 idx;

    constructor(CanaryHub h, address s) {
        hub = h;
        spender = s;
    }

    function setIdx(uint256 i) external {
        idx = i;
    }

    function allowance(address, address) external pure returns (uint256) {
        return 1;
    }

    function approve(address, uint256) external returns (bool) {
        hub.prune(spender, idx);
        return true;
    }
}

contract CanaryTest is Test {
    address constant SYS = 0x8888888888888888888888888888888888888888;
    address constant PROXY = address(0xB0B0B0B0);
    uint256 constant PID = 1;
    uint256 constant PK_A = 0xA11CE;
    uint256 constant PK_B = 0xB0B;
    uint256 constant AMT = 1_000e6;
    uint256 constant UPGRADED_TOPIC = uint256(keccak256("Upgraded(address)"));

    CanaryReactive reactive;
    CanaryHub hub;
    CanaryShield shield;
    DemoToken token;
    LeakyRouter router;
    address userA;
    address userB;
    address canary = makeAddr("canary");
    address attacker = makeAddr("attacker");

    function setUp() public {
        vm.chainId(84532);
        address mock = address(new MockSystem());
        vm.etch(SYS, mock.code);
        vm.etch(PROXY, mock.code);

        reactive = new CanaryReactive{value: 1 ether}();
        hub = new CanaryHub{value: 1 ether}(IPayable(payable(PROXY)), address(reactive));
        shield = hub.SHIELD();
        token = new DemoToken();
        router = new LeakyRouter();

        reactive.addTarget(PID, block.chainid, address(hub), address(router));
        reactive.addCanary(PID, block.chainid, address(token), canary);
        reactive.watchEvent(PID, block.chainid, address(router), UPGRADED_TOPIC);

        userA = vm.addr(PK_A);
        userB = vm.addr(PK_B);
        token.mint(canary, AMT);
        vm.prank(canary);
        token.approve(address(router), type(uint256).max);
    }

    // ---------- helpers ----------

    function _protect(uint256 pk) internal returns (address user) {
        user = vm.addr(pk);
        vm.signAndAttachDelegation(address(shield), pk);
        token.mint(user, AMT);
        vm.startPrank(user);
        token.approve(address(router), type(uint256).max);
        hub.enroll(address(token), address(router));
        vm.stopPrank();
    }

    function _log(address emitter, uint256 topic0, uint256 topic1, uint256 opCode)
        internal
        view
        returns (IReactive.LogRecord memory)
    {
        return IReactive.LogRecord({
            chainId: block.chainid,
            contractAddress: emitter,
            topic0: topic0,
            topic1: topic1,
            topic2: uint256(uint160(attacker)),
            topic3: 0,
            data: abi.encode(AMT),
            blockNumber: 77,
            opCode: opCode,
            blockHash: 0,
            txHash: 0xabc,
            logIndex: 0
        });
    }

    function _drainLog() internal view returns (IReactive.LogRecord memory) {
        return _log(address(token), reactive.TRANSFER_TOPIC(), uint256(uint160(canary)), 3);
    }

    function _react(IReactive.LogRecord memory l) internal {
        vm.prank(SYS);
        reactive.react(l);
    }

    function _callbacks() internal view returns (uint256) {
        return MockSystem(payable(SYS)).cbCount();
    }

    /// @dev What the callback proxy does: overwrite the first argument with the reactive address.
    function _deliver(uint256 i, address injected) internal returns (bool ok) {
        bytes memory p = MockSystem(payable(SYS)).cbAt(i).payload;
        assembly {
            mstore(add(p, 36), injected)
        }
        vm.prank(PROXY);
        (ok,) = address(hub).call(p);
    }

    function _args(bytes memory p) internal pure returns (bytes memory out) {
        out = new bytes(p.length - 4);
        for (uint256 i; i < out.length; ++i) {
            out[i] = p[i + 4];
        }
    }

    function _steal(address victim) internal {
        vm.prank(attacker);
        router.swapAndBridge(address(token), abi.encodeCall(token.transferFrom, (victim, attacker, AMT)));
    }

    // ---------- reactive: configuration ----------

    function test_subscriptionsRegistered() public view {
        MockSystem sys = MockSystem(payable(SYS));
        assertEq(sys.subCount(), 2);
        (uint256 c, address t, uint256 t0, uint256 t1, uint256 t2, uint256 t3) = sys.subs(0);
        assertEq(c, block.chainid);
        assertEq(t, address(token));
        assertEq(t0, reactive.TRANSFER_TOPIC());
        assertEq(t1, uint256(uint160(canary)));
        assertEq(t2, t3);
        (c, t, t0, t1, t2, t3) = sys.subs(1);
        assertEq(t, address(router));
        assertEq(t0, UPGRADED_TOPIC);
        assertEq(t1, t2);
        assertEq(t2, t3);
        assertEq(t1, 0xa65f96fc951c35ead38878e0f0b7a3c744a6f5ccc1476b313353ce31712313ad);
    }

    function test_nonOwnerConfigReverts() public {
        vm.startPrank(attacker);
        vm.expectRevert();
        reactive.addTarget(PID, 1, address(1), address(2));
        vm.expectRevert();
        reactive.addCanary(PID, 1, address(1), address(2));
        vm.expectRevert();
        reactive.watchEvent(PID, 1, address(1), 5);
        vm.expectRevert();
        reactive.rearm(PID);
        vm.expectRevert();
        reactive.setCallbackGasLimit(200_000);
        vm.stopPrank();
    }

    function test_reactFromNonSystemReverts() public {
        IReactive.LogRecord memory l = _drainLog();
        vm.expectRevert();
        reactive.react(l);
    }

    // ---------- reactive: react ----------

    function test_canaryDrainTripsOnceWithCorrectPayload() public {
        reactive.addTarget(PID, 1301, address(0xBEEF), address(0xCAFE));
        _react(_drainLog());

        assertTrue(reactive.tripped(PID));
        MockSystem sys = MockSystem(payable(SYS));
        assertEq(sys.cbCount(), 2);

        MockSystem.Cb memory a = sys.cbAt(0);
        assertEq(a.chainId, block.chainid);
        assertEq(a.recipient, address(hub));
        assertGe(a.gasLimit, 100_000);
        assertEq(bytes4(a.payload), CanaryHub.onTrip.selector);
        (address placeholder, address spender, uint8 reason, uint256 oc, uint256 oh, uint256 ob) =
            abi.decode(_args(a.payload), (address, address, uint8, uint256, uint256, uint256));
        assertEq(placeholder, address(0));
        assertEq(spender, address(router));
        assertEq(reason, 1);
        assertEq(oc, block.chainid);
        assertEq(oh, 0xabc);
        assertEq(ob, 77);

        MockSystem.Cb memory b = sys.cbAt(1);
        assertEq(b.chainId, 1301);
        assertEq(b.recipient, address(0xBEEF));
        (, spender,,,,) = abi.decode(_args(b.payload), (address, address, uint8, uint256, uint256, uint256));
        assertEq(spender, address(0xCAFE));
    }

    function test_secondMatchingLogDoesNothing() public {
        _react(_drainLog());
        _react(_drainLog());
        assertEq(_callbacks(), 1);
    }

    function test_codeChangeTripsWithReasonTwo() public {
        _react(_log(address(router), UPGRADED_TOPIC, uint256(uint160(address(0x1234))), 2));
        assertEq(_callbacks(), 1);
        (,,uint8 reason,,,) = abi.decode(
            _args(MockSystem(payable(SYS)).cbAt(0).payload), (address, address, uint8, uint256, uint256, uint256)
        );
        assertEq(reason, 2);
    }

    function test_unknownLogsReturnWithoutRevert() public {
        _react(_log(address(0xDEAD), 0x1234, 0, 0));
        _react(_log(address(0xDEAD), 0x1234, 0, 1));
        _react(_log(address(0xDEAD), reactive.TRANSFER_TOPIC(), uint256(uint160(attacker)), 3));
        // a Transfer from the canary on a token nobody subscribed to
        _react(_log(address(0xDEAD), reactive.TRANSFER_TOPIC(), uint256(uint160(canary)), 3));
        assertEq(_callbacks(), 0);
        assertFalse(reactive.tripped(PID));
    }

    function test_rearmAllowsSecondTrip() public {
        _react(_drainLog());
        reactive.rearm(PID);
        _react(_drainLog());
        assertEq(_callbacks(), 2);
    }

    // ---------- hub: callback auth ----------

    function test_onTripFromNonProxyReverts() public {
        vm.expectRevert();
        hub.onTrip(address(reactive), address(router), 1, 1, 1, 1);
    }

    function test_onTripWithWrongInjectedSenderReverts() public {
        _react(_drainLog());
        assertFalse(_deliver(0, address(0xBAD)));
    }

    // ---------- full path ----------

    function test_fullPathRevokesEveryEnrolledUser() public {
        _protect(PK_A);
        _protect(PK_B);
        router.upgradeTo(address(0x1234));

        _steal(canary);
        assertEq(token.balanceOf(attacker), AMT);

        _react(_drainLog());
        assertTrue(_deliver(0, address(reactive)));

        assertEq(token.allowance(userA, address(router)), 0);
        assertEq(token.allowance(userB, address(router)), 0);
        vm.expectRevert();
        _steal(userA);
        vm.expectRevert();
        _steal(userB);
        assertEq(token.balanceOf(userA), AMT);
        assertEq(token.balanceOf(userB), AMT);
    }

    function test_revokedEventCarriesOriginTx() public {
        _protect(PK_A);
        _react(_drainLog());
        vm.expectEmit(true, true, true, true, address(hub));
        emit CanaryHub.Revoked(userA, address(token), address(router), 0xabc);
        assertTrue(_deliver(0, address(reactive)));
    }

    function test_noLongerDelegatedUserIsSkipped() public {
        _protect(PK_A);
        _protect(PK_B);
        vm.etch(userA, bytes(""));
        _react(_drainLog());
        assertTrue(_deliver(0, address(reactive)));
        assertEq(token.allowance(userA, address(router)), type(uint256).max);
        assertEq(token.allowance(userB, address(router)), 0);
    }

    function test_failingApproveEmitsRevokeFailedAndLoopContinues() public {
        StubbornToken bad = new StubbornToken();
        vm.signAndAttachDelegation(address(shield), PK_A);
        vm.prank(userA);
        hub.enroll(address(bad), address(router));
        _protect(PK_B);

        _react(_drainLog());
        vm.expectEmit(true, true, true, true, address(hub));
        emit CanaryHub.RevokeFailed(userA, address(bad), address(router));
        assertTrue(_deliver(0, address(reactive)));
        assertEq(token.allowance(userB, address(router)), 0);
    }

    function test_gasBurningTokenCannotStarveLaterUsers() public {
        GasBurnerToken burner = new GasBurnerToken();
        vm.signAndAttachDelegation(address(shield), PK_A);
        vm.prank(userA);
        hub.enroll(address(burner), address(router));
        _protect(PK_B);

        _react(_drainLog());
        MockSystem.Cb memory cb = MockSystem(payable(SYS)).cbAt(0);
        bytes memory p = cb.payload;
        address r = address(reactive);
        assembly {
            mstore(add(p, 36), r)
        }
        vm.prank(PROXY);
        (bool ok,) = address(hub).call{gas: cb.gasLimit}(p);
        assertTrue(ok);
        assertEq(token.allowance(userB, address(router)), 0);
    }

    function test_zeroValueCanaryTransferDoesNotTrip() public {
        IReactive.LogRecord memory l = _drainLog();
        l.data = abi.encode(uint256(0));
        _react(l);
        assertFalse(reactive.tripped(PID));
        assertEq(_callbacks(), 0);
        // the real thing still trips
        _react(_drainLog());
        assertTrue(reactive.tripped(PID));
    }

    function test_shortReturnTokenIsSkippedAndOthersRevoked() public {
        ShortReturnToken junk = new ShortReturnToken();
        vm.signAndAttachDelegation(address(shield), PK_A);
        vm.prank(userA);
        hub.enroll(address(junk), address(router));
        _protect(PK_B);

        _react(_drainLog());
        assertTrue(_deliver(0, address(reactive)));
        assertEq(token.allowance(userB, address(router)), 0);
    }

    function test_manyGasBurnersCannotRevertTheCallback() public {
        _protect(PK_A); // honest user enrolled first
        GasBurnerToken burner = new GasBurnerToken();
        for (uint256 i; i < 20; ++i) {
            uint256 pk = 0x1000 + i;
            vm.signAndAttachDelegation(address(shield), pk);
            vm.prank(vm.addr(pk));
            hub.enroll(address(burner), address(router));
        }

        _react(_drainLog());
        MockSystem.Cb memory cb = MockSystem(payable(SYS)).cbAt(0);
        bytes memory p = cb.payload;
        address r = address(reactive);
        assembly {
            mstore(add(p, 36), r)
        }
        vm.prank(PROXY);
        (bool ok,) = address(hub).call{gas: cb.gasLimit}(p);
        assertTrue(ok, "callback must not revert");
        assertEq(token.allowance(userA, address(router)), 0);
    }

    function test_pruneFreesSlotOfUndelegatedUser() public {
        _protect(PK_A);
        _protect(PK_B);
        vm.etch(userA, bytes(""));
        hub.prune(address(router), 0);
        assertFalse(hub.isEnrolled(userA, address(token), address(router)));
        assertTrue(hub.isEnrolled(userB, address(token), address(router)));
        vm.expectRevert(CanaryHub.StillShielded.selector);
        hub.prune(address(router), 0);
    }

    function test_tokenCannotPruneDuringRevoke() public {
        bytes memory d = abi.encodePacked(hex"ef0100", address(shield));
        address ghost = makeAddr("ghost");
        vm.etch(ghost, d);
        vm.prank(ghost);
        hub.enroll(address(token), address(router)); // index 0, will stop being delegated
        PruningToken pt = new PruningToken(hub, address(router));
        uint256 pkEvil = 0xE11;
        address evil = vm.addr(pkEvil);
        vm.signAndAttachDelegation(address(shield), pkEvil);
        vm.prank(evil);
        hub.enroll(address(pt), address(router)); // index 1, prunes index 0 from inside approve()
        _protect(PK_A);
        _protect(PK_B);
        vm.etch(ghost, bytes(""));
        pt.setIdx(0);

        _react(_drainLog());
        assertTrue(_deliver(0, address(reactive)), "callback must not revert");
        assertEq(token.allowance(userA, address(router)), 0);
        assertEq(token.allowance(userB, address(router)), 0);
        assertEq(hub.enrolledCount(address(router)), 4, "list unchanged during the revoke");
    }

    function test_resumeFinishesATruncatedRevoke() public {
        GasBurnerToken burner = new GasBurnerToken();
        for (uint256 i; i < 25; ++i) {
            uint256 pk = 0x2000 + i;
            vm.signAndAttachDelegation(address(shield), pk);
            vm.prank(vm.addr(pk));
            hub.enroll(address(burner), address(router));
        }
        _protect(PK_A); // honest user enrolled after the junk

        _react(_drainLog());
        MockSystem.Cb memory cb = MockSystem(payable(SYS)).cbAt(0);
        bytes memory p = cb.payload;
        address r = address(reactive);
        assembly {
            mstore(add(p, 36), r)
        }
        vm.prank(PROXY);
        (bool ok,) = address(hub).call{gas: cb.gasLimit}(p);
        assertTrue(ok);
        assertGt(hub.resumeAt(address(router)), 0, "loop was truncated");
        assertEq(token.allowance(userA, address(router)), type(uint256).max);

        vm.expectRevert(CanaryHub.Busy.selector);
        vm.prank(userA);
        hub.unenroll(address(token), address(router));

        vm.prank(attacker); // anyone may finish the job
        hub.resume(address(router));
        assertEq(token.allowance(userA, address(router)), 0);
        assertEq(hub.resumeAt(address(router)), 0);

        vm.expectRevert(CanaryHub.NotResumable.selector);
        hub.resume(address(router));
    }

    function test_resumeExpiresAfterWindow() public {
        GasBurnerToken burner = new GasBurnerToken();
        for (uint256 i; i < 25; ++i) {
            uint256 pk = 0x3000 + i;
            vm.signAndAttachDelegation(address(shield), pk);
            vm.prank(vm.addr(pk));
            hub.enroll(address(burner), address(router));
        }
        _protect(PK_A);
        _react(_drainLog());
        MockSystem.Cb memory cb = MockSystem(payable(SYS)).cbAt(0);
        bytes memory p = cb.payload;
        address r = address(reactive);
        assembly {
            mstore(add(p, 36), r)
        }
        vm.prank(PROXY);
        (bool ok,) = address(hub).call{gas: cb.gasLimit}(p);
        assertTrue(ok);
        vm.warp(block.timestamp + hub.RESUME_WINDOW() + 1);
        vm.expectRevert(CanaryHub.NotResumable.selector);
        hub.resume(address(router));
        vm.prank(userA); // and the list is free again
        hub.unenroll(address(token), address(router));
    }

    // ---------- shield / enrollment ----------

    function test_shieldRevokeFromNonHubReverts() public {
        _protect(PK_A);
        vm.expectRevert(CanaryShield.NotHub.selector);
        CanaryShield(payable(userA)).revoke(address(token), address(router));
        assertEq(token.allowance(userA, address(router)), type(uint256).max);
    }

    function test_enrollFromNonDelegatedReverts() public {
        vm.prank(userA);
        vm.expectRevert(CanaryHub.NotDelegated.selector);
        hub.enroll(address(token), address(router));
    }

    function test_enrollIsIdempotent() public {
        _protect(PK_A);
        vm.prank(userA);
        hub.enroll(address(token), address(router));
        assertEq(hub.enrolledCount(address(router)), 1);
        assertTrue(hub.isEnrolled(userA, address(token), address(router)));
    }

    function test_unenrollRemovesUserAndKeepsOthers() public {
        _protect(PK_A);
        _protect(PK_B);
        vm.prank(userA);
        hub.unenroll(address(token), address(router));
        assertFalse(hub.isEnrolled(userA, address(token), address(router)));
        assertTrue(hub.isEnrolled(userB, address(token), address(router)));
        assertEq(hub.enrolledCount(address(router)), 1);

        _react(_drainLog());
        assertTrue(_deliver(0, address(reactive)));
        assertEq(token.allowance(userA, address(router)), type(uint256).max);
        assertEq(token.allowance(userB, address(router)), 0);
    }

    function test_maxPerSpenderEnforced() public {
        bytes memory designator = abi.encodePacked(hex"ef0100", address(shield));
        uint256 max = hub.MAX_PER_SPENDER();
        for (uint256 i; i < max; ++i) {
            address u = address(uint160(0x10000 + i));
            vm.etch(u, designator);
            vm.prank(u);
            hub.enroll(address(token), address(router));
        }
        address extra = address(uint160(0x20000));
        vm.etch(extra, designator);
        vm.prank(extra);
        vm.expectRevert(CanaryHub.SpenderFull.selector);
        hub.enroll(address(token), address(router));
    }

    function test_delegatedEoaCanReceiveEth() public {
        _protect(PK_A);
        vm.deal(address(this), 1 ether);
        (bool ok,) = payable(userA).call{value: 1 ether}("");
        assertTrue(ok);
        assertEq(userA.balance, 1 ether);
    }

    function test_coverDebtPaysProxy() public {
        MockSystem(payable(PROXY)).setDebt(address(hub), 0.25 ether);
        uint256 before = PROXY.balance;
        hub.coverDebt();
        assertEq(PROXY.balance - before, 0.25 ether);
    }
}
