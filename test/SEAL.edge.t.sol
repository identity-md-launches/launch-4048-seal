// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {SEAL} from "../src/SEAL.sol";
import {Base, Cheats} from "./utils/Cheats.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";

/// @dev Deploys and distributes in one call, as the launch factory does in one transaction.
contract OneTransactionFactory {
    function launch(bytes32 salt, address distributor, address pool, address requester, uint256 poolShare)
        external
        returns (SEAL token)
    {
        token = new SEAL{salt: salt}();
        uint256 supply = token.totalSupply();
        require(token.balanceOf(address(this)) == supply, "supply not minted to the factory");
        uint256 swarm = supply / 10;
        require(token.transfer(distributor, swarm), "swarm");
        require(token.transfer(pool, poolShare), "pool");
        require(token.transfer(requester, supply - swarm - poolShare), "requester");
    }

    function call(address target, bytes calldata data) external returns (bool ok) {
        (ok,) = target.call(data);
    }
}

/// @notice Inputs and callers the ordinary-use suite in SEAL.t.sol leaves out: the ends of every
///         range, callers without rights, calls the token should not answer, and the launch itself.
contract SEALEdgeTest is Base {
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);
    address private constant CAROL = address(0xCA401);
    address private constant DISTRIBUTOR = address(0xD157);
    address private constant POOL = address(0xB001);
    address private constant REQUESTER = address(0x4E9);

    SEAL private token;

    function setUp() public {
        token = new SEAL();
    }

    // ---------------------------------------------------------------- deployment

    /// @dev The mint goes to the contract that runs the constructor, never to the wallet behind it.
    function test_launchInOneCallMintsToTheFactoryAndNotToTheWallet() public {
        OneTransactionFactory factory = new OneTransactionFactory();
        vm.prank(ALICE, ALICE);
        SEAL launched = factory.launch(keccak256("launch"), DISTRIBUTOR, POOL, REQUESTER, SUPPLY / 10 * 8);

        vm.assertEq(launched.balanceOf(DISTRIBUTOR), 100_000_000e18, "swarm share");
        vm.assertEq(launched.balanceOf(POOL), 800_000_000e18, "pool share");
        vm.assertEq(launched.balanceOf(REQUESTER), 100_000_000e18, "requester share");
        vm.assertEq(launched.balanceOf(address(factory)), 0, "factory kept something");
        vm.assertEq(launched.balanceOf(ALICE), 0, "the wallet was minted to");
        vm.assertEq(launched.totalSupply(), SUPPLY, "supply");
    }

    /// @dev Any pool share the economics may set moves exactly, down to one unit and to nothing.
    function testFuzz_launchMovesExactAmountsForAnyPoolShare(uint256 poolShare) public {
        poolShare = bound(poolShare, 0, SUPPLY / 10 * 9);
        OneTransactionFactory factory = new OneTransactionFactory();
        SEAL launched = factory.launch(bytes32(0), DISTRIBUTOR, POOL, REQUESTER, poolShare);
        vm.assertEq(launched.balanceOf(DISTRIBUTOR), 100_000_000e18, "swarm share");
        vm.assertEq(launched.balanceOf(POOL), poolShare, "pool share");
        vm.assertEq(launched.balanceOf(REQUESTER), 900_000_000e18 - poolShare, "requester share");
        vm.assertEq(launched.balanceOf(address(factory)), 0, "factory kept something");
    }

    /// @dev Every claimant is paid whole and only the division's dust stays: no claim is shorted.
    function testFuzz_everySwarmClaimIsPaidWhole(uint256 seats) public {
        seats = bound(seats, 1, 60);
        uint256 swarm = SUPPLY / 10;
        uint256 each = swarm / seats;
        token.transfer(DISTRIBUTOR, swarm);
        for (uint256 i; i < seats; ++i) {
            address seat = address(uint160(0x5EA70000 + i));
            vm.prank(DISTRIBUTOR);
            vm.assertTrue(token.transfer(seat, each), "claim returned false");
            vm.assertEq(token.balanceOf(seat), each, "claim arrived short");
        }
        vm.assertEq(token.balanceOf(DISTRIBUTOR), swarm % seats, "distributor holds more or less than the dust");
    }

    function test_constructorRefusesEther() public {
        vm.deal(address(this), 1 ether);
        bytes memory code = type(SEAL).creationCode;
        address made;
        assembly ("memory-safe") {
            made := create(1, add(code, 32), mload(code))
        }
        vm.assertEq(made, address(0), "a deployment carrying ETH would strand it");
        // The same code without the wei deploys, so it is the value that was refused.
        assembly ("memory-safe") {
            made := create(0, add(code, 32), mload(code))
        }
        vm.assertEq(SEAL(made).balanceOf(address(this)), SUPPLY, "control deployment");
    }

    function test_twoDeploymentsShareNothing() public {
        SEAL other = new SEAL();
        token.transfer(ALICE, 5);
        token.approve(BOB, 7);
        vm.assertEq(other.balanceOf(ALICE), 0, "balance leaked");
        vm.assertEq(other.allowance(address(this), BOB), 0, "allowance leaked");
        vm.assertEq(other.balanceOf(address(this)), SUPPLY, "supply leaked");
    }

    // ---------------------------------------------------------------- what the token answers to

    /// @dev The dispatcher compares the selector with each function it has. Exactly the nine ERC-20
    ///      functions are there, so there is no owner, mint, burn, pause, fee or freeze under any name.
    function test_onlyTheNineERC20FunctionsAreCallable() public view {
        bytes4[9] memory expected = [
            IERC20.totalSupply.selector,
            IERC20.balanceOf.selector,
            IERC20.transfer.selector,
            IERC20.allowance.selector,
            IERC20.approve.selector,
            IERC20.transferFrom.selector,
            bytes4(keccak256("name()")),
            bytes4(keccak256("symbol()")),
            bytes4(keccak256("decimals()"))
        ];
        bytes memory code = address(token).code;
        bool[9] memory seen;
        uint256 count;
        for (uint256 i; i < code.length; ++i) {
            uint8 op = uint8(code[i]);
            if (op < 0x60 || op > 0x7F) continue;
            uint256 size = op - 0x5F;
            // PUSH3 or PUSH4, then EQ: a selector (one with a leading zero byte takes PUSH3).
            if ((size == 3 || size == 4) && i + size + 1 < code.length && uint8(code[i + size + 1]) == 0x14) {
                uint32 value;
                for (uint256 j = 1; j <= size; ++j) {
                    value = (value << 8) | uint8(code[i + j]);
                }
                bool known;
                for (uint256 k; k < 9; ++k) {
                    if (uint32(expected[k]) == value) known = seen[k] = true;
                }
                vm.assertTrue(known, "the token answers a selector outside ERC-20");
                ++count;
            }
            i += size;
        }
        vm.assertEq(count, 9, "selectors in the dispatcher");
        for (uint256 k; k < 9; ++k) {
            vm.assertTrue(seen[k], "an ERC-20 function is missing");
        }
    }

    /// @dev No instruction reads the gas left or calls out, so nothing can be skipped at a wallet's
    ///      gas, no recipient is called back, and no other code runs in the token's storage.
    function test_codeNeverReadsGasLeftOrCallsOut() public view {
        bytes memory code = address(token).code;
        vm.assertGt(code.length, 0, "no code");
        bool reachable = true;
        for (uint256 i; i < code.length; ++i) {
            uint8 op = uint8(code[i]);
            if (op == 0x5B) reachable = true;
            if (op >= 0x60 && op <= 0x7F) {
                i += op - 0x5F;
                continue;
            }
            if (!reachable) continue;
            vm.assertFalse(op == 0x5A, "GAS");
            vm.assertFalse(op == 0xF0 || op == 0xF5, "CREATE or CREATE2");
            vm.assertFalse(op == 0xF1 || op == 0xFA, "CALL or STATICCALL");
            vm.assertFalse(op == 0xF2 || op == 0xF4, "CALLCODE or DELEGATECALL");
            vm.assertFalse(op == 0xFF, "SELFDESTRUCT");
            // STOP, JUMP, RETURN, REVERT and INVALID end a path; what follows is data until a JUMPDEST.
            if (op == 0x00 || op == 0x56 || op == 0xF3 || op == 0xFD || op == 0xFE) reachable = false;
        }
    }

    function testFuzz_unknownSelectorsRevertForAnyCaller(address caller, bytes4 selector, uint256 a, uint256 b) public {
        if (_isERC20(selector)) return;
        vm.prank(caller);
        (bool ok,) = address(token).call(abi.encodeWithSelector(selector, a, b));
        vm.assertFalse(ok, "answered an unknown selector");
        vm.assertEq(token.totalSupply(), SUPPLY, "supply");
        vm.assertEq(token.balanceOf(address(this)), SUPPLY, "deployer balance");
    }

    /// @dev Named admin calls with well-formed arguments, from the deployer, which is who a token
    ///      would trust, and from a stranger; the holder is untouched and can still transfer.
    function test_noAdministrativeCallWorksForDeployerOrStranger() public {
        token.transfer(ALICE, 1_000e18);
        bytes[] memory calls = new bytes[](16);
        calls[0] = abi.encodeWithSignature("mint(address,uint256)", BOB, 1);
        calls[1] = abi.encodeWithSignature("mint(uint256)", 1);
        calls[2] = abi.encodeWithSignature("burn(uint256)", 1);
        calls[3] = abi.encodeWithSignature("burn(address,uint256)", ALICE, 1);
        calls[4] = abi.encodeWithSignature("burnFrom(address,uint256)", ALICE, 1);
        calls[5] = abi.encodeWithSignature("owner()");
        calls[6] = abi.encodeWithSignature("transferOwnership(address)", BOB);
        calls[7] = abi.encodeWithSignature("pause()");
        calls[8] = abi.encodeWithSignature("setTransfersEnabled(bool)", false);
        calls[9] = abi.encodeWithSignature("blacklist(address)", ALICE);
        calls[10] = abi.encodeWithSignature("freeze(address)", ALICE);
        calls[11] = abi.encodeWithSignature("seize(address)", ALICE);
        calls[12] = abi.encodeWithSignature("setFee(uint256)", 1);
        calls[13] = abi.encodeWithSignature("initialize(address)", BOB);
        calls[14] = abi.encodeWithSignature("upgradeTo(address)", BOB);
        calls[15] = abi.encodeWithSignature("grantRole(bytes32,address)", bytes32(0), BOB);
        for (uint256 i; i < calls.length; ++i) {
            (bool ok,) = address(token).call(calls[i]);
            vm.assertFalse(ok, "answered the deployer");
            vm.prank(BOB);
            (ok,) = address(token).call(calls[i]);
            vm.assertFalse(ok, "answered a stranger");
        }
        vm.assertEq(token.totalSupply(), SUPPLY, "supply");
        vm.assertEq(token.balanceOf(BOB), 0, "stranger gained");
        vm.prank(ALICE);
        vm.assertTrue(token.transfer(CAROL, 1_000e18), "holder frozen");
        vm.assertEq(token.balanceOf(CAROL), 1_000e18, "holder's transfer arrived short");
    }

    function test_refusesEtherAndEmptyOrTruncatedCalls() public {
        vm.deal(address(this), 1 ether);
        (bool ok,) = address(token).call{value: 1}("");
        vm.assertFalse(ok, "took plain ETH");
        (ok,) = address(token).call{value: 1}(abi.encodeCall(token.transfer, (ALICE, 1)));
        vm.assertFalse(ok, "took ETH with a transfer");
        (ok,) = address(token).call("");
        vm.assertFalse(ok, "answered empty calldata");
        (ok,) = address(token).call(hex"a9059c");
        vm.assertFalse(ok, "answered three bytes");
        (ok,) = address(token).call(abi.encodeWithSelector(token.transfer.selector, ALICE));
        vm.assertFalse(ok, "transfer without an amount");
        // Dirty upper bits must not be truncated into somebody's address.
        (ok,) = address(token)
            .call(abi.encodeWithSelector(token.transfer.selector, uint256(uint160(ALICE)) | (1 << 160), uint256(1)));
        vm.assertFalse(ok, "accepted a malformed address");
        vm.assertEq(address(token).balance, 0, "ETH stranded");
        vm.assertEq(token.balanceOf(ALICE), 0, "tokens moved");
        vm.assertEq(token.balanceOf(address(this)), SUPPLY, "deployer balance");
    }

    // ---------------------------------------------------------------- transfer

    /// @dev Exact delivery between any two accounts: no fee, burn, limit or favoured address, and one
    ///      Transfer event that says the same.
    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_transferIsExactBetweenAnyTwoAccounts(address from, address to, uint256 held, uint256 amount)
        public
    {
        if (from == address(0)) from = ALICE;
        if (to == address(0)) to = BOB;
        held = bound(held, 0, SUPPLY);
        amount = bound(amount, 0, held);
        token.transfer(from, held);
        uint256 fromBefore = token.balanceOf(from);
        uint256 toBefore = token.balanceOf(to);

        vm.recordLogs();
        vm.prank(from);
        vm.assertTrue(token.transfer(to, amount), "returned false");
        _assertOnlyTransferLog(from, to, amount);

        if (from == to) {
            vm.assertEq(token.balanceOf(from), fromBefore, "a self-transfer changed the balance");
        } else {
            vm.assertEq(token.balanceOf(from), fromBefore - amount, "sender");
            vm.assertEq(token.balanceOf(to), toBefore + amount, "recipient");
        }
        vm.assertEq(token.totalSupply(), SUPPLY, "supply");
    }

    /// @dev Anything above the balance, up to the maximum, reverts, to oneself as to anyone else.
    function testFuzz_transferAboveBalanceReverts(uint256 held, uint256 amount, bool toSelf) public {
        held = bound(held, 0, SUPPLY);
        amount = bound(amount, held + 1, type(uint256).max);
        token.transfer(ALICE, held);
        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, ALICE, held, amount));
        vm.prank(ALICE);
        token.transfer(toSelf ? ALICE : BOB, amount);
        vm.assertEq(token.balanceOf(ALICE), held, "sender");
        vm.assertEq(token.balanceOf(BOB), 0, "recipient");
    }

    function test_transferAtTheEdges() public {
        // An empty account has nothing, not even one unit, and the maximum does not wrap.
        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, ALICE, 0, 1));
        vm.prank(ALICE);
        token.transfer(BOB, 1);
        vm.expectRevert(
            abi.encodeWithSelector(
                IERC20Errors.ERC20InsufficientBalance.selector, address(this), SUPPLY, type(uint256).max
            )
        );
        token.transfer(BOB, type(uint256).max);

        token.transfer(ALICE, 1);
        vm.assertEq(token.balanceOf(ALICE), 1, "one unit");
        vm.assertEq(token.balanceOf(address(this)), SUPPLY - 1, "all but one unit");

        // The same transfer twice: the second has nothing left to send.
        vm.prank(ALICE);
        token.transfer(BOB, 1);
        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, ALICE, 0, 1));
        vm.prank(ALICE);
        token.transfer(BOB, 1);
        vm.assertEq(token.balanceOf(BOB), 1, "paid twice");
    }

    /// @dev The zero address can neither receive nor stand in for a burn, at zero as at any amount.
    function testFuzz_zeroAddressNeverReceives(uint256 amount) public {
        bytes memory reason = abi.encodeWithSelector(IERC20Errors.ERC20InvalidReceiver.selector, address(0));
        vm.expectRevert(reason);
        token.transfer(address(0), amount);

        token.approve(BOB, type(uint256).max);
        vm.expectRevert(reason);
        vm.prank(BOB);
        token.transferFrom(address(this), address(0), amount);

        vm.assertEq(token.balanceOf(address(0)), 0, "zero address holds tokens");
        vm.assertEq(token.totalSupply(), SUPPLY, "supply");
    }

    // ---------------------------------------------------------------- approve and transferFrom

    /// @dev An approval may exceed the balance and the supply, replaces the last, and moves nothing.
    function testFuzz_approveReplacesAndMovesNothing(address spender, uint256 first, uint256 second) public {
        if (spender == address(0)) spender = BOB;
        vm.assertTrue(token.approve(spender, first), "returned false");
        vm.assertEq(token.allowance(address(this), spender), first, "first approval");

        vm.recordLogs();
        token.approve(spender, second);
        Cheats.Log[] memory logs = vm.getRecordedLogs();
        vm.assertEq(logs.length, 1, "one event");
        vm.assertEq(logs[0].topics[0], IERC20.Approval.selector, "Approval");
        vm.assertEq(logs[0].topics[1], _topic(address(this)), "owner");
        vm.assertEq(logs[0].topics[2], _topic(spender), "spender");
        vm.assertEq(abi.decode(logs[0].data, (uint256)), second, "value");

        vm.assertEq(token.allowance(address(this), spender), second, "replaced, not added");
        vm.assertEq(token.balanceOf(address(this)), SUPPLY, "approving moved tokens");
    }

    /// @dev One approval serves one owner and one spender, in one direction.
    function test_allowanceServesOnlyItsOwnerAndSpender() public {
        token.transfer(ALICE, 100);
        token.transfer(BOB, 100);
        token.transfer(CAROL, 100);
        vm.prank(ALICE);
        token.approve(BOB, 100);

        _expectNoAllowance(CAROL);
        vm.prank(CAROL); // another spender
        token.transferFrom(ALICE, CAROL, 1);
        _expectNoAllowance(BOB);
        vm.prank(BOB); // another owner
        token.transferFrom(CAROL, BOB, 1);
        _expectNoAllowance(ALICE);
        vm.prank(ALICE); // the other direction
        token.transferFrom(BOB, ALICE, 1);
        _expectNoAllowance(address(this)); // the deployer has no standing right
        token.transferFrom(ALICE, address(this), 1);

        vm.prank(BOB);
        vm.assertTrue(token.transferFrom(ALICE, CAROL, 100), "the approved spender");
        vm.assertEq(token.balanceOf(CAROL), 200, "delivered");
        vm.assertEq(token.balanceOf(BOB), 100, "the spender's own balance was used");
    }

    /// @dev Owning the tokens is not an approval: moving one's own by transferFrom needs one too.
    function test_ownerNeedsAnAllowanceForTransferFrom() public {
        _expectNoAllowance(address(this));
        token.transferFrom(address(this), ALICE, 1);
        token.approve(address(this), 1);
        vm.assertTrue(token.transferFrom(address(this), ALICE, 1), "after approving oneself");
        vm.assertEq(token.allowance(address(this), address(this)), 0, "allowance not used");
        vm.assertEq(token.balanceOf(ALICE), 1, "delivered");
    }

    /// @dev Only the exact maximum is unlimited. One below it is a number like any other.
    function test_onlyTheExactMaximumIsUnlimited() public {
        token.approve(BOB, type(uint256).max - 1);
        vm.prank(BOB);
        token.transferFrom(address(this), ALICE, 10);
        vm.assertEq(token.allowance(address(this), BOB), type(uint256).max - 11, "just below the maximum");

        token.approve(BOB, type(uint256).max);
        vm.prank(BOB);
        token.transferFrom(address(this), ALICE, 10);
        vm.assertEq(token.allowance(address(this), BOB), type(uint256).max, "the maximum");
    }

    /// @dev An unlimited allowance is still limited by the balance.
    function testFuzz_unlimitedAllowanceCannotOverdraw(uint256 held, uint256 amount) public {
        held = bound(held, 0, SUPPLY);
        amount = bound(amount, held + 1, type(uint256).max);
        token.transfer(ALICE, held);
        vm.prank(ALICE);
        token.approve(BOB, type(uint256).max);
        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, ALICE, held, amount));
        vm.prank(BOB);
        token.transferFrom(ALICE, BOB, amount);
        vm.assertEq(token.balanceOf(ALICE), held, "owner");
        vm.assertEq(token.balanceOf(BOB), 0, "spender");
    }

    /// @dev Spending in two parts takes the allowance to zero and not one unit further.
    function testFuzz_allowanceIsSpentOnceAcrossTwoCalls(uint256 allowed, uint256 part) public {
        allowed = bound(allowed, 1, SUPPLY - 1);
        part = bound(part, 0, allowed);
        token.approve(BOB, allowed);
        vm.startPrank(BOB);
        token.transferFrom(address(this), CAROL, part);
        vm.assertEq(token.allowance(address(this), BOB), allowed - part, "after the first part");
        vm.recordLogs();
        token.transferFrom(address(this), CAROL, allowed - part);
        vm.stopPrank();
        _assertOnlyTransferLog(address(this), CAROL, allowed - part);

        _expectNoAllowance(BOB);
        vm.prank(BOB);
        token.transferFrom(address(this), CAROL, 1);
        vm.assertEq(token.balanceOf(CAROL), allowed, "more was taken than approved");
        vm.assertEq(token.balanceOf(address(this)), SUPPLY - allowed, "owner");
    }

    /// @dev Moving an owner's tokens back to the owner changes no balance but does use the allowance.
    function test_transferFromBackToTheOwnerUsesTheAllowance() public {
        token.approve(BOB, 10);
        vm.prank(BOB);
        token.transferFrom(address(this), address(this), 10);
        vm.assertEq(token.balanceOf(address(this)), SUPPLY, "balance");
        vm.assertEq(token.allowance(address(this), BOB), 0, "allowance");
    }

    /// @dev The zero address cannot be drawn on, even for nothing.
    function test_transferFromZeroAddressReverts() public {
        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InvalidApprover.selector, address(0)));
        vm.prank(BOB);
        token.transferFrom(address(0), BOB, 0);
        _expectNoAllowance(BOB);
        vm.prank(BOB);
        token.transferFrom(address(0), BOB, 1);
    }

    /// @dev A stranger's zero-value transferFrom is allowed by ERC-20; it must move and grant nothing.
    function test_strangersZeroValueTransferFromChangesNothing() public {
        vm.prank(BOB);
        vm.assertTrue(token.transferFrom(address(this), CAROL, 0), "returned false");
        vm.assertEq(token.balanceOf(address(this)), SUPPLY, "owner");
        vm.assertEq(token.balanceOf(CAROL), 0, "recipient");
        vm.assertEq(token.allowance(address(this), BOB), 0, "allowance");
    }

    // ---------------------------------------------------------------- helpers

    function _expectNoAllowance(address spender) private {
        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, spender, 0, 1));
    }

    function _assertOnlyTransferLog(address from, address to, uint256 amount) private {
        Cheats.Log[] memory logs = vm.getRecordedLogs();
        vm.assertEq(logs.length, 1, "exactly one event");
        vm.assertEq(logs[0].emitter, address(token), "emitter");
        vm.assertEq(logs[0].topics.length, 3, "topics");
        vm.assertEq(logs[0].topics[0], IERC20.Transfer.selector, "Transfer");
        vm.assertEq(logs[0].topics[1], _topic(from), "from");
        vm.assertEq(logs[0].topics[2], _topic(to), "to");
        vm.assertEq(abi.decode(logs[0].data, (uint256)), amount, "value");
    }

    function _topic(address account) private pure returns (bytes32) {
        return bytes32(uint256(uint160(account)));
    }

    function _isERC20(bytes4 s) private pure returns (bool) {
        return s == IERC20.totalSupply.selector || s == IERC20.balanceOf.selector || s == IERC20.transfer.selector
            || s == IERC20.allowance.selector || s == IERC20.approve.selector || s == IERC20.transferFrom.selector
            || s == bytes4(keccak256("name()")) || s == bytes4(keccak256("symbol()"))
            || s == bytes4(keccak256("decimals()"));
    }
}
