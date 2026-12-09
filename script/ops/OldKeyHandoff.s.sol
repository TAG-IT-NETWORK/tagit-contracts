// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Script, console2} from "@forge-std/Script.sol";
import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/**
 * @title OldKeyHandoff
 * @author TAG IT Network
 * @notice VEST-T06: the retired deployer key hands everything it still controls in the
 *         LIVE Base Sepolia deployment to the TimelockController, and its TAGIT to SUPPLY_TO.
 *
 * Read from the chain on 2026-12-09 (and checked again by an independent review the same
 * day), the retired key 0x458B…Cb3D still held, in the live deployment:
 *   - owner of 20 contracts: Token, Staking, Governor, Emissions, Burner, Vesting,
 *     wTAGStaking, Programs, Paymaster, AccountFactory, CCIPAdapter, the three Agent
 *     registries, RoboticAuthorizer, IntegrationFactory, IdentityBadge,
 *     VerificationEscrow, ReputationStaking and the TAG IT Voucher. On the upgradeable
 *     ones, owner = the right to upgrade.
 *   - "governor" of Staking, Emissions, Burner, Programs (set by the owner) and of
 *     Paymaster, AccountFactory, CCIPAdapter (set by the governor itself);
 *     AccountFactory's protocol guardian (given to every new smart account);
 *     governor AND only signer of the Treasury; VerificationEscrow's trusted oracle;
 *     admin and minter of wTAG; identity badges 1 and 10; a working IntegrationFactory
 *     signer (1 of 1 needed; the other two signers have no keys).
 *   - 7,777,776,233 of the 7,777,777,333 TAGIT.
 * The core (TAGITCore, TAGITAccess, CapabilityBadge, Recovery) belongs to the Timelock
 * since the August 2026 key ceremony; nothing here touches it.
 *
 * NOT done by this script, reported at the end as known leftovers:
 *   - the Governor's guardian (setGuardian is governance-only and the Governor holds no
 *     role on the Timelock): needs a Governor upgrade by the Timelock afterwards.
 *   - the March 2026 deployment (an older Timelock where the old key is still proposer,
 *     an older token holding 7.78B, about 25 contracts): nothing live points at it, and
 *     Artem put it out of scope on 2026-12-09.
 *
 * Every step is skipped when already done, so a run that stops half way is finished by
 * running it again. Order matters: setters that need the old key as owner or governor run
 * before ownership moves; wTAG's renounces are the very last transactions.
 *
 * Dry run (simulates everything except the two IntegrationFactory signatures):
 *   SKIP_INTEGRATION_SIGNERS=true forge script script/ops/OldKeyHandoff.s.sol \
 *     --rpc-url base_sepolia --chain 84532 --sender 0x458B4d0c3a55006965Fd13D6af7B8509De51Cb3D
 * Real run (Artem only, after his yes), signed by the retired key, ONE transaction at a time:
 *   forge script script/ops/OldKeyHandoff.s.sol --rpc-url base_sepolia --chain 84532 \
 *     --account <old-key keystore> --sender 0x458B4d0c3a55006965Fd13D6af7B8509De51Cb3D \
 *     --broadcast --slow
 *   --slow is REQUIRED: it waits for each transaction before sending the next, so wTAG's
 *   renounces are never sent unless the Timelock's grants landed first.
 * Options: SUPPLY_TO=<address> (default: the Timelock; Artem's decision 2026-12-09: the TAGIT
 *   stay with the Timelock until the allocation spec, VEST-T03, says where they go).
 */
