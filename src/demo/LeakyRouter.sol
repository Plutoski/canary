// SPDX-License-Identifier: MIT
pragma solidity 0.8.29;

import {IERC20} from "../interfaces/IERC20.sol";

/// @title LeakyRouter
/// @notice Demo spender that models the LI.FI 2024 exploit: an upgrade ships an
///         arbitrary-call bug, then anyone can make the router spend its approvals.
/// @dev Deliberately vulnerable. Testnet only.
contract LeakyRouter {
    error NotOwner();
    error NotLive();
    error CallFailed();

    /// @dev EIP-1967 event, so watchers treat it like a proxy upgrade.
    event Upgraded(address indexed implementation);

    address public immutable owner;
    bool public bugLive;

    constructor() {
        owner = msg.sender;
    }

    /// @notice Ships the "new facet": turns the bug on and emits `Upgraded`.
    function upgradeTo(address impl) external {
        if (msg.sender != owner) revert NotOwner();
        bugLive = true;
        emit Upgraded(impl);
    }

    /// @notice A normal use that makes approvals look legitimate.
    function deposit(address token, uint256 amount) external {
        IERC20(token).transferFrom(msg.sender, address(this), amount);
    }

    /// @notice The bug: once live, calls any target with any data, so an attacker can
    ///         make the router call `token.transferFrom(victim, attacker, amount)`.
    function swapAndBridge(address target, bytes calldata data) external {
        if (!bugLive) revert NotLive();
        (bool ok,) = target.call(data);
        if (!ok) revert CallFailed();
    }
}
