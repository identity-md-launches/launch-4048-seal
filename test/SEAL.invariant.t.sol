// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {SEAL} from "../src/SEAL.sol";
import {Base} from "./utils/Cheats.sol";
import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";

/// @notice Deploys the token, and so holds the supply as the factory does, then drives it from a
///         closed set of accounts. It keeps its own account of who sent, received and approved what.
/// @dev A revert inside a handler does not fail an invariant run by default, so nothing here relies on
///      one: every call is low level and anything unexpected is written to `violation`, which an
///      invariant reads.
contract SEALHandler is Base {
    SEAL public immutable token;

    /// @dev The first `SENDERS` accounts act. The last is the token itself, which only receives.
    uint256 public constant SENDERS = 6;
    uint256 public constant ACCOUNTS = 7;
    address[ACCOUNTS] public accounts;

    mapping(address => uint256) public received;
    mapping(address => uint256) public sent;
    mapping(address => mapping(address => uint256)) public approved;

    string public violation;
    uint256 public moved;
    uint256 public spent;
    uint256 public refused;

    constructor() {
        token = new SEAL();
        accounts = [
            address(this),
            address(0xD157),
            address(0xB001),
            address(0xA11CE),
            address(0xB0B),
            address(0xCA401),
            address(token)
        ];
        received[address(this)] = SUPPLY;
    }

    // ------------------------------------------------------------ calls that must work

    function transfer(uint256 fromSeed, uint256 toSeed, uint256 amount) external {
        address from = _sender(fromSeed);
        address to = _account(toSeed);
        amount = bound(amount, 0, token.balanceOf(from));
        _mustWork(from, abi.encodeCall(token.transfer, (to, amount)), "transfer within the balance");
        sent[from] += amount;
        received[to] += amount;
        if (amount != 0) ++moved;
    }

    function approve(uint256 ownerSeed, uint256 spenderSeed, uint256 amount, uint8 kind) external {
        address owner = _sender(ownerSeed);
        address spender = _sender(spenderSeed);
        if (kind % 8 == 0) amount = 0;
        else if (kind % 8 == 1) amount = type(uint256).max;
        else amount = bound(amount, 1, 2 * SUPPLY);
        _mustWork(owner, abi.encodeCall(token.approve, (spender, amount)), "approve");
        approved[owner][spender] = amount;
    }

    function transferFrom(uint256 spenderSeed, uint256 ownerSeed, uint256 toSeed, uint256 amount) external {
        address spender = _sender(spenderSeed);
        address owner = _sender(ownerSeed);
        address to = _account(toSeed);
        uint256 allowed = approved[owner][spender];
        uint256 held = token.balanceOf(owner);
        amount = bound(amount, 0, held < allowed ? held : allowed);
        _mustWork(spender, abi.encodeCall(token.transferFrom, (owner, to, amount)), "transferFrom within both limits");
        if (allowed != type(uint256).max) approved[owner][spender] = allowed - amount;
        sent[owner] += amount;
        received[to] += amount;
        if (amount != 0) ++spent;
    }

    // ------------------------------------------------------------ calls that must be refused

    function transferTooMuch(uint256 fromSeed, uint256 toSeed, uint256 amount) external {
        address from = _sender(fromSeed);
        uint256 held = token.balanceOf(from);
        amount = bound(amount, held + 1, type(uint256).max);
        _mustRevert(
            from,
            abi.encodeCall(token.transfer, (_account(toSeed), amount)),
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, from, held, amount),
            "transfer above the balance"
        );
    }

    function spendTooMuch(uint256 spenderSeed, uint256 ownerSeed, uint256 toSeed, uint256 amount) external {
        address spender = _sender(spenderSeed);
        address owner = _sender(ownerSeed);
        uint256 allowed = approved[owner][spender];
        uint256 held = token.balanceOf(owner);
        bytes memory reason;
        if (allowed == type(uint256).max) {
            amount = bound(amount, held + 1, type(uint256).max);
            reason = abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, owner, held, amount);
        } else if (amount % 2 == 0 && allowed > held) {
            // Within the allowance and above the balance: the allowance already taken must come back.
            amount = bound(amount, held + 1, allowed);
            reason = abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, owner, held, amount);
        } else {
            amount = bound(amount, allowed + 1, type(uint256).max);
            reason = abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, spender, allowed, amount);
        }
        _mustRevert(
            spender,
            abi.encodeCall(token.transferFrom, (owner, _account(toSeed), amount)),
            reason,
            "transferFrom above a limit"
        );
    }

    function useZeroAddress(uint256 callerSeed, uint256 amount, bool approving) external {
        address caller = _sender(callerSeed);
        _mustRevert(
            caller,
            approving
                ? abi.encodeCall(token.approve, (address(0), amount))
                : abi.encodeCall(token.transfer, (address(0), amount)),
            abi.encodeWithSelector(
                approving ? IERC20Errors.ERC20InvalidSpender.selector : IERC20Errors.ERC20InvalidReceiver.selector,
                address(0)
            ),
            "zero address"
        );
    }

    function callAsAdmin(uint256 callerSeed, uint256 targetSeed, uint256 amount, uint8 which) external {
        address target = _account(targetSeed);
        bytes memory data;
        if (which % 4 == 0) data = abi.encodeWithSignature("mint(address,uint256)", target, amount);
        else if (which % 4 == 1) data = abi.encodeWithSignature("burn(uint256)", amount);
        else if (which % 4 == 2) data = abi.encodeWithSignature("burnFrom(address,uint256)", target, amount);
        else data = abi.encodeWithSignature("pause()");
        _mustRevert(_sender(callerSeed), data, "", "administrative call");
    }

    // ------------------------------------------------------------ what the invariants read

    /// @return total What all the accounts hold together.
    /// @return unexplained An account whose balance the calls made do not explain, or zero.
    function sumBalances() external view returns (uint256 total, address unexplained) {
        for (uint256 i; i < ACCOUNTS; ++i) {
            address account = accounts[i];
            uint256 held = token.balanceOf(account);
            total += held;
            if (held != received[account] - sent[account]) unexplained = account;
        }
    }

    // ------------------------------------------------------------ helpers

    function _sender(uint256 seed) private view returns (address) {
        return accounts[seed % SENDERS];
    }

    function _account(uint256 seed) private view returns (address) {
        return accounts[seed % ACCOUNTS];
    }

    function _mustWork(address from, bytes memory data, string memory what) private {
        vm.prank(from);
        (bool ok, bytes memory out) = address(token).call(data);
        if (!ok || out.length != 32 || abi.decode(out, (uint256)) != 1) violation = string.concat("refused: ", what);
    }

    function _mustRevert(address from, bytes memory data, bytes memory reason, string memory what) private {
        vm.prank(from);
        (bool ok, bytes memory out) = address(token).call(data);
        if (ok) violation = string.concat("accepted: ", what);
        else if (keccak256(out) != keccak256(reason)) violation = string.concat("wrong revert: ", what);
        ++refused;
    }
}

