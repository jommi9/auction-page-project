// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title IDailyAuction
/// @notice Interface for the Daily Auction contract
interface IDailyAuction {
    // ============ Enums ============

    enum AuctionStatus {
        Active,     // Day is current or future, bids accepted
        Pending,    // Day has passed, awaiting settlement
        Settled     // Settlement complete
    }

    // ============ Events ============

    /// @notice Emitted when a bid is placed or increased
    event BidPlaced(
        uint256 indexed day,
        address indexed bidder,
        uint256 amount,
        uint256 totalBid
    );

    /// @notice Emitted when an auction day is settled
    event AuctionSettled(
        uint256 indexed day,
        address indexed winner,
        uint256 winningBid
    );

    /// @notice Emitted when the winner's bid is paid to recipient
    event WinnerPaid(
        uint256 indexed day,
        address indexed winner,
        uint256 amount
    );

    /// @notice Emitted when a loser's refund is processed
    event LoserRefunded(
        uint256 indexed day,
        address indexed bidder,
        uint256 refundAmount,
        uint256 fee
    );

    /// @notice Emitted when a user claims their pending refund
    event RefundClaimed(address indexed bidder, uint256 amount);

    /// @notice Emitted when a settler receives their reward
    event SettlerRewarded(address indexed settler, uint256 reward);

    /// @notice Emitted when the recipient address is updated
    event RecipientUpdated(address indexed oldRecipient, address indexed newRecipient);

    /// @notice Emitted when the admin address is updated
    event AdminUpdated(address indexed oldAdmin, address indexed newAdmin);

    // ============ Errors ============

    error ZeroAddress();
    error NotAdmin();
    error ContractPaused();
    error ContractNotPaused();
    error ZeroBid();
    error BidTooLow();
    error PastDay();
    error CannotSettle();
    error NoRefund();
    error TransferFailed();
    error MaxBiddersReached();
    error InvalidBatchSize();

    // ============ View Functions ============

    /// @notice Returns the current day index
    function getCurrentDay() external view returns (uint256);

    /// @notice Returns the auction status for a specific day
    function getAuctionStatus(uint256 day) external view returns (AuctionStatus);

    /// @notice Returns whether a day can be settled
    function canSettle(uint256 day) external view returns (bool);

    /// @notice Returns a bidder's current bid for a day
    function getBid(uint256 day, address bidder) external view returns (uint256);

    /// @notice Returns the number of bidders for a day
    function getBidderCount(uint256 day) external view returns (uint256);

    /// @notice Returns the pending refund amount for an address
    function getPendingRefund(address bidder) external view returns (uint256);

    /// @notice Returns auction info for a day
    function getDayAuction(uint256 day) external view returns (
        address highestBidder,
        uint96 highestBid,
        uint32 bidderCount,
        uint32 settledBidderCount,
        bool settled,
        bool winnerPaid
    );

    // ============ Bidding Functions ============

    /// @notice Place or increase a bid for a specific day
    function bid(uint256 day) external payable;

    /// @notice Convenience function to bid on the current day
    function bidToday() external payable;

    // ============ Settlement Functions ============

    /// @notice Settle a completed auction day
    function settle(uint256 day, uint256 maxLosersToProcess) external returns (uint256 settlerReward);

    /// @notice Settle multiple days in one transaction
    function settleMultiple(uint256[] calldata dayIndices, uint256 maxLosersPerDay) external returns (uint256 totalReward);

    // ============ Refund Functions ============

    /// @notice Claim pending refunds
    function claimRefund() external;

    // ============ Admin Functions ============

    /// @notice Update the recipient address
    function setRecipient(address newRecipient) external;

    /// @notice Set pending admin (two-step transfer)
    function setPendingAdmin(address newAdmin) external;

    /// @notice Accept admin role
    function acceptAdmin() external;

    /// @notice Pause the contract
    function pause() external;

    /// @notice Unpause the contract
    function unpause() external;
}