abstract contract OldKeyHandoffPlan {
    error BadSupplyDestination(address to);
    error TokenTransferFailed();
    error WrongChain(uint256 chainId);
    error TimelockNotUsable();
    error HandoffIncomplete(uint256 itemsLeft);
    error NoOracleToHandTo(address oracle);

    // ─── Who ──────────────────────────────────────────────────────────────────
    address internal constant OLD_KEY = 0x458B4d0c3a55006965Fd13D6af7B8509De51Cb3D;
    address internal constant TIMELOCK = 0xfdA2478dB73064eF770f4e5E5b97BC83801126e1;
    /// KEY_A: the Timelock's proposer, executor and canceller since the key ceremony.
    address internal constant TIMELOCK_OPERATOR = 0xA155a6ce930cAcbBDfe830e802DA324555A9fAD4;
    /// TAGITCore proxy: its trusted oracle is the services signer VerificationEscrow must trust.
    address internal constant CORE = 0x3aDc7EFDb58Ae85483eFf5D4966D916185f31d1D;

    // ─── Token side ─────────────────────────────────────────────────────────────
    address internal constant TOKEN = 0x5f98B83cD7Aef769cc51D2FB739BA49D561170DE;
    address internal constant STAKING = 0xB22F5688559D07e3a12DBB89f0481b967407F267;
    address internal constant GOVERNOR = 0xCF67DF870EccBB7838c3ab7876467c89d84dce89;
    address internal constant TREASURY = 0xa4a3720d705334f409DD24836CC75d642125f759;
    address internal constant EMISSIONS = 0x0672fcC5b753786C2cD1805494fF094CB5d6E579;
    address internal constant BURNER = 0xCB8AbCe0770C499B789481F8c6C20Fa0d6980d2a;
    address internal constant VESTING = 0x7dd4c98a2aFE60eE06bA5c136dBeb7f93DD2699D;
    address internal constant WTAG = 0x746385e59aCB225779D64e74200e464a3f1C23d0;
    address internal constant WTAG_STAKING = 0xBd4c4848C9fF09B7955a193E3b96456344D9acBe;

    // ─── Everything else the old key controls in the live deployment ───────────
    address internal constant PROGRAMS = 0x62a3CF048E66BE0119F0ccD97Ec964B726B9a982;
    address internal constant PAYMASTER = 0x6fFFa92efb419E812d5c9C9D0c1B1a0f5c6fFd1C;
    address internal constant ACCOUNT_FACTORY = 0x3ed2c0E92F0e52dC68d04172aD37df4724893aD3;
    address internal constant CCIP_ADAPTER = 0x5e190F6Ebde4BD1e11a5566a1e81a933cdDf3505;
    address internal constant AGENT_IDENTITY = 0x0611FE60f6E37230bDaf04c5F2Ac2dc9012130a9;
    address internal constant AGENT_REPUTATION = 0x32be6C82A57d5bCe897538d7dA4109eA0eeB0aA1;
    address internal constant AGENT_VALIDATION = 0x34766dBa7040C2c8817f1Ee1e448209826DD607e;
    address internal constant ROBOTIC_AUTHORIZER = 0x5C38684d87e826589Ec5Ed401D94C9671caE9f40;
    address internal constant INTEGRATION_FACTORY = 0xd68919371c26700dDb8252aD1825Aa02a0381a86;
    address internal constant IDENTITY_BADGE = 0xebdAC9A0663c02a7297681b078aaD893EF345030;
    address internal constant ESCROW = 0x4c9aACfcb64169E3BC187c227c4C0e0a5CFDA1cF;
    address internal constant REPUTATION_STAKING = 0x4154af74DA2B3a98096317100296966Ade15574A;
    /// "TAG IT Voucher" (vTAG) proxy; its source is not in this repo, only owner() is used.
    address internal constant VOUCHER = 0xc7fB8B6A838449a19d138601cF1711C5f36Fd655;

    bytes32 internal constant DEFAULT_ADMIN_ROLE = 0x00;
    bytes32 internal constant MINTER_ROLE = keccak256("MINTER_ROLE");
    bytes32 internal constant PROPOSER_ROLE = keccak256("PROPOSER_ROLE");
    bytes32 internal constant EXECUTOR_ROLE = keccak256("EXECUTOR_ROLE");
    bytes32 internal constant CANCELLER_ROLE = keccak256("CANCELLER_ROLE");

    /// Every single-owner contract the old key owns, in the order they are handed over.
    function ownedContracts() internal pure returns (address[] memory list) {
        list = new address[](20);
        list[0] = TOKEN;
        list[1] = STAKING;
        list[2] = GOVERNOR;
        list[3] = EMISSIONS;
        list[4] = BURNER;
        list[5] = VESTING;
        list[6] = WTAG_STAKING;
        list[7] = PROGRAMS;
        list[8] = PAYMASTER;
        list[9] = ACCOUNT_FACTORY;
        list[10] = CCIP_ADAPTER;
        list[11] = AGENT_IDENTITY;
        list[12] = AGENT_REPUTATION;
        list[13] = AGENT_VALIDATION;
        list[14] = ROBOTIC_AUTHORIZER;
        list[15] = INTEGRATION_FACTORY;
        list[16] = IDENTITY_BADGE;
        list[17] = ESCROW;
        list[18] = REPUTATION_STAKING;
        list[19] = VOUCHER;
    }

    /// Contracts whose "governor" is set by the OWNER (so: before ownership moves).
    function ownerSetsGovernor() internal pure returns (address[] memory list) {
        list = new address[](4);
        list[0] = STAKING;
        list[1] = EMISSIONS;
        list[2] = BURNER;
        list[3] = PROGRAMS;
    }

    /// Contracts whose "governor" is set by the GOVERNOR itself.
    function governorSetsGovernor() internal pure returns (address[] memory list) {
        list = new address[](3);
        list[0] = PAYMASTER;
        list[1] = ACCOUNT_FACTORY;
        list[2] = CCIP_ADAPTER;
    }

    /// Identity badge ids that exist (TAGIT BIDGES). The old key held 1 and 10.
    function badgeIds() internal pure returns (uint256[] memory ids) {
        ids = new uint256[](7);
        ids[0] = 1;
        ids[1] = 2;
        ids[2] = 3;
        ids[3] = 10;
        ids[4] = 11;
        ids[5] = 20;
        ids[6] = 21;
    }

    /**
     * @notice Refuses to hand anything to a Timelock nobody can use, or one the old key
     *         still has a say in: it must have code and a delay, KEY_A as proposer and
     *         executor, and the old key must hold none of its roles.
     */
    function _timelockIsUsable() internal view returns (bool) {
        if (TIMELOCK.code.length == 0) return false;
        if (ITimelockLike(TIMELOCK).getMinDelay() == 0) return false;
        IAccessControl t = IAccessControl(TIMELOCK);
        if (!t.hasRole(PROPOSER_ROLE, TIMELOCK_OPERATOR) || !t.hasRole(EXECUTOR_ROLE, TIMELOCK_OPERATOR)) {
            return false;
        }
        return !t.hasRole(DEFAULT_ADMIN_ROLE, OLD_KEY) && !t.hasRole(PROPOSER_ROLE, OLD_KEY)
            && !t.hasRole(EXECUTOR_ROLE, OLD_KEY) && !t.hasRole(CANCELLER_ROLE, OLD_KEY);
    }

    /**
     * @notice The hand-over, without the IntegrationFactory signers (see
     *         _swapIntegrationSigners). Must be called with msg.sender = OLD_KEY. Each step
     *         is skipped when already done, or when the old key can no longer do it (then
     *         _leftWithOldKey reports it, for the Timelock to finish).
     */
    function _handoff(address supplyTo) internal {
        if (supplyTo == address(0) || supplyTo == OLD_KEY) revert BadSupplyDestination(supplyTo);

        // 1. The token supply leaves the old key.
        uint256 supply = IERC20(TOKEN).balanceOf(OLD_KEY);
        if (supply > 0 && !IERC20(TOKEN).transfer(supplyTo, supply)) revert TokenTransferFailed();

        // 2. Governors set by the owner, while the old key is still the owner.
        address[] memory byOwner = ownerSetsGovernor();
        for (uint256 i = 0; i < byOwner.length; i++) {
            if (IGovernedLike(byOwner[i]).governor() != TIMELOCK && IOwnableLike(byOwner[i]).owner() == OLD_KEY) {
                IGovernedLike(byOwner[i]).setGovernor(TIMELOCK);
            }
        }

        // 3. Governors set by the governor. AccountFactory's guardian first: it is the
        //    governor's to change.
        if (IGovernedLike(ACCOUNT_FACTORY).governor() == OLD_KEY) {
            if (IAccountFactoryLike(ACCOUNT_FACTORY).protocolGuardian() == OLD_KEY) {
                IAccountFactoryLike(ACCOUNT_FACTORY).setProtocolGuardian(TIMELOCK);
            }
        }
        address[] memory byGovernor = governorSetsGovernor();
        for (uint256 i = 0; i < byGovernor.length; i++) {
            if (IGovernedLike(byGovernor[i]).governor() == OLD_KEY) IGovernedLike(byGovernor[i]).setGovernor(TIMELOCK);
        }

        // 4. Treasury: drop the old key as a signer, then hand over the governor.
        if (ITreasuryLike(TREASURY).governor() == OLD_KEY) {
            if (ITreasuryLike(TREASURY).isSigner(OLD_KEY)) ITreasuryLike(TREASURY).setSigner(OLD_KEY, false);
            ITreasuryLike(TREASURY).setGovernor(TIMELOCK);
        }

        // 5. VerificationEscrow trusts the services signer, as TAGITCore does.
        if (IOwnableLike(ESCROW).owner() == OLD_KEY && IEscrowLike(ESCROW).trustedOracle() == OLD_KEY) {
            address oracle = ICoreLike(CORE).trustedOracle();
            if (oracle == address(0) || oracle == OLD_KEY) revert NoOracleToHandTo(oracle);
            IEscrowLike(ESCROW).setTrustedOracle(oracle);
        }

        // 6. wTAG: the Timelock gets both roles now; the old key gives them up at the end.
        IAccessControl wtag = IAccessControl(WTAG);
        if (wtag.hasRole(DEFAULT_ADMIN_ROLE, OLD_KEY)) {
            if (!wtag.hasRole(DEFAULT_ADMIN_ROLE, TIMELOCK)) wtag.grantRole(DEFAULT_ADMIN_ROLE, TIMELOCK);
            if (!wtag.hasRole(MINTER_ROLE, TIMELOCK)) wtag.grantRole(MINTER_ROLE, TIMELOCK);
        }

        // 7. The identity badges the old key holds, while it still owns the badge contract.
        if (IOwnableLike(IDENTITY_BADGE).owner() == OLD_KEY) {
            uint256[] memory ids = badgeIds();
            for (uint256 i = 0; i < ids.length; i++) {
                if (IIdentityBadgeLike(IDENTITY_BADGE).hasIdentity(OLD_KEY, ids[i])) {
                    IIdentityBadgeLike(IDENTITY_BADGE).revokeIdentity(OLD_KEY, ids[i]);
                }
            }
        }

        // 8. Ownership.
        address[] memory owned = ownedContracts();
        for (uint256 i = 0; i < owned.length; i++) {
            if (IOwnableLike(owned[i]).owner() == OLD_KEY) IOwnableLike(owned[i]).transferOwnership(TIMELOCK);
        }

        // 9. Last: wTAG renounces, only once the Timelock holds the admin role.
        if (wtag.hasRole(DEFAULT_ADMIN_ROLE, TIMELOCK)) {
            if (wtag.hasRole(MINTER_ROLE, OLD_KEY)) wtag.renounceRole(MINTER_ROLE, OLD_KEY);
            if (wtag.hasRole(DEFAULT_ADMIN_ROLE, OLD_KEY)) wtag.renounceRole(DEFAULT_ADMIN_ROLE, OLD_KEY);
        }
    }

    /**
     * @notice The message IntegrationFactory checks for a signer change:
     *         keccak256(abi.encodePacked(op, signer, nonce)), signed with the EIP-191 prefix.
     *         It names no chain and no contract, so a signature is good on any
     *         IntegrationFactory that has the same signer and nonce.
     */
    function _integrationDigest(string memory op, address signer, uint256 nonce) internal pure returns (bytes32) {
        bytes32 messageHash = keccak256(abi.encodePacked(op, signer, nonce));
        return keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", messageHash));
    }

    /**
     * @notice IntegrationFactory: KEY_A becomes a signer, then the old key stops being one.
     *         Each needs one signature from a current signer (1 of 1 required), made for
     *         the factory's nonce at that moment (n, then n + 1).
     */
    function _swapIntegrationSigners(bytes memory addSig, bytes memory removeSig) internal {
        IIntegrationFactoryLike f = IIntegrationFactoryLike(INTEGRATION_FACTORY);
        if (!_isIntegrationSigner(OLD_KEY)) return;
        if (!_isIntegrationSigner(TIMELOCK_OPERATOR)) {
            bytes[] memory a = new bytes[](1);
            a[0] = addSig;
            f.addSigner(TIMELOCK_OPERATOR, a);
        }
        bytes[] memory r = new bytes[](1);
        r[0] = removeSig;
        f.removeSigner(OLD_KEY, r);
    }

    /**
     * @notice The two messages to sign for _swapIntegrationSigners, for the factory's
     *         nonce now: ADD_SIGNER(KEY_A) at n, then REMOVE_SIGNER(old key) at n + 1
     *         (at n when KEY_A is already a signer and only the removal is sent).
     */
    function _integrationMessages() internal view returns (bytes32 addDigest, bytes32 removeDigest) {
        uint256 n = IIntegrationFactoryLike(INTEGRATION_FACTORY).nonce();
        bool addFirst = !_isIntegrationSigner(TIMELOCK_OPERATOR);
        addDigest = _integrationDigest("ADD_SIGNER", TIMELOCK_OPERATOR, n);
        removeDigest = _integrationDigest("REMOVE_SIGNER", OLD_KEY, addFirst ? n + 1 : n);
    }

    function _isIntegrationSigner(address who) internal view returns (bool) {
        address[] memory s = IIntegrationFactoryLike(INTEGRATION_FACTORY).getSigners();
        for (uint256 i = 0; i < s.length; i++) {
            if (s[i] == who) return true;
        }
        return false;
    }

    /// @notice What the old key still controls that this script hands over. Empty = done.
    function _leftWithOldKey() internal view returns (string[] memory found, uint256 n) {
        found = new string[](48);
        address[] memory owned = ownedContracts();
        for (uint256 i = 0; i < owned.length; i++) {
            if (IOwnableLike(owned[i]).owner() != TIMELOCK) {
                found[n++] = string.concat("owner not Timelock: ", _hex(owned[i]));
            }
        }
        address[] memory byOwner = ownerSetsGovernor();
        for (uint256 i = 0; i < byOwner.length; i++) {
            if (IGovernedLike(byOwner[i]).governor() != TIMELOCK) {
                found[n++] = string.concat("governor not Timelock: ", _hex(byOwner[i]));
            }
        }
        address[] memory byGovernor = governorSetsGovernor();
        for (uint256 i = 0; i < byGovernor.length; i++) {
            if (IGovernedLike(byGovernor[i]).governor() != TIMELOCK) {
                found[n++] = string.concat("governor not Timelock: ", _hex(byGovernor[i]));
            }
        }
        if (IAccountFactoryLike(ACCOUNT_FACTORY).protocolGuardian() == OLD_KEY) {
            found[n++] = "AccountFactory protocol guardian: old key";
        }
        if (ITreasuryLike(TREASURY).governor() != TIMELOCK) found[n++] = "Treasury governor not Timelock";
        if (ITreasuryLike(TREASURY).isSigner(OLD_KEY)) found[n++] = "Treasury signer: old key";
        if (IEscrowLike(ESCROW).trustedOracle() == OLD_KEY) found[n++] = "VerificationEscrow oracle: old key";
        IAccessControl wtag = IAccessControl(WTAG);
        if (wtag.hasRole(DEFAULT_ADMIN_ROLE, OLD_KEY)) found[n++] = "wTAG admin: old key";
        if (wtag.hasRole(MINTER_ROLE, OLD_KEY)) found[n++] = "wTAG minter: old key";
        if (!wtag.hasRole(DEFAULT_ADMIN_ROLE, TIMELOCK)) found[n++] = "wTAG admin: not Timelock";
        if (IIdentityBadgeLike(IDENTITY_BADGE).balanceOf(OLD_KEY) != 0) found[n++] = "identity badge: old key";
        if (IERC20(TOKEN).balanceOf(OLD_KEY) != 0) found[n++] = "TAGIT supply: old key";
    }

    /// @notice What stays with the old key after this script, by design (see the header).
    function _knownLeftovers() internal view returns (string[] memory found, uint256 n) {
        found = new string[](4);
        if (IGovernorLike(GOVERNOR).guardian() == OLD_KEY) {
            found[n++] = "Governor guardian: old key (needs a Governor upgrade by the Timelock)";
        }
        if (_isIntegrationSigner(OLD_KEY)) {
            found[n++] = "IntegrationFactory signer: old key (run without SKIP_INTEGRATION_SIGNERS)";
        }
    }

    function _hex(address a) internal pure returns (string memory) {
        bytes memory s = new bytes(42);
        bytes16 digits = "0123456789abcdef";
        s[0] = "0";
        s[1] = "x";
        for (uint256 i = 0; i < 20; i++) {
            uint8 b = uint8(uint160(a) >> (8 * (19 - i)));
            s[2 + i * 2] = digits[b >> 4];
            s[3 + i * 2] = digits[b & 0x0f];
        }
        return string(s);
    }
}

