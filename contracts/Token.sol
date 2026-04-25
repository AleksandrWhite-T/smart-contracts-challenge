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

  // Accumulated, withdrawable ETH dividends per address.
  mapping(address => uint256) private _withdrawableDividend;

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
    return true;
  }

  function transferFrom(address from, address to, uint256 value) external override returns (bool) {
    uint256 allowed = _allowances[from][msg.sender];
    require(allowed >= value, "ERC20: allowance exceeded");
    _allowances[from][msg.sender] = allowed.sub(value);
    _transfer(from, to, value);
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

    uint256 n = _holders.length;
    uint256 assigned = 0;
    address lastNonZeroHolder = address(0);
    for (uint256 i = 0; i < n; i = i.add(1)) {
      address holder = _holders[i];
      uint256 bal = balanceOf[holder];
      if (bal == 0) {
        continue;
      }
      lastNonZeroHolder = holder;
      uint256 share = msg.value.mul(bal).div(supply);
      if (share > 0) {
        _withdrawableDividend[holder] = _withdrawableDividend[holder].add(share);
        assigned = assigned.add(share);
      }
    }

    if (assigned < msg.value && lastNonZeroHolder != address(0)) {
      // Ensure the full msg.value is assigned (no remainder stays in the contract).
      _withdrawableDividend[lastNonZeroHolder] = _withdrawableDividend[lastNonZeroHolder].add(
        msg.value.sub(assigned)
      );
    }
  }

  function getWithdrawableDividend(address payee) external view override returns (uint256) {
    return _withdrawableDividend[payee];
  }

  function withdrawDividend(address payable dest) external override {
    uint256 amount = _withdrawableDividend[msg.sender];
    require(amount > 0, "withdraw: empty");
    _withdrawableDividend[msg.sender] = 0;

    // Zero out balance before sending ETH to reduce reentrancy risk.
    (bool ok, ) = dest.call{ value: amount }("");
    require(ok, "withdraw: eth transfer failed");
  }

  // Internal helpers

  function _transfer(address from, address to, uint256 value) internal {
    require(to != address(0), "ERC20: transfer to zero");
    uint256 fromBal = balanceOf[from];
    require(fromBal >= value, "ERC20: balance exceeded");

    if (value == 0) {
      return;
    }

    balanceOf[from] = fromBal.sub(value);
    balanceOf[to] = balanceOf[to].add(value);

    _syncHolder(from);
    _syncHolder(to);
  }

  function _mint(address to, uint256 amount) internal {
    totalSupply = totalSupply.add(amount);
    balanceOf[to] = balanceOf[to].add(amount);
    _syncHolder(to);
  }

  function _burn(address from, uint256 amount) internal {
    balanceOf[from] = balanceOf[from].sub(amount);
    totalSupply = totalSupply.sub(amount);
    _syncHolder(from);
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
