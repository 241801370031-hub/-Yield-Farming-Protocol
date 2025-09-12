// SPDX-License-Identifier: MIT
pragma solidity ^0.8.19;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/security/ReentrancyGuard.sol";
import "@openzeppelin/contracts/access/Ownable.sol";

/**
 * @title YieldFarmingProtocol
 * @dev A decentralized yield farming protocol where users can stake tokens to earn rewards
 */
contract YieldFarmingProtocol is ReentrancyGuard, Ownable {
    using SafeERC20 for IERC20;

    uint256 private constant ACC_REWARD_PRECISION = 1e12;

    // Struct to store user staking information
    struct UserInfo {
        uint256 amount;        // Amount of tokens staked
        uint256 rewardDebt;    // Reward debt for calculating pending rewards
        uint256 lastStakeTime; // Timestamp of last stake
    }

    // Struct to store pool information
    struct PoolInfo {
        IERC20 stakingToken;      // Token to be staked
        IERC20 rewardToken;       // Token given as reward
        uint256 rewardPerSecond;  // Reward tokens per second
        uint256 lastRewardTime;   // Last time rewards were calculated
        uint256 accRewardPerShare;// Accumulated reward per share (scaled by ACC_REWARD_PRECISION)
        uint256 totalStaked;      // Total amount of tokens staked
        bool isActive;            // Pool status
    }

    PoolInfo[] public poolInfo;
    mapping(uint256 => mapping(address => UserInfo)) public userInfo;

    // Events
    event Deposit(address indexed user, uint256 indexed pid, uint256 amount);
    event Withdraw(address indexed user, uint256 indexed pid, uint256 amount);
    event Harvest(address indexed user, uint256 indexed pid, uint256 amount);
    event PoolAdded(uint256 indexed pid, address stakingToken, address rewardToken);
    event RewardRateUpdated(uint256 indexed pid, uint256 rewardPerSecond);
    event PoolStatusUpdated(uint256 indexed pid, bool isActive);

    /// @dev Constructor: sets contract deployer as the initial owner
    constructor() Ownable(msg.sender) {}

    /**
     * @dev Stake tokens to earn rewards
     */
    function stakeTokens(uint256 _pid, uint256 _amount) external nonReentrant {
        require(_pid < poolInfo.length, "Pool does not exist");
        require(_amount > 0, "Amount must be greater than 0");

        PoolInfo storage pool = poolInfo[_pid];
        require(pool.isActive, "Pool is not active");

        UserInfo storage user = userInfo[_pid][msg.sender];

        updatePool(_pid);

        uint256 pending = _pendingFor(user.amount, pool.accRewardPerShare, user.rewardDebt);
        if (pending > 0) {
            pool.rewardToken.safeTransfer(msg.sender, pending);
            emit Harvest(msg.sender, _pid, pending);
        }

        pool.stakingToken.safeTransferFrom(msg.sender, address(this), _amount);

        user.amount += _amount;
        user.lastStakeTime = block.timestamp;
        user.rewardDebt = (user.amount * pool.accRewardPerShare) / ACC_REWARD_PRECISION;

        pool.totalStaked += _amount;

        emit Deposit(msg.sender, _pid, _amount);
    }

    /**
     * @dev Unstake tokens and claim rewards
     */
    function unstakeTokens(uint256 _pid, uint256 _amount) external nonReentrant {
        require(_pid < poolInfo.length, "Pool does not exist");
        require(_amount > 0, "Amount must be greater than 0");

        PoolInfo storage pool = poolInfo[_pid];
        UserInfo storage user = userInfo[_pid][msg.sender];

        require(user.amount >= _amount, "Insufficient staked amount");

        updatePool(_pid);

        uint256 pending = _pendingFor(user.amount, pool.accRewardPerShare, user.rewardDebt);
        if (pending > 0) {
            pool.rewardToken.safeTransfer(msg.sender, pending);
            emit Harvest(msg.sender, _pid, pending);
        }

        user.amount -= _amount;
        user.rewardDebt = (user.amount * pool.accRewardPerShare) / ACC_REWARD_PRECISION;

        pool.totalStaked -= _amount;

        pool.stakingToken.safeTransfer(msg.sender, _amount);

        emit Withdraw(msg.sender, _pid, _amount);
    }

    /**
     * @dev Harvest rewards without unstaking
     */
    function harvestRewards(uint256 _pid) external nonReentrant {
        require(_pid < poolInfo.length, "Pool does not exist");

        PoolInfo storage pool = poolInfo[_pid];
        UserInfo storage user = userInfo[_pid][msg.sender];

        require(user.amount > 0, "No tokens staked");

        updatePool(_pid);

        uint256 pending = _pendingFor(user.amount, pool.accRewardPerShare, user.rewardDebt);
        require(pending > 0, "No rewards available");

        user.rewardDebt = (user.amount * pool.accRewardPerShare) / ACC_REWARD_PRECISION;

        pool.rewardToken.safeTransfer(msg.sender, pending);

        emit Harvest(msg.sender, _pid, pending);
    }

    /**
     * @dev Update reward variables for a pool
     */
    function updatePool(uint256 _pid) public {
        require(_pid < poolInfo.length, "Pool does not exist");
        PoolInfo storage pool = poolInfo[_pid];

        if (block.timestamp <= pool.lastRewardTime) {
            return;
        }

        if (pool.totalStaked == 0) {
            pool.lastRewardTime = block.timestamp;
            return;
        }

        uint256 timeElapsed = block.timestamp - pool.lastRewardTime;
        uint256 reward = timeElapsed * pool.rewardPerSecond;
        pool.accRewardPerShare += (reward * ACC_REWARD_PRECISION) / pool.totalStaked;
        pool.lastRewardTime = block.timestamp;
    }

    /**
     * @dev Add a new staking pool (Owner only)
     */
    function addPool(
        IERC20 _stakingToken,
        IERC20 _rewardToken,
        uint256 _rewardPerSecond
    ) external onlyOwner {
        poolInfo.push(PoolInfo({
            stakingToken: _stakingToken,
            rewardToken: _rewardToken,
            rewardPerSecond: _rewardPerSecond,
            lastRewardTime: block.timestamp,
            accRewardPerShare: 0,
            totalStaked: 0,
            isActive: true
        }));

        uint256 pid = poolInfo.length - 1;
        emit PoolAdded(pid, address(_stakingToken), address(_rewardToken));
    }

    /**
     * @dev Get pending rewards for a user
     */
    function pendingRewards(uint256 _pid, address _user) external view returns (uint256) {
        require(_pid < poolInfo.length, "Pool does not exist");
        PoolInfo storage pool = poolInfo[_pid];
        UserInfo storage user = userInfo[_pid][_user];

        uint256 accRewardPerShare = pool.accRewardPerShare;

        if (block.timestamp > pool.lastRewardTime && pool.totalStaked != 0) {
            uint256 timeElapsed = block.timestamp - pool.lastRewardTime;
            uint256 reward = timeElapsed * pool.rewardPerSecond;
            accRewardPerShare += (reward * ACC_REWARD_PRECISION) / pool.totalStaked;
        }

        return _pendingFor(user.amount, accRewardPerShare, user.rewardDebt);
    }

    /**
     * @dev Update reward rate for a pool (Owner only)
     */
    function updateRewardRate(uint256 _pid, uint256 _rewardPerSecond) external onlyOwner {
        require(_pid < poolInfo.length, "Pool does not exist");
        updatePool(_pid);
        poolInfo[_pid].rewardPerSecond = _rewardPerSecond;
        emit RewardRateUpdated(_pid, _rewardPerSecond);
    }

    /**
     * @dev Toggle pool status (Owner only)
     */
    function setPoolStatus(uint256 _pid, bool _isActive) external onlyOwner {
        require(_pid < poolInfo.length, "Pool does not exist");
        poolInfo[_pid].isActive = _isActive;
        emit PoolStatusUpdated(_pid, _isActive);
    }

    /**
     * @dev Helper: safe pending calculation preventing underflow
     */
    function _pendingFor(uint256 _amount, uint256 _accRewardPerShare, uint256 _rewardDebt) internal pure returns (uint256) {
        uint256 accumulated = (_amount * _accRewardPerShare) / ACC_REWARD_PRECISION;
        if (accumulated <= _rewardDebt) {
            return 0;
        }
        return accumulated - _rewardDebt;
    }

    /**
     * @dev Get pool count
     */
    function poolLength() external view returns (uint256) {
        return poolInfo.length;
    }
}
