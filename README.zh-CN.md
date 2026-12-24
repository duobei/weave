# 经纬 Weave

> **iPreGraph**（*A Composable Graph Index for Hybrid Vector Search*, [arXiv:2612.25910](https://arxiv.org/abs/2612.25910)）的纯 MoonBit 实现。

[English README](./README.mbt.md)

**经纬（Weave）** 通过分层可复用近似 RNG 基础图，在查询时按需动态编织*谓词专属图（Predicate-Dedicated Graph, PDG）*，在多属性布尔过滤（数值区间、分类标签、跨属性比较及 `AND` / `OR` / `NOT` 组合）场景下大幅降低无效距离计算，无需为每个过滤条件单独建索引。

## 核心特性

- **纯 MoonBit、零 C FFI**：通过 `moon check --target all --warn-list +73 --deny-warn`。
- **多属性排序与区间优化**（`src/order`）：Morton / Z-order 编码、`LabelFirst` / `ZFirst` 混合排序、最大堆区间合并（$\rho$）与 Morton 前缀保守覆盖（$\tau$）。
- **分层基础图与三值摘要剪枝**（`src/index`、`src/pred`）：二叉线段树近似 RNG（总边数 $O(n M \log n)$）、数值 MBR、标签 Bitmap、可选 per-label MBR 与 Kleene 三值保守求值器。
- **完整实现论文 4 个核心算法**（`src/search`）：
  - **Algorithm 1**：区间内局部边选择（Intra-range）；
  - **Algorithm 2 & 3**：跨区间 2-hop DFS 边选择（含 Opt 1 早停与 Opt 2 跳层）；
  - **Algorithm 4**：`CrossRange-Summary` 摘要制导搜索（无需显式枚举碎片区间）。

## 基准对比（`N=2000, dim=32, ~5% 混合过滤选择率, k=10, ef=48`）

| 检索策略 | Recall@10 | 平均距离计算次数 (NDC) | 相对 PostFilter 降幅 |
| :--- | :---: | :---: | :---: |
| `PostFilter`（全图后过滤，`ef=4×`） | 0.95 | 1,243.3 | 1.0× |
| `iPreGraph-Range`（算法 1–3 + 区间合并） | 1.00 | 138.1 | **9.0×** |
| `iPreGraph-Summary`（算法 4 摘要制导） | 1.00 | 97.6 | **12.7×** |

## 构建与测试

```bash
moon fmt --check
moon check --target all --warn-list +73 --deny-warn
moon test --target native -v
moon run src/main --target native --release
```

## 许可证

Apache-2.0