interface IOwnableLike {
    function owner() external view returns (address);
    function transferOwnership(address newOwner) external;
}

interface IGovernedLike {
    function governor() external view returns (address);
    function setGovernor(address newGovernor) external;
}

interface IAccountFactoryLike {
    function protocolGuardian() external view returns (address);
    function setProtocolGuardian(address newGuardian) external;
}

interface ITreasuryLike {
    function governor() external view returns (address);
    function isSigner(address signer) external view returns (bool);
    function setGovernor(address newGovernor) external;
    function setSigner(address signer, bool active) external;
}

interface IEscrowLike {
    function trustedOracle() external view returns (address);
    function setTrustedOracle(address newOracle) external;
}

interface ICoreLike {
    function trustedOracle() external view returns (address);
}

interface IGovernorLike {
    function guardian() external view returns (address);
}

interface IIdentityBadgeLike {
    function hasIdentity(address account, uint256 badgeId) external view returns (bool);
    function revokeIdentity(address account, uint256 badgeId) external;
    function balanceOf(address account) external view returns (uint256);
}

interface IIntegrationFactoryLike {
    function nonce() external view returns (uint256);
    function getSigners() external view returns (address[] memory);
    function addSigner(address signer, bytes[] calldata signatures) external;
    function removeSigner(address signer, bytes[] calldata signatures) external;
}

