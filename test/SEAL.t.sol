// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {SEAL} from "../src/SEAL.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";

// Only the Foundry cheatcodes used by this suite.
interface Vm {
    struct Log {
        bytes32[] topics;
        bytes data;
        address emitter;
    }

    function recordLogs() external;
    function getRecordedLogs() external returns (Log[] memory);
    function expectEmit(address emitter) external;
    function expectRevert(bytes calldata reason) external;
    function prank(address sender) external;
}

contract SEALTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant SUPPLY = 1e27;
    address private constant HOLDER = address(0xA11CE);
    address private constant SPENDER = address(0xB0B);
    address private constant RECIPIENT = address(0xCAFE);

    SEAL private token;

    function setUp() public {
        token = new SEAL();
    }

    function test_MetadataAndInitialSupply() public view {
        assert(keccak256(bytes(token.name())) == keccak256("SEAL"));
        assert(keccak256(bytes(token.symbol())) == keccak256("SEAL"));
        assert(token.decimals() == 18);
        assert(token.totalSupply() == SUPPLY);
        assert(token.balanceOf(address(this)) == SUPPLY);
        assert(token.balanceOf(address(token)) == 0);
    }

    function test_Create2MintsOnceToCreatingContract() public {
        vm.recordLogs();
        SEAL created = new SEAL{salt: keccak256("SEAL")}();
        Vm.Log[] memory logs = vm.getRecordedLogs();

        assert(logs.length == 1);
        assert(logs[0].emitter == address(created));
        assert(logs[0].topics.length == 3);
        assert(logs[0].topics[0] == IERC20.Transfer.selector);
        assert(logs[0].topics[1] == bytes32(0));
        assert(logs[0].topics[2] == bytes32(uint256(uint160(address(this)))));
        assert(abi.decode(logs[0].data, (uint256)) == SUPPLY);
        assert(created.balanceOf(address(this)) == SUPPLY);
        assert(created.totalSupply() == SUPPLY);
    }

    function test_LaunchDistributionClaimAndPoolTransfers() public {
        address distributor = address(0xD157);
        address poolManager = address(0xB001);
        uint256 share = SUPPLY / 10;
        uint256 seed = 8 * share;

        assert(token.transfer(distributor, share));
        assert(token.transfer(poolManager, seed));
        assert(token.transfer(RECIPIENT, share));
        assert(token.balanceOf(address(this)) == 0);
        assert(token.balanceOf(distributor) == share);
        assert(token.balanceOf(poolManager) == seed);
        assert(token.balanceOf(RECIPIENT) == share);

        vm.prank(distributor);
        assert(token.transfer(HOLDER, share));
        assert(token.balanceOf(distributor) == 0);
        assert(token.balanceOf(HOLDER) == share);

        // Exercise the token side of a buy and a sale, including a fractional amount.
        uint256 bought = 123e18 + 1;
        vm.prank(poolManager);
        assert(token.transfer(SPENDER, bought));
        assert(token.balanceOf(SPENDER) == bought);
        assert(token.balanceOf(poolManager) == seed - bought);
        vm.prank(SPENDER);
        assert(token.transfer(poolManager, bought));
        assert(token.balanceOf(SPENDER) == 0);
        assert(token.balanceOf(poolManager) == seed);
        assert(token.totalSupply() == SUPPLY);
    }

    function test_DeployerCannotMintAgainOrTakeTokensBack() public {
        assert(token.transfer(HOLDER, SUPPLY));
        (bool minted,) = address(token).call(abi.encodeWithSignature("mint(address,uint256)", address(this), 1));
        assert(!minted);

        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, address(this), 0, 1));
        token.transferFrom(HOLDER, address(this), 1);
        assert(token.balanceOf(HOLDER) == SUPPLY);
        assert(token.balanceOf(address(this)) == 0);
        assert(token.totalSupply() == SUPPLY);
    }

    function test_ZeroAndSelfTransfersPreserveBalances() public {
        vm.expectEmit(address(token));
        emit IERC20.Transfer(HOLDER, RECIPIENT, 0);
        vm.prank(HOLDER);
        assert(token.transfer(RECIPIENT, 0));
        assert(token.transfer(address(this), SUPPLY));
        assert(token.balanceOf(address(this)) == SUPPLY);
        assert(token.balanceOf(RECIPIENT) == 0);
        assert(token.totalSupply() == SUPPLY);
    }

    function test_RejectsZeroReceiverAndSpender() public {
        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InvalidReceiver.selector, address(0)));
        token.transfer(address(0), 1);
        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InvalidSpender.selector, address(0)));
        token.approve(address(0), 1);
        assert(token.balanceOf(address(this)) == SUPPLY);
        assert(token.totalSupply() == SUPPLY);
        assert(token.allowance(address(this), address(0)) == 0);
    }

    function test_RevokedAllowanceCannotBeSpent() public {
        vm.expectEmit(address(token));
        emit IERC20.Approval(address(this), SPENDER, 10);
        assert(token.approve(SPENDER, 10));
        assert(token.approve(SPENDER, 0));

        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, SPENDER, 0, 1));
        vm.prank(SPENDER);
        token.transferFrom(address(this), RECIPIENT, 1);
        assert(token.allowance(address(this), SPENDER) == 0);
        assert(token.balanceOf(RECIPIENT) == 0);
    }

    function test_MaxAllowanceRemainsUntilRevoked() public {
        assert(token.approve(SPENDER, type(uint256).max));
        vm.prank(SPENDER);
        assert(token.transferFrom(address(this), RECIPIENT, SUPPLY));
        assert(token.balanceOf(RECIPIENT) == SUPPLY);
        assert(token.allowance(address(this), SPENDER) == type(uint256).max);
        assert(token.approve(SPENDER, 0));
        assert(token.allowance(address(this), SPENDER) == 0);
    }

    function test_InsufficientBalanceRevertsAndRestoresAllowance() public {
        uint256 tooMuch = SUPPLY + 1;
        bytes memory reason =
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, address(this), SUPPLY, tooMuch);
        vm.expectRevert(reason);
        token.transfer(RECIPIENT, tooMuch);

        assert(token.approve(SPENDER, tooMuch));
        vm.expectRevert(reason);
        vm.prank(SPENDER);
        token.transferFrom(address(this), RECIPIENT, tooMuch);
        assert(token.allowance(address(this), SPENDER) == tooMuch);
        assert(token.balanceOf(address(this)) == SUPPLY);
        assert(token.balanceOf(RECIPIENT) == 0);
    }

    function testFuzz_TransfersConserveSupplyAndConsumeAllowance(uint256 rawAmount, uint256 rawSpend) public {
        uint256 amount = rawAmount % (SUPPLY + 1);
        uint256 spend = rawSpend % (amount + 1);
        assert(token.transfer(HOLDER, amount));
        vm.prank(HOLDER);
        assert(token.approve(SPENDER, amount));

        vm.expectEmit(address(token));
        emit IERC20.Transfer(HOLDER, RECIPIENT, spend);
        vm.prank(SPENDER);
        assert(token.transferFrom(HOLDER, RECIPIENT, spend));
        assert(token.allowance(HOLDER, SPENDER) == amount - spend);
        assert(token.balanceOf(address(this)) == SUPPLY - amount);
        assert(token.balanceOf(HOLDER) == amount - spend);
        assert(token.balanceOf(RECIPIENT) == spend);
        assert(token.balanceOf(SPENDER) == 0);
        assert(token.totalSupply() == SUPPLY);
    }

    function testFuzz_CannotSpendOneUnitOverAllowance(uint256 rawAllowance) public {
        uint256 allowed = rawAllowance % SUPPLY;
        assert(token.approve(SPENDER, allowed));
        vm.expectRevert(
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, SPENDER, allowed, allowed + 1)
        );
        vm.prank(SPENDER);
        token.transferFrom(address(this), RECIPIENT, allowed + 1);
        assert(token.allowance(address(this), SPENDER) == allowed);
        assert(token.balanceOf(address(this)) == SUPPLY);
        assert(token.balanceOf(RECIPIENT) == 0);
        assert(token.totalSupply() == SUPPLY);
    }
}
