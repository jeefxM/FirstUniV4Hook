// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {BaseHook}       from "v4-periphery/src/utils/BaseHook.sol";
import {Hooks}          from "v4-core/libraries/Hooks.sol";
import {IPoolManager}   from "v4-core/interfaces/IPoolManager.sol";
import {PoolKey}        from "v4-core/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/types/PoolId.sol";
import {BalanceDelta}   from "v4-core/types/BalanceDelta.sol";
import {SwapParams, ModifyLiquidityParams} from "v4-core/types/PoolOperation.sol";
import {BeforeSwapDelta} from "v4-core/types/BeforeSwapDelta.sol";

/// @title Counter Hook with Referral Fees
/// @notice Tracks referral codes, accrues hook fees per pool, and allows referrers to claim in ETH
contract Counter is BaseHook {
    using PoolIdLibrary for PoolKey;

    /// @notice referral fee in basis points (e.g. 100 = 1%)
    uint24 public immutable REF_FEE;

    struct Fees { uint128 fee0; uint128 fee1; }

    /// @dev refCode => poolId => accrued fees
    mapping(bytes32 => mapping(PoolId => Fees)) public refFees;
    /// @dev refCode => referrer address
    mapping(bytes32 => address)        public refs;
    /// @dev temporary storage of hook-fees before interaction
    mapping(PoolId => uint256)         private startFee0;
    mapping(PoolId => uint256)         private startFee1;

    constructor(IPoolManager _poolManager, uint24 _refFee)
        BaseHook(_poolManager)
    {
        REF_FEE = _refFee;
    }

    /// @inheritdoc BaseHook
    function getHookPermissions()
        public
        pure
        override
        returns (Hooks.Permissions memory)
    {
        return Hooks.Permissions({
            beforeInitialize: false,
            afterInitialize: false,
            beforeAddLiquidity: true,
            afterAddLiquidity: true,
            beforeRemoveLiquidity: true,
            afterRemoveLiquidity: true,
            beforeSwap: true,
            afterSwap: true,
            beforeDonate: false,
            afterDonate: false,
            beforeSwapReturnDelta: false,
            afterSwapReturnDelta: false,
            afterAddLiquidityReturnDelta: false,
            afterRemoveLiquidityReturnDelta: false
        });
    }

    /// @notice Returns the referral fee in basis points
    function getFee(
        address,
        PoolKey calldata,
        SwapParams calldata,
        bytes calldata
    ) external view returns (uint24) {
        return REF_FEE;
    }

    // --- Swap Hooks --------------------------------------------

    function _beforeSwap(
        address,
        PoolKey calldata key,
        SwapParams calldata /* params */,
        bytes calldata
    ) internal override returns (bytes4, BeforeSwapDelta, uint24) {
        PoolId id = key.toId();
        // Store initial fee state - simplified for now
        startFee0[id] = 0;
        startFee1[id] = 0;
        return (BaseHook.beforeSwap.selector, BeforeSwapDelta.wrap(0), REF_FEE);
    }

    function _afterSwap(
        address,
        PoolKey calldata key,
        SwapParams calldata params,
        BalanceDelta,
        bytes calldata data
    ) internal override returns (bytes4, int128) {
        bytes32 refCode = abi.decode(data, (bytes32));
        if (refCode == bytes32(0) || refs[refCode] == address(0)) {
            return (BaseHook.afterSwap.selector, 0);
        }
        PoolId id = key.toId();
        Fees storage f = refFees[refCode][id];

        // Simplified fee tracking - in a real implementation you'd track actual fees
        if (params.zeroForOne) {
            f.fee0 += uint128(1); // Placeholder
        } else {
            f.fee1 += uint128(1); // Placeholder
        }
        return (BaseHook.afterSwap.selector, 0);
    }

    // --- Liquidity Hooks ---------------------------------------

    function _beforeAddLiquidity(
        address,
        PoolKey calldata key,
        ModifyLiquidityParams calldata,
        bytes calldata
    ) internal override returns (bytes4) {
        PoolId id = key.toId();
        startFee0[id] = 0;
        startFee1[id] = 0;
        return BaseHook.beforeAddLiquidity.selector;
    }

    function _afterAddLiquidity(
        address,
        PoolKey calldata key,
        ModifyLiquidityParams calldata,
        BalanceDelta,
        BalanceDelta,
        bytes calldata data
    ) internal override returns (bytes4, BalanceDelta) {
        _handleLiquidityFees(key, data);
        return (BaseHook.afterAddLiquidity.selector, BalanceDelta.wrap(0));
    }

    function _beforeRemoveLiquidity(
        address,
        PoolKey calldata key,
        ModifyLiquidityParams calldata,
        bytes calldata
    ) internal override returns (bytes4) {
        PoolId id = key.toId();
        startFee0[id] = 0;
        startFee1[id] = 0;
        return BaseHook.beforeRemoveLiquidity.selector;
    }

    function _afterRemoveLiquidity(
        address,
        PoolKey calldata key,
        ModifyLiquidityParams calldata,
        BalanceDelta,
        BalanceDelta,
        bytes calldata data
    ) internal override returns (bytes4, BalanceDelta) {
        _handleLiquidityFees(key, data);
        return (BaseHook.afterRemoveLiquidity.selector, BalanceDelta.wrap(0));
    }

    function _handleLiquidityFees(PoolKey calldata key, bytes calldata data) internal {
        bytes32 refCode = abi.decode(data, (bytes32));
        if (refCode == bytes32(0) || refs[refCode] == address(0)) return;

        PoolId id = key.toId();
        Fees storage f = refFees[refCode][id];

        // Simplified fee tracking
        f.fee0 += uint128(1);
        f.fee1 += uint128(1);
    }

    // --- Referral Management & Claims --------------------------

    /// @notice create a new referral code or default to your address
    function generateRefLink(bytes32 refCode) external returns (bytes32) {
        bytes32 code = refCode == bytes32(0)
            ? bytes32(uint256(uint160(msg.sender)))
            : refCode;
        require(refs[code] == address(0), "refcode already set");
        refs[code] = msg.sender;
        return code;
    }

    /// @notice update your referral payout address
    function updateRefLink(bytes32 refCode, address newAddr) external {
        require(msg.sender == refs[refCode], "Not referrer");
        refs[refCode] = newAddr;
    }

    /// @notice claim all accrued fees for a pool (ETH payouts)
    function claimRefFees(
        bytes32     refCode,
        PoolId      id,
        address[] calldata /* currencies */
    ) external {
        require(msg.sender == refs[refCode], "Not referrer");
        Fees storage f = refFees[refCode][id];

        if (f.fee0 > 0) {
            // Simplified - in real implementation you'd call poolManager.collectHookFees
            f.fee0 = 0;
        }
        if (f.fee1 > 0) {
            // Simplified - in real implementation you'd call poolManager.collectHookFees
            f.fee1 = 0;
        }
    }
} 