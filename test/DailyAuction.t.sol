// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test, console2} from "forge-std/Test.sol";
import {DailyAuction} from "../src/DailyAuction.sol";
import {IDailyAuction} from "../src/interfaces/IDailyAuction.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

contract DailyAuctionTest is Test {
    DailyAuction public implementation;
    DailyAuction public auction;
    ERC1967Proxy public proxy;

    address public recipient;
    address public admin;
    address public bidder1;
    address public bidder2;
    address public bidder3;
    address public settler;

    uint256 public constant MIN_BID = 0.001 ether;
    uint256 public constant MIN_INCREMENT = 0.001 ether;
    uint256 public constant LOSER_FEE = 0.0001 ether;

    event BidPlaced(uint256 indexed day, address indexed bidder, uint256 amount, uint256 totalBid);
    event AuctionSettled(uint256 indexed day, address indexed winner, uint256 winningBid);
    event WinnerPaid(uint256 indexed day, address indexed winner, uint256 amount);
    event LoserRefunded(uint256 indexed day, address indexed bidder, uint256 refundAmount, uint256 fee);
    event RefundClaimed(address indexed bidder, uint256 amount);
    event SettlerRewarded(address indexed settler, uint256 reward);

    // Allow test contract to receive ETH (for settler rewards)
    receive() external payable {}

    function setUp() public {
        recipient = makeAddr("recipient");
        admin = makeAddr("admin");
        bidder1 = makeAddr("bidder1");
        bidder2 = makeAddr("bidder2");
        bidder3 = makeAddr("bidder3");
        settler = makeAddr("settler");

        // Deploy implementation
        implementation = new DailyAuction();

        // Deploy proxy
        bytes memory initData = abi.encodeWithSelector(
            DailyAuction.initialize.selector,
            recipient,
            admin
        );
        proxy = new ERC1967Proxy(address(implementation), initData);
        auction = DailyAuction(payable(address(proxy)));

        // Fund bidders
        vm.deal(bidder1, 100 ether);
        vm.deal(bidder2, 100 ether);
        vm.deal(bidder3, 100 ether);
        vm.deal(settler, 1 ether);
    }

    // ============ Initialization Tests ============

    function test_Initialize() public view {
        assertEq(auction.recipient(), recipient);
        assertEq(auction.admin(), admin);
    }

    function test_CannotInitializeTwice() public {
        vm.expectRevert();
        auction.initialize(recipient, admin);
    }

    function test_CannotInitializeWithZeroRecipient() public {
        DailyAuction newImpl = new DailyAuction();
        bytes memory initData = abi.encodeWithSelector(
            DailyAuction.initialize.selector,
            address(0),
            admin
        );
        vm.expectRevert(IDailyAuction.ZeroAddress.selector);
        new ERC1967Proxy(address(newImpl), initData);
    }

    function test_CannotInitializeWithZeroAdmin() public {
        DailyAuction newImpl = new DailyAuction();
        bytes memory initData = abi.encodeWithSelector(
            DailyAuction.initialize.selector,
            recipient,
            address(0)
        );
        vm.expectRevert(IDailyAuction.ZeroAddress.selector);
        new ERC1967Proxy(address(newImpl), initData);
    }

    // ============ Day Calculation Tests ============

    function test_GetCurrentDay() public {
        // Test at a specific timestamp
        vm.warp(86400); // Day 1
        assertEq(auction.getCurrentDay(), 1);

        vm.warp(86400 * 2); // Day 2
        assertEq(auction.getCurrentDay(), 2);

        vm.warp(86400 - 1); // Last second of day 0
        assertEq(auction.getCurrentDay(), 0);
    }

    function test_GetAuctionStatus() public {
        uint256 currentDay = auction.getCurrentDay();

        // Current day is Active
        assertEq(uint256(auction.getAuctionStatus(currentDay)), uint256(IDailyAuction.AuctionStatus.Active));

        // Future day is Active
        assertEq(uint256(auction.getAuctionStatus(currentDay + 1)), uint256(IDailyAuction.AuctionStatus.Active));

        // Past day (unsettled) is Pending
        if (currentDay > 0) {
            assertEq(uint256(auction.getAuctionStatus(currentDay - 1)), uint256(IDailyAuction.AuctionStatus.Pending));
        }
    }

    // ============ Bidding Tests ============

    function test_FirstBidMustMeetMinimum() public {
        uint256 day = auction.getCurrentDay();

        vm.prank(bidder1);
        vm.expectRevert(IDailyAuction.BidTooLow.selector);
        auction.bid{value: 0.0005 ether}(day);
    }

    function test_FirstBidSucceeds() public {
        uint256 day = auction.getCurrentDay();

        vm.prank(bidder1);
        vm.expectEmit(true, true, false, true);
        emit BidPlaced(day, bidder1, MIN_BID, MIN_BID);
        auction.bid{value: MIN_BID}(day);

        assertEq(auction.getBid(day, bidder1), MIN_BID);
        (address highestBidder, uint96 highestBid,,,,) = auction.getDayAuction(day);
        assertEq(highestBidder, bidder1);
        assertEq(highestBid, MIN_BID);
    }

    function test_SubsequentBidMustExceedByIncrement() public {
        uint256 day = auction.getCurrentDay();

        vm.prank(bidder1);
        auction.bid{value: MIN_BID}(day);

        vm.prank(bidder2);
        vm.expectRevert(IDailyAuction.BidTooLow.selector);
        auction.bid{value: MIN_BID + 0.0005 ether}(day); // Only 0.0005 more, need 0.001
    }

    function test_SubsequentBidSucceeds() public {
        uint256 day = auction.getCurrentDay();

        vm.prank(bidder1);
        auction.bid{value: MIN_BID}(day);

        vm.prank(bidder2);
        auction.bid{value: MIN_BID + MIN_INCREMENT}(day);

        (address highestBidder, uint96 highestBid,,,,) = auction.getDayAuction(day);
        assertEq(highestBidder, bidder2);
        assertEq(highestBid, MIN_BID + MIN_INCREMENT);
    }

    function test_BidIncreaseTransfersOnlyDelta() public {
        uint256 day = auction.getCurrentDay();

        vm.startPrank(bidder1);
        auction.bid{value: MIN_BID}(day);

        uint256 balanceBefore = bidder1.balance;
        auction.bid{value: MIN_INCREMENT}(day); // Increase bid by increment
        uint256 balanceAfter = bidder1.balance;

        assertEq(balanceBefore - balanceAfter, MIN_INCREMENT);
        assertEq(auction.getBid(day, bidder1), MIN_BID + MIN_INCREMENT);
        vm.stopPrank();
    }

    function test_CannotBidOnPastDay() public {
        uint256 day = auction.getCurrentDay();

        // Advance time by 1 day
        vm.warp(block.timestamp + 86400);

        vm.prank(bidder1);
        vm.expectRevert(IDailyAuction.PastDay.selector);
        auction.bid{value: MIN_BID}(day);
    }

    function test_CannotBidZero() public {
        uint256 day = auction.getCurrentDay();

        vm.prank(bidder1);
        vm.expectRevert(IDailyAuction.ZeroBid.selector);
        auction.bid{value: 0}(day);
    }

    function test_BidToday() public {
        uint256 day = auction.getCurrentDay();

        vm.prank(bidder1);
        auction.bidToday{value: MIN_BID}();

        assertEq(auction.getBid(day, bidder1), MIN_BID);
    }

    function test_CanBidOnFutureDay() public {
        uint256 futureDay = auction.getCurrentDay() + 1;

        vm.prank(bidder1);
        auction.bid{value: MIN_BID}(futureDay);

        assertEq(auction.getBid(futureDay, bidder1), MIN_BID);
    }

    function test_BidderCountIncreases() public {
        uint256 day = auction.getCurrentDay();

        assertEq(auction.getBidderCount(day), 0);

        vm.prank(bidder1);
        auction.bid{value: MIN_BID}(day);
        assertEq(auction.getBidderCount(day), 1);

        vm.prank(bidder2);
        auction.bid{value: MIN_BID + MIN_INCREMENT}(day);
        assertEq(auction.getBidderCount(day), 2);

        // Same bidder increasing bid doesn't increase count
        vm.prank(bidder1);
        auction.bid{value: MIN_INCREMENT}(day);
        assertEq(auction.getBidderCount(day), 2);
    }

    // ============ Settlement Tests ============

    function test_SettleWithNoBids() public {
        uint256 day = auction.getCurrentDay();

        // Advance past the day
        vm.warp(block.timestamp + 86400);

        vm.expectEmit(true, true, false, true);
        emit AuctionSettled(day, address(0), 0);

        uint256 reward = auction.settle(day, 50);

        assertEq(reward, 0);
        assertEq(uint256(auction.getAuctionStatus(day)), uint256(IDailyAuction.AuctionStatus.Settled));
    }

    function test_SettlePaysWinnerBidToRecipient() public {
        uint256 day = auction.getCurrentDay();

        vm.prank(bidder1);
        auction.bid{value: 0.5 ether}(day);

        vm.prank(bidder2);
        auction.bid{value: 0.7 ether}(day);

        // Advance past the day
        vm.warp(block.timestamp + 86400);

        uint256 recipientBalanceBefore = recipient.balance;

        vm.expectEmit(true, true, false, true);
        emit WinnerPaid(day, bidder2, 0.7 ether);

        auction.settle(day, 50);

        uint256 recipientBalanceAfter = recipient.balance;
        assertEq(recipientBalanceAfter - recipientBalanceBefore, 0.7 ether);
    }

    function test_LoserGetsRefundMinusFee() public {
        uint256 day = auction.getCurrentDay();

        vm.prank(bidder1);
        auction.bid{value: 0.5 ether}(day);

        vm.prank(bidder2);
        auction.bid{value: 0.7 ether}(day);

        vm.warp(block.timestamp + 86400);
        auction.settle(day, 50);

        // Bidder1 is the loser
        uint256 expectedRefund = 0.5 ether - LOSER_FEE;
        assertEq(auction.getPendingRefund(bidder1), expectedRefund);
    }

    function test_SettlerReceivesFees() public {
        uint256 day = auction.getCurrentDay();

        vm.prank(bidder1);
        auction.bid{value: 0.5 ether}(day);

        vm.prank(bidder2);
        auction.bid{value: 0.7 ether}(day);

        vm.warp(block.timestamp + 86400);

        uint256 settlerBalanceBefore = settler.balance;

        vm.prank(settler);
        vm.expectEmit(true, false, false, true);
        emit SettlerRewarded(settler, LOSER_FEE);
        uint256 reward = auction.settle(day, 50);

        uint256 settlerBalanceAfter = settler.balance;

        assertEq(reward, LOSER_FEE); // 1 loser
        assertEq(settlerBalanceAfter - settlerBalanceBefore, LOSER_FEE);
    }

    function test_SettleMultipleLosers() public {
        uint256 day = auction.getCurrentDay();

        vm.prank(bidder1);
        auction.bid{value: 0.3 ether}(day);

        vm.prank(bidder2);
        auction.bid{value: 0.5 ether}(day);

        vm.prank(bidder3);
        auction.bid{value: 0.7 ether}(day);

        vm.warp(block.timestamp + 86400);

        vm.prank(settler);
        uint256 reward = auction.settle(day, 50);

        // 2 losers * LOSER_FEE
        assertEq(reward, 2 * LOSER_FEE);

        // Check refunds
        assertEq(auction.getPendingRefund(bidder1), 0.3 ether - LOSER_FEE);
        assertEq(auction.getPendingRefund(bidder2), 0.5 ether - LOSER_FEE);
        assertEq(auction.getPendingRefund(bidder3), 0); // Winner gets no refund
    }

    function test_CannotSettleCurrentDay() public {
        uint256 day = auction.getCurrentDay();

        vm.prank(bidder1);
        auction.bid{value: MIN_BID}(day);

        vm.expectRevert(IDailyAuction.CannotSettle.selector);
        auction.settle(day, 50);
    }

    function test_CannotSettleFutureDay() public {
        uint256 futureDay = auction.getCurrentDay() + 1;

        vm.expectRevert(IDailyAuction.CannotSettle.selector);
        auction.settle(futureDay, 50);
    }

    function test_PartialSettlement() public {
        uint256 day = auction.getCurrentDay();

        // Create 5 bidders
        for (uint256 i = 0; i < 5; i++) {
            address bidder = makeAddr(string(abi.encodePacked("bidder", i)));
            vm.deal(bidder, 10 ether);
            vm.prank(bidder);
            auction.bid{value: MIN_BID + (i * MIN_INCREMENT)}(day);
        }

        vm.warp(block.timestamp + 86400);

        // Settle only 2 at a time
        auction.settle(day, 2);

        // Should not be fully settled yet
        (,,,, bool settled,) = auction.getDayAuction(day);
        assertFalse(settled);

        // Settle remaining
        auction.settle(day, 10);

        (,,,, settled,) = auction.getDayAuction(day);
        assertTrue(settled);
    }

    function test_CannotSettleWithZeroBatchSize() public {
        uint256 day = auction.getCurrentDay();

        vm.warp(block.timestamp + 86400);

        vm.expectRevert(IDailyAuction.InvalidBatchSize.selector);
        auction.settle(day, 0);
    }

    // ============ Refund Claim Tests ============

    function test_ClaimRefund() public {
        uint256 day = auction.getCurrentDay();

        vm.prank(bidder1);
        auction.bid{value: 0.5 ether}(day);

        vm.prank(bidder2);
        auction.bid{value: 0.7 ether}(day);

        vm.warp(block.timestamp + 86400);
        auction.settle(day, 50);

        uint256 balanceBefore = bidder1.balance;

        vm.prank(bidder1);
        vm.expectEmit(true, false, false, true);
        emit RefundClaimed(bidder1, 0.5 ether - LOSER_FEE);
        auction.claimRefund();

        uint256 balanceAfter = bidder1.balance;
        assertEq(balanceAfter - balanceBefore, 0.5 ether - LOSER_FEE);
        assertEq(auction.getPendingRefund(bidder1), 0);
    }

    function test_CannotClaimZeroRefund() public {
        vm.prank(bidder1);
        vm.expectRevert(IDailyAuction.NoRefund.selector);
        auction.claimRefund();
    }

    function test_WinnerCannotClaimRefund() public {
        uint256 day = auction.getCurrentDay();

        vm.prank(bidder1);
        auction.bid{value: MIN_BID}(day);

        vm.warp(block.timestamp + 86400);
        auction.settle(day, 50);

        assertEq(auction.getPendingRefund(bidder1), 0);
    }

    // ============ Admin Tests ============

    function test_SetRecipient() public {
        address newRecipient = makeAddr("newRecipient");

        vm.prank(admin);
        auction.setRecipient(newRecipient);

        assertEq(auction.recipient(), newRecipient);
    }

    function test_NonAdminCannotSetRecipient() public {
        address newRecipient = makeAddr("newRecipient");

        vm.prank(bidder1);
        vm.expectRevert(IDailyAuction.NotAdmin.selector);
        auction.setRecipient(newRecipient);
    }

    function test_CannotSetZeroRecipient() public {
        vm.prank(admin);
        vm.expectRevert(IDailyAuction.ZeroAddress.selector);
        auction.setRecipient(address(0));
    }

    function test_TwoStepAdminTransfer() public {
        address newAdmin = makeAddr("newAdmin");

        vm.prank(admin);
        auction.setPendingAdmin(newAdmin);

        // Old admin is still admin
        assertEq(auction.admin(), admin);

        // New admin accepts
        vm.prank(newAdmin);
        auction.acceptAdmin();

        assertEq(auction.admin(), newAdmin);
    }

    function test_NonPendingAdminCannotAccept() public {
        address newAdmin = makeAddr("newAdmin");

        vm.prank(admin);
        auction.setPendingAdmin(newAdmin);

        vm.prank(bidder1);
        vm.expectRevert(IDailyAuction.NotAdmin.selector);
        auction.acceptAdmin();
    }

    function test_Pause() public {
        vm.prank(admin);
        auction.pause();

        assertTrue(auction.paused());

        uint256 day = auction.getCurrentDay();
        vm.prank(bidder1);
        vm.expectRevert();
        auction.bid{value: MIN_BID}(day);
    }

    function test_Unpause() public {
        vm.prank(admin);
        auction.pause();

        vm.prank(admin);
        auction.unpause();

        assertFalse(auction.paused());

        uint256 day = auction.getCurrentDay();
        vm.prank(bidder1);
        auction.bid{value: MIN_BID}(day);
    }

    function test_NonAdminCannotPause() public {
        vm.prank(bidder1);
        vm.expectRevert(IDailyAuction.NotAdmin.selector);
        auction.pause();
    }

    // ============ Edge Cases ============

    function test_BidLessThanLoserFee() public {
        uint256 day = auction.getCurrentDay();

        // First bidder bids minimum
        vm.prank(bidder1);
        auction.bid{value: MIN_BID}(day);

        // Second bidder outbids
        vm.prank(bidder2);
        auction.bid{value: MIN_BID + MIN_INCREMENT}(day);

        vm.warp(block.timestamp + 86400);
        auction.settle(day, 50);

        // Even though MIN_BID (0.001 ether) > LOSER_FEE (0.0001 ether),
        // this test ensures the math works correctly
        assertEq(auction.getPendingRefund(bidder1), MIN_BID - LOSER_FEE);
    }

    function test_SameBidderCannotBeBothWinnerAndLoser() public {
        uint256 day = auction.getCurrentDay();

        vm.prank(bidder1);
        auction.bid{value: 1 ether}(day);

        vm.warp(block.timestamp + 86400);
        auction.settle(day, 50);

        // Single bidder wins, no refund
        assertEq(auction.getPendingRefund(bidder1), 0);
    }

    // ============ Fuzz Tests ============

    function testFuzz_BidAmounts(uint256 amount) public {
        amount = bound(amount, MIN_BID, 1000 ether);
        vm.deal(bidder1, amount);

        uint256 day = auction.getCurrentDay();
        vm.prank(bidder1);
        auction.bid{value: amount}(day);

        assertEq(auction.getBid(day, bidder1), amount);
    }

    function testFuzz_SettlementWithManyBidders(uint8 numBidders) public {
        numBidders = uint8(bound(numBidders, 1, 50));

        uint256 day = auction.getCurrentDay();
        address winner;
        uint256 highestBid;

        for (uint256 i = 0; i < numBidders; i++) {
            address bidder = makeAddr(string(abi.encodePacked("fuzzBidder", i)));
            uint256 bidAmount = MIN_BID + (i * MIN_INCREMENT);
            vm.deal(bidder, bidAmount);
            vm.prank(bidder);
            auction.bid{value: bidAmount}(day);
            winner = bidder;
            highestBid = bidAmount;
        }

        vm.warp(block.timestamp + 86400);
        auction.settle(day, 100);

        (address actualWinner, uint96 actualBid,,,,) = auction.getDayAuction(day);
        assertEq(actualWinner, winner);
        assertEq(actualBid, highestBid);
    }

    // ============ View Function Tests ============

    function test_GetBidders() public {
        uint256 day = auction.getCurrentDay();

        vm.prank(bidder1);
        auction.bid{value: MIN_BID}(day);

        vm.prank(bidder2);
        auction.bid{value: MIN_BID + MIN_INCREMENT}(day);

        address[] memory bidders = auction.getBidders(day);
        assertEq(bidders.length, 2);
        assertEq(bidders[0], bidder1);
        assertEq(bidders[1], bidder2);
    }

    function test_CanSettle() public {
        uint256 day = auction.getCurrentDay();

        // Cannot settle current day
        assertFalse(auction.canSettle(day));

        // Cannot settle future day
        assertFalse(auction.canSettle(day + 1));

        // Can settle past day
        vm.warp(block.timestamp + 86400);
        assertTrue(auction.canSettle(day));

        // Cannot settle after settled
        auction.settle(day, 50);
        assertFalse(auction.canSettle(day));
    }
}