interface ITimelockLike {
    function getMinDelay() external view returns (uint256);
}

contract OldKeyHandoff is Script, OldKeyHandoffPlan {
    function run() external {
        if (block.chainid != 84532) revert WrongChain(block.chainid);
        if (!_timelockIsUsable()) revert TimelockNotUsable();
        address supplyTo = vm.envOr("SUPPLY_TO", TIMELOCK);
        bool skipSigners = vm.envOr("SKIP_INTEGRATION_SIGNERS", false);
        console2.log("TAGIT moving to:", supplyTo);
        console2.log("TAGIT amount   :", IERC20(TOKEN).balanceOf(OLD_KEY));

        // The two signatures come from the old key's own wallet (--account / --private-key).
        bytes memory addSig;
        bytes memory removeSig;
        if (!skipSigners && _isIntegrationSigner(OLD_KEY)) {
            (bytes32 addDigest, bytes32 removeDigest) = _integrationMessages();
            addSig = _signAsOldKey(addDigest);
            removeSig = _signAsOldKey(removeDigest);
        }

        vm.startBroadcast(OLD_KEY);
        _handoff(supplyTo);
        if (!skipSigners) _swapIntegrationSigners(addSig, removeSig);
        vm.stopBroadcast();

        (string[] memory found, uint256 n2) = _leftWithOldKey();
        for (uint256 i = 0; i < n2; i++) {
            console2.log("STILL WITH OLD KEY:", found[i]);
        }
        if (n2 != 0) revert HandoffIncomplete(n2);
        (string[] memory later, uint256 m) = _knownLeftovers();
        for (uint256 i = 0; i < m; i++) {
            console2.log("LEFT FOR LATER   :", later[i]);
        }
        console2.log("Done: everything this script hands over is with the Timelock.");
    }

    function _signAsOldKey(bytes32 digest) internal returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(OLD_KEY, digest);
        return abi.encodePacked(r, s, v);
    }
}
