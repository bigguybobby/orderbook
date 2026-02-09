// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "../src/Orderbook.sol";

contract MockToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    function mint(address to, uint256 a) external { balanceOf[to] += a; }
    function approve(address s, uint256 a) external returns (bool) { allowance[msg.sender][s] = a; return true; }
    function transfer(address to, uint256 a) external returns (bool) {
        require(balanceOf[msg.sender] >= a); balanceOf[msg.sender] -= a; balanceOf[to] += a; return true;
    }
    function transferFrom(address f, address t, uint256 a) external returns (bool) {
        require(balanceOf[f] >= a && allowance[f][msg.sender] >= a);
        allowance[f][msg.sender] -= a; balanceOf[f] -= a; balanceOf[t] += a; return true;
    }
}

contract OrderbookTest is Test {
    Orderbook ob;
    MockToken base;
    MockToken quote;
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address admin;

    uint256 constant PRICE = 2000e18; // 2000 quote per base

    function setUp() public {
        admin = address(this);
        base = new MockToken();
        quote = new MockToken();
        ob = new Orderbook(address(base), address(quote), 100); // 1% fee

        base.mint(alice, 100e18);
        base.mint(bob, 100e18);
        quote.mint(alice, 500_000e18);
        quote.mint(bob, 500_000e18);

        vm.prank(alice); base.approve(address(ob), type(uint256).max);
        vm.prank(alice); quote.approve(address(ob), type(uint256).max);
        vm.prank(bob); base.approve(address(ob), type(uint256).max);
        vm.prank(bob); quote.approve(address(ob), type(uint256).max);
    }

    // ─── Constructor ─────────────────────────────────────────────────
    function test_constructor() public view { assertEq(ob.feeBps(), 100); }
    function test_constructor_zeroToken() public { vm.expectRevert("zero token"); new Orderbook(address(0), address(quote), 0); }
    function test_constructor_highFee() public { vm.expectRevert("fee too high"); new Orderbook(address(base), address(quote), 501); }

    // ─── Place Buy ───────────────────────────────────────────────────
    function test_placeBuy() public {
        vm.prank(alice);
        uint256 id = ob.placeBuyOrder(PRICE, 10e18); // wants 10 base at 2000 each = 20000 quote
        assertEq(id, 0);
        (address maker, bool isBuy, uint256 price, uint256 amount,,) = ob.orders(0);
        assertEq(maker, alice);
        assertTrue(isBuy);
        assertEq(price, PRICE);
        assertEq(amount, 10e18);
    }
    function test_placeBuy_zero() public { vm.prank(alice); vm.expectRevert("zero value"); ob.placeBuyOrder(0, 10e18); }

    // ─── Place Sell ──────────────────────────────────────────────────
    function test_placeSell() public {
        vm.prank(alice);
        uint256 id = ob.placeSellOrder(PRICE, 5e18);
        assertEq(id, 0);
    }
    function test_placeSell_zero() public { vm.prank(alice); vm.expectRevert("zero value"); ob.placeSellOrder(PRICE, 0); }

    // ─── Fill Buy Order ──────────────────────────────────────────────
    function test_fillBuyOrder() public {
        vm.prank(alice); ob.placeBuyOrder(PRICE, 10e18);
        // Bob fills — sells 5 base to alice
        vm.prank(bob); ob.fillOrder(0, 5e18);
        (, , , uint256 remaining, uint256 filled,) = ob.orders(0);
        assertEq(remaining, 5e18);
        assertEq(filled, 5e18);
    }

    // ─── Fill Sell Order ─────────────────────────────────────────────
    function test_fillSellOrder() public {
        vm.prank(alice); ob.placeSellOrder(PRICE, 10e18);
        // Bob fills — buys 3 base from alice
        vm.prank(bob); ob.fillOrder(0, 3e18);
        (, , , uint256 remaining, uint256 filled,) = ob.orders(0);
        assertEq(remaining, 7e18);
        assertEq(filled, 3e18);
    }

    function test_fill_exceedsRemaining() public {
        vm.prank(alice); ob.placeSellOrder(PRICE, 5e18);
        vm.prank(bob); vm.expectRevert("exceeds remaining"); ob.fillOrder(0, 6e18);
    }

    function test_fill_cancelled() public {
        vm.prank(alice); ob.placeSellOrder(PRICE, 5e18);
        vm.prank(alice); ob.cancelOrder(0);
        vm.prank(bob); vm.expectRevert("cancelled"); ob.fillOrder(0, 1e18);
    }

    function test_fill_zero() public {
        vm.prank(alice); ob.placeSellOrder(PRICE, 5e18);
        vm.prank(bob); vm.expectRevert("zero amount"); ob.fillOrder(0, 0);
    }

    // ─── Cancel ──────────────────────────────────────────────────────
    function test_cancelBuy() public {
        vm.prank(alice); ob.placeBuyOrder(PRICE, 10e18);
        uint256 bal = quote.balanceOf(alice);
        vm.prank(alice); ob.cancelOrder(0);
        assertEq(quote.balanceOf(alice), bal + 20000e18);
    }

    function test_cancelSell() public {
        vm.prank(alice); ob.placeSellOrder(PRICE, 5e18);
        uint256 bal = base.balanceOf(alice);
        vm.prank(alice); ob.cancelOrder(0);
        assertEq(base.balanceOf(alice), bal + 5e18);
    }

    function test_cancel_notMaker() public { vm.prank(alice); ob.placeSellOrder(PRICE, 5e18); vm.prank(bob); vm.expectRevert("not maker"); ob.cancelOrder(0); }
    function test_cancel_alreadyCancelled() public {
        vm.prank(alice); ob.placeSellOrder(PRICE, 5e18);
        vm.prank(alice); ob.cancelOrder(0);
        vm.prank(alice); vm.expectRevert("already cancelled"); ob.cancelOrder(0);
    }

    // ─── Fees ────────────────────────────────────────────────────────
    function test_fees() public {
        vm.prank(alice); ob.placeSellOrder(PRICE, 10e18);
        vm.prank(bob); ob.fillOrder(0, 10e18);
        assertTrue(ob.feesBase() > 0);
        assertTrue(ob.feesQuote() > 0);
    }

    function test_withdrawFees() public {
        vm.prank(alice); ob.placeSellOrder(PRICE, 10e18);
        vm.prank(bob); ob.fillOrder(0, 10e18);
        ob.withdrawFees();
        assertEq(ob.feesBase(), 0);
        assertEq(ob.feesQuote(), 0);
    }

    function test_withdrawFees_none() public { vm.expectRevert("no fees"); ob.withdrawFees(); }
}
