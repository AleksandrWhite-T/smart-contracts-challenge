pragma solidity 0.7.0;

import "./IERC20.sol";
import "./IMintableToken.sol";
import "./IDividends.sol";
import "./SafeMath.sol";

contract Token is IERC20, IMintableToken, IDividends {
  // ------------------------------------------ //
  // ----- BEGIN: DO NOT EDIT THIS SECTION ---- //
  // ------------------------------------------ //
  using SafeMath for uint256;
  uint256 public totalSupply;
  uint256 public decimals = 18;
  string public name = "Test token";
  string public symbol = "TEST";
  mapping (address => uint256) public balanceOf;
  // ------------------------------------------ //
  // ----- END: DO NOT EDIT THIS SECTION ------ //
  // ------------------------------------------ //

  // Minimal ERC-20 allowance storage (owner => spender => amount)
  mapping(address => mapping(address => uint256)) private _allowances;

  // Track holders with non-zero balance for dividend assignment.
  // Uses O(1) add/remove via an array + 1-based index mapping.
  address[] private _holders;
  mapping(address => uint256) private _holderIndex1;

  // Dividend accounting via per-share accumulator pattern (no unbounded loops).
  // Scaled by PRECISION to preserve integer precision during division.
  uint256 private constant PRECISION = 1e18;
  uint256 private _dividendPerShareAccumulated;
  mapping(address => uint256) private _dividendPerShareClaimed;
  mapping(address => uint256) private _pendingDividend;

  // --- Events (ERC-20 compatible) ---
  event Transfer(address indexed from, address indexed to, uint256 value);
  event Approval(address indexed owner, address indexed spender, uint256 value);
  event DividendRecorded(address indexed payer, uint256 amount);
  event DividendWithdrawn(address indexed payee, address indexed dest, uint256 amount);

  // IERC20

  function allowance(address owner, address spender) external view override returns (uint256) {
    return _allowances[owner][spender];
  }

  function transfer(address to, uint256 value) external override returns (bool) {
    _transfer(msg.sender, to, value);
    return true;
  }

  function approve(address spender, uint256 value) external override returns (bool) {
    _allowances[msg.sender][spender] = value;
    emit Approval(msg.sender, spender, value);
    return true;
  }

  function transferFrom(address from, address to, uint256 value) external override returns (bool) {
    uint256 allowed = _allowances[from][msg.sender];
    require(allowed >= value, "ERC20: allowance exceeded");
    _allowances[from][msg.sender] = allowed.sub(value);
    emit Approval(from, msg.sender, _allowances[from][msg.sender]);
    _transfer(from, to, value);
    return true;
  }

  function increaseAllowance(address spender, uint256 addedValue) external returns (bool) {
    uint256 next = _allowances[msg.sender][spender].add(addedValue);
    _allowances[msg.sender][spender] = next;
    emit Approval(msg.sender, spender, next);
    return true;
  }

  function decreaseAllowance(address spender, uint256 subtractedValue) external returns (bool) {
    uint256 current = _allowances[msg.sender][spender];
    require(current >= subtractedValue, "ERC20: decreased below zero");
    uint256 next = current.sub(subtractedValue);
    _allowances[msg.sender][spender] = next;
    emit Approval(msg.sender, spender, next);
    return true;
  }

  // IMintableToken

  function mint() external payable override {
    require(msg.value > 0, "mint: empty");
    _mint(msg.sender, msg.value);
  }

  function burn(address payable dest) external override {
    uint256 amount = balanceOf[msg.sender];
    require(amount > 0, "burn: empty");

    _burn(msg.sender, amount);

    // State is updated before sending ETH to reduce reentrancy risk.
    (bool ok, ) = dest.call{ value: amount }("");
    require(ok, "burn: eth transfer failed");
  }

  // IDividends

  function getNumTokenHolders() external view override returns (uint256) {
    return _holders.length;
  }

  function getTokenHolder(uint256 index) external view override returns (address) {
    // 1-based indexing as per interface/tests.
    if (index == 0 || index > _holders.length) {
      return address(0);
    }
    return _holders[index - 1];
  }

  function recordDividend() external payable override {
    require(msg.value > 0, "dividend: empty");
    uint256 supply = totalSupply;
    require(supply > 0, "dividend: no supply");

    // O(1): increment global accumulator instead of looping over all holders.
    _dividendPerShareAccumulated = _dividendPerShareAccumulated.add(
      msg.value.mul(PRECISION).div(supply)
    );

    emit DividendRecorded(msg.sender, msg.value);
  }

  function getWithdrawableDividend(address payee) external view override returns (uint256) {
    return _pendingDividend[payee].add(
      _dividendPerShareAccumulated.sub(_dividendPerShareClaimed[payee])
        .mul(balanceOf[payee])
        .div(PRECISION)
    );
  }

  function withdrawDividend(address payable dest) external override {
    _settleDividend(msg.sender);
    uint256 amount = _pendingDividend[msg.sender];
    require(amount > 0, "withdraw: empty");
    _pendingDividend[msg.sender] = 0;

    // Zero out balance before sending ETH to reduce reentrancy risk.
    (bool ok, ) = dest.call{ value: amount }("");
    require(ok, "withdraw: eth transfer failed");

    emit DividendWithdrawn(msg.sender, dest, amount);
  }

  // Internal helpers

  function _transfer(address from, address to, uint256 value) internal {
    require(to != address(0), "ERC20: transfer to zero");
    uint256 fromBal = balanceOf[from];
    require(fromBal >= value, "ERC20: balance exceeded");

    if (value == 0) {
      emit Transfer(from, to, 0);
      return;
    }

    // Settle dividends at current balances before they change.
    _settleDividend(from);
    _settleDividend(to);

    balanceOf[from] = fromBal.sub(value);
    balanceOf[to] = balanceOf[to].add(value);

    _syncHolder(from);
    _syncHolder(to);

    emit Transfer(from, to, value);
  }

  function _mint(address to, uint256 amount) internal {
    // Settle at current balance before it increases.
    _settleDividend(to);

    totalSupply = totalSupply.add(amount);
    balanceOf[to] = balanceOf[to].add(amount);

    _syncHolder(to);
    emit Transfer(address(0), to, amount);
  }

  function _burn(address from, uint256 amount) internal {
    // Settle at current balance before it drops to zero.
    _settleDividend(from);

    balanceOf[from] = balanceOf[from].sub(amount);
    totalSupply = totalSupply.sub(amount);

    _syncHolder(from);
    emit Transfer(from, address(0), amount);
  }

  function _settleDividend(address a) internal {
    uint256 acc = _dividendPerShareAccumulated;
    uint256 claimed = _dividendPerShareClaimed[a];
    if (acc > claimed) {
      _pendingDividend[a] = _pendingDividend[a].add(
        acc.sub(claimed).mul(balanceOf[a]).div(PRECISION)
      );
      _dividendPerShareClaimed[a] = acc;
    }
  }

  function _syncHolder(address a) internal {
    uint256 idx1 = _holderIndex1[a];
    if (balanceOf[a] > 0) {
      if (idx1 == 0) {
        _holders.push(a);
        _holderIndex1[a] = _holders.length;
      }
    } else {
      if (idx1 != 0) {
        uint256 idx0 = idx1 - 1;
        uint256 last0 = _holders.length - 1;
        if (idx0 != last0) {
          address last = _holders[last0];
          _holders[idx0] = last;
          _holderIndex1[last] = idx0 + 1;
        }
        _holders.pop();
        _holderIndex1[a] = 0;
      }
    }
  }
}
