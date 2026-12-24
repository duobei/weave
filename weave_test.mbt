///|
test "predicate exact and 3-valued summary soundness" {
  let a0 = @weave.Attrs::hybrid([10, 50], 1)
  let a1 = @weave.Attrs::hybrid([20, 40], 2)
  let a2 = @weave.Attrs::hybrid([30, 30], 1)
  let idx = @weave.build(
    2,
    [[1.0, 0.0], [0.0, 1.0], [1.0, 1.0]],
    [a0, a1, a2],
    config={
      ..@weave.BuildConfig::default(),
      max_deg: 4,
      ef_construct: 8,
      order_mode: LabelFirst,
      metric: L2Sq,
      track_per_label_mbr: true,
      max_per_label_cardinality: 16,
    },
  )
  // Root summary must never falsely reject a predicate satisfied by any element.
  let root = idx.nodes[0].summary
  let p_cross = @weave.Predicate::CrossCmp(0, Lt, 1) // 10 < 50 holds for a0
  inspect(root.reject(p_cross), content="false")
  // Contradictory range must be rejected.
  let p_impossible = @weave.Predicate::NumRange(0, 100, 200)
  inspect(root.reject(p_impossible), content="true")
  // Label + numeric conjunctive predicate rejected via per-label MBR:
  // label 2 only has a1 = (20, 40), so label=2 AND col0 >= 25 is impossible.
  let p_tight = @weave.Predicate::And(LabelEq(2), NumCmp(0, Ge, 25))
  inspect(root.reject(p_tight), content="true")
  // Negation of a partially satisfied predicate must NOT be falsely rejected.
  let p_not_lbl2 = @weave.Predicate::Not(LabelEq(2))
  inspect(root.reject(p_not_lbl2), content="false")
}

///|
test "range merging respects rho budget and absorbs smallest gaps" {
  let ranges : Array[@weave.PosRange] = [
    { l: 0, r: 2, }, // len 3, gap 1
    { l: 4, r: 6, }, // len 3, gap 10
    { l: 17, r: 19, }, // len 3
  ]
  // Total qualifying = 9; rho = 1.2 -> budget = 10 -> absorbs gap of 1, splits gap of 10.
  let merged = @weave.merge_ranges(ranges, 1.2)
  assert_eq(merged.length(), 2)
  assert_eq(merged[0], { l: 0, r: 6, })
  assert_eq(merged[1], { l: 17, r: 19, })
  // High rho absorbs everything into I_min.
  let all_merged = @weave.merge_ranges(ranges, 3.0)
  assert_eq(all_merged.length(), 1)
  assert_eq(all_merged[0], { l: 0, r: 19, })
}

///|
test "morton conservative cover never misses qualifying objects" {
  let (vectors, attrs) = @bench.generate_hybrid_dataset(200, 8, 5, 7UL)
  let idx = @weave.build(8, vectors, attrs, config={
    ..@weave.BuildConfig::default(),
    max_deg: 8,
    ef_construct: 24,
    order_mode: ZOrder,
    metric: L2Sq,
    track_per_label_mbr: false,
    max_per_label_cardinality: 16,
  })
  let box_min = [200, 300]
  let box_max = [500, 600]
  let cover = @weave.morton_cover(idx, box_min, box_max, 64UL)
  let p = @weave.Predicate::And(NumRange(0, 200, 500), NumRange(1, 300, 600))
  for pos = 0; pos < idx.n; pos = pos + 1 {
    if p.eval(idx.sorted_attrs[pos]) {
      let mut covered = false
      for rg in cover {
        if pos >= rg.l && pos <= rg.r {
          covered = true
          break
        }
      }
      assert_true(covered)
    }
  }
}

///|
test "hybrid search recall and predicate correctness (RangeBased & SummaryGuided)" {
  let (vectors, attrs) = @bench.generate_hybrid_dataset(400, 16, 8, 123UL)
  let idx = @weave.build(16, vectors, attrs, config={
    ..@weave.BuildConfig::default(),
    max_deg: 12,
    ef_construct: 48,
    order_mode: LabelFirst,
    metric: L2Sq,
    track_per_label_mbr: true,
    max_per_label_cardinality: 16,
  })
  let scratch = @weave.new_scratch(idx)
  let query = vectors[17]
  let pred = @weave.Predicate::And(
    LabelIn([1, 3]),
    And(NumRange(0, 100, 800), CrossCmp(0, Lt, 1)),
  )
  let truth = @weave.exact_search(idx, query, pred, 10)
  let r_range = @weave.search(idx, scratch, query, pred, 10, config={
    ef_search: 48,
    mode: RangeBased,
    rho: 1.5,
    num_entries: 8,
    cross_hop: 2,
  })
  let r_sum = @weave.search(idx, scratch, query, pred, 10, config={
    ef_search: 48,
    mode: SummaryGuided,
    rho: 1.5,
    num_entries: 8,
    cross_hop: 2,
  })
  // Every returned object must strictly satisfy the predicate (Definition 2.2).
  for nb in r_range.neighbors {
    assert_true(pred.eval(attrs[nb.id]))
  }
  for nb in r_sum.neighbors {
    assert_true(pred.eval(attrs[nb.id]))
  }
  let rec_range = @bench.recall_at_k(truth, r_range.neighbors)
  let rec_sum = @bench.recall_at_k(truth, r_sum.neighbors)
  assert_true(rec_range >= 0.9)
  assert_true(rec_sum >= 0.9)
}