/// @notice Random sequences of valid and invalid calls between a closed set of accounts: 64 sequences of
///         500 calls each, with every invariant checked after every call.
contract SEALLedgerInvariantTest is Base {
    SEALHandler private handler;
    SEAL private token;

    function setUp() public {
        handler = new SEALHandler();
        token = handler.token();
    }

    /// @dev Read by forge: only the handler is called, so no tokens leave the closed set.
    function targetContracts() public view returns (address[] memory targets) {
        targets = new address[](1);
        targets[0] = address(handler);
    }

    /// @dev The supply never changes, and all of it is always in somebody's balance.
    /// forge-config: default.invariant.runs = 64
    function invariant_supplyIsFixedAndFullyHeld() public view {
        (uint256 total,) = handler.sumBalances();
        vm.assertEq(token.totalSupply(), SUPPLY, "supply changed");
        vm.assertEq(total, SUPPLY, "balances do not add up to the supply");
        vm.assertEq(token.balanceOf(address(0)), 0, "the zero address holds tokens");
    }

    /// @dev Every account holds what it received less what it sent: no call has an effect on the
    ///      balance of an account it does not name.
    /// forge-config: default.invariant.runs = 64
    function invariant_everyBalanceIsAccountedFor() public view {
        (, address unexplained) = handler.sumBalances();
        vm.assertEq(unexplained, address(0), "this account's balance is not what it received less what it sent");
    }

    /// @dev Read by forge at the end of every sequence. Every allowance is what was approved less what
    ///      was spent, for all pairs of accounts and not only those the sequence used.
    function afterInvariant() public view {
        for (uint256 i; i < handler.ACCOUNTS(); ++i) {
            address owner = handler.accounts(i);
            for (uint256 j; j < handler.ACCOUNTS(); ++j) {
                address spender = handler.accounts(j);
                vm.assertEq(token.allowance(owner, spender), handler.approved(owner, spender), "allowance unexplained");
            }
        }
    }

    /// @dev Calls within the limits always work and calls beyond them always revert, for their reason.
    /// forge-config: default.invariant.runs = 64
    function invariant_callsWorkOrRevertAsTheyShould() public view {
        vm.assertEq(handler.violation(), "", "a call did what it should not");
    }

    /// @dev Shows that the handler reaches every kind of call, so the invariants are not vacuous.
    function test_handlerReachesEveryKindOfCall() public {
        handler.transfer(0, 3, 1_000);
        handler.transfer(0, 6, 5); // to the token itself
        handler.approve(3, 4, 600, 2);
        handler.transferFrom(4, 3, 5, 400);
        handler.transferTooMuch(3, 4, 601);
        handler.spendTooMuch(4, 3, 4, 201); // above the allowance
        handler.approve(3, 4, 700, 2);
        handler.spendTooMuch(4, 3, 4, 650); // above the balance alone
        handler.approve(3, 4, 0, 1);
        handler.spendTooMuch(4, 3, 4, 601); // unlimited, above the balance
        handler.transferFrom(4, 3, 4, 100);
        handler.useZeroAddress(3, 1, true);
        handler.useZeroAddress(3, 1, false);
        for (uint8 i; i < 4; ++i) {
            handler.callAsAdmin(0, 3, 1, i);
        }
        vm.assertEq(handler.violation(), "", "violation");
        vm.assertEq(handler.moved(), 2, "moved");
        vm.assertEq(handler.spent(), 2, "spent");
        vm.assertEq(handler.refused(), 10, "refused");
        vm.assertEq(token.balanceOf(address(0xA11CE)), 500, "alice");
        vm.assertEq(token.balanceOf(address(0xB0B)), 100, "bob");
        vm.assertEq(token.balanceOf(address(0xCA401)), 400, "carol");
        vm.assertEq(token.balanceOf(address(token)), 5, "token");
        invariant_supplyIsFixedAndFullyHeld();
        invariant_everyBalanceIsAccountedFor();
        afterInvariant();
    }
}

