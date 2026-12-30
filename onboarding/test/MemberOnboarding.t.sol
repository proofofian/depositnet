// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {MemberOnboarding, IAllowList} from "../src/MemberOnboarding.sol";

/// @notice Stand-in for Subnet-EVM's allowlist precompile, placed at the
///         precompile address with vm.etch. It follows the same rule as
///         subnet-evm v0.8.0 (precompile/allowlist/role.go, CanModify): an
///         admin may change anything, a manager may only move an address
///         between none (0) and enabled (1), everyone else may change nothing.
contract MockAllowList is IAllowList {
    uint256 constant NONE = 0;
    uint256 constant ENABLED = 1;
    uint256 constant ADMIN = 2;
    uint256 constant MANAGER = 3;

    error CannotModifyAllowList(address caller, uint256 fromRole, uint256 toRole);

    mapping(address => uint256) public roles;

    /// @dev Test setup only: the real precompile is seeded from genesis.
    function seed(address addr, uint256 role) external {
        roles[addr] = role;
    }

    function setAdmin(address addr) external {
        _set(addr, ADMIN);
    }

    function setManager(address addr) external {
        _set(addr, MANAGER);
    }

    function setEnabled(address addr) external {
        _set(addr, ENABLED);
    }

    function setNone(address addr) external {
        _set(addr, NONE);
    }

    function readAllowList(address addr) external view returns (uint256) {
        return roles[addr];
    }

    function _set(address addr, uint256 to) internal {
        uint256 caller = roles[msg.sender];
        uint256 from = roles[addr];
        bool ok = caller == ADMIN
            || (caller == MANAGER && (from == NONE || from == ENABLED) && (to == NONE || to == ENABLED));
        if (!ok) revert CannotModifyAllowList(msg.sender, from, to);
        roles[addr] = to;
    }
}

