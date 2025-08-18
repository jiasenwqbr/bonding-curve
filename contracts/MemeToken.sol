// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol"; // 或 OpenZeppelin ERC20

contract MemeToken is ERC20 {
    address public pool;          // 池子拥有铸币权（或初始供给持有者）
    bool    public mintLocked;

    constructor(string memory n, string memory s)
        ERC20(n, s) {}

    modifier onlyPool() { require(msg.sender == pool, "not pool"); _; }

    function setPool(address p) external {
        require(pool == address(0), "pool set");
        pool = p;
    }

    function mint(address to, uint256 amt) external onlyPool {
        require(!mintLocked, "mint locked");
        _mint(to, amt);
    }

    function lockMint() external onlyPool {
        mintLocked = true;
    }
}