/// @notice The same promise with no handler to shape it: forge calls the token itself with any
///         arguments, from accounts that hold some of the supply.
contract SEALIdleHolderInvariantTest is Base {
    address private constant IDLE = address(0x1D7E);
    uint256 private constant IDLE_BALANCE = 700_000_000e18;

    SEAL private token;

    function setUp() public {
        token = new SEAL();
        token.transfer(IDLE, IDLE_BALANCE);
        address[] memory senders = targetSenders();
        for (uint256 i; i < 3; ++i) {
            token.transfer(senders[i], 100_000_000e18);
        }
    }

    /// @dev Read by forge.
    function targetContracts() public view returns (address[] memory targets) {
        targets = new address[](1);
        targets[0] = address(token);
    }

    /// @dev Read by forge. The deployer is among them: it has no more power over a holder than anyone.
    function targetSenders() public view returns (address[] memory senders) {
        senders = new address[](4);
        senders[0] = address(0xA11CE);
        senders[1] = address(0xB0B);
        senders[2] = address(0xCA401);
        senders[3] = address(this);
    }

    /// @dev A holder who approves nobody never loses a unit, whatever everyone else does.
    /// forge-config: default.invariant.runs = 256
    function invariant_nobodyElseCanTakeFromAnIdleHolder() public view {
        vm.assertGe(token.balanceOf(IDLE), IDLE_BALANCE, "an idle holder lost tokens");
        vm.assertEq(token.totalSupply(), SUPPLY, "supply changed");
        address[] memory senders = targetSenders();
        for (uint256 i; i < senders.length; ++i) {
            vm.assertEq(token.allowance(IDLE, senders[i]), 0, "an allowance the holder never gave");
        }
    }
}
