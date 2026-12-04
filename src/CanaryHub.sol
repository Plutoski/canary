// SPDX-License-Identifier: MIT
pragma solidity 0.8.29;

import {AbstractCallback} from "reactive-lib/base/AbstractCallback.sol";
import {IPayable} from "reactive-lib/interfaces/IPayable.sol";
import {IERC20} from "./interfaces/IERC20.sol";
import {CanaryShield} from "./CanaryShield.sol";

/// @title CanaryHub
/// @notice Per-chain callback contract. Users enroll (token, spender) pairs; when the
///         Reactive contract trips a spender, the hub revokes every enrolled approval
///         through each user's EIP-7702 delegation to CanaryShield.
/// @dev The hub pays for callbacks in the chain's native ETH. Users pay nothing after enrolling.
contract CanaryHub is AbstractCallback {
    struct Enrollment {
        address user;
        address token;
    }

    error NotDelegated();
    error SpenderFull();
    error NotAContract();

    event Enrolled(address indexed user, address indexed token, address indexed spender);
    event Unenrolled(address indexed user, address indexed token, address indexed spender);
    event Tripped(
        address indexed spender, uint8 reason, uint256 originChainId, uint256 originTxHash, uint256 originBlock
    );
    event Revoked(address indexed user, address indexed token, address indexed spender, uint256 originTxHash);
    event RevokeFailed(address indexed user, address indexed token, address indexed spender);

    /// @notice Delegate code every enrolled EOA must point to. Created by this hub.
    CanaryShield public immutable SHIELD;
    /// @notice Caps one callback's loop. Production would page across callbacks.
    uint256 public constant MAX_PER_SPENDER = 50;
    /// @notice Gas caps per user, so one hostile token cannot starve the rest of the loop.
    uint256 public constant ALLOWANCE_GAS = 30_000;
    uint256 public constant REVOKE_GAS = 80_000;

    mapping(address spender => Enrollment[]) private _enrolled;
    /// @dev key = keccak256(user, token, spender); value = position + 1 in `_enrolled[spender]`.
    mapping(bytes32 key => uint256 indexPlusOne) private _index;

    constructor(IPayable proxy, address reactive) payable AbstractCallback(proxy, reactive) {
        SHIELD = new CanaryShield(address(this));
    }

    /// @notice Enroll msg.sender's approval of `spender` on `token`. Idempotent.
    /// @dev The caller must already be delegated to SHIELD.
    function enroll(address token, address spender) external {
        if (!isShielded(msg.sender)) revert NotDelegated();
        if (token.code.length == 0) revert NotAContract();
        bytes32 k = _key(msg.sender, token, spender);
        if (_index[k] != 0) return;
        Enrollment[] storage list = _enrolled[spender];
        if (list.length >= MAX_PER_SPENDER) revert SpenderFull();
        list.push(Enrollment(msg.sender, token));
        _index[k] = list.length;
        emit Enrolled(msg.sender, token, spender);
    }

    /// @notice Remove msg.sender's enrollment. No-op if not enrolled.
    function unenroll(address token, address spender) external {
        bytes32 k = _key(msg.sender, token, spender);
        uint256 idx = _index[k];
        if (idx == 0) return;
        Enrollment[] storage list = _enrolled[spender];
        Enrollment memory last = list[list.length - 1];
        list[idx - 1] = last;
        _index[_key(last.user, last.token, spender)] = idx;
        list.pop();
        delete _index[k];
        emit Unenrolled(msg.sender, token, spender);
    }

    /// @notice Callback from the Reactive contract: revoke every enrolled approval for `spender`.
    /// @param reactive Injected by the callback proxy; must be the CanaryReactive address.
    /// @param reason 1 = canary drained, 2 = spender code changed.
    function onTrip(
        address reactive,
        address spender,
        uint8 reason,
        uint256 originChainId,
        uint256 originTxHash,
        uint256 originBlock
    ) external onlyServiceProvider onlyCallbackSender(reactive) {
        Enrollment[] storage list = _enrolled[spender];
        uint256 n = list.length;
        emit Tripped(spender, reason, originChainId, originTxHash, originBlock);
        for (uint256 i; i < n; ++i) {
            Enrollment memory e = list[i];
            if (!isShielded(e.user)) continue;
            try IERC20(e.token).allowance{gas: ALLOWANCE_GAS}(e.user, spender) returns (uint256 a) {
                if (a == 0) continue;
            } catch {}
            try CanaryShield(payable(e.user)).revoke{gas: REVOKE_GAS}(e.token, spender) {
                emit Revoked(e.user, e.token, spender, originTxHash);
            } catch {
                emit RevokeFailed(e.user, e.token, spender);
            }
        }
    }

    /// @notice Pays any callback debt owed to the callback proxy from this contract's ETH.
    function coverDebt() external {
        _coverDebt();
    }

    function isEnrolled(address user, address token, address spender) external view returns (bool) {
        return _index[_key(user, token, spender)] != 0;
    }

    function enrolledCount(address spender) external view returns (uint256) {
        return _enrolled[spender].length;
    }

    function enrollments(address spender) external view returns (Enrollment[] memory) {
        return _enrolled[spender];
    }

    /// @notice True if `user` is currently EIP-7702 delegated to this hub's SHIELD.
    function isShielded(address user) public view returns (bool) {
        bytes memory c = user.code;
        return c.length == 23 && keccak256(c) == keccak256(abi.encodePacked(hex"ef0100", address(SHIELD)));
    }

    function _key(address user, address token, address spender) private pure returns (bytes32) {
        return keccak256(abi.encode(user, token, spender));
    }
}