contract MemberOnboardingTest is Test {
    address constant PRECOMPILE = 0x0200000000000000000000000000000000000002;

    MockAllowList allowList = MockAllowList(PRECOMPILE);
    MemberOnboarding onboarding;

    address centralBank = makeAddr("central bank");
    address officer1 = makeAddr("officer 1");
    address officer2 = makeAddr("officer 2");
    address officer3 = makeAddr("officer 3");
    address bankC = makeAddr("bank C");
    address stranger = makeAddr("stranger");

    function setUp() public {
        vm.etch(PRECOMPILE, address(new MockAllowList()).code);
        allowList.seed(centralBank, 2);
        allowList.seed(officer1, 1);
        allowList.seed(officer2, 1);
        allowList.seed(officer3, 1);
        onboarding = _deploy(_officers(officer1, officer2), 2);
    }

    function _officers(address a, address b) internal pure returns (address[] memory list) {
        list = new address[](2);
        list[0] = a;
        list[1] = b;
    }

    function _deploy(address[] memory officers, uint256 threshold) internal returns (MemberOnboarding o) {
        o = new MemberOnboarding(officers, threshold);
        vm.prank(centralBank);
        allowList.setManager(address(o));
    }

    // ------------------------------------------------------------ adding

    function test_OneApprovalDoesNotEnable() public {
        vm.prank(officer1);
        uint256 id = onboarding.propose(bankC);
        assertEq(allowList.readAllowList(bankC), 0);
        (address member, uint256 approvals, bool executed) = onboarding.proposal(id);
        assertEq(member, bankC);
        assertEq(approvals, 1);
        assertFalse(executed);
    }

    function test_TwoDifferentOfficersEnable() public {
        vm.prank(officer1);
        uint256 id = onboarding.propose(bankC);
        vm.expectEmit(address(onboarding));
        emit MemberOnboarding.MemberAdded(id, bankC);
        vm.prank(officer2);
        onboarding.approve(id);
        assertEq(allowList.readAllowList(bankC), 1);
        (,, bool executed) = onboarding.proposal(id);
        assertTrue(executed);
    }

    function test_SameOfficerTwiceReverts() public {
        vm.prank(officer1);
        uint256 id = onboarding.propose(bankC);
        vm.prank(officer1);
        vm.expectRevert(abi.encodeWithSelector(MemberOnboarding.AlreadyApproved.selector, id, officer1));
        onboarding.approve(id);
        assertEq(allowList.readAllowList(bankC), 0);
    }

    function test_NonOfficersRevert() public {
        vm.startPrank(stranger);
        vm.expectRevert(abi.encodeWithSelector(MemberOnboarding.NotOfficer.selector, stranger));
        onboarding.propose(bankC);
        vm.stopPrank();

        vm.prank(officer1);
        uint256 id = onboarding.propose(bankC);

        vm.startPrank(centralBank); // even the admin is not an officer of this contract
        vm.expectRevert(abi.encodeWithSelector(MemberOnboarding.NotOfficer.selector, centralBank));
        onboarding.approve(id);
        vm.expectRevert(abi.encodeWithSelector(MemberOnboarding.NotOfficer.selector, centralBank));
        onboarding.suspend(officer1);
        vm.stopPrank();
    }

    function test_ApprovingExecutedProposalReverts() public {
        MemberOnboarding three = _deploy(_three(), 2);
        vm.prank(officer1);
        uint256 id = three.propose(bankC);
        vm.prank(officer2);
        three.approve(id);
        vm.prank(officer3);
        vm.expectRevert(abi.encodeWithSelector(MemberOnboarding.AlreadyExecuted.selector, id));
        three.approve(id);
    }

    function test_ProposingExistingMemberReverts() public {
        vm.prank(officer1);
        vm.expectRevert(abi.encodeWithSelector(MemberOnboarding.NotNewMember.selector, officer2, 1));
        onboarding.propose(officer2);
        vm.prank(officer1);
        vm.expectRevert(abi.encodeWithSelector(MemberOnboarding.NotNewMember.selector, centralBank, 2));
        onboarding.propose(centralBank);
    }

    function test_FinalApprovalRechecksMember() public {
        vm.prank(officer1);
        uint256 id = onboarding.propose(bankC);
        vm.prank(centralBank);
        allowList.setEnabled(bankC); // enabled by other means in the meantime
        vm.prank(officer2);
        vm.expectRevert(abi.encodeWithSelector(MemberOnboarding.NotNewMember.selector, bankC, 1));
        onboarding.approve(id);
    }

    function test_UnknownProposalReverts() public {
        vm.prank(officer1);
        vm.expectRevert(abi.encodeWithSelector(MemberOnboarding.UnknownProposal.selector, 7));
        onboarding.approve(7);
    }

    function test_WithoutManagerRoleTheChainRefuses() public {
        MemberOnboarding noRole = new MemberOnboarding(_officers(officer1, officer2), 2);
        vm.prank(officer1);
        uint256 id = noRole.propose(bankC);
        vm.prank(officer2);
        vm.expectRevert(abi.encodeWithSelector(MockAllowList.CannotModifyAllowList.selector, address(noRole), 0, 1));
        noRole.approve(id);
    }

    // ------------------------------------------------------------ suspending

    function test_SuspendWorks() public {
        allowList.seed(bankC, 1);
        vm.expectEmit(address(onboarding));
        emit MemberOnboarding.MemberSuspended(bankC, officer2);
        vm.prank(officer2);
        onboarding.suspend(bankC);
        assertEq(allowList.readAllowList(bankC), 0);
    }

    function test_SuspendingANonMemberReverts() public {
        // bankC has role 0: it was never let in, so there is nothing to suspend
        // and no MemberSuspended event may be emitted for it.
        vm.prank(officer1);
        vm.expectRevert(abi.encodeWithSelector(MemberOnboarding.NotMember.selector, bankC));
        onboarding.suspend(bankC);
        vm.prank(officer1);
        vm.expectRevert(abi.encodeWithSelector(MemberOnboarding.NotMember.selector, address(0)));
        onboarding.suspend(address(0));
        assertEq(allowList.readAllowList(bankC), 0);
    }

    function test_OfficerCannotSuspendAnotherOfficer() public {
        vm.prank(officer1);
        vm.expectRevert(abi.encodeWithSelector(MemberOnboarding.OfficerCannotBeSuspended.selector, officer2));
        onboarding.suspend(officer2);
        assertEq(allowList.readAllowList(officer2), 1);
    }

    function test_SuspendingTheAdminIsRefused() public {
        vm.prank(officer1);
        vm.expectRevert(abi.encodeWithSelector(MockAllowList.CannotModifyAllowList.selector, address(onboarding), 2, 0));
        onboarding.suspend(centralBank);
        assertEq(allowList.readAllowList(centralBank), 2);
    }

    // ------------------------------------------------------------ constructor

    function test_BadThresholdsRevert() public {
        address[] memory two = _officers(officer1, officer2);
        vm.expectRevert(abi.encodeWithSelector(MemberOnboarding.InvalidThreshold.selector, 1, 2));
        new MemberOnboarding(two, 1);
        vm.expectRevert(abi.encodeWithSelector(MemberOnboarding.InvalidThreshold.selector, 3, 2));
        new MemberOnboarding(two, 3);
        vm.expectRevert(abi.encodeWithSelector(MemberOnboarding.InvalidThreshold.selector, 0, 2));
        new MemberOnboarding(two, 0);
        vm.expectRevert(abi.encodeWithSelector(MemberOnboarding.InvalidThreshold.selector, 2, 0));
        new MemberOnboarding(new address[](0), 2);
    }

    function test_BadOfficerListsRevert() public {
        vm.expectRevert(abi.encodeWithSelector(MemberOnboarding.DuplicateOfficer.selector, officer1));
        new MemberOnboarding(_officers(officer1, officer1), 2);
        vm.expectRevert(MemberOnboarding.ZeroAddress.selector);
        new MemberOnboarding(_officers(officer1, address(0)), 2);
    }

    function test_OfficersAndThresholdAreFixed() public view {
        address[] memory list = onboarding.officers();
        assertEq(list.length, 2);
        assertEq(list[0], officer1);
        assertEq(list[1], officer2);
        assertEq(onboarding.threshold(), 2);
    }

    function _three() internal view returns (address[] memory list) {
        list = new address[](3);
        list[0] = officer1;
        list[1] = officer2;
        list[2] = officer3;
    }
}
