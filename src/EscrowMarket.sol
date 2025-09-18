// SPDX-License-Identifier: SEE LICENSE IN LICENSE
pragma solidity 0.8.28;

contract EscrowMarket {
    // --- Types ---
    enum State { Initiated, Shipped, Disputed }

    struct Deal {
        address seller;
        address buyer;
        uint128 amount;  // wei
        uint64 createdAt;   // timestamp
        State state;
    }

    struct Listing {
        address seller;
        uint128 price;
        bool active;
    }

    // ---- Storage ----
    address public immutable ADMIN;
    uint256 public nextDealId;
    uint256 public nextListingId;

    mapping(uint256 => Deal) private deals;   // dealId => Deal
    mapping(uint256 => Listing) private listings;   // listingId => Listing
    mapping(address => uint256) public pendingWithdrawals;   // pull-payments

    // -------- Errors (declared early so constructor can use) --------
    error ZeroAddress();

    constructor(address _admin) {
        if (_admin == address(0)) revert ZeroAddress();
        ADMIN = _admin;
    }

    // --- Errors ---
    error NotAdmin();
    error NotSeller();
    error NotBuyer();
    error InvalidState(uint8 expected, uint8 actual);
    error NoFunds();
    error EtherNotAccepted();
    error Reentrancy();
    error NotFound(); // when a deal or listing doesn't exist

    // --- Events ---
    event ListingCreated(uint256 indexed listingId, address indexed seller, uint128 price);
    event ListingUpdated(uint256 listingId, uint128 price, bool active);

    event DealStarted(uint256 indexed dealId, address indexed buyer, address indexed seller, uint128 amount);
    event Shipped(uint256 indexed dealId);
    event Delivered(uint256 indexed dealId);
    event Cancelled(uint256 indexed dealId);
    event Disputed(uint256 indexed dealId, address indexed by);
    event Resolved(uint256 dealId, bool releasedToSeller);
    event Withdraw(address indexed to, uint256 amount);

    // --- Reentrancy Guard ---
    uint256 private locked; // 0 = unlocked, 1 = locked

    modifier nonReentrant() {
        if (locked == 1) revert Reentrancy();
        locked = 1;
        _;
        locked = 0;
    }

    // --- Role Guards ---

    modifier onlyAdmin() {
        if (msg.sender != ADMIN) revert NotAdmin();
        _;
    }

    modifier onlySeller(uint256 dealId) {
        Deal storage d = deals[dealId];
        if (d.seller == address(0)) revert NotFound();
        if (msg.sender != d.seller) revert NotSeller();
        _;
    }

    modifier onlyBuyer(uint256 dealId) {
        Deal storage d = deals[dealId];
        if (d.buyer == address(0)) revert NotFound();
        if (msg.sender != d.buyer) revert NotBuyer();
        _;
    }

    
    // --- Listings ---
    function createListing(uint128 price) external returns (uint256 id) {
        require(price > 0, "price=0"); // explicit require for VG
        id = nextListingId;
        unchecked { nextListingId = id + 1; }
        listings[id] = Listing({ seller: msg.sender, price: price, active: true });
        emit ListingCreated(id, msg.sender, price);
    }

    function updateListing(uint256 listingId, uint128 newPrice, bool active) external {
    Listing storage l = listings[listingId];
    if (l.seller == address(0)) revert NotFound();
    if (msg.sender != l.seller) revert NotSeller();
    if (newPrice == 0) revert(); // explicit revert path for VG
    l.price = newPrice;
    l.active = active;
    emit ListingUpdated(listingId, newPrice, active);
    }

    function getListing(uint256 listingId) external view returns (Listing memory) {
        return listings[listingId];
    }

    // --- Deal Creation ---
    function _startDeal(address seller, uint128 amount) internal returns (uint256 dealId) {
        if (seller == address(0)) revert ZeroAddress();
        dealId = nextDealId;
        unchecked { nextDealId = dealId + 1; }
        deals[dealId] = Deal({
            seller: seller,
            buyer: msg.sender,
            amount: amount,
            createdAt: uint64(block.timestamp),
            state: State.Initiated
        });
        assert(deals[dealId].buyer == msg.sender); // invariant: buyer recorded correctly
        emit DealStarted(dealId, msg.sender, seller, amount);
    }

    function startDealFromListing(uint256 listingId) external payable returns (uint256 dealId) {
    Listing storage l = listings[listingId];
    if (l.seller == address(0)) revert NotFound();
    if (!l.active) revert InvalidState(uint8(1), uint8(0)); // expected active
    require(msg.value == l.price, "wrong price");
    dealId = _startDeal(l.seller, uint128(msg.value));
    }

    // Optional open path (not tied to listing)
    function startDeal(address seller) external payable returns (uint256 dealId) {
        require(msg.value > 0 && msg.value <= type(uint128).max, "invalid value");
        dealId = _startDeal(seller, uint128(msg.value));
    }

// --- State machine ---
function markShipped(uint256 dealId) external onlySeller(dealId) {
    Deal storage d = deals[dealId];
    if (d.state != State.Initiated) revert InvalidState(uint8(State.Initiated), uint8(d.state));
    d.state = State.Shipped;
    emit Shipped(dealId);
}

function confirmDelivered(uint256 dealId) external onlyBuyer(dealId) {
    Deal storage d = deals[dealId];
    if (d.state != State.Shipped) revert InvalidState(uint8(State.Shipped), uint8(d.state));
    pendingWithdrawals[d.seller] += d.amount; // credit seller
    delete deals[dealId]; // terminal: free storage, shrink attack surface
    emit Delivered(dealId);
}

function cancel(uint256 dealId) external onlyBuyer(dealId) {
    Deal storage d = deals[dealId];
    if (d.state != State.Initiated) revert InvalidState(uint8(State.Initiated), uint8(d.state));
     pendingWithdrawals[d.buyer] += d.amount; // refund buyer
     delete deals[dealId];
     emit Cancelled(dealId);
}

// for tests/ui

function getDeal(uint256 dealId) external view returns (Deal memory) {
    return deals[dealId];
}

function dealExists(uint256 dealId) external view returns (bool) {
    return deals[dealId].buyer != address(0);
}


// --- Dispute and Admin resolve ---

function dispute(uint256 dealId) external {
    Deal storage d = deals[dealId];
    if (d.seller == address(0)) revert NotFound();
    if (msg.sender != d.buyer && msg.sender != d.seller) revert(); // explicit revert path (VG requirement)
    if (d.state == State.Disputed) return; // idempotent
    if (d.state == State.Initiated || d.state == State.Shipped) {
        d.state = State.Disputed;
        emit Disputed(dealId, msg.sender);
    } else {
        revert InvalidState(uint8(State.Initiated), uint8(d.state));
    }
}

function adminResolve(uint256 dealId, bool releaseToSeller) external onlyAdmin {
    Deal storage d = deals[dealId];
    if (d.state != State.Disputed) revert InvalidState(uint8(State.Disputed), uint8(d.state));
    if (releaseToSeller) {
        pendingWithdrawals[d.seller] += d.amount;
    } else {
        pendingWithdrawals[d.buyer] += d.amount;
    }
    delete deals[dealId];
    emit Resolved(dealId, releaseToSeller);
}

// --- Withdraw + Fallback/Recieve

function withdraw() external nonReentrant {
    uint256 amt = pendingWithdrawals[msg.sender];
    if (amt == 0) revert NoFunds();
    // effects first
    pendingWithdrawals[msg.sender] = 0;
    // interaction last
    (bool ok, ) = msg.sender.call{ value: amt }("");
    require(ok, "transfer failed");
    emit Withdraw(msg.sender, amt);
}

receive() external payable { revert EtherNotAccepted(); }
fallback() external payable { revert EtherNotAccepted(); }
    
}