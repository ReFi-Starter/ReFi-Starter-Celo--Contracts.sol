// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/security/ReentrancyGuard.sol";

/**
 * @title RevenueShare
 * @dev A flexible revenue distribution contract for Celo Network
 * Distributes incoming cUSD, CELO, or any ERC-20 to multiple recipients
 */
contract RevenueShare is Ownable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    // === CONSTANTS ===
    uint32 public constant BASIS_POINTS = 10_000; // 100% = 10,000 bps

    // === TOKEN ===
    IERC20 public immutable revenueToken; // e.g., cUSD, CELO

    // === RECIPIENTS & SHARES ===
    struct Recipient {
        address wallet;
        uint32 bps; // Share in basis points
        uint256 lastClaimed;
    }

    Recipient[] public recipients;
    mapping(address => bool) public isRecipient;

    // === DISTRIBUTION STATE ===
    uint256 public totalShares = 0;
    uint256 public lastDistributionTime;
    uint256 public totalDistributed;

    // === MINIMUM DISTRIBUTION ===
    uint256 public minDistributionAmount = 1e18; // e.g., 1 cUSD

    // === EVENTS ===
    event RecipientAdded(address wallet, uint32 bps);
    event RecipientRemoved(address wallet);
    event SharesUpdated(address wallet, uint32 oldBps, uint32 newBps);
    event Distribution(address indexed distributor, uint256 amount);
    event Claimed(address indexed recipient, uint256 amount);
    event MinDistributionAmountUpdated(uint256 oldAmount, uint256 newAmount);

    // === ERRORS ===
    error InvalidBasisPoints();
    error DuplicateRecipient();
    error NotRecipient();
    error AmountTooLow();

    // === CONSTRUCTOR ===
    constructor(address _revenueToken) {
        revenueToken = IERC20(_revenueToken);
    }

    // === ADD RECIPIENT ===
    function addRecipient(address wallet, uint32 bps) external onlyOwner {
        if (bps == 0) revert InvalidBasisPoints();
        if (isRecipient[wallet]) revert DuplicateRecipient();

        totalShares += bps;
        if (totalShares > BASIS_POINTS) revert InvalidBasisPoints();

        recipients.push(Recipient({
            wallet: wallet,
            bps: bps,
            lastClaimed: 0
        }));
        isRecipient[wallet] = true;

        emit RecipientAdded(wallet, bps);
    }

    // === UPDATE RECIPIENT SHARES ===
    function updateRecipient(address wallet, uint32 newBps) external onlyOwner {
        if (newBps == 0) revert InvalidBasisPoints();
        if (!isRecipient[wallet]) revert NotRecipient();

        for (uint256 i = 0; i < recipients.length; i++) {
            if (recipients[i].wallet == wallet) {
                uint32 oldBps = recipients[i].bps;
                totalShares = totalShares - oldBps + newBps;
                if (totalShares > BASIS_POINTS) revert InvalidBasisPoints();

                recipients[i].bps = newBps;
                emit SharesUpdated(wallet, oldBps, newBps);
                break;
            }
        }
    }

    // === REMOVE RECIPIENT ===
    function removeRecipient(address wallet) external onlyOwner {
        if (!isRecipient[wallet]) revert NotRecipient();

        for (uint256 i = 0; i < recipients.length; i++) {
            if (recipients[i].wallet == wallet) {
                totalShares -= recipients[i].bps;
                isRecipient[wallet] = false;

                // Move last to current position and pop
                recipients[i] = recipients[recipients.length - 1];
                recipients.pop();

                emit RecipientRemoved(wallet);
                break;
            }
        }
    }

    // === DISTRIBUTE REVENUE ===
    function distribute() external nonReentrant {
        uint256 balance = revenueToken.balanceOf(address(this));
        if (balance < minDistributionAmount) revert AmountTooLow();

        uint256 amountPerBp = balance / BASIS_POINTS;

        for (uint256 i = 0; i < recipients.length; i++) {
            uint256 amount = amountPerBp * recipients[i].bps;
            if (amount > 0) {
                revenueToken.safeTransfer(recipients[i].wallet, amount);
            }
        }

        totalDistributed += balance;
        lastDistributionTime = block.timestamp;

        emit Distribution(msg.sender, balance);
    }

    // === CLAIM OWN SHARE (Optional: Pull-over-Push) ===
    function claim() external nonReentrant {
        uint256 share = getClaimableShare(msg.sender);
        require(share > 0, "No share to claim");

        recipients[getRecipientIndex(msg.sender)].lastClaimed = block.timestamp;
        revenueToken.safeTransfer(msg.sender, share);

        emit Claimed(msg.sender, share);
    }

    // === VIEW: Get claimable amount for user ===
    function getClaimableShare(address user) public view returns (uint256) {
        if (!isRecipient[user]) return 0;

        uint256 balance = revenueToken.balanceOf(address(this));
        for (uint256 i = 0; i < recipients.length; i++) {
            if (recipients[i].wallet == user) {
                return (balance * recipients[i].bps) / BASIS_POINTS;
            }
        }
        return 0;
    }

    // === INTERNAL: Get recipient index ===
    function getRecipientIndex(address user) internal view returns (uint256) {
        for (uint256 i = 0; i < recipients.length; i++) {
            if (recipients[i].wallet == user) {
                return i;
            }
        }
        revert NotRecipient();
    }

    // === SET MIN DISTRIBUTION AMOUNT ===
    function setMinDistributionAmount(uint256 amount) external onlyOwner {
        emit MinDistributionAmountUpdated(minDistributionAmount, amount);
        minDistributionAmount = amount;
    }

    // === EMERGENCY WITHDRAW ===
    function emergencyWithdraw(address token, address to) external onlyOwner {
        IERC20(token).safeTransfer(to, IERC20(token).balanceOf(address(this)));
    }
}
