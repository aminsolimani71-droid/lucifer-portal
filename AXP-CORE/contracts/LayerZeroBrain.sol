// SPDX-License-Identifier: MIT
pragma solidity ^0.8.17;

contract LayerZeroBrain {
    struct Message {
        address signer;
        uint8 layer; // 1,2,3
        bytes32 msgHash;
        uint256 timestamp;
    }

    mapping(bytes32 => Message) public messages;
    event MessageStored(bytes32 indexed msgHash, address indexed signer, uint8 layer, uint256 ts);

    // store a message hash with layer id
    function storeMessage(bytes32 msgHash, uint8 layer) external {
        require(messages[msgHash].timestamp == 0, "exists");
        messages[msgHash] = Message({ signer: msg.sender, layer: layer, msgHash: msgHash, timestamp: block.timestamp });
        emit MessageStored(msgHash, msg.sender, layer, block.timestamp);
    }

    // existence helper
    function messageExists(bytes32 msgHash) external view returns (bool) {
        return messages[msgHash].timestamp != 0;
    }

    function getMessageSigner(bytes32 msgHash) external view returns (address) {
        return messages[msgHash].signer;
    }

    function getMessageLayer(bytes32 msgHash) external view returns (uint8) {
        return messages[msgHash].layer;
    }
}
