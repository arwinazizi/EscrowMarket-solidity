// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "forge-std/Test.sol";
import {EscrowMarket} from "src/EscrowMarket.sol";


contract EscrowMarketTest is Test {
    EscrowMarket m;
    address admin = address(0xA11CE);
    address seller = address(0xBEEF);
    address buyer  = address(0xCAFE);
    address rando  = address(0xD00D);

    function setUp() public {
        vm.deal(seller, 100 ether);
        vm.deal(buyer, 100 ether);
        vm.deal(rando, 100 ether);
        m = new EscrowMarket(admin);
    }

    // --- LISTINGS (happy) ---
    function test_CreateListing_StoresAndEmits() public {
        vm.prank(seller);
        vm.expectEmit(true, true, false, true);
        emit EscrowMarket.ListingCreated(0, seller, uint128(1 ether));
        uint256 lid = m.createListing(uint128(1 ether));

        EscrowMarket.Listing memory L = m.getListing(lid);
        assertEq(L.seller, seller);
        assertEq(L.price, 1 ether);
        assertTrue(L.active);

    }

    function test_UpdateListing_StorageAndOnlySeller() public {
    // Seller creates a listing at 1 ether
    vm.prank(seller);
    uint256 lid = m.createListing(uint128(1 ether));

    // Seller updates price to 2 ether and deactivates it
    vm.prank(seller);
    m.updateListing(lid, uint128(2 ether), false);

    // Assert storage changed
    EscrowMarket.Listing memory L = m.getListing(lid);
    assertEq(L.price, 2 ether);
    assertTrue(!L.active);

    // Non-seller tries to update -> must revert with NotSeller
    vm.prank(rando);
    vm.expectRevert(EscrowMarket.NotSeller.selector);
    m.updateListing(lid, uint128(3 ether), true);
}

function test_StartDealFromListing_WrongPrice_And_Inactive() public {
    // Seller creates a listing at 1 ether
    vm.prank(seller);
    uint256 lid = m.createListing(uint128(1 ether));

    // Wrong price: buyer underpays -> must revert with "wrong price"
    vm.prank(buyer);
    vm.expectRevert(bytes("wrong price"));
    m.startDealFromListing{value: 0.5 ether}(lid);

    // Deactivate the listing
    vm.prank(seller);
    m.updateListing(lid, uint128(1 ether), false);

    // Inactive listing: even with correct price -> InvalidState(1,0)
    vm.prank(buyer);
    vm.expectRevert(abi.encodeWithSelector(
        EscrowMarket.InvalidState.selector,
        1,
        0
    ));
    m.startDealFromListing{value: 1 ether}(lid);
}

function test_Flow_ListToDelivered_SellerWithdraws() public {
    // Seller cretes listing at 1 ether
    vm.prank(seller);
    uint256 lid = m.createListing(uint128(1 ether));

    // Buyer starts deal, paying exactly 1 ether
    vm.prank(buyer);
    uint256 did = m.startDealFromListing{value: 1 ether}(lid);

    // Seller marks shipped
    vm.prank(seller);
    m.markShipped(did);

    // Buyer confirms delivered
    vm.prank(buyer);
    m.confirmDelivered(did);

    // Seller should now have 1 ether pending
    assertEq(m.pendingWithdrawals(seller), 1 ether);

    // Seller withdraws
    uint256 before = seller.balance;
    vm.prank(seller);
    m.withdraw();
    assertEq(seller.balance, before + 1 ether);
}

function test_Flow_CancelRefundsBuyer() public {
    // Seller creates listing at 2 ether
    vm.prank(seller);
    uint256 lid = m.createListing(uint128(2 ether));
    
    // Buyer starts deal, paying 2 ether
    vm.prank(buyer);
    uint256 did = m.startDealFromListing{value: 2 ether}(lid);

    // Buyer cancels before shipped
    vm.prank(buyer);
    m.cancel(did);

    // Buyer should now have 2 ether pedning
    assertEq(m.pendingWithdrawals(buyer), 2 ether);

    // Withdraw to actual balance
    uint256 before = buyer.balance;
    vm.prank(buyer);
    m.withdraw();
    assertEq(buyer.balance, before + 2 ether);
}

function test_MarkShipped_OnlySeller() public {
    vm.prank(seller);
    uint256 lid = m.createListing(uint128(1 ether));

    vm.prank(buyer);
    uint256 did = m.startDealFromListing{value: 1 ether}(lid);

    // Rando tries to ship -> should revert
    vm.prank(rando);
    vm.expectRevert(EscrowMarket.NotSeller.selector);
    m.markShipped(did);
}

function test_ConfirmDelivered_OnlyBuyer_AndCorrectState() public {
    vm.prank(seller);
    uint256 lid = m.createListing(uint128(1 ether));

    vm.prank(buyer);
    uint256 did = m.startDealFromListing{value: 1 ether}(lid);

    // Wrong caller -> NotBuyer
    vm.prank(rando);
    vm.expectRevert(EscrowMarket.NotBuyer.selector);
    m.confirmDelivered(did);

    // Correct caller but wrong state (stills Initiated) -> InvalidState
    vm.prank(buyer);
    vm.expectRevert(abi.encodeWithSelector(
        EscrowMarket.InvalidState.selector,
        uint8(EscrowMarket.State.Shipped),
        uint8(EscrowMarket.State.Initiated)
    ));
    m.confirmDelivered(did);
}

function test_Cancel_RevertAfterShipped() public {
    vm.prank(seller);
    uint256 lid = m.createListing(uint128(1 ether));

    vm.prank(buyer);
    uint256 did = m.startDealFromListing{value: 1 ether}(lid);

    vm.prank(seller);
    m.markShipped(did);

    // Buyer tries to cancel after shiped -> InvalidState
    vm.prank(buyer);
    vm.expectRevert(abi.encodeWithSelector(
        EscrowMarket.InvalidState.selector,
        uint8(EscrowMarket.State.Initiated),
        uint8(EscrowMarket.State.Shipped)
    ));
    m.cancel(did);
}

function test_Dispute_ByBuyer_AdminResolvesToBuyer() public {
    // Seller lists at 3 ether
    vm.prank(seller);
    uint256 lid = m.createListing(uint128(3 ether));

    // Buyer starts deal (Initiated)
    vm.prank(buyer);
    uint256 did = m.startDealFromListing{value: 3 ether}(lid);

    // Buyer opens dispute from Initiated
    vm.prank(buyer);
    m.dispute(did);

    //Admin resolves to buyer (refund)
    vm.prank(admin);
    m.adminResolve(did, false);

    // Deal should be deleted; buyer credited
    assertEq(m.pendingWithdrawals(buyer), 3 ether);

    // Withdraw to balance
    uint256 before = buyer.balance;
    vm.prank(buyer);
    m.withdraw();
    assertEq(buyer.balance, before + 3 ether);
}

function test_Dispute_BySeller_AdminResolvesToSeller() public {
    // Seller lists at 3 ether
    vm.prank(seller);
    uint256 lid = m.createListing(uint128(3 ether));

    // Buyer starts deal
    vm.prank(buyer);
    uint256 did = m.startDealFromListing{value: 3 ether}(lid);

    // Seller opens dispute (allowed from Initiated)
    vm.prank(seller);
    m.dispute(did);

    // Admin resolves in favor of seller (releaseToSeller = true)
    vm.prank(admin);
    m.adminResolve(did, true);

    // Seller credited; deal deleted
    assertEq(m.pendingWithdrawals(seller), 3 ether);

    // Withdraw to balance
    uint256 before = seller.balance;
    vm.prank(seller);
    m.withdraw();
    assertEq(seller.balance, before + 3 ether);
    }

    function test_Dispute_RevertIfNotBuyerOrSeller() public {
        // Seller creates listing
        vm.prank(seller);
        uint256 lid = m.createListing(uint128(1 ether));

        // Buyer starts deal
        vm.prank(buyer);
        uint256 did = m.startDealFromListing{value: 1 ether}(lid);

        // Random address tries to dispute -> must hit explicit revert()
        vm.prank(rando);
        vm.expectRevert(); // no selector, because contract just uses 'revert();
        m.dispute(did);
    }

    function test_AdminResolve_RevertIfWrongState() public {
        // List + start (state = Initiated)
        vm.prank(seller);
        uint256 lid = m.createListing(uint128(1 ether));
        vm.prank(buyer);
        uint256 did = m.startDealFromListing{value: 1 ether}(lid);

        // Admin tries to resolve without dispute -> InvalidState(expected=Disputed, actual=Initiated)
        vm.prank(admin);
        vm.expectRevert(abi.encodeWithSelector(
            EscrowMarket.InvalidState.selector,
            uint8(EscrowMarket.State.Disputed),
            uint8(EscrowMarket.State.Initiated)
        ));
        m.adminResolve(did, true);
    }

    function test_AdminResolve_RevertIfNotAdmin() public {
        // List + start + open dispute
        vm.prank(seller);
        uint256 lid = m.createListing(uint128(1 ether));
        vm.prank(buyer);
        uint256 did = m.startDealFromListing{value: 1 ether}(lid);
        vm.prank(buyer);
        m.dispute(did); // now state = Disputed

        // Non-admin tries to resolve -> NotAdmin
        vm.prank(rando);
        vm.expectRevert(EscrowMarket.NotAdmin.selector);
        m.adminResolve(did, true);
    }

    function test_DirectEthSend_Revert() public {
        vm.expectRevert(EscrowMarket.EtherNotAccepted.selector);
        (bool ok, ) = address(m).call{value: 1 wei}("");
        ok; // silence warning
    }

    function test_Withdraw_NoFunds_Reverts() public {
        vm.expectRevert(EscrowMarket.NoFunds.selector);
        m.withdraw();
    }
}

