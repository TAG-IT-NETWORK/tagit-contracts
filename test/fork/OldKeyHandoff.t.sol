// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "@forge-std/Test.sol";
import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {
    OldKeyHandoff,
    OldKeyHandoffPlan,
    IOwnableLike,
    IGovernedLike,
    IAccountFactoryLike,
    ITreasuryLike,
    IEscrowLike,
    ICoreLike,
    IGovernorLike,
    IIdentityBadgeLike,
    IIntegrationFactoryLike,
    ITimelockLike
} from "../../script/ops/OldKeyHandoff.s.sol";

interface ITimelockOps {
    function schedule(
        address target,
        uint256 value,
        bytes calldata data,
        bytes32 predecessor,
        bytes32 salt,
        uint256 delay
    ) external;
    function execute(address target, uint256 value, bytes calldata payload, bytes32 predecessor, bytes32 salt)
        external
        payable;
}

interface IPausableLike {
    function pause() external;
    function unpause() external;
    function paused() external view returns (bool);
}

interface IUUPSLike {
    function upgradeToAndCall(address newImplementation, bytes calldata data) external payable;
}

/**
 * @title OldKeyHandoffForkTest
 * @notice VEST-T06. Runs the hand-over on a fork of the LIVE Base Sepolia state, as the
 *         retired key, with the steps the script broadcasts, and proves: the old key ends
 *         with nothing in the live deployment (checked against an independent list, not the
 *         script's own), it can no longer act, the Timelock can, and a half-finished run
 *         is finished by running again.
 * @dev Skipped unless BASE_SEPOLIA_RPC_URL is set. Run:
 *      BASE_SEPOLIA_RPC_URL=https://sepolia.base.org forge test --match-path test/fork/OldKeyHandoff.t.sol -vv
 */