///|
test "empty qualifying set returns empty cleanly" {
  let (vectors, attrs) = @bench.generate_hybrid_dataset(50, 4, 4, 9UL)
  let idx = @weave.build(4, vectors, attrs)
  let scratch = @weave.new_scratch(idx)
  let impossible = @weave.Predicate::LabelEq(999)
  let r1 = @weave.search(idx, scratch, vectors[0], impossible, 5, config={
    ef_search: 16,
    mode: RangeBased,
    rho: 1.0,
    num_entries: 4,
    cross_hop: 2,
  })
  let r2 = @weave.search(idx, scratch, vectors[0], impossible, 5, config={
    ef_search: 16,
    mode: SummaryGuided,
    rho: 1.0,
    num_entries: 4,
    cross_hop: 2,
  })
  inspect(r1.neighbors.length(), content="0")
  inspect(r2.neighbors.length(), content="0")
}

///|
test "randomized 3-valued summary soundness across all tree nodes" {
  let (vectors, attrs) = @bench.generate_hybrid_dataset(128, 4, 8, 777UL)
  let idx = @weave.build(4, vectors, attrs, config={
    ..@weave.BuildConfig::default(),
    max_deg: 8,
    ef_construct: 16,
    order_mode: ZOrder,
    track_per_label_mbr: true,
    max_per_label_cardinality: 16,
  })
  let rng = @bench.Rng::new(999UL)
  let ops : Array[@weave.CmpOp] = [Lt, Le, Gt, Ge, Eq, Ne]
  for trial = 0; trial < 40; trial = trial + 1 {
    let l1 = rng.next_int(8)
    let l2 = rng.next_int(8)
    let lo0 = rng.next_int(800)
    let hi0 = lo0 + rng.next_int(400)
    let op = ops[rng.next_int(6)]
    let p_base = @weave.Predicate::And(LabelIn([l1, l2]), NumRange(0, lo0, hi0))
    let p_cross = @weave.Predicate::CrossCmp(0, op, 1)
    let p = if trial % 3 == 0 {
      @weave.Predicate::And(p_base, p_cross)
    } else if trial % 3 == 1 {
      Or(p_base, Not(p_cross))
    } else {
      Not(p_base)
    }
    for node in idx.nodes {
      if node.summary.reject(p) {
        // Soundness invariant: if summary rejects p, NO element in [l, r] may satisfy p.
        for pos = node.l; pos <= node.r; pos = pos + 1 {
          assert_true(!p.eval(idx.sorted_attrs[pos]))
        }
      }
    }
  }
}

///|
test "low-selectivity pruning beats PostFilter on n=1500" {
  let stats = @bench.run_hybrid_benchmark(1500, 16, 15, 10, 32, LabelFirst)
  let post = stats[0]
  let range_s = stats[1]
  let sum_s = stats[2]
  assert_true(range_s.recall_at_k >= 0.85)
  assert_true(sum_s.recall_at_k >= 0.85)
  assert_true(sum_s.avg_dist_comps < post.avg_dist_comps)
}

///|
test "edge cases: n=1, n=2, extreme Int32 coords, sparse label span" {
  // n = 1
  let idx1 = @weave.build(2, [[1.0, 2.0]], [@weave.Attrs::hybrid([5, 10], 7)])
  let s1 = @weave.new_scratch(idx1)
  let r1 = @weave.search(idx1, s1, [1.0, 2.0], LabelEq(7), 5)
  assert_eq(r1.neighbors.length(), 1)
  assert_eq(r1.neighbors[0].id, 0)

  // n = 2 with extreme Int32 coordinates and huge sparse label span (disables bitmap safely)
  let a_lo = @weave.Attrs::hybrid([-2000000000, -2000000000], 0)
  let a_hi = @weave.Attrs::hybrid([2000000000, 2000000000], 1000000000)
  let idx2 = @weave.build(2, [[0.0, 0.0], [10.0, 10.0]], [a_lo, a_hi], config={
    ..@weave.BuildConfig::default(),
    order_mode: ZOrder,
  })
  let s2 = @weave.new_scratch(idx2)
  let r2 = @weave.search(
    idx2,
    s2,
    [9.0, 9.0],
    And(LabelEq(1000000000), NumCmp(0, Ge, 1000000000)),
    2,
  )
  assert_eq(r2.neighbors.length(), 1)
  assert_eq(r2.neighbors[0].id, 1)
  let cov = @weave.morton_cover(
    idx2,
    [1000000000, 1000000000],
    [2000000000, 2000000000],
    16UL,
  )
  assert_true(!cov.is_empty())
}
