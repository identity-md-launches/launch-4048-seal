// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @notice Fixed supply of one billion SEAL with 18 decimals.
contract SEAL is ERC20 {
    uint256 private constant WHOLE_TOKENS = 1_000_000_000;

    /// @dev The launch factory receives the only mint and handles distribution.
    constructor() ERC20("SEAL", "SEAL") {
        _mint(msg.sender, WHOLE_TOKENS * 10 ** decimals());
    }
}