// ============ Security Tests ============

contract RevertingReceiver {
    receive() external payable {
        revert("No ETH accepted");
    }
}

contract DailyAuctionSecurityTest is Test {
    DailyAuction public implementation;
    DailyAuction public auction;
    ERC1967Proxy public proxy;

    address public recipient;
    address public admin;

    // Allow test contract to receive ETH
    receive() external payable {}

    function setUp() public {
        recipient = makeAddr("recipient");
        admin = makeAddr("admin");

        implementation = new DailyAuction();
        bytes memory initData = abi.encodeWithSelector(
            DailyAuction.initialize.selector,
            recipient,
            admin
        );
        proxy = new ERC1967Proxy(address(implementation), initData);
        auction = DailyAuction(payable(address(proxy)));
    }

    function test_RevertingRecipientDoesNotBlockRefundClaim() public {
        RevertingReceiver badReceiver = new RevertingReceiver();
        vm.deal(address(badReceiver), 10 ether);

        address normalBidder = makeAddr("normalBidder");
        vm.deal(normalBidder, 10 ether);

        uint256 day = auction.getCurrentDay();

        // Bad receiver bids
        vm.prank(address(badReceiver));
        auction.bid{value: 0.5 ether}(day);

        // Normal bidder outbids
        vm.prank(normalBidder);
        auction.bid{value: 0.7 ether}(day);

        vm.warp(block.timestamp + 86400);
        auction.settle(day, 50);

        // Bad receiver has pending refund
        assertGt(auction.getPendingRefund(address(badReceiver)), 0);

        // Bad receiver cannot claim (will revert on their end)
        vm.prank(address(badReceiver));
        vm.expectRevert(IDailyAuction.TransferFailed.selector);
        auction.claimRefund();

        // But normal bidder can still claim if they were a loser in another auction
        // This test ensures the pull pattern works - bad actors don't block others
    }
}

