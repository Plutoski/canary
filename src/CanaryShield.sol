// SPDX-License-Identifier: MIT
pragma solidity 0.8.29;

import {IERC20} from "./interfaces/IERC20.sol";

/// @title CanaryShield
/// @notice EIP-7702 delegate. A user's EOA delegates to this code so that the
///         CanaryHub can lower the user's allowances to zero. Nothing else.
/// @dev Stateless on purpose: it reads no storage, so it cannot collide with
///      anything else the EOA has stored. `HUB` lives in the code, not storage.
contract CanaryShield {
    error NotHub();
    error ApproveFailed();

    /// @notice The only caller allowed to revoke.
    address public immutable HUB;

    constructor(address hub) {
        HUB = hub;
    }

    /// @notice Sets `spender`'s allowance on `token` to zero. `msg.sender` of the
    ///         inner call is the delegated EOA, so the token sees the user.
    /// @dev Can only lower an allowance to zero. Moves no funds, grants nothing.
    function revoke(address token, address spender) external {
        if (msg.sender != HUB) revert NotHub();
        (bool ok, bytes memory ret) = token.call(abi.encodeCall(IERC20.approve, (spender, 0)));
        // Accept tokens that return nothing (USDT style) or return true.
        if (!ok || (ret.length != 0 && !abi.decode(ret, (bool)))) revert ApproveFailed();
    }

    /// @dev A delegated EOA has code, so senders that check for code would revert without these.
    receive() external payable {}

    function onERC721Received(address, address, uint256, bytes calldata) external pure returns (bytes4) {
        return 0x150b7a02;
    }

    function onERC1155Received(address, address, uint256, uint256, bytes calldata) external pure returns (bytes4) {
        return 0xf23a6e61;
    }

    function onERC1155BatchReceived(address, address, uint256[] calldata, uint256[] calldata, bytes calldata)
        external
        pure
        returns (bytes4)
    {
        return 0xbc197c81;
    }
}
