// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Label} from "./libraries/Label.sol";

contract LpRecords {
    error AlreadyClaimed();
    error LabelTaken();
    error BadKey();

    event Claimed(address indexed lp, string label);
    event DataChanged(address indexed lp, string key);

    string public constant APPETITE = "colosseo.appetite";

    mapping(address => string) public labelOf;
    mapping(string => address) public lpOf;
    mapping(address => mapping(string => bytes)) internal datas;

    function claim(string calldata label) external {
        if (bytes(labelOf[msg.sender]).length != 0) revert AlreadyClaimed();
        Label.check(label);
        if (lpOf[label] != address(0)) revert LabelTaken();
        lpOf[label] = msg.sender;
        labelOf[msg.sender] = label;
        emit Claimed(msg.sender, label);
    }

    function setData(string calldata key, bytes calldata value) external {
        if (keccak256(bytes(key)) != keccak256(bytes(APPETITE))) revert BadKey();
        datas[msg.sender][key] = value;
        emit DataChanged(msg.sender, key);
    }

    function data(address lp, string calldata key) external view returns (bytes memory) {
        return datas[lp][key];
    }
}
