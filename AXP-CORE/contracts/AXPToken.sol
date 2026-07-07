// SPDX-License-Identifier: MIT
pragma solidity ^0.8.17;

import "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import "@openzeppelin/contracts/access/Ownable.sol";

interface IMotherContract {
    function isRegisteredPortal(address portal) external view returns (bool);
}

contract AXPToken is ERC20, Ownable {
    uint256 public issuanceTime;
    uint256 public constant LISTING_DELAY = 12 * 365 days;
    address public motherContract; // set by owner after deploy

    mapping(address => bool) public whitelistedExchange;

    event MotherContractSet(address indexed mc);
    event ExchangeWhitelisted(address indexed ex, bool active);

    constructor(string memory name_, string memory symbol_, uint256 initialSupply) ERC20(name_, symbol_) {
        _mint(msg.sender, initialSupply);
        issuanceTime = block.timestamp;
    }

    function setMotherContract(address mc) external onlyOwner {
        motherContract = mc;
        emit MotherContractSet(mc);
    }

    function setWhitelistedExchange(address ex, bool active) external onlyOwner {
        whitelistedExchange[ex] = active;
        emit ExchangeWhitelisted(ex, active);
    }

    function _beforeTokenTransfer(address from, address to, uint256 amount) internal virtual override {
        super._beforeTokenTransfer(from, to, amount);

        // allow mint/burn
        if (from == address(0) || to == address(0)) return;
        // if motherContract not set, bootstrap phase: allow transfers
        if (motherContract == address(0)) return;

        // if listingDelay passed => allow everything
        if (block.timestamp >= issuanceTime + LISTING_DELAY) return;

        // allow whitelisted exchanges
        if (whitelistedExchange[from] || whitelistedExchange[to]) return;

        // allow registered portals (through motherContract)
        try IMotherContract(motherContract).isRegisteredPortal(from) returns (bool okFrom) {
            if (okFrom) return;
        } catch {}

        try IMotherContract(motherContract).isRegisteredPortal(to) returns (bool okTo) {
            if (okTo) return;
        } catch {}

        revert("AXP: transfer restricted until listing");
    }
}
