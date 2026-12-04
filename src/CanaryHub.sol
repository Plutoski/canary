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
    error StillShielded();
    /// @notice The enrollment list is locked while a revoke is running or a truncated revoke can still resume.
    error Busy();
    error NotResumable();

    event Enrolled(address indexed user, address indexed token, address indexed spender);
    event Unenrolled(address indexed user, address indexed token, address indexed spender);
    event Tripped(
        address indexed spender, uint8 reason, uint256 originChainId, uint256 originTxHash, uint256 originBlock
    );
    event Revoked(address indexed user, address indexed token, address indexed spender, uint256 originTxHash);
    event RevokeFailed(address indexed user, address indexed token, address indexed spender);
    /// @notice The loop stopped early to stay inside the callback's gas; entries from `nextIndex` were not processed.
    event Truncated(address indexed spender, uint256 nextIndex);
    event Resumed(address indexed spender, uint256 fromIndex);

    /// @notice Delegate code every enrolled EOA must point to. Created by this hub.
    CanaryShield public immutable SHIELD;
    /// @notice Caps one callback's loop. Production would page across callbacks.
    uint256 public constant MAX_PER_SPENDER = 50;
    /// @notice Gas caps per user, so one hostile token cannot starve the rest of the loop.
    uint256 public constant ALLOWANCE_GAS = 30_000;
    uint256 public constant REVOKE_GAS = 80_000;
    /// @notice Gas an iteration may need in the worst case. Below this the loop stops instead of running dry.
    uint256 public constant GAS_PER_ENTRY = ALLOWANCE_GAS + REVOKE_GAS + 25_000;

    /// @notice How long after a trip anyone may call `resume` to finish a truncated revoke.
    uint256 public constant RESUME_WINDOW = 1 hours;

    mapping(address spender => Enrollment[]) private _enrolled;
    /// @dev key = keccak256(user, token, spender); value = position + 1 in `_enrolled[spender]`.
    mapping(bytes32 key => uint256 indexPlusOne) private _index;

    /// @notice When `spender` last tripped, and where a truncated revoke stopped (index + 1; 0 = finished).
    mapping(address spender => uint256) public trippedAt;
    mapping(address spender => uint256) public resumeAt;
    mapping(address spender => uint256) private _tripOrigin;

    /// @dev Set for the duration of a revoke loop, so a hostile token cannot reshape the list mid-loop.
    bool transient _revoking;

    constructor(IPayable proxy, address reactive) payable AbstractCallback(proxy, reactive) {
        SHIELD = new CanaryShield(address(this));
    }

    /// @notice Enroll msg.sender's approval of `spender` on `token`. Idempotent.
    /// @dev The caller must already be delegated to SHIELD.
    function enroll(address token, address spender) external {
        if (_revoking) revert Busy();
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
        _remove(msg.sender, token, spender);
    }

    /// @notice Anyone can free a slot held by a user who is no longer delegated to SHIELD.
    function prune(address spender, uint256 index) external {
        Enrollment memory e = _enrolled[spender][index];
        if (isShielded(e.user)) revert StillShielded();
        _remove(e.user, e.token, spender);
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
        emit Tripped(spender, reason, originChainId, originTxHash, originBlock);
        trippedAt[spender] = block.timestamp;
        _tripOrigin[spender] = originTxHash;
        _revokeFrom(spender, 0, originTxHash);
    }

    /// @notice Anyone may finish a revoke that stopped early for gas, within RESUME_WINDOW of the trip.
    function resume(address spender) external {
        uint256 at = resumeAt[spender];
        if (at == 0 || _revoking || block.timestamp > trippedAt[spender] + RESUME_WINDOW) revert NotResumable();
        emit Resumed(spender, at - 1);
        _revokeFrom(spender, at - 1, _tripOrigin[spender]);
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

    /// @dev Reads allowance with a gas cap, copying at most one word of return data. Returns 0 on any failure.
    function _allowance(address token, address user, address spender) private view returns (uint256 a) {
        bytes memory data = abi.encodeCall(IERC20.allowance, (user, spender));
        assembly ("memory-safe") {
            let ok := staticcall(ALLOWANCE_GAS, token, add(data, 32), mload(data), 0, 32)
            if and(ok, gt(returndatasize(), 31)) { a := mload(0) }
        }
    }

    function _revokeFrom(address spender, uint256 start, uint256 originTxHash) private {
        _revoking = true;
        resumeAt[spender] = 0;
        Enrollment[] storage list = _enrolled[spender];
        uint256 n = list.length;
        for (uint256 i = start; i < n; ++i) {
            if (gasleft() < GAS_PER_ENTRY) {
                resumeAt[spender] = i + 1;
                emit Truncated(spender, i);
                break;
            }
            Enrollment memory e = list[i];
            if (!isShielded(e.user)) continue;
            // Skip unless the token answers allowance() with a full word above zero. A failing or short
            // answer is not an ERC-20 we can safely zero (an ERC-721 shares approve's selector).
            if (_allowance(e.token, e.user, spender) == 0) continue;
            try CanaryShield(payable(e.user)).revoke{gas: REVOKE_GAS}(e.token, spender) {
                emit Revoked(e.user, e.token, spender, originTxHash);
            } catch {
                emit RevokeFailed(e.user, e.token, spender);
            }
        }
        _revoking = false;
    }

    function _remove(address user, address token, address spender) private {
        // Removal swaps entries around, so it waits until no revoke is running or pending for this spender.
        if (_revoking || (resumeAt[spender] != 0 && block.timestamp <= trippedAt[spender] + RESUME_WINDOW)) {
            revert Busy();
        }
        bytes32 k = _key(user, token, spender);
        uint256 idx = _index[k];
        if (idx == 0) return;
        Enrollment[] storage list = _enrolled[spender];
        Enrollment memory last = list[list.length - 1];
        list[idx - 1] = last;
        _index[_key(last.user, last.token, spender)] = idx;
        list.pop();
        delete _index[k];
        emit Unenrolled(user, token, spender);
    }

    function _key(address user, address token, address spender) private pure returns (bytes32) {
        return keccak256(abi.encode(user, token, spender));
    }
}