// ---- Reentrancy helper contract ----
contract Malicious {
    EscrowMarket m;
    constructor(EscrowMarket _m) { m = _m; }

    // When the contract recieves ETH, it immediately calls withdraw() again to try to re-enter.
    receive() external payable {
        // attempt to re-enter withdraw on the EscrowMarket
        m.withdraw();
    }

    // helper to trigger withdraw() from this contract
    function attack() external {
        m.withdraw();
    }
}

contract EscrowMarketReentrancyTest is Test {
    EscrowMarket m;
    Malicious mal;
    address admin = address(0xA11CE);
    address buyer = address(0xCAFE);

    function setUp() public {
        vm.deal(buyer, 100 ether);
        m = new EscrowMarket(admin);
        mal = new Malicious(m);
    }

    function test_Withdraw_ReentrancyAttempt_FailsAndKeepsCredit() public {
        // Mal creates listing as seller
        vm.prank(address(mal));
        uint256 lid = m.createListing(uint128(1 ether));

        // Buyer starts deal
        vm.prank(buyer);
        uint256 did = m.startDealFromListing{value: 1 ether}(lid);

        // Mal marks shipped
        vm.prank(address(mal));
        m.markShipped(did);

        // Buyer confirms delivered -> credit to mal
        vm.prank(buyer);
        m.confirmDelivered(did);
        assertEq(m.pendingWithdrawals(address(mal)), 1 ether);

        // Mal withdraws, triggering reentrancy attempts
        vm.prank(address(mal));
        vm.expectRevert(bytes("transfer failed"));
        mal.attack();

        // Credit remains
        assertEq(m.pendingWithdrawals(address(mal)), 1 ether);
    }
}