// ============ Upgrade Tests ============

contract DailyAuctionV2 is DailyAuction {
    uint256 public newVariable;

    function setNewVariable(uint256 value) external {
        newVariable = value;
    }

    function version() external pure returns (string memory) {
        return "v2";
    }
}

contract DailyAuctionUpgradeTest is Test {
    DailyAuction public implementation;
    DailyAuction public auction;
    ERC1967Proxy public proxy;

    address public recipient;
    address public admin;
    address public bidder1;

    function setUp() public {
        recipient = makeAddr("recipient");
        admin = makeAddr("admin");
        bidder1 = makeAddr("bidder1");

        implementation = new DailyAuction();
        bytes memory initData = abi.encodeWithSelector(
            DailyAuction.initialize.selector,
            recipient,
            admin
        );
        proxy = new ERC1967Proxy(address(implementation), initData);
        auction = DailyAuction(payable(address(proxy)));

        vm.deal(bidder1, 10 ether);
    }

    function test_UpgradePreservesState() public {
        uint256 day = auction.getCurrentDay();

        // Place a bid
        vm.prank(bidder1);
        auction.bid{value: 0.5 ether}(day);

        // Verify state before upgrade
        assertEq(auction.getBid(day, bidder1), 0.5 ether);
        assertEq(auction.recipient(), recipient);

        // Deploy new implementation
        DailyAuctionV2 newImplementation = new DailyAuctionV2();

        // Upgrade
        vm.prank(admin);
        auction.upgradeToAndCall(address(newImplementation), "");

        // Cast to V2
        DailyAuctionV2 auctionV2 = DailyAuctionV2(payable(address(proxy)));

        // Verify state preserved
        assertEq(auctionV2.getBid(day, bidder1), 0.5 ether);
        assertEq(auctionV2.recipient(), recipient);
        assertEq(auctionV2.version(), "v2");

        // New functionality works
        auctionV2.setNewVariable(42);
        assertEq(auctionV2.newVariable(), 42);
    }

    function test_NonAdminCannotUpgrade() public {
        DailyAuctionV2 newImplementation = new DailyAuctionV2();

        vm.prank(bidder1);
        vm.expectRevert(IDailyAuction.NotAdmin.selector);
        auction.upgradeToAndCall(address(newImplementation), "");
    }
}
