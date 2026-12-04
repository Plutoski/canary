// SPDX-License-Identifier: MIT
pragma solidity 0.8.29;

import {AbstractReactive} from "reactive-lib/base/AbstractReactive.sol";
import {ISystemContract} from "reactive-lib/interfaces/ISystemContract.sol";

interface ICanaryHub {
    function onTrip(
        address reactive,
        address spender,
        uint8 reason,
        uint256 originChainId,
        uint256 originTxHash,
        uint256 originBlock
    ) external;
}

/// @title CanaryReactive
/// @notice Lives on Reactive Lasna. Watches canary wallets and spender events on the
///         destination chains and, the first time a protocol trips, requests one
///         `CanaryHub.onTrip` callback per target chain.
contract CanaryReactive is AbstractReactive {
    struct Target {
        uint256 chainId;
        address hub;
        address spender;
    }

    error NotOwner();
    error BadPid();
    error GasTooLow();

    event TargetAdded(uint256 indexed pid, uint256 chainId, address hub, address spender);
    event CanaryAdded(uint256 indexed pid, uint256 chainId, address token, address canary);
    event EventWatched(uint256 indexed pid, uint256 chainId, address emitter, uint256 topic0);
    event Tripped(uint256 indexed pid, uint8 reason, uint256 originChainId, uint256 originTxHash, uint256 originBlock);
    event Rearmed(uint256 indexed pid);

    uint8 public constant CANARY_DRAINED = 1;
    uint8 public constant CODE_CHANGED = 2;
    uint256 public constant TRANSFER_TOPIC = uint256(keccak256("Transfer(address,address,uint256)"));
    uint64 public constant MIN_CALLBACK_GAS = 100_000;

    address public immutable OWNER;
    uint64 public callbackGasLimit = 2_000_000;

    /// @dev `pid` is a protocol id starting at 1; zero means unknown.
    mapping(uint256 pid => Target[]) private _targets;
    mapping(uint256 pid => bool) public tripped;
    /// @dev keccak256(chainId, token, canary) -> pid
    mapping(bytes32 => uint256) private _canaryPid;
    /// @dev keccak256(chainId, emitter, topic0) -> pid
    mapping(bytes32 => uint256) private _watchPid;

    modifier onlyOwner() {
        if (msg.sender != OWNER) revert NotOwner();
        _;
    }

    constructor() payable {
        OWNER = msg.sender;
    }

    /// @notice Add a chain where `spender` is approved and `hub` revokes.
    function addTarget(uint256 pid, uint256 chainId, address hub, address spender) external onlyOwner {
        if (pid == 0) revert BadPid();
        _targets[pid].push(Target(chainId, hub, spender));
        emit TargetAdded(pid, chainId, hub, spender);
    }

    /// @notice Treat any `Transfer` out of `canary` on `token` as a drain of protocol `pid`.
    function addCanary(uint256 pid, uint256 chainId, address token, address canary) external onlyOwner {
        if (pid == 0) revert BadPid();
        _canaryPid[keccak256(abi.encode(chainId, token, canary))] = pid;
        SYSTEM.subscribe(
            chainId, token, TRANSFER_TOPIC, uint256(uint160(canary)), REACTIVE_IGNORE, REACTIVE_IGNORE
        );
        emit CanaryAdded(pid, chainId, token, canary);
    }

    /// @notice Treat `topic0` emitted by `emitter` (the spender) as a code change of protocol `pid`.
    function watchEvent(uint256 pid, uint256 chainId, address emitter, uint256 topic0) external onlyOwner {
        if (pid == 0) revert BadPid();
        _watchPid[keccak256(abi.encode(chainId, emitter, topic0))] = pid;
        SYSTEM.subscribe(chainId, emitter, topic0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        emit EventWatched(pid, chainId, emitter, topic0);
    }

    /// @notice Allow a tripped protocol to trip again.
    function rearm(uint256 pid) external onlyOwner {
        tripped[pid] = false;
        emit Rearmed(pid);
    }

    function setCallbackGasLimit(uint64 gasLimit) external onlyOwner {
        if (gasLimit < MIN_CALLBACK_GAS) revert GasTooLow();
        callbackGasLimit = gasLimit;
    }

    function coverDebt() external onlyOwner {
        _coverDebt();
    }

    function targets(uint256 pid) external view returns (Target[] memory) {
        return _targets[pid];
    }

    /// @dev Never reverts on logs it does not recognise. Trips each protocol once.
    function react(LogRecord calldata log) external onlySystem {
        uint256 topics = _topicCount(log.opCode);
        uint256 pid;
        uint8 reason;
        // A zero-value transfer can be emitted by anyone without an allowance, so it is not a drain.
        if (topics >= 2 && log.topic0 == TRANSFER_TOPIC && _movedValue(log.data)) {
            pid = _canaryPid[keccak256(abi.encode(log.chainId, log.contractAddress, address(uint160(log.topic1))))];
            reason = CANARY_DRAINED;
        }
        if (pid == 0 && topics >= 1) {
            pid = _watchPid[keccak256(abi.encode(log.chainId, log.contractAddress, log.topic0))];
            reason = CODE_CHANGED;
        }
        if (pid == 0 || tripped[pid]) return;

        tripped[pid] = true;
        emit Tripped(pid, reason, log.chainId, log.txHash, log.blockNumber);

        Target[] storage list = _targets[pid];
        uint256 n = list.length;
        for (uint256 i; i < n; ++i) {
            Target memory t = list[i];
            SYSTEM.requestCallbackV_1_0(
                ISystemContract.CallbackConfiguration_V_1_0({
                    chainId: t.chainId,
                    recipient: t.hub,
                    gasLimit: callbackGasLimit,
                    payload: abi.encodeCall(
                        ICanaryHub.onTrip,
                        (address(0), t.spender, reason, log.chainId, log.txHash, log.blockNumber)
                    )
                })
            );
        }
    }

    function _movedValue(bytes calldata data) private pure returns (bool) {
        return data.length >= 32 && uint256(bytes32(data[:32])) > 0;
    }

    /// @dev `opCode` is the topic count; also accepts the raw LOG0..LOG4 opcodes (0xa0..0xa4).
    function _topicCount(uint256 opCode) private pure returns (uint256) {
        return opCode >= 0xa0 ? opCode - 0xa0 : opCode;
    }
}
