#![allow(clippy::too_many_arguments)]

use alloy::sol;

sol! {
    #[derive(Debug, Default)]
    struct PoolKey {
        address currency0;
        address currency1;
        uint24 fee;
        int24 tickSpacing;
        address hooks;
    }

    #[derive(Debug, Default)]
    struct SwapParams {
        bool zeroForOne;
        int256 amountSpecified;
        uint160 sqrtPriceLimitX96;
    }

    #[derive(Debug, Default)]
    struct TestSettings {
        bool takeClaims;
        bool settleUsingBurn;
    }

    #[derive(Debug, Default)]
    struct Mandate {
        int24 minWidth;
        int24 maxWidth;
        int24 maxTickShift;
        uint8 maxRebalancesPerEpoch;
        uint32 minRebalanceInterval;
        uint32 epochLength;
    }

    #[sol(rpc)]
    interface Arena {
        event SeatOpened(address indexed seat, address indexed curator, int24 tickLower, int24 tickUpper);
        event AgentSeatOpened(address indexed seat, uint256 indexed agentId);
        event Crowned(address indexed seat, address indexed curator);
        event Abdicated(address indexed seat);
        event MandateAdopted(uint256 indexed agentId, bytes32 hash, uint64 activeAt);

        function params() external view returns (uint256 seatSize, uint8 maxSeats, uint32 window, uint32 minAge, uint32 minReign, uint16 marginBps, int24 minHalfWidth, uint16 perfBps);
        function seatCount() external view returns (uint256);
        function seats(uint256 i) external view returns (address);
        function leader() external view returns (address);
        function leaderSeat() external view returns (address);
        function reignStart() external view returns (uint64);
        function openedAt(address seat) external view returns (uint64);
        function agentOf(address seat) external view returns (uint256);
        function isAgentSeat(address seat) external view returns (bool);
        function seatOfAgent(uint256 agentId) external view returns (address);
        function mandateOf(uint256 agentId) external view returns (bytes32 hash, uint64 activeAt);
        function tallyOf(uint256 agentId) external view returns (uint128 reigns, uint128 reignBlocks);
        function openSeat(int24 lo, int24 hi, uint256 amount0Max, uint256 amount1Max, uint256 minShares) external returns (address seat);
        function openAgentSeat(uint256 agentId, string label, int24 lo, int24 hi, uint256 amount0Max, uint256 amount1Max, uint256 minShares) external returns (address seat);
        function rebalanceSeat(address seat, int24 lo, int24 hi, SwapParams seatSwap, SwapParams vaultSwap) external;
        function adoptMandate(uint256 agentId) external;
        function closeSeat(address seat) external;
        function claimCrown(address seat, SwapParams vaultSwap) external;
        function abdicate(SwapParams vaultSwap) external;
        function sync(address seat) external;
    }

    #[sol(rpc)]
    interface ArenaFactory {
        event FollowVaultCreated(bytes32 indexed id, uint256 indexed agentId, address vault);
        function createFollowVault(bytes32 id, uint256 agentId) external returns (address vault);
        function followVaultOf(bytes32 id, uint256 agentId) external view returns (address);
        function namerOf(address arena) external view returns (address);
    }

    #[sol(rpc)]
    interface ArenaNamer {
        function resolverOf(uint256 agentId) external view returns (address);
        function nodeOf(uint256 agentId) external view returns (bytes32);
        function nameOf(uint256 agentId) external view returns (bytes);
        function walletOf(uint256 agentId) external view returns (address);
        function crownResolver() external view returns (address);
        function vacantResolver() external view returns (address);
        function labelTaken(bytes32 labelHash) external view returns (bool);
    }

    #[sol(rpc)]
    interface Seat {
        function curator() external view returns (address);
        function tickLower() external view returns (int24);
        function tickUpper() external view returns (int24);
        function totalSupply() external view returns (uint256);
        function liquidity() external view returns (uint128);
        function fundedAt() external view returns (uint64);
        function lastRebalance() external view returns (uint64);
        function totalValue() external view returns (uint256);
    }

    #[sol(rpc)]
    interface Scorer {
        function poke(address seat) external;
        function scoreN(address seat, address other) external view returns (int256 sSeat, int256 sOther, bool ok);
        function window() external view returns (uint32);
        function slot() external view returns (uint32);
    }

    #[sol(rpc)]
    interface CrownVault {
        function curator() external view returns (address);
        function tickLower() external view returns (int24);
        function tickUpper() external view returns (int24);
        function totalValue() external view returns (uint256);
    }

    #[sol(rpc)]
    interface FollowVault {
        function target() external view returns (uint256);
        function seat() external view returns (address);
        function curator() external view returns (address);
        function tickLower() external view returns (int24);
        function tickUpper() external view returns (int24);
        function sync(SwapParams swap) external returns (uint256 cost);
    }

    #[sol(rpc)]
    interface ColosseoHook {
        function feeWindow(uint24 fee) external view returns (uint16);
        function closeState(bytes32 id) external view returns (uint160 lastMeanSqrtPX96, uint96 rateX32);
    }

    #[sol(rpc)]
    interface MockERC20 {
        function mint(address to, uint256 value) external;
        function approve(address spender, uint256 amount) external returns (bool);
        function allowance(address owner, address spender) external view returns (uint256);
        function balanceOf(address who) external view returns (uint256);
        function symbol() external view returns (string);
    }

    #[sol(rpc)]
    interface PoolSwapTest {
        function swap(PoolKey key, SwapParams params, TestSettings testSettings, bytes hookData) external payable returns (int256 delta);
    }

    #[sol(rpc)]
    interface StateView {
        function getSlot0(bytes32 poolId) external view returns (uint160 sqrtPriceX96, int24 tick, uint24 protocolFee, uint24 lpFee);
    }

    #[sol(rpc)]
    interface Identity {
        event Transfer(address indexed from, address indexed to, uint256 indexed tokenId);
        function register(string agentURI) external returns (uint256 agentId);
        function ownerOf(uint256 agentId) external view returns (address);
        function getAgentWallet(uint256 agentId) external view returns (address);
    }

    #[sol(rpc)]
    interface Reputation {
        function getSummary(uint256 agentId, address[] clients, string tag1, string tag2) external view returns (uint64 count, int128 summaryValue, uint8 summaryValueDecimals);
    }

    #[sol(rpc)]
    interface UniversalResolver {
        function resolve(bytes name, bytes data) external view returns (bytes, address);
    }

    #[sol(rpc)]
    interface PermissionedResolver {
        function setText(bytes name, string key, string value) external;
        function setData(bytes name, string key, bytes value) external;
    }

    interface Records {
        function text(bytes32 node, string key) external view returns (string);
        function addr(bytes32 node) external view returns (address);
        function data(bytes32 node, string key) external view returns (bytes);
    }

    #[derive(Debug)]
    interface Errors {
        error AlreadyInitialized();
        error NotCurator();
        error NotLeader();
        error IsLeader();
        error SeatsFull();
        error UnknownSeat();
        error TooYoung();
        error ReignTooYoung();
        error NoWindow();
        error MarginNotMet();
        error NotAgentOwner();
        error AgentSeated();
        error MandateChanged();
        error MandateNotActive();
        error LowGas();
        error NoArena();
        error FollowVaultExists();
        error InSync();
        error UseSync();
        error BadLabel();
        error LabelTaken();
        error LabelMismatch();
        error WidthTooSmall();
        error WidthTooLarge();
        error ShiftTooFar();
        error TooManyRebalances();
        error MandateTooSoon();
        error EACUnauthorizedAccountRoles(uint256 resource, uint256 roleBitmap, address account);
        error AlreadyFunded();
        error Drift();
        error InsufficientShares();
        error NotArena();
        error NotRegistered(int24 tick);
        error NotRegistrar();
        error RangeNotRegistered(int24 tickLower, int24 tickUpper);
        error RebalanceTooSoon(uint256 next);
        error RebalCostTooHigh(uint256 cost, uint256 value);
        error SeatTooNarrow();
        error SeatTooSmall(uint256 value, uint256 size);
        error Slippage();
        error TooNarrow();
        error ZeroLiquidity();
        error ZeroShares();
    }
}
