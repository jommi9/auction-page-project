// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import {PausableUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/PausableUpgradeable.sol";
import {IDailyAuction} from "./interfaces/IDailyAuction.sol";

/// @title DailyAuction
/// @notice A daily auction contract where the highest bidder wins each calendar day
/// @dev Upgradeable via UUPS proxy pattern
contract DailyAuction is
    Initializable,
    UUPSUpgradeable,
    PausableUpgradeable,
    IDailyAuction
{
    // ============ Constants ============

    uint256 public constant SECONDS_PER_DAY = 86400;
    uint256 public constant MIN_BID_INCREMENT = 0.001 ether;
    uint256 public constant MIN_FIRST_BID = 0.001 ether;
    uint256 public constant LOSER_FEE = 0.0001 ether;
    uint256 public constant MAX_BIDDERS_PER_DAY = 10000;
    uint256 public constant DEFAULT_BATCH_SIZE = 50;

    // Reentrancy guard constants
    uint256 private constant NOT_ENTERED = 1;
    uint256 private constant ENTERED = 2;

    // ============ Structs ============

    /// @notice Per-day auction state (packed for gas efficiency)
    struct DayAuction {
        address highestBidder;      // 20 bytes
        uint96 highestBid;          // 12 bytes (fits up to ~79 billion ETH)
        uint32 bidderCount;         // 4 bytes
        uint32 settledBidderCount;  // 4 bytes (tracks refund progress)
        bool settled;               // 1 byte
        bool winnerPaid;            // 1 byte
    }

    /// @notice Per-bidder state within a day
    struct BidderState {
        uint96 amount;              // Current bid amount (only latest stored)
        bool refunded;              // Has this bidder been refunded?
    }

    // ============ Storage ============

    /// @notice Reentrancy guard status
    uint256 private _reentrancyStatus;

    /// @notice Recipient of winning bids
    address public recipient;

    /// @notice Admin for configuration changes
    address public admin;

    /// @notice Pending admin for two-step transfer
    address public pendingAdmin;

    /// @notice Day index => auction state
    mapping(uint256 => DayAuction) internal _dayAuctions;

    /// @notice Day index => bidder address => bidder state
    mapping(uint256 => mapping(address => BidderState)) internal _bidderStates;

    /// @notice Day index => array of bidder addresses (for iteration during settlement)
    mapping(uint256 => address[]) internal _dayBidders;

    /// @notice Total unclaimed refunds per address (pull-based)
    mapping(address => uint256) public pendingRefunds;

    /// @notice Storage gap for future upgrades
    uint256[43] private __gap;

    // ============ Errors ============

    error ReentrancyGuardReentrantCall();

    // ============ Modifiers ============

    modifier onlyAdmin() {
        if (msg.sender != admin) revert NotAdmin();
        _;
    }

    modifier nonReentrant() {
        if (_reentrancyStatus == ENTERED) revert ReentrancyGuardReentrantCall();
        _reentrancyStatus = ENTERED;
        _;
        _reentrancyStatus = NOT_ENTERED;
    }

    // ============ Constructor ============

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    // ============ Initializer ============

    /// @notice Initialize the contract
    /// @param _recipient Address to receive winning bids
    /// @param _admin Address with admin privileges
    function initialize(address _recipient, address _admin) external initializer {
        if (_recipient == address(0)) revert ZeroAddress();
        if (_admin == address(0)) revert ZeroAddress();

        __Pausable_init();

        _reentrancyStatus = NOT_ENTERED;
        recipient = _recipient;
        admin = _admin;
    }

    // ============ View Functions ============

    /// @inheritdoc IDailyAuction
    function getCurrentDay() public view returns (uint256) {
        return block.timestamp / SECONDS_PER_DAY;
    }

    /// @inheritdoc IDailyAuction
    function getAuctionStatus(uint256 day) public view returns (AuctionStatus) {
        uint256 currentDay = getCurrentDay();
        if (day >= currentDay) return AuctionStatus.Active;
        if (_dayAuctions[day].settled) return AuctionStatus.Settled;
        return AuctionStatus.Pending;
    }

    /// @inheritdoc IDailyAuction
    function canSettle(uint256 day) public view returns (bool) {
        return getAuctionStatus(day) == AuctionStatus.Pending;
    }

    /// @inheritdoc IDailyAuction
    function getBid(uint256 day, address bidder) external view returns (uint256) {
        return _bidderStates[day][bidder].amount;
    }

    /// @inheritdoc IDailyAuction
    function getBidderCount(uint256 day) external view returns (uint256) {
        return _dayAuctions[day].bidderCount;
    }

    /// @inheritdoc IDailyAuction
    function getPendingRefund(address bidder) external view returns (uint256) {
        return pendingRefunds[bidder];
    }

    /// @inheritdoc IDailyAuction
    function getDayAuction(uint256 day) external view returns (
        address highestBidder,
        uint96 highestBid,
        uint32 bidderCount,
        uint32 settledBidderCount,
        bool settled,
        bool winnerPaid
    ) {
        DayAuction storage auction = _dayAuctions[day];
        return (
            auction.highestBidder,
            auction.highestBid,
            auction.bidderCount,
            auction.settledBidderCount,
            auction.settled,
            auction.winnerPaid
        );
    }

    /// @notice Get all bidders for a day
    function getBidders(uint256 day) external view returns (address[] memory) {
        return _dayBidders[day];
    }

    // ============ Bidding Functions ============

    /// @inheritdoc IDailyAuction
    function bid(uint256 day) external payable nonReentrant whenNotPaused {
        if (msg.value == 0) revert ZeroBid();
        if (day < getCurrentDay()) revert PastDay();

        DayAuction storage auction = _dayAuctions[day];
        BidderState storage bidder = _bidderStates[day][msg.sender];

        uint256 newTotalBid = uint256(bidder.amount) + msg.value;

        // First bid for this day must meet minimum
        if (auction.highestBid == 0) {
            if (newTotalBid < MIN_FIRST_BID) revert BidTooLow();
        } else {
            // Subsequent bids must exceed highest by increment
            if (newTotalBid < uint256(auction.highestBid) + MIN_BID_INCREMENT) {
                revert BidTooLow();
            }
        }

        // Track new bidder
        if (bidder.amount == 0) {
            if (auction.bidderCount >= MAX_BIDDERS_PER_DAY) revert MaxBiddersReached();
            _dayBidders[day].push(msg.sender);
            unchecked {
                auction.bidderCount++;
            }
        }

        // Update bidder state (only delta was transferred)
        bidder.amount = uint96(newTotalBid);

        // Update highest bid if this is now the leader
        if (newTotalBid > auction.highestBid) {
            auction.highestBidder = msg.sender;
            auction.highestBid = uint96(newTotalBid);
        }

        emit BidPlaced(day, msg.sender, msg.value, newTotalBid);
    }

    /// @inheritdoc IDailyAuction
    function bidToday() external payable {
        this.bid{value: msg.value}(getCurrentDay());
    }

    // ============ Settlement Functions ============

    /// @inheritdoc IDailyAuction
    function settle(uint256 day, uint256 maxLosersToProcess)
        external
        nonReentrant
        whenNotPaused
        returns (uint256 settlerReward)
    {
        if (!canSettle(day)) revert CannotSettle();
        if (maxLosersToProcess == 0) revert InvalidBatchSize();

        DayAuction storage auction = _dayAuctions[day];

        // Handle no-bid case
        if (auction.bidderCount == 0) {
            auction.settled = true;
            auction.winnerPaid = true;
            emit AuctionSettled(day, address(0), 0);
            return 0;
        }

        // Pay winner's bid to recipient (once)
        if (!auction.winnerPaid) {
            auction.winnerPaid = true;
            uint256 winningBid = auction.highestBid;

            // Transfer winning bid to recipient
            (bool success,) = recipient.call{value: winningBid}("");
            if (!success) revert TransferFailed();

            emit WinnerPaid(day, auction.highestBidder, winningBid);
            emit AuctionSettled(day, auction.highestBidder, winningBid);
        }

        // Process loser refunds (partial settlement support)
        address[] storage bidders = _dayBidders[day];
        uint256 startIndex = auction.settledBidderCount;
        uint256 endIndex = startIndex + maxLosersToProcess;
        if (endIndex > bidders.length) {
            endIndex = bidders.length;
        }

        uint256 totalFees = 0;
        address winner = auction.highestBidder;

        for (uint256 i = startIndex; i < endIndex;) {
            address bidderAddr = bidders[i];

            // Skip the winner
            if (bidderAddr == winner) {
                unchecked {
                    auction.settledBidderCount++;
                    i++;
                }
                continue;
            }

            BidderState storage bidderState = _bidderStates[day][bidderAddr];

            // Skip already refunded (shouldn't happen but safety)
            if (bidderState.refunded) {
                unchecked {
                    auction.settledBidderCount++;
                    i++;
                }
                continue;
            }

            uint256 bidAmount = bidderState.amount;
            uint256 fee = LOSER_FEE;

            // Handle edge case where bid is less than fee
            if (bidAmount <= fee) {
                fee = bidAmount;
            }

            uint256 refundAmount = bidAmount - fee;

            // Mark as refunded
            bidderState.refunded = true;
            unchecked {
                auction.settledBidderCount++;
            }

            // Add to pending refunds (pull-based)
            if (refundAmount > 0) {
                pendingRefunds[bidderAddr] += refundAmount;
            }

            totalFees += fee;

            emit LoserRefunded(day, bidderAddr, refundAmount, fee);

            unchecked {
                i++;
            }
        }

        // Check if settlement is complete
        if (auction.settledBidderCount >= bidders.length) {
            auction.settled = true;
        }

        // Pay settler their reward
        if (totalFees > 0) {
            (bool success,) = msg.sender.call{value: totalFees}("");
            if (!success) revert TransferFailed();
            emit SettlerRewarded(msg.sender, totalFees);
        }

        return totalFees;
    }

    /// @inheritdoc IDailyAuction
    function settleMultiple(uint256[] calldata dayIndices, uint256 maxLosersPerDay)
        external
        nonReentrant
        whenNotPaused
        returns (uint256 totalReward)
    {
        for (uint256 i = 0; i < dayIndices.length;) {
            if (canSettle(dayIndices[i])) {
                totalReward += this.settle(dayIndices[i], maxLosersPerDay);
            }
            unchecked {
                i++;
            }
        }
        return totalReward;
    }

    // ============ Refund Functions ============

    /// @inheritdoc IDailyAuction
    function claimRefund() external nonReentrant {
        uint256 amount = pendingRefunds[msg.sender];
        if (amount == 0) revert NoRefund();

        pendingRefunds[msg.sender] = 0;

        (bool success,) = msg.sender.call{value: amount}("");
        if (!success) revert TransferFailed();

        emit RefundClaimed(msg.sender, amount);
    }

    // ============ Admin Functions ============

    /// @inheritdoc IDailyAuction
    function setRecipient(address newRecipient) external onlyAdmin {
        if (newRecipient == address(0)) revert ZeroAddress();
        address oldRecipient = recipient;
        recipient = newRecipient;
        emit RecipientUpdated(oldRecipient, newRecipient);
    }

    /// @inheritdoc IDailyAuction
    function setPendingAdmin(address newAdmin) external onlyAdmin {
        if (newAdmin == address(0)) revert ZeroAddress();
        pendingAdmin = newAdmin;
    }

    /// @inheritdoc IDailyAuction
    function acceptAdmin() external {
        if (msg.sender != pendingAdmin) revert NotAdmin();
        address oldAdmin = admin;
        admin = msg.sender;
        pendingAdmin = address(0);
        emit AdminUpdated(oldAdmin, msg.sender);
    }

    /// @inheritdoc IDailyAuction
    function pause() external onlyAdmin {
        _pause();
    }

    /// @inheritdoc IDailyAuction
    function unpause() external onlyAdmin {
        _unpause();
    }

    // ============ UUPS ============

    /// @notice Authorize upgrade (admin only)
    function _authorizeUpgrade(address newImplementation) internal override onlyAdmin {}

    // ============ Receive ============

    /// @notice Allow contract to receive ETH
    receive() external payable {}
}
