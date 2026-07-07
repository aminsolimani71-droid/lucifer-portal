// SPDX-License-Identifier: MIT
pragma solidity ^0.8.17;

import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/security/ReentrancyGuard.sol";

interface IAXPPortal {
    function withdrawByMother(address token, address to, uint256 amount, bytes32 ref) external;
}
interface ILayerZeroBrain {
    function messageExists(bytes32 msgHash) external view returns (bool);
    function getMessageSigner(bytes32 msgHash) external view returns (address);
}

contract MotherContract is ReentrancyGuard {
    using SafeERC20 for IERC20;

    // --- Core identities ---
    address public architect;          // ultimate authority (placeholder, replace)
    address public treasuryPortal;     // treasury recipient (placeholder)
    address public layerZeroBrain;     // LayerZero registry contract (placeholder)
    address public guardianMultisig;   // optional multisig address for safety

    // --- Shares & phases ---
    uint16 public systemSharePct = 40;
    uint16 public architectSharePct = 60;
    uint256 public phaseStart;
    uint256 public constant PHASE1_DURATION = 6 * 365 days;

    // --- Timelock / Queue ---
    uint256 public constant TIMELOCK_DELAY = 48 hours;
    mapping(bytes32 => PendingAction) public pendingActions;

    enum ActionType { CHANGE_ARCHITECT, CONFISCATE, UPDATE_SHARES, SET_WAVEPARAMS, SET_FEE_PARAMS }

    struct PendingAction {
        ActionType actionType;
        address proposer;
        uint256 eta;
        bytes data;
        bool executed;
    }

    // --- Registries ---
    mapping(address => bool) public registeredEngines;
    mapping(address => bool) public registeredPortals;
    mapping(address => bool) public blockedAddress;

    // --- Constitution ---
    bytes32 public constitutionHash;
    event ConstitutionUpdated(bytes32 indexed constitutionHash, uint256 ts);

    // --- Wave Params (per engine id) ---
    struct WaveParams {
        uint256 T;      // time constant (seconds)
        uint256 kappa;  // coherence amplitude (scaled)
        uint256 omega;  // angular frequency (scaled)
        uint256 phi;    // phase
        uint256 weight; // engine weight (scaled)
    }
    mapping(uint8 => WaveParams) public waveParams;
    event WaveParamsSet(uint8 indexed engineId, WaveParams params);

    // --- Fee engine params ---
    uint256 public fee_base;   // base fee (in token units scaled)
    uint256 public fee_alpha;  // alpha coefficient
    uint256 public fee_beta;   // beta smoothing
    event FeeParamsSet(uint256 baseF, uint256 alpha, uint256 beta);

    // --- Events ---
    event ArchitectChanged(address indexed oldA, address indexed newA);
    event EngineRegistered(address indexed engine, bool active);
    event PortalRegistered(address indexed portal, bool active);
    event RevenueProcessed(address indexed engine, address token, uint256 gross, uint256 systemShare, uint256 architectShare);
    event WarningIssued(address indexed target, bytes32 evidenceHash, uint256 ts);
    event AddressBlocked(address indexed target, bytes32 evidenceHash, uint256 ts);
    event ActionQueued(bytes32 id, ActionType typ, uint256 eta);
    event ActionExecuted(bytes32 id, ActionType typ);
    event AssetsConfiscated(address indexed portal, address token, uint256 amount, string reason);

    // --- Modifiers ---
    modifier onlyArchitect() {
        require(msg.sender == architect, "Only architect");
        _;
    }
    modifier onlyArchitectOrGuardian() {
        require(msg.sender == architect || (guardianMultisig != address(0) && msg.sender == guardianMultisig), "Not permitted");
        _;
    }
    modifier onlyRegisteredEngine() {
        require(registeredEngines[msg.sender], "Only engine");
        _;
    }

    constructor(address _architect, address _treasuryPortal, address _layerZeroBrain) {
        require(_architect != address(0), "zero architect");
        architect = _architect;
        treasuryPortal = _treasuryPortal;
        layerZeroBrain = _layerZeroBrain;
        phaseStart = block.timestamp;

        // default fee params (placeholders -- can be set via timelock)
        fee_base = 0;
        fee_alpha = 0;
        fee_beta = 1;
    }

    // --- Registry management ---
    function registerEngine(address engine, bool active) external onlyArchitect {
        registeredEngines[engine] = active;
        emit EngineRegistered(engine, active);
    }

    function registerPortal(address portal, bool active) external onlyArchitect {
        registeredPortals[portal] = active;
        emit PortalRegistered(portal, active);
    }

    function isRegisteredPortal(address portal) external view returns (bool) {
        return registeredPortals[portal];
    }

    function setGuardianMultisig(address _multi) external onlyArchitect {
        guardianMultisig = _multi;
    }

    // --- Constitution ---
    function setConstitution(bytes32 docHash) external onlyArchitect {
        constitutionHash = docHash;
        emit ConstitutionUpdated(docHash, block.timestamp);
    }

    // --- Wave params ---
    function setWaveParams(uint8 engineId, uint256 T, uint256 kappa, uint256 omega, uint256 phi, uint256 weight) external onlyArchitect {
        waveParams[engineId] = WaveParams({ T: T, kappa: kappa, omega: omega, phi: phi, weight: weight });
        emit WaveParamsSet(engineId, waveParams[engineId]);
    }

    // --- Fee engine ---
    function setFeeParams(uint256 baseF, uint256 alpha, uint256 beta) external onlyArchitect {
        fee_base = baseF;
        fee_alpha = alpha;
        fee_beta = beta;
        emit FeeParamsSet(baseF, alpha, beta);
    }

    // Simple fee function (adjustable): fee = base + alpha * volume / (volume + beta)
    function computeFee(uint256 volume) public view returns (uint256) {
        if (volume == 0) return fee_base;
        return fee_base + (fee_alpha * volume) / (volume + fee_beta);
    }

    // --- Phase helpers ---
    function isPhase1() public view returns (bool) {
        return block.timestamp < phaseStart + PHASE1_DURATION;
    }

    // --- Revenue processing (atomic) ---
    // Engines call this to deposit ERC20 revenue (engine must have approved this contract)
    function processRevenueERC20(address token, uint256 gross) external nonReentrant onlyRegisteredEngine {
        require(gross > 0, "zero");
        uint256 systemAmount = (gross * systemSharePct) / 100;
        uint256 architectAmount = gross - systemAmount;

        // Pull tokens from engine
        IERC20(token).safeTransferFrom(msg.sender, address(this), gross);

        // First, transfer architect share; require success
        IERC20(token).safeTransfer(architect, architectAmount);

        // Then transfer system share to treasuryPortal; require success (make atomic)
        require(treasuryPortal != address(0), "no treasury");
        // attempt direct transfer to treasuryPortal
        IERC20(token).safeTransfer(treasuryPortal, systemAmount);

        emit RevenueProcessed(msg.sender, token, gross, systemAmount, architectAmount);
    }

    // For ETH revenue: engine sends ETH
    function processRevenueETH() external payable nonReentrant onlyRegisteredEngine {
        uint256 gross = msg.value;
        require(gross > 0, "zero");
        uint256 systemAmount = (gross * systemSharePct) / 100;
        uint256 architectAmount = gross - systemAmount;

        // transfer to architect (revert on fail)
        (bool s1, ) = payable(architect).call{value: architectAmount}("");
        require(s1, "arch transfer failed");

        // transfer system share
        require(treasuryPortal != address(0), "no treasury");
        (bool s2, ) = payable(treasuryPortal).call{value: systemAmount}("");
        require(s2, "treasury transfer failed");

        emit RevenueProcessed(msg.sender, address(0), gross, systemAmount, architectAmount);
    }

    // --- Enforcement: engines can issue warnings/blocks (immediate) ---
    function issueWarning(address target, bytes32 evidenceHash) external onlyRegisteredEngine {
        emit WarningIssued(target, evidenceHash, block.timestamp);
    }

    function blockAddress(address target, bytes32 evidenceHash) external onlyRegisteredEngine {
        blockedAddress[target] = true;
        emit AddressBlocked(target, evidenceHash, block.timestamp);
    }

    function isBlocked(address addr) external view returns (bool) {
        return blockedAddress[addr];
    }

    // --- Evidence verification (LayerZero integration) ---
    function verifyEvidence(bytes32 msgHash) public view returns (bool) {
        if (layerZeroBrain == address(0)) return false;
        return ILayerZeroBrain(layerZeroBrain).messageExists(msgHash);
    }

    // --- Timelock queue (queue -> execute after TIMELOCK_DELAY) ---
    function _queueAction(ActionType typ, bytes calldata data) internal returns (bytes32) {
        bytes32 id = keccak256(abi.encodePacked(typ, data, block.timestamp));
        PendingAction storage p = pendingActions[id];
        require(p.eta == 0, "exists");

        p.actionType = typ;
        p.proposer = msg.sender;
        p.eta = block.timestamp + TIMELOCK_DELAY;
        p.data = data;
        p.executed = false;

        emit ActionQueued(id, typ, p.eta);
        return id;
    }

    // Queue functions (architect can propose)
    function queueChangeArchitect(address newArchitect) external onlyArchitect returns (bytes32) {
        return _queueAction(ActionType.CHANGE_ARCHITECT, abi.encode(newArchitect));
    }

    function queueUpdateShares(uint16 newSystemPct, uint16 newArchitectPct) external onlyArchitect returns (bytes32) {
        return _queueAction(ActionType.UPDATE_SHARES, abi.encode(newSystemPct, newArchitectPct));
    }

    function queueConfiscation(address portalContract, address token, uint256 amount, string calldata reason) external onlyArchitect returns (bytes32) {
        require(registeredPortals[portalContract], "must be portal");
        return _queueAction(ActionType.CONFISCATE, abi.encode(portalContract, token, amount, reason));
    }

    function queueSetWaveParams(uint8 engineId, uint256 T, uint256 kappa, uint256 omega, uint256 phi, uint256 weight) external onlyArchitect returns (bytes32) {
        return _queueAction(ActionType.SET_WAVEPARAMS, abi.encode(engineId, T, kappa, omega, phi, weight));
    }

    function queueSetFeeParams(uint256 baseF, uint256 alpha, uint256 beta) external onlyArchitect returns (bytes32) {
        return _queueAction(ActionType.SET_FEE_PARAMS, abi.encode(baseF, alpha, beta));
    }

    // Execute queued action after timelock; executable by architect or guardian multsig (if set)
    function executeAction(bytes32 id) external onlyArchitectOrGuardian {
        PendingAction storage p = pendingActions[id];
        require(p.eta != 0 && block.timestamp >= p.eta, "not ready");
        require(!p.executed, "done");

        if (p.actionType == ActionType.CHANGE_ARCHITECT) {
            address newArch = abi.decode(p.data, (address));
            address old = architect;
            architect = newArch;
            emit ArchitectChanged(old, newArch);
        } else if (p.actionType == ActionType.UPDATE_SHARES) {
            (uint16 sys, uint16 arch) = abi.decode(p.data, (uint16, uint16));
            require(sys + arch == 100, "sum100");
            require(!isPhase1(), "phase1 locked");
            systemSharePct = sys;
            architectSharePct = arch;
        } else if (p.actionType == ActionType.CONFISCATE) {
            (address portalContract, address token, uint256 amount, string memory reason) = abi.decode(p.data, (address, address, uint256, string));
            bytes32 ref = keccak256(abi.encodePacked(id, block.timestamp));
            IAXPPortal(portalContract).withdrawByMother(token, architect, amount, ref);
            emit AssetsConfiscated(portalContract, token, amount, reason);
        } else if (p.actionType == ActionType.SET_WAVEPARAMS) {
            (uint8 engineId, uint256 T, uint256 kappa, uint256 omega, uint256 phi, uint256 weight) = abi.decode(p.data, (uint8, uint256, uint256, uint256, uint256, uint256));
            waveParams[engineId] = WaveParams({T:T,kappa:kappa,omega:omega,phi:phi,weight:weight});
            emit WaveParamsSet(engineId, waveParams[engineId]);
        } else if (p.actionType == ActionType.SET_FEE_PARAMS) {
            (uint256 baseF, uint256 alpha, uint256 beta) = abi.decode(p.data, (uint256, uint256, uint256));
            fee_base = baseF; fee_alpha = alpha; fee_beta = beta;
            emit FeeParamsSet(baseF, alpha, beta);
        }

        p.executed = true;
        emit ActionExecuted(id, p.actionType);
    }

    // Admin setters (architect)
    function setTreasuryPortal(address p) external onlyArchitect {
        treasuryPortal = p;
    }

    function setLayerZero(address lz) external onlyArchitect {
        layerZeroBrain = lz;
    }

    receive() external payable {}
}
