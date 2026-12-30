// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice The allowlist interface that Subnet-EVM exposes at its permission
///         precompiles. Roles: 0 none, 1 enabled, 2 admin, 3 manager.
interface IAllowList {
    function setAdmin(address addr) external;
    function setManager(address addr) external;
    function setEnabled(address addr) external;
    function setNone(address addr) external;
    function readAllowList(address addr) external view returns (uint256 role);
}

/// @title MemberOnboarding
/// @notice Lets new institutions onto depositnet only when a set number of
///         different officers agree, and lets any single officer cut a member
///         off at once.
/// @dev    Give this contract the Manager role (3) on the transaction allowlist.
///         Subnet-EVM lets a Manager move an address only between "none" and
///         "enabled", so this contract can never create, change or remove an
///         admin or another manager. The central bank stays the only admin.
///
///         Adding a member needs `threshold` approvals; suspending needs one.
///         That asymmetry is deliberate: letting someone in should take two
///         people, stopping a bad actor should not have to wait for a second.
///         Officers themselves cannot be suspended through this contract.
///
///         Officers and the threshold are fixed when the contract is deployed.
///         To change them, the central bank deploys a new contract, gives it the
///         Manager role and removes the role from the old one.
contract MemberOnboarding {
    /// @notice The transaction allowlist precompile.
    IAllowList public constant TX_ALLOW_LIST = IAllowList(0x0200000000000000000000000000000000000002);

    uint256 internal constant ROLE_NONE = 0;

    struct Proposal {
        address member;
        uint256 approvals;
        bool executed;
    }

    /// @notice How many different officers must approve before a member is added.
    uint256 public immutable threshold;

    address[] private _officers;
    mapping(address => bool) public isOfficer;

    Proposal[] private _proposals;
    mapping(uint256 id => mapping(address officer => bool)) public hasApproved;

    /// @notice A new member was proposed. The proposer's approval is the first.
    event Proposed(uint256 indexed id, address indexed member, address indexed officer);
    /// @notice An officer approved a proposal; `approvals` is the new total.
    event Approved(uint256 indexed id, address indexed officer, uint256 approvals);
    /// @notice The member was enabled on the transaction allowlist.
    event MemberAdded(uint256 indexed id, address indexed member);
    /// @notice An officer removed a member from the transaction allowlist.
    event MemberSuspended(address indexed member, address indexed officer);

    error NotOfficer(address caller);
    error InvalidThreshold(uint256 threshold, uint256 officerCount);
    error ZeroAddress();
    error DuplicateOfficer(address officer);
    error NotNewMember(address member, uint256 role);
    error UnknownProposal(uint256 id);
    error AlreadyApproved(uint256 id, address officer);
    error AlreadyExecuted(uint256 id);
    error OfficerCannotBeSuspended(address member);
    error NotMember(address member);

    modifier onlyOfficer() {
        if (!isOfficer[msg.sender]) revert NotOfficer(msg.sender);
        _;
    }

    /// @param officers_   The people who may propose, approve and suspend.
    /// @param threshold_  Approvals needed to add a member: at least 2, and no
    ///                    more than the number of officers.
    constructor(address[] memory officers_, uint256 threshold_) {
        if (threshold_ < 2 || threshold_ > officers_.length) {
            revert InvalidThreshold(threshold_, officers_.length);
        }
        for (uint256 i; i < officers_.length; ++i) {
            address officer = officers_[i];
            // A bad officer list must stop the deployment, so reverting here is intended.
            // forge-lint: disable-next-line(require-revert-in-loop)
            if (officer == address(0)) revert ZeroAddress();
            // forge-lint: disable-next-line(require-revert-in-loop)
            if (isOfficer[officer]) revert DuplicateOfficer(officer);
            isOfficer[officer] = true;
            _officers.push(officer);
        }
        threshold = threshold_;
    }

    /// @notice Propose letting `member` onto the chain. Only an address with no
    ///         role can be proposed. Your proposal counts as your approval.
    /// @return id The proposal's number, used to approve it.
    function propose(address member) external onlyOfficer returns (uint256 id) {
        if (member == address(0)) revert ZeroAddress();
        _requireNoRole(member);
        id = _proposals.length;
        _proposals.push(Proposal({member: member, approvals: 1, executed: false}));
        hasApproved[id][msg.sender] = true;
        emit Proposed(id, member, msg.sender);
        emit Approved(id, msg.sender, 1);
    }

    /// @notice Approve proposal `id`. Each officer may approve a proposal once.
    ///         The approval that reaches the threshold enables the member.
    function approve(uint256 id) external onlyOfficer {
        if (id >= _proposals.length) revert UnknownProposal(id);
        Proposal storage p = _proposals[id];
        if (p.executed) revert AlreadyExecuted(id);
        if (hasApproved[id][msg.sender]) revert AlreadyApproved(id, msg.sender);

        hasApproved[id][msg.sender] = true;
        uint256 approvals = ++p.approvals;
        emit Approved(id, msg.sender, approvals);

        if (approvals >= threshold) {
            // The member may have been given a role since the proposal was made.
            _requireNoRole(p.member);
            p.executed = true;
            emit MemberAdded(id, p.member);
            TX_ALLOW_LIST.setEnabled(p.member);
        }
    }

    /// @notice Remove `member` from the transaction allowlist right away. One
    ///         officer is enough. An officer cannot be suspended here, so one
    ///         officer cannot shut out the others; officers are removed only by
    ///         the central bank, which can call setNone directly as admin. The
    ///         chain itself refuses this for an admin or a manager, so officers
    ///         cannot lock out the central bank either.
    function suspend(address member) external onlyOfficer {
        if (isOfficer[member]) revert OfficerCannotBeSuspended(member);
        // Only an address that is actually on the list can be suspended. Without
        // this, suspending a non-member (or the zero address) would succeed and
        // emit MemberSuspended for someone who was never let in. An admin or a
        // manager still passes this check and is refused by the chain itself.
        if (TX_ALLOW_LIST.readAllowList(member) == ROLE_NONE) revert NotMember(member);
        emit MemberSuspended(member, msg.sender);
        TX_ALLOW_LIST.setNone(member);
    }

    /// @notice The officers, in the order given at deployment.
    function officers() external view returns (address[] memory) {
        return _officers;
    }

    /// @notice How many proposals have been made. The next one gets this id.
    function proposalCount() external view returns (uint256) {
        return _proposals.length;
    }

    /// @notice A proposal's member, approval count and whether it was executed.
    function proposal(uint256 id) external view returns (address member, uint256 approvals, bool executed) {
        if (id >= _proposals.length) revert UnknownProposal(id);
        Proposal storage p = _proposals[id];
        return (p.member, p.approvals, p.executed);
    }

    function _requireNoRole(address member) internal view {
        uint256 role = TX_ALLOW_LIST.readAllowList(member);
        if (role != ROLE_NONE) revert NotNewMember(member, role);
    }
}
