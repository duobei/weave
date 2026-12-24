# 经纬 Weave

> Pure MoonBit implementation of **iPreGraph** (*A Composable Graph Index for Hybrid Vector Search*, [arXiv:2612.25910](https://arxiv.org/abs/2612.25910)).

[中文说明](./README.zh-CN.md)

**Weave** composes a *predicate-dedicated graph (PDG)* on demand from a shared hierarchy of reusable approximate-RNG base graphs, enabling fast hybrid approximate nearest neighbor search under arbitrary Boolean predicates over numeric and categorical attributes — without building a separate index per predicate.

## Key Features

- **Pure MoonBit, zero C FFI** — passes `moon check --target all --warn-list +73 --deny-warn`.
- **Multi-attribute ordering** (`src/order`) — Morton / Z-order encoding, `LabelFirst`, and `ZFirst` layouts.
- **Hierarchical base graphs & 3-valued summaries** (`src/index`, `src/pred`) — binary segment tree with approximate RNG base graphs ($O(n M \log n)$ edges), numeric MBRs, label bitmaps, optional per-label MBRs, and conservative Kleene 3-valued pruning (`Eval(S, φ) ∈ {True, False, Unknown}`).
- **All 4 paper algorithms** (`src/search`):
  - **Algorithm 1**: Intra-range edge selection.
  - **Algorithms 2 & 3**: Cross-range 2-hop DFS edge selection with Opt 1 (early termination) & Opt 2 (layer skipping).
  - **Algorithm 4**: `CrossRange-Summary` — summary-guided pruning without enumerating fragmented ranges.
  - **§4.2 Range Merging & Morton Cover**: Max-heap gap absorption ($\rho$) and Morton-prefix conservative cover ($\tau$).

## Quick Start

```moonbit nocheck
///|
test "hybrid vector search with weave" {
  let vectors : Array[Array[Float]] = [
    [1.0, 0.0, 0.0, 0.0],
    [0.9, 0.1, 0.0, 0.0],
    [0.0, 1.0, 0.0, 0.0],
    [0.0, 0.0, 1.0, 0.0],
  ]
  let attrs : Array[@weave.Attrs] = [
    @weave.Attrs::hybrid([10, 50], 1),
    @weave.Attrs::hybrid([20, 60], 1),
    @weave.Attrs::hybrid([15, 55], 2),
    @weave.Attrs::hybrid([80, 90], 1),
  ]
  let idx = @weave.build(4, vectors, attrs, config={
    ..@weave.BuildConfig::default(),
    max_deg: 4,
    ef_construct: 16,
    order_mode: LabelFirst,
    metric: L2Sq,
    track_per_label_mbr: true,
    max_per_label_cardinality: 16,
  })
  let scratch = @weave.new_scratch(idx)
  let predicate = @weave.Predicate::And(LabelEq(1), NumRange(0, 5, 30))
  let res = @weave.search(idx, scratch, [1.0, 0.0, 0.0, 0.0], predicate, 2)
  assert_eq(res.neighbors.length(), 2)
  assert_eq(res.neighbors[0].id, 0)
  assert_eq(res.neighbors[1].id, 1)
}
```

## Benchmark (`N=2000, dim=32, ~5% hybrid selectivity, k=10, ef=48`)

```bash
moon run src/main --target native --release
```

| Strategy | Recall@10 | Avg Distance Computations | Reduction vs PostFilter |
| :--- | :---: | :---: | :---: |
| `PostFilter` (global graph, `ef=4×`) | 0.95 | 1,243.3 | 1.0× |
| `iPreGraph-Range` (Alg 1–3 + Merge) | 1.00 | 138.1 | **9.0×** |
| `iPreGraph-Summary` (Alg 4) | 1.00 | 97.6 | **12.7×** |

## License

Apache-2.0
