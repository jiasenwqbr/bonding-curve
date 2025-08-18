// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@uniswap/v2-periphery/contracts/interfaces/IUniswapV2Router02.sol";
import {MemeToken} from "./MemeToken.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
contract BondingCurvePool {
    event Buy(address indexed user, uint256 ethIn, uint256 tokenOut);
    event Sell(address indexed user, uint256 tokenIn, uint256 ethOut);
    event Finalized(address pair, uint256 lpLockedUntil);

    MemeToken public immutable token;
    IERC20     public immutable WETH;
    IUniswapV2Router02 public immutable router;
    address   public immutable locker;
    address   public feeTo;     // 平台收款地址
    uint16    public feeBps;    // 例：200 = 2%

    // 线性参数：p(S)=c+m*S（以 wei/Token）
    uint256 public c; // intercept
    uint256 public m; // slope (wei per token)

    uint256 public sold;            // 已售出数量（18位）
    uint256 public soldTarget;      // 达到即 finalize
    bool    public finalized;

    constructor(
        address _token, address _weth, address _router,
        address _locker, address _feeTo, uint16 _feeBps,
        uint256 _c, uint256 _m, uint256 _soldTarget
    ) {
        token   = MemeToken(_token);
        WETH    = IERC20(_weth);
        router  = IUniswapV2Router02(_router);
        locker  = _locker;
        feeTo   = _feeTo;
        feeBps  = _feeBps;
        c = _c; m = _m;
        soldTarget = _soldTarget;
    }

    // ============ View: 价格与积分 ============
    function price(uint256 S) public view returns (uint256) {
        // price per token at supply S
        return c + (m * S) / 1e18;
    }

    function buyCost(uint256 curS, uint256 dS) public view returns (uint256) {
        // ∫(c+m x) dx = c*dS + 0.5*m*((S+dS)^2 - S^2)
        // 统一用 1e18 精度
        uint256 term1 = (c * dS) / 1e18;
        uint256 a = curS + dS;
        uint256 term2 = (m * (a*a - curS*curS) / 2) / 1e36;
        return term1 + term2;
    }

    function sellRefund(uint256 curS, uint256 dS) public view returns (uint256) {
        // ∫_{S-dS}^{S}(c+m x) dx
        uint256 prev = curS - dS;
        uint256 term1 = (c * dS) / 1e18;
        uint256 term2 = (m * (curS*curS - prev*prev) / 2) / 1e36;
        return term1 + term2;
    }

    // ============ 买入（仅 ETH→Token） ============
    function buy(uint256 tokenOutMin, uint256 deadline) external payable  {
        require(!finalized, "finalized");
        require(block.timestamp <= deadline, "expired");
        // 按支付 ETH 反解 dS：需要数值法（牛顿迭代）或前端预解并传 dS + 校验
        // MVP：简单使用二分/牛顿（省略实现细节），这里假设前端传 dS 更稳妥：
        revert("MVP: The front-end design is more stable according to buyExactTokens: pass in dS and the upper limit to be paid");
    }

    // ============ 买入（按 token 数量） ============
    function buyExactTokens(uint256 dS, uint256 maxEthIn, uint256 deadline) external payable  {
        require(!finalized, "finalized");
        require(block.timestamp <= deadline, "expired");
        uint256 cost = buyCost(sold, dS);
        uint256 fee  = cost * feeBps / 10000;
        uint256 need = cost + fee;

        require(msg.value >= need, "insufficient ETH");
        // 手续费入库
        if (fee > 0) payable(feeTo).transfer(fee);

        // 铸币给用户（或从池库存转给用户）
        token.mint(msg.sender, dS);
        sold += dS;

        // 多余找零
        if (msg.value > need) payable(msg.sender).transfer(msg.value - need);

        emit Buy(msg.sender, need, dS);

        // 达标则自动 finalize
        if (sold >= soldTarget) {
            _finalize();
        }
    }

    // ============ 卖出（可选，很多平台前期禁用） ============
    function sell(uint256 dS, uint256 minEthOut, uint256 deadline) external  {
        require(!finalized, "finalized");
        require(block.timestamp <= deadline, "expired");
        // 将 token 从用户转回并销毁（若使用库存模式则转回库存）
        // 这里简单 burn（需要 Token 开放 burnFrom 或授权转回）
        // revert("MVP: 可实现 sellRefund 并 burnFrom，再按 minEthOut 返 ETH");
        revert("");
    }

    // ============ Finalize：迁移到 DEX 并锁 LP ============
    function finalize() external  {
        require(!finalized, "already");
        require(sold >= soldTarget, "not reached");
        _finalize();
    }

    function _finalize() internal {
        finalized = true;

        // 将合约内 ETH 与 token 用于加池
        uint256 ethBal = address(this).balance;
        uint256 tokenBal = token.balanceOf(address(this));
        // 常见做法：保留一部分金库做营销，或全部入池
        // 这里演示全部入池，并锁 LP

        token.approve(address(router), tokenBal);
        // addLiquidityETH
        // router.addLiquidityETH(token, tokenAmt, amtMinToken, amtMinETH, to, deadline)
        // 注意 deadline 处理，这里用近似 now+...
        (,, uint256 liquidity) = router.addLiquidityETH{value: ethBal}(
            address(token),
            tokenBal,
            0, 0,
            address(this),
            block.timestamp + 600
        );

        // 将 LP 转 Locker 并锁 180 天（示意）
        address pair = pairForERC20(address(token));
        //IERC20(pair).approve(locker, liquidity);
        // ILocker(locker).lock(pair, liquidity, msg.sender, block.timestamp + 180 days);

        // 锁死 mint（防止后续增发）
        token.lockMint();

        emit Finalized(pair, block.timestamp + 180 days);
    }

    function pairForERC20(address t) internal view returns (address) {
        // 可通过 factory 预测或从 router.factory() 再读 pairFor
        // 这里省略，生产用 UniswapV2Library.pairFor(factory, t, WETH)
        return address(0); // 占位
    }

    receive() external payable {}
}