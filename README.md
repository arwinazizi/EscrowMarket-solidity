Simple escrow market place screated and deployed on the Ethereum sepolia testnet network.

ETH sepolia verified contract: 

https://sepolia.etherscan.io/address/0x810fd2a558A4F927D6F9904417617E6C981E9506#code 

- Seller creates a listing
- Buyer starts deal by paying price
- Seller marks shipped
- Buyer confirms delivered (or disputes)
- Funds released to seller or refunded to buyer

"ADMIN" can resolve disputes by choosing to release funds to seller or refund buyer.

Tests: Tests cover happy flows, negative paths(wring role, wrong state, wrong price), disputes, ETH handling and reentrancy. Coverage >  90%.

Here are 3 concrete gas optimizations / security measures I implemented in the Escrow Market smart contract with the "what & why".

1) Custom errors (instead of revert strings)

what: error NotSeller(); error InvalidState(uint8 expected, uint8 actual);
why: Reverts encode a 4-byte selector(+ compact args) instead of long strings which means smaller bytecode and cheaper reverts = cheaper gas fees.

2) Storage packing in {Deal}

what: uint128 amount; uint64 createdAt; State state; packed togheter.
why: Because these types are smaller than 32 bytes, Solidity can pack them into one slot instead of spreading them across multiple slots. This means fewer storage writes, which lowers the gas cost (each extra slot written costs ~20,000 gas). 

3) Immutable admin

what: address public immutable ADMIN;
why: when admin is immutable, its stored in bytecode, not storage -> cheaper reads plus it cannot be changed -> safety. This makes every OnlyAdmin checks cost less.


How to run locally:

forge install
forge build
forge test -vv
forge coverage


