// SPDX-License-Identifier: MIT
pragma solidity ^0.8.17;

import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/utils/Address.sol";

contract AXPPortal {
    using SafeERC20 for IERC20;
    using Address for address payable;

    address public motherContract;
    address public operator;

    event Deposited(address indexed user, address indexed token, uint256 amount, bytes32 depositId);
    event WithdrawByMother(address indexed token, address indexed to, uint256 amount, bytes32 ref);
    event OperatorChanged(address oldOp, address newOp);

    modifier onlyMother() {
        require(msg.sender == motherContract, "only mother");
        _;
    }

    constructor(address _motherContract, address _operator) {
        motherContract = _motherContract;
        operator = _operator;
    }

    function setOperator(address newOp) external {
        require(msg.sender == operator || msg.sender == motherContract, "not allowed");
        address old = operator;
        operator = newOp;
        emit OperatorChanged(old, newOp);
    }

    function depositERC20(address token, uint256 amount) external {
        require(amount > 0, "zero");
        IERC20(token).safeTransferFrom(msg.sender, address(this), amount);
        bytes32 id = keccak256(abi.encodePacked(msg.sender, token, amount, block.timestamp));
        emit Deposited(msg.sender, token, amount, id);
    }

    receive() external payable {
        require(msg.value > 0, "zero");
        bytes32 id = keccak256(abi.encodePacked(msg.sender, address(0), msg.value, block.timestamp));
        emit Deposited(msg.sender, address(0), msg.value, id);
    }

    function withdrawByMother(address token, address to, uint256 amount, bytes32 ref) external onlyMother {
        require(amount > 0, "zero");
        if (token == address(0)) {
            payable(to).sendValue(amount);
        } else {
            IERC20(token).safeTransfer(to, amount);
        }
        emit WithdrawByMother(token, to, amount, ref);
    }
}
