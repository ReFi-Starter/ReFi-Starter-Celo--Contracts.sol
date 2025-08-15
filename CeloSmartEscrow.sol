// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/access/AccessControlDefaultAdminRules.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @title CeloSmartEscrow
///
/// @notice A secure escrow contract for vesting ERC-20 tokens on the Celo Network.
///         Supports cliff, periodic vesting, termination, and role-based updates.
contract CeloSmartEscrow is AccessControlDefaultAdminRules {
    //////////////////////////////////////////////////////////////////////////////////////
    ///                                   Constants                                    ///
    //////////////////////////////////////////////////////////////////////////////////////

    /// @notice ERC-20 token being vested (e.g., cUSD, CELO, or custom token)
    IERC20 public immutable token;

    /// @notice Role which can update benefactor address
    bytes32 public constant BENEFACTOR_OWNER_ROLE = keccak256("smartescrow.roles.benefactorowner");

    /// @notice Role which can update beneficiary address
    bytes32 public constant BENEFICIARY_OWNER_ROLE = keccak256("smartescrow.roles.beneficiaryowner");

    /// @notice Role which can terminate the contract
    bytes32 public constant TERMINATOR_ROLE = keccak256("smartescrow.roles.terminator");

    //////////////////////////////////////////////////////////////////////////////////////
    ///                                   Immutables                                   ///
    //////////////////////////////////////////////////////////////////////////////////////

    /// @notice Timestamp of the start of vesting period
    uint256 public immutable start;

    /// @notice Timestamp of the cliff (when vesting begins)
    uint256 public immutable cliffStart;

    /// @notice Timestamp of the end of the vesting period
    uint256 public immutable end;

    /// @notice Period between each vesting event (in seconds)
    uint256 public immutable vestingPeriod;

    /// @notice Number of tokens that vest at start time (immediate release)
    uint256 public immutable initialTokens;

    /// @notice Number of tokens that vest per vesting event
    uint256 public immutable vestingEventTokens;

    //////////////////////////////////////////////////////////////////////////////////////
    ///                                    Storage                                     ///
    //////////////////////////////////////////////////////////////////////////////////////

    /// @notice Address that receives unvested tokens if contract is terminated
    address public benefactor;

    /// @notice Address that receives vested tokens
    address public beneficiary;

    /// @notice Total amount of tokens released to the beneficiary
    uint256 public released;

    /// @notice Whether the contract has been terminated
    bool public contractTerminated;

    //////////////////////////////////////////////////////////////////////////////////////
    ///                                     Events                                     ///
    //////////////////////////////////////////////////////////////////////////////////////

    event TokensWithdrawn(address indexed benefactor, uint256 amount);
    event TokensReleased(address indexed beneficiary, uint256 amount);
    event BenefactorUpdated(address indexed oldBenefactor, address indexed newBenefactor);
    event BeneficiaryUpdated(address indexed oldBeneficiary, address indexed newBeneficiary);
    event ContractTerminated();
    event ContractResumed();

    //////////////////////////////////////////////////////////////////////////////////////
    ///                                     Errors                                     ///
    //////////////////////////////////////////////////////////////////////////////////////

    error AddressIsZeroAddress();
    error StartTimeAfterEndTime(uint256 startTimestamp, uint256 endTimestamp);
    error CliffStartTimeInvalid(uint256 cliffStartTimestamp, uint256 startTime);
    error CliffStartTimeAfterEndTime(uint256 cliffStartTimestamp, uint256 endTimestamp);
    error VestingPeriodIsZeroSeconds();
    error VestingEventTokensIsZero();
    error VestingPeriodExceedsContractDuration(uint256 vestingPeriodSeconds);
    error UnevenVestingPeriod(uint256 vestingPeriodSeconds, uint256 startTimestamp, uint256 endTimestamp);
    error ContractIsTerminated();
    error ContractIsNotTerminated();

    //////////////////////////////////////////////////////////////////////////////////////
    ///                                  Constructor                                   ///
    //////////////////////////////////////////////////////////////////////////////////////

    constructor(
        address _token,               // Token to vest (e.g., cUSD)
        address _benefactor,          // Who gets unvested tokens if terminated
        address _beneficiary,         // Who receives vested tokens
        address _benefactorOwner,     // Can update benefactor
        address _beneficiaryOwner,    // Can update beneficiary
        address _escrowOwner,         // Admin (can assign roles)
        uint256 _start,               // Vesting start time
        uint256 _cliffStart,          // When vesting begins
        uint256 _end,                 // Vesting end time
        uint256 _vestingPeriod,       // E.g., 30 days
        uint256 _initialTokens,       // Immediate release
        uint256 _vestingEventTokens  // Per period
    ) AccessControlDefaultAdminRules(5 days, _escrowOwner) {
        if (
            _token == address(0) ||
            _benefactor == address(0) ||
            _beneficiary == address(0) ||
            _benefactorOwner == address(0) ||
            _beneficiaryOwner == address(0)
        ) {
            revert AddressIsZeroAddress();
        }
        if (_start >= _end) revert StartTimeAfterEndTime({startTimestamp: _start, endTimestamp: _end});
        if (_cliffStart < _start) revert CliffStartTimeInvalid({cliffStartTimestamp: _cliffStart, startTime: _start});
        if (_cliffStart >= _end) revert CliffStartTimeAfterEndTime({cliffStartTimestamp: _cliffStart, endTimestamp: _end});
        if (_vestingPeriod == 0) revert VestingPeriodIsZeroSeconds();
        if (_vestingEventTokens == 0) revert VestingEventTokensIsZero();
        if ((_end - _start) < _vestingPeriod) revert VestingPeriodExceedsContractDuration({vestingPeriodSeconds: _vestingPeriod});
        if ((_end - _start) % _vestingPeriod != 0) revert UnevenVestingPeriod({
            vestingPeriodSeconds: _vestingPeriod,
            startTimestamp: _start,
            endTimestamp: _end
        });

        token = IERC20(_token);
        benefactor = _benefactor;
        beneficiary = _beneficiary;
        start = _start;
        cliffStart = _cliffStart;
        end = _end;
        vestingPeriod = _vestingPeriod;
        initialTokens = _initialTokens;
        vestingEventTokens = _vestingEventTokens;

        _grantRole(BENEFACTOR_OWNER_ROLE, _benefactorOwner);
        _grantRole(TERMINATOR_ROLE, _benefactorOwner);
        _grantRole(BENEFICIARY_OWNER_ROLE, _beneficiaryOwner);
        _grantRole(TERMINATOR_ROLE, _beneficiaryOwner);
    }

    //////////////////////////////////////////////////////////////////////////////////////
    ///                               External Functions                               ///
    //////////////////////////////////////////////////////////////////////////////////////

    function terminate() external onlyRole(TERMINATOR_ROLE) {
        release();
        contractTerminated = true;
        emit ContractTerminated();
    }

    function resume() external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (!contractTerminated) revert ContractIsNotTerminated();
        contractTerminated = false;
        emit ContractResumed();
    }

    function updateBenefactor(address newBenefactor) external onlyRole(BENEFACTOR_OWNER_ROLE) {
        if (newBenefactor == address(0)) revert AddressIsZeroAddress();
        address oldBenefactor = benefactor;
        if (oldBenefactor != newBenefactor) {
            benefactor = newBenefactor;
            emit BenefactorUpdated(oldBenefactor, newBenefactor);
        }
    }

    function updateBeneficiary(address newBeneficiary) external onlyRole(BENEFICIARY_OWNER_ROLE) {
        if (newBeneficiary == address(0)) revert AddressIsZeroAddress();
        address oldBeneficiary = beneficiary;
        if (oldBeneficiary != newBeneficiary) {
            beneficiary = newBeneficiary;
            emit BeneficiaryUpdated(oldBeneficiary, newBeneficiary);
        }
    }

    function withdrawUnvestedTokens() external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (!contractTerminated) revert ContractIsNotTerminated();
        uint256 amount = token.balanceOf(address(this));
        if (amount > 0) {
            token.transfer(benefactor, amount);
            emit TokensWithdrawn(benefactor, amount);
        }
    }

    //////////////////////////////////////////////////////////////////////////////////////
    ///                                Public Functions                                ///
    //////////////////////////////////////////////////////////////////////////////////////

    function release() public {
        if (contractTerminated) revert ContractIsTerminated();
        uint256 amount = releasable();
        if (amount > 0) {
            released += amount;
            token.transfer(beneficiary, amount);
            emit TokensReleased(beneficiary, amount);
        }
    }

    function releasable() public view returns (uint256) {
        return vestedAmount(block.timestamp) - released;
    }

    function vestedAmount(uint256 timestamp) public view returns (uint256) {
        return _vestingSchedule(timestamp);
    }

    //////////////////////////////////////////////////////////////////////////////////////
    ///                               Internal Functions                               ///
    //////////////////////////////////////////////////////////////////////////////////////

    function _vestingSchedule(uint256 timestamp) internal view returns (uint256) {
        if (timestamp < cliffStart) {
            return 0;
        } else if (timestamp >= end) {
            return initialTokens + ((end - start) / vestingPeriod) * vestingEventTokens;
        } else {
            return initialTokens + ((timestamp - start) / vestingPeriod) * vestingEventTokens;
        }
    }
}
