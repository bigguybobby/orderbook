// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @title Orderbook — On-chain limit order book for ERC20 pairs
interface IERC20 {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
}

contract Orderbook {
    struct Order {
        address maker;
        bool isBuy;       // true=buy baseToken, false=sell baseToken
        uint256 price;    // quoteToken per baseToken (18 decimals)
        uint256 amount;   // baseToken amount remaining
        uint256 filled;
        bool cancelled;
    }

    IERC20 public immutable baseToken;
    IERC20 public immutable quoteToken;
    uint256 public orderCount;
    mapping(uint256 => Order) public orders;
    uint256 public feeBps;
    address public owner;
    uint256 public feesBase;
    uint256 public feesQuote;

    event OrderPlaced(uint256 indexed id, address indexed maker, bool isBuy, uint256 price, uint256 amount);
    event OrderFilled(uint256 indexed id, address indexed taker, uint256 amount, uint256 cost);
    event OrderCancelled(uint256 indexed id);

    modifier onlyOwner() { require(msg.sender == owner, "not owner"); _; }

    constructor(address _base, address _quote, uint256 _feeBps) {
        require(_base != address(0) && _quote != address(0), "zero token");
        require(_feeBps <= 500, "fee too high");
        baseToken = IERC20(_base);
        quoteToken = IERC20(_quote);
        feeBps = _feeBps;
        owner = msg.sender;
    }

    function placeBuyOrder(uint256 _price, uint256 _amount) external returns (uint256 id) {
        require(_price > 0 && _amount > 0, "zero value");
        uint256 cost = (_price * _amount) / 1e18;
        require(quoteToken.transferFrom(msg.sender, address(this), cost), "deposit failed");

        id = orderCount++;
        orders[id] = Order(msg.sender, true, _price, _amount, 0, false);
        emit OrderPlaced(id, msg.sender, true, _price, _amount);
    }

    function placeSellOrder(uint256 _price, uint256 _amount) external returns (uint256 id) {
        require(_price > 0 && _amount > 0, "zero value");
        require(baseToken.transferFrom(msg.sender, address(this), _amount), "deposit failed");

        id = orderCount++;
        orders[id] = Order(msg.sender, false, _price, _amount, 0, false);
        emit OrderPlaced(id, msg.sender, false, _price, _amount);
    }

    function fillOrder(uint256 _orderId, uint256 _amount) external {
        Order storage o = orders[_orderId];
        require(!o.cancelled, "cancelled");
        require(_amount > 0, "zero amount");
        require(_amount <= o.amount, "exceeds remaining");

        uint256 cost = (o.price * _amount) / 1e18;
        uint256 baseFee = (_amount * feeBps) / 10000;
        uint256 quoteFee = (cost * feeBps) / 10000;

        if (o.isBuy) {
            // Taker sells base, gets quote
            require(baseToken.transferFrom(msg.sender, address(this), _amount), "base deposit failed");
            require(quoteToken.transfer(msg.sender, cost - quoteFee), "quote payout failed");
            require(baseToken.transfer(o.maker, _amount - baseFee), "base payout failed");
            feesBase += baseFee;
            feesQuote += quoteFee;
        } else {
            // Taker buys base, pays quote
            require(quoteToken.transferFrom(msg.sender, address(this), cost), "quote deposit failed");
            require(baseToken.transfer(msg.sender, _amount - baseFee), "base payout failed");
            require(quoteToken.transfer(o.maker, cost - quoteFee), "quote payout failed");
            feesBase += baseFee;
            feesQuote += quoteFee;
        }

        o.amount -= _amount;
        o.filled += _amount;
        emit OrderFilled(_orderId, msg.sender, _amount, cost);
    }

    function cancelOrder(uint256 _orderId) external {
        Order storage o = orders[_orderId];
        require(msg.sender == o.maker, "not maker");
        require(!o.cancelled, "already cancelled");
        require(o.amount > 0, "fully filled");

        o.cancelled = true;

        if (o.isBuy) {
            uint256 refund = (o.price * o.amount) / 1e18;
            require(quoteToken.transfer(o.maker, refund), "refund failed");
        } else {
            require(baseToken.transfer(o.maker, o.amount), "refund failed");
        }
        emit OrderCancelled(_orderId);
    }

    function withdrawFees() external onlyOwner {
        uint256 fb = feesBase; uint256 fq = feesQuote;
        require(fb > 0 || fq > 0, "no fees");
        feesBase = 0; feesQuote = 0;
        if (fb > 0) baseToken.transfer(owner, fb);
        if (fq > 0) quoteToken.transfer(owner, fq);
    }
}