contract OldKeyHandoffForkTest is Test, OldKeyHandoffPlan {
    bytes32 internal constant ERC1967_IMPL_SLOT = 0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc;
    /// IntegrationFactory storage: mapping(address => bool) _signers (forge inspect).
    uint256 internal constant IF_SIGNERS_SLOT = 10;

    /// The block before the real run (2026-12-09, first transaction in block 69,644,059). The
    /// tests that replay the hand-over fork here; the public node keeps about 1.8M blocks.
    uint256 internal constant BLOCK_BEFORE_RUN = 69_644_058;
    string internal rpcUrl;
    bool internal alreadyHandedOver;

    uint256 internal supplyBefore;
    uint256 internal totalBefore;
    uint256 internal timelockTagitBefore;

    function setUp() public {
        string memory rpc = vm.envOr("BASE_SEPOLIA_RPC_URL", string(""));
        if (bytes(rpc).length == 0) {
            vm.skip(true);
            return;
        }
        rpcUrl = rpc;
        try vm.createSelectFork(rpc, BLOCK_BEFORE_RUN) returns (uint256) {}
        catch {
            vm.createSelectFork(rpc);
        }
        assertEq(block.chainid, 84532, "not Base Sepolia");
        alreadyHandedOver = IOwnableLike(TOKEN).owner() != OLD_KEY;
        supplyBefore = IERC20(TOKEN).balanceOf(OLD_KEY);
        totalBefore = IERC20(TOKEN).totalSupply();
        timelockTagitBefore = IERC20(TOKEN).balanceOf(TIMELOCK);
    }

    /// Tests that replay the hand-over need the chain as it was before the run. Once that
    /// history is pruned they skip; test_live_handoverStaysComplete keeps watching.
    modifier beforeRun() {
        if (alreadyHandedOver) {
            vm.skip(true);
            return;
        }
        _;
    }

    function _runHandoff(address supplyTo) internal {
        vm.startPrank(OLD_KEY, OLD_KEY);
        _handoff(supplyTo);
        vm.stopPrank();
    }

    // ─── An independent view of the live deployment ────────────────────────────

    /// The 20 contracts the old key owned on 2026-12-09, copied from the chain read,
    /// so a contract dropped or doubled in the script's list is caught here.
    function _expectedOwned() internal pure returns (address[20] memory a) {
        a = [
            0x5f98B83cD7Aef769cc51D2FB739BA49D561170DE, // Token
            0xB22F5688559D07e3a12DBB89f0481b967407F267, // Staking
            0xCF67DF870EccBB7838c3ab7876467c89d84dce89, // Governor
            0x0672fcC5b753786C2cD1805494fF094CB5d6E579, // Emissions
            0xCB8AbCe0770C499B789481F8c6C20Fa0d6980d2a, // Burner
            0x7dd4c98a2aFE60eE06bA5c136dBeb7f93DD2699D, // Vesting
            0xBd4c4848C9fF09B7955a193E3b96456344D9acBe, // wTAGStaking
            0x62a3CF048E66BE0119F0ccD97Ec964B726B9a982, // Programs
            0x6fFFa92efb419E812d5c9C9D0c1B1a0f5c6fFd1C, // Paymaster
            0x3ed2c0E92F0e52dC68d04172aD37df4724893aD3, // AccountFactory
            0x5e190F6Ebde4BD1e11a5566a1e81a933cdDf3505, // CCIPAdapter
            0x0611FE60f6E37230bDaf04c5F2Ac2dc9012130a9, // AgentIdentity
            0x32be6C82A57d5bCe897538d7dA4109eA0eeB0aA1, // AgentReputation
            0x34766dBa7040C2c8817f1Ee1e448209826DD607e, // AgentValidation
            0x5C38684d87e826589Ec5Ed401D94C9671caE9f40, // RoboticAuthorizer
            0xd68919371c26700dDb8252aD1825Aa02a0381a86, // IntegrationFactory
            0xebdAC9A0663c02a7297681b078aaD893EF345030, // IdentityBadge
            0x4c9aACfcb64169E3BC187c227c4C0e0a5CFDA1cF, // VerificationEscrow
            0x4154af74DA2B3a98096317100296966Ade15574A, // ReputationStaking
            0xc7fB8B6A838449a19d138601cF1711C5f36Fd655 // TAG IT Voucher
        ];
    }

    /// Every live contract of the deployment (the SDK's list, the full deploy of 2026-03 to
    /// the live addresses, and the core the August ceremony already moved).
    function _liveContracts() internal pure returns (address[27] memory a) {
        address[20] memory owned = _expectedOwned();
        for (uint256 i = 0; i < 20; i++) {
            a[i] = owned[i];
        }
        a[20] = 0x3aDc7EFDb58Ae85483eFf5D4966D916185f31d1D; // TAGITCore
        a[21] = 0xb56A1D91995C212342FaA843468F03521340A1D6; // TAGITAccess
        a[22] = 0xb05d22706B08A3F6409601de520cf7A6dbCB573d; // CapabilityBadge
        a[23] = 0x6BC3C69367E586810A3B317fA9F0406504e95866; // Recovery
        a[24] = 0xa4a3720d705334f409DD24836CC75d642125f759; // Treasury
        a[25] = 0x746385e59aCB225779D64e74200e464a3f1C23d0; // wTAG
        a[26] = 0xfdA2478dB73064eF770f4e5E5b97BC83801126e1; // Timelock
    }

    /// Reads an address getter if the contract has it; (false, 0) otherwise.
    function _read(address target, string memory sig) internal view returns (bool ok, address value) {
        (bool success, bytes memory ret) = target.staticcall(abi.encodeWithSignature(sig));
        if (!success || ret.length != 32) return (false, address(0));
        return (true, abi.decode(ret, (address)));
    }

    /// Every address-holding power on every live contract that names the old key, except
    /// the Governor's guardian (a known leftover, asserted separately).
    function _oldKeyPowersAnywhere() internal view returns (uint256 count, string memory first) {
        address[27] memory live = _liveContracts();
        string[5] memory getters = ["owner()", "governor()", "guardian()", "protocolGuardian()", "trustedOracle()"];
        for (uint256 i = 0; i < live.length; i++) {
            for (uint256 g = 0; g < getters.length; g++) {
                (bool ok, address v) = _read(live[i], getters[g]);
                if (!ok || v != OLD_KEY) continue;
                if (live[i] == GOVERNOR && g == 2) continue;
                if (count == 0) first = string.concat(_hex(live[i]), " ", getters[g]);
                count++;
            }
        }
        if (IIdentityBadgeLike(IDENTITY_BADGE).balanceOf(OLD_KEY) != 0) count++;
        if (IAccessControl(WTAG).hasRole(DEFAULT_ADMIN_ROLE, OLD_KEY)) count++;
        if (IAccessControl(WTAG).hasRole(MINTER_ROLE, OLD_KEY)) count++;
        if (ITreasuryLike(TREASURY).isSigner(OLD_KEY)) count++;
        if (IERC20(TOKEN).balanceOf(OLD_KEY) != 0) count++;
    }

    // ─── The plan matches the chain ─────────────────────────────────────────────

    function test_plan_listsEveryOwnedContractExactlyOnce() public pure {
        address[] memory owned = ownedContracts();
        address[20] memory expected = _expectedOwned();
        assertEq(owned.length, expected.length, "count");
        for (uint256 i = 0; i < expected.length; i++) {
            uint256 hits;
            for (uint256 j = 0; j < owned.length; j++) {
                if (owned[j] == expected[i]) hits++;
            }
            assertEq(hits, 1, _hex(expected[i]));
        }
    }

    function test_plan_matchesTheLiveChain() public beforeRun {
        address[20] memory expected = _expectedOwned();
        for (uint256 i = 0; i < expected.length; i++) {
            assertEq(IOwnableLike(expected[i]).owner(), OLD_KEY, _hex(expected[i]));
        }
        address[] memory byOwner = ownerSetsGovernor();
        for (uint256 i = 0; i < byOwner.length; i++) {
            assertEq(IGovernedLike(byOwner[i]).governor(), OLD_KEY, _hex(byOwner[i]));
        }
        address[] memory byGovernor = governorSetsGovernor();
        for (uint256 i = 0; i < byGovernor.length; i++) {
            assertEq(IGovernedLike(byGovernor[i]).governor(), OLD_KEY, _hex(byGovernor[i]));
        }
        assertEq(IAccountFactoryLike(ACCOUNT_FACTORY).protocolGuardian(), OLD_KEY, "guardian");
        assertEq(IEscrowLike(ESCROW).trustedOracle(), OLD_KEY, "escrow oracle");
        assertEq(ITreasuryLike(TREASURY).governor(), OLD_KEY, "treasury governor");
        assertTrue(ITreasuryLike(TREASURY).isSigner(OLD_KEY), "treasury signer");
        assertTrue(IAccessControl(WTAG).hasRole(DEFAULT_ADMIN_ROLE, OLD_KEY), "wTAG admin");
        assertTrue(IAccessControl(WTAG).hasRole(MINTER_ROLE, OLD_KEY), "wTAG minter");
        assertEq(IIdentityBadgeLike(IDENTITY_BADGE).balanceOf(OLD_KEY), 2, "badges 1 and 10");
        assertTrue(_isIntegrationSigner(OLD_KEY), "integration signer");
        assertGt(supplyBefore, 0, "old key holds TAGIT");
        assertTrue(_timelockIsUsable(), "timelock usable");
        (uint256 powers,) = _oldKeyPowersAnywhere();
        assertGt(powers, 30, "the independent sweep sees them all");
    }

    // ─── After the hand-over ───────────────────────────────────────────────────

    function test_handoff_leavesNothingInTheLiveDeployment() public beforeRun {
        _runHandoff(TIMELOCK);

        (string[] memory found, uint256 n) = _leftWithOldKey();
        for (uint256 i = 0; i < n; i++) {
            emit log_string(found[i]);
        }
        assertEq(n, 0, "the script's own check");

        (uint256 powers, string memory first) = _oldKeyPowersAnywhere();
        assertEq(powers, 0, first);

        address[20] memory expected = _expectedOwned();
        for (uint256 i = 0; i < expected.length; i++) {
            assertEq(IOwnableLike(expected[i]).owner(), TIMELOCK, _hex(expected[i]));
        }
        assertEq(IAccountFactoryLike(ACCOUNT_FACTORY).protocolGuardian(), TIMELOCK, "guardian");
        assertEq(
            IEscrowLike(ESCROW).trustedOracle(), ICoreLike(CORE).trustedOracle(), "escrow trusts the core's oracle"
        );
        assertTrue(IAccessControl(WTAG).hasRole(MINTER_ROLE, TIMELOCK), "wTAG minter to Timelock");
        assertEq(IERC20(TOKEN).balanceOf(OLD_KEY), 0, "old key TAGIT");
        assertEq(IERC20(TOKEN).balanceOf(TIMELOCK), timelockTagitBefore + supplyBefore, "Timelock got it all");
        assertEq(IERC20(TOKEN).totalSupply(), totalBefore, "no TAGIT made or lost");

        // Known leftovers, by design: reported, not hidden.
        assertEq(IGovernorLike(GOVERNOR).guardian(), OLD_KEY, "Governor guardian stays (needs an upgrade)");
        (, uint256 later) = _knownLeftovers();
        assertEq(later, 2, "guardian + integration signer (not part of _handoff)");
    }

    function test_handoff_canSendTheSupplyElsewhere() public beforeRun {
        address pool = makeAddr("pool");
        _runHandoff(pool);
        assertEq(IERC20(TOKEN).balanceOf(pool), supplyBefore);
        assertEq(IERC20(TOKEN).balanceOf(OLD_KEY), 0);
    }

    function test_handoff_refusesNoDestinationOrTheOldKey() public beforeRun {
        vm.expectRevert(abi.encodeWithSelector(BadSupplyDestination.selector, address(0)));
        this.handoffExternal(address(0));
        vm.expectRevert(abi.encodeWithSelector(BadSupplyDestination.selector, OLD_KEY));
        this.handoffExternal(OLD_KEY);
        assertEq(IERC20(TOKEN).balanceOf(OLD_KEY), supplyBefore, "nothing moved");
    }

    /// @dev External hop so expectRevert can catch the plan's own first check, which runs
    ///      before any call is made (so no prank is needed to reach it).
    function handoffExternal(address supplyTo) external {
        _handoff(supplyTo);
    }

    // ─── Half-finished runs ────────────────────────────────────────────────────

    function test_partialRun_harmlessPartIsFinishedOnTheNextRun() public beforeRun {
        vm.startPrank(OLD_KEY, OLD_KEY);
        IERC20(TOKEN).transfer(TIMELOCK, supplyBefore);
        IGovernedLike(STAKING).setGovernor(TIMELOCK);
        IOwnableLike(TOKEN).transferOwnership(TIMELOCK);
        vm.stopPrank();

        _runHandoff(TIMELOCK);
        (, uint256 n) = _leftWithOldKey();
        assertEq(n, 0, "finished on the second run");
        _runHandoff(TIMELOCK);
        (, n) = _leftWithOldKey();
        assertEq(n, 0, "a third run changes nothing");
        assertEq(IERC20(TOKEN).balanceOf(TIMELOCK), timelockTagitBefore + supplyBefore);
    }

    /// Ownership landed but the governor did not: the re-run must not revert (it used to,
    /// blocking every later step); it reports the governor for the Timelock to set.
    function test_partialRun_ownershipMovedBeforeTheGovernor() public beforeRun {
        vm.prank(OLD_KEY);
        IOwnableLike(STAKING).transferOwnership(TIMELOCK);

        _runHandoff(TIMELOCK);
        (string[] memory found, uint256 n) = _leftWithOldKey();
        assertEq(n, 1, "only the staking governor is left");
        assertEq(found[0], string.concat("governor not Timelock: ", _hex(STAKING)));

        _throughTimelock(STAKING, abi.encodeWithSelector(IGovernedLike.setGovernor.selector, TIMELOCK), "gov");
        (, n) = _leftWithOldKey();
        assertEq(n, 0, "the Timelock finished it");
    }

    /// wTAG's grant to the Timelock fails: the run stops and the old key keeps its roles
    /// (wTAG is never left without an admin).
    function test_partialRun_wtagGrantFailsSoNothingIsRenounced() public beforeRun {
        vm.mockCallRevert(
            WTAG, abi.encodeWithSelector(IAccessControl.grantRole.selector, DEFAULT_ADMIN_ROLE, TIMELOCK), "no"
        );
        vm.expectRevert();
        this.handoffAsOldKey();
        vm.clearMockedCalls();
        assertTrue(IAccessControl(WTAG).hasRole(DEFAULT_ADMIN_ROLE, OLD_KEY), "old key still admin");
    }

    /// wTAG's grant is accepted but grants nothing (what a failed grant looks like to a
    /// later transaction sent without --slow): the old key must NOT renounce, or wTAG would
    /// be left with no admin for good (it cannot be upgraded).
    function test_partialRun_wtagGrantDidNotLandSoTheOldKeyKeepsItsRoles() public beforeRun {
        vm.mockCall(WTAG, abi.encodeWithSelector(IAccessControl.grantRole.selector, DEFAULT_ADMIN_ROLE, TIMELOCK), "");
        _runHandoff(TIMELOCK);
        vm.clearMockedCalls();
        assertFalse(IAccessControl(WTAG).hasRole(DEFAULT_ADMIN_ROLE, TIMELOCK), "grant did not land");
        assertTrue(IAccessControl(WTAG).hasRole(DEFAULT_ADMIN_ROLE, OLD_KEY), "old key kept admin");
        assertTrue(IAccessControl(WTAG).hasRole(MINTER_ROLE, OLD_KEY), "old key kept minter");
        (string[] memory found, uint256 n) = _leftWithOldKey();
        assertGt(n, 0, "reported");
        found;
    }

    function handoffAsOldKey() external {
        vm.startPrank(OLD_KEY, OLD_KEY);
        _handoff(TIMELOCK);
        vm.stopPrank();
    }

    // ─── IntegrationFactory signers ────────────────────────────────────────────

    /// The real run signs with the old key's wallet (vm.sign(OLD_KEY, …)), which a test
    /// does not have. A stand-in signer is written into the factory's signer map, and the
    /// same digests, order and nonces are used: proves the message format and the swap.
    function test_integrationSigners_swapWithTheScriptsMessages() public beforeRun {
        (address standIn, uint256 standInKey) = makeAddrAndKey("stand-in signer");
        vm.store(INTEGRATION_FACTORY, keccak256(abi.encode(standIn, IF_SIGNERS_SLOT)), bytes32(uint256(1)));

        uint256 n = IIntegrationFactoryLike(INTEGRATION_FACTORY).nonce();
        (bytes32 addDigest, bytes32 removeDigest) = _integrationMessages();
        bytes memory addSig = _sig(standInKey, addDigest);
        bytes memory removeSig = _sig(standInKey, removeDigest);
        _swapIntegrationSigners(addSig, removeSig);

        assertTrue(_isIntegrationSigner(TIMELOCK_OPERATOR), "KEY_A signs now");
        assertFalse(_isIntegrationSigner(OLD_KEY), "old key does not");
        assertEq(IIntegrationFactoryLike(INTEGRATION_FACTORY).nonce(), n + 2);
        _swapIntegrationSigners(addSig, removeSig); // a re-run does nothing
    }

    function _sig(uint256 key, bytes32 digest) internal pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        return abi.encodePacked(r, s, v);
    }

    // ─── The script's own guards and entry point ───────────────────────────────

    function test_guard_refusesATimelockNobodyCanUse() public beforeRun {
        vm.prank(TIMELOCK);
        IAccessControl(TIMELOCK).revokeRole(PROPOSER_ROLE, TIMELOCK_OPERATOR);
        assertFalse(_timelockIsUsable(), "no proposer");

        OldKeyHandoff script = new OldKeyHandoff();
        vm.expectRevert(OldKeyHandoffPlan.TimelockNotUsable.selector);
        script.run();
        assertEq(IOwnableLike(TOKEN).owner(), OLD_KEY, "nothing handed over");
    }

    function test_guard_refusesTheExecutorGone() public beforeRun {
        vm.prank(TIMELOCK);
        IAccessControl(TIMELOCK).revokeRole(EXECUTOR_ROLE, TIMELOCK_OPERATOR);
        assertFalse(_timelockIsUsable(), "no executor");
    }

    function test_guard_refusesATimelockTheOldKeyStillHasASayIn() public beforeRun {
        vm.prank(TIMELOCK);
        IAccessControl(TIMELOCK).grantRole(CANCELLER_ROLE, OLD_KEY);
        assertFalse(_timelockIsUsable(), "old key is a canceller");
    }

    function test_guard_refusesAnotherChain() public beforeRun {
        OldKeyHandoff script = new OldKeyHandoff();
        vm.chainId(8453);
        vm.expectRevert(abi.encodeWithSelector(OldKeyHandoffPlan.WrongChain.selector, uint256(8453)));
        script.run();
    }

    /// The script's entry point end to end (the signer swap skipped: no wallet in a test).
    function test_script_runLeavesNothingButTheKnownLeftovers() public beforeRun {
        vm.setEnv("SKIP_INTEGRATION_SIGNERS", "true");
        OldKeyHandoff script = new OldKeyHandoff();
        script.run();
        (, uint256 n) = _leftWithOldKey();
        assertEq(n, 0, "nothing left");
        (uint256 powers, string memory first) = _oldKeyPowersAnywhere();
        assertEq(powers, 0, first);
        assertEq(IERC20(TOKEN).balanceOf(TIMELOCK), timelockTagitBefore + supplyBefore, "supply to the Timelock");
    }

    // ─── The old key can no longer act ─────────────────────────────────────────

    function test_afterHandoff_theOldKeyIsRefusedEverywhere() public beforeRun {
        _runHandoff(TIMELOCK);

        address[20] memory owned = _expectedOwned();
        for (uint256 i = 0; i < owned.length; i++) {
            vm.prank(OLD_KEY);
            (bool ok,) = owned[i].call(abi.encodeWithSelector(IOwnableLike.transferOwnership.selector, OLD_KEY));
            assertFalse(ok, _hex(owned[i]));
        }
        address[] memory byGovernor = governorSetsGovernor();
        for (uint256 i = 0; i < byGovernor.length; i++) {
            vm.prank(OLD_KEY);
            (bool okG,) = byGovernor[i].call(abi.encodeWithSelector(IGovernedLike.setGovernor.selector, OLD_KEY));
            assertFalse(okG, _hex(byGovernor[i]));
        }
        vm.prank(OLD_KEY);
        (bool ok2,) = TREASURY.call(abi.encodeWithSelector(ITreasuryLike.setGovernor.selector, OLD_KEY));
        assertFalse(ok2, "treasury setGovernor");
        vm.prank(OLD_KEY);
        (bool ok3,) = WTAG.call(abi.encodeWithSelector(IAccessControl.grantRole.selector, MINTER_ROLE, OLD_KEY));
        assertFalse(ok3, "wTAG grantRole");
        vm.prank(OLD_KEY);
        (bool ok4,) = TOKEN.call(abi.encodeWithSelector(IUUPSLike.upgradeToAndCall.selector, address(1), ""));
        assertFalse(ok4, "token upgrade");
        vm.prank(OLD_KEY);
        (bool ok5,) = ESCROW.call(abi.encodeWithSelector(IEscrowLike.setTrustedOracle.selector, OLD_KEY));
        assertFalse(ok5, "escrow oracle");
    }

    // ─── The Timelock can act ──────────────────────────────────────────────────

    function _throughTimelock(address target, bytes memory data, bytes32 salt) internal {
        uint256 delay = ITimelockLike(TIMELOCK).getMinDelay();
        vm.prank(TIMELOCK_OPERATOR);
        ITimelockOps(TIMELOCK).schedule(target, 0, data, bytes32(0), salt, delay);
        vm.warp(block.timestamp + delay);
        vm.prank(TIMELOCK_OPERATOR);
        ITimelockOps(TIMELOCK).execute(target, 0, data, bytes32(0), salt);
    }

    function test_afterHandoff_theTimelockCanUseWhatItGot() public beforeRun {
        _runHandoff(TIMELOCK);

        _throughTimelock(WTAG_STAKING, abi.encodeWithSelector(IPausableLike.pause.selector), "pause");
        assertTrue(IPausableLike(WTAG_STAKING).paused(), "paused by the Timelock");
        _throughTimelock(WTAG_STAKING, abi.encodeWithSelector(IPausableLike.unpause.selector), "unpause");
        assertFalse(IPausableLike(WTAG_STAKING).paused(), "unpaused by the Timelock");

        address impl = address(uint160(uint256(vm.load(TOKEN, ERC1967_IMPL_SLOT))));
        _throughTimelock(TOKEN, abi.encodeWithSelector(IUUPSLike.upgradeToAndCall.selector, impl, ""), "upgrade");
        assertEq(address(uint160(uint256(vm.load(TOKEN, ERC1967_IMPL_SLOT)))), impl, "same implementation");

        address someone = makeAddr("someone");
        _throughTimelock(WTAG, abi.encodeWithSelector(IAccessControl.grantRole.selector, MINTER_ROLE, someone), "grant");
        assertTrue(IAccessControl(WTAG).hasRole(MINTER_ROLE, someone), "granted by the Timelock");

        _throughTimelock(TREASURY, abi.encodeWithSelector(ITreasuryLike.setSigner.selector, someone, true), "signer");
        assertTrue(ITreasuryLike(TREASURY).isSigner(someone), "signer set by the Timelock");

        _throughTimelock(
            PAYMASTER, abi.encodeWithSelector(IGovernedLike.setGovernor.selector, TIMELOCK), "paymaster governor"
        );
        _throughTimelock(
            ACCOUNT_FACTORY,
            abi.encodeWithSelector(IAccountFactoryLike.setProtocolGuardian.selector, someone),
            "guardian"
        );
        assertEq(IAccountFactoryLike(ACCOUNT_FACTORY).protocolGuardian(), someone, "guardian set by the Timelock");

        _throughTimelock(TOKEN, abi.encodeWithSelector(IERC20.transfer.selector, someone, 1e18), "spend");
        assertEq(IERC20(TOKEN).balanceOf(someone), 1e18, "Timelock spent TAGIT");
    }

    // ─── The live chain, every day ──────────────────────────────────────────────

    /// The hand-over ran on 2026-12-09. On today's chain the old key must still control
    /// nothing in the live deployment but the Governor's guardian (a known leftover).
    function test_live_handoverStaysComplete() public {
        vm.createSelectFork(rpcUrl);
        (string[] memory found, uint256 n) = _leftWithOldKey();
        for (uint256 i = 0; i < n; i++) {
            emit log_string(found[i]);
        }
        assertEq(n, 0, "something is back with the old key");
        (uint256 powers, string memory first) = _oldKeyPowersAnywhere();
        assertEq(powers, 0, first);
        assertFalse(_isIntegrationSigner(OLD_KEY), "integration signer");
        assertTrue(_timelockIsUsable(), "Timelock still usable");
    }
}
