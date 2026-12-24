///|
fn qc_cmp_op(code : Int32) -> @weave.CmpOp {
  let m = (code % 6 + 6) % 6
  match m {
    0 => Lt
    1 => Le
    2 => Gt
    3 => Ge
    4 => Eq
    _ => Ne
  }
}

///|
fn qc_order_mode(code : Int32) -> @weave.OrderMode {
  let m = (code % 3 + 3) % 3
  match m {
    0 => ZOrder
    1 => LabelFirst
    _ => ZFirst
  }
}

///|
fn qc_build_pred(
  kind : Int32,
  l1 : Int32,
  l2 : Int32,
  lo0 : Int32,
  hi0 : Int32,
  op_code : Int32,
) -> @weave.Predicate {
  let a = @weave.Predicate::LabelIn([l1, l2])
  let b = @weave.Predicate::NumRange(0, lo0, hi0)
  let c = @weave.Predicate::CrossCmp(0, qc_cmp_op(op_code), 1)
  match (kind % 6 + 6) % 6 {
    0 => And(a, b)
    1 => And(a, c)
    2 => Or(And(a, b), Not(c))
    3 => Not(And(LabelEq(l1), NumCmp(1, qc_cmp_op(op_code), lo0)))
    4 => And(Not(LabelEq(l1)), Or(b, c))
    _ => Or(b, And(LabelEq(l2), c))
  }
}

///|
test "quickcheck: 3-valued summary soundness (both True and False) across all tree nodes" {
  @quickcheck.quick_check_fn(
    fn(
      input : (
        Array[(Int32, Int32, Int32)],
        Int32,
        Int32,
        Int32,
        Int32,
        Int32,
        Int32,
      ),
    ) -> Bool {
      let (raw, mode_c, kind, l1_r, l2_r, lo_r, op_c) = input
      if raw.is_empty() {
        return true
      }
      // Bound size so 100+ shrunk cases run fast while covering rich trees.
      let n = if raw.length() > 40 { 40 } else { raw.length() }
      let vectors : Array[Array[Float]] = []
      let attrs : Array[@weave.Attrs] = []
      for i = 0; i < n; i = i + 1 {
        let (x, y, lbl) = raw[i]
        let cx = x % 50
        let cy = y % 50
        let cl = (lbl % 6 + 6) % 6
        vectors.push([
          Float::from_double(cx.to_double()),
          Float::from_double(cy.to_double()),
        ])
        attrs.push(@weave.Attrs::hybrid([cx, cy], cl))
      }
      let idx = @weave.build(2, vectors, attrs, config={
        ..@weave.BuildConfig::default(),
        max_deg: 6,
        ef_construct: 12,
        order_mode: qc_order_mode(mode_c),
        track_per_label_mbr: true,
        max_per_label_cardinality: 8,
      })
      let l1 = (l1_r % 6 + 6) % 6
      let l2 = (l2_r % 6 + 6) % 6
      let lo0 = lo_r % 50
      let hi0 = lo0 + 25
      let p = qc_build_pred(kind, l1, l2, lo0, hi0, op_c)
      for node in idx.nodes {
        match node.summary.eval(p) {
          False =>
            for pos = node.l; pos <= node.r; pos = pos + 1 {
              if p.eval(idx.sorted_attrs[pos]) {
                return false
              }
            }
          True =>
            for pos = node.l; pos <= node.r; pos = pos + 1 {
              if !p.eval(idx.sorted_attrs[pos]) {
                return false
              }
            }
          Unknown => ()
        }
      }
      true
    },
    max_success=120,
    seed=20261224UL,
  )
}

///|
test "quickcheck: merge_ranges covers all inputs, stays sorted/disjoint, and respects rho" {
  @quickcheck.quick_check_fn(
    fn(input : (Array[(Int32, Int32)], Int32)) -> Bool {
      let (spec, rho_tenths_raw) = input
      let k = if spec.length() > 30 { 30 } else { spec.length() }
      let ranges : Array[@weave.PosRange] = []
      let mut cursor = 0
      let mut qual_count = 0
      for i = 0; i < k; i = i + 1 {
        let (gap_r, len_r) = spec[i]
        let gap = (gap_r % 15 + 15) % 15 + 1
        let len = (len_r % 8 + 8) % 8 + 1
        if i > 0 {
          cursor = cursor + gap
        }
        let l = cursor
        let r = cursor + len - 1
        ranges.push({ l, r, })
        qual_count = qual_count + len
        cursor = r + 1
      }
      let rho = 1.0 + ((rho_tenths_raw % 30 + 30) % 30).to_double() / 10.0
      let merged = @weave.merge_ranges(ranges, rho)
      if ranges.is_empty() {
        return merged.is_empty()
      }
      // 1. Output must be strictly sorted and disjoint.
      let mut total_covered = 0
      for i = 0; i < merged.length(); i = i + 1 {
        if merged[i].l > merged[i].r {
          return false
        }
        if i > 0 && merged[i - 1].r >= merged[i].l {
          return false
        }
        total_covered = total_covered + merged[i].len()
      }
      // 2. Every input range must be completely contained in some output range.
      for rg in ranges {
        let mut ok = false
        for mg in merged {
          if mg.l <= rg.l && rg.r <= mg.r {
            ok = true
            break
          }
        }
        if !ok {
          return false
        }
      }
      // 3. Total covered positions must not exceed budget = floor(rho * qual_count).
      let budget = (rho * qual_count.to_double()).to_int()
      if !(total_covered <= budget && total_covered >= qual_count) {
        return false
      }
      // 4. Non-triviality & monotonicity: a higher rho must produce <= as many ranges,
      //    and sufficiently large rho must collapse everything into 1 range.
      let merged_hi = @weave.merge_ranges(ranges, rho + 2.0)
      let merged_all = @weave.merge_ranges(ranges, 1000.0)
      merged_hi.length() <= merged.length() && merged_all.length() == 1
    },
    max_success=200,
    seed=20261225UL,
  )
}

///|
test "quickcheck: morton_cover never misses qualifying points (ZOrder & ZFirst)" {
  @quickcheck.quick_check_fn(
    fn(
      input : (
        Array[(Int32, Int32, Int32)],
        Int32,
        Int32,
        Int32,
        Int32,
        Bool,
        Int32,
      ),
    ) -> Bool {
      let (pts, b0, b1, w0, w1, use_zfirst, tau_shift) = input
      if pts.is_empty() {
        return true
      }
      let n = if pts.length() > 50 { 50 } else { pts.length() }
      let vectors : Array[Array[Float]] = []
      let attrs : Array[@weave.Attrs] = []
      for i = 0; i < n; i = i + 1 {
        let (x, y, lbl) = pts[i]
        vectors.push([Float::from_double(i.to_double()), (0.0 : Float)])
        attrs.push(@weave.Attrs::hybrid([x, y], (lbl % 4 + 4) % 4))
      }
      let mode : @weave.OrderMode = if use_zfirst { ZFirst } else { ZOrder }
      let idx = @weave.build(2, vectors, attrs, config={
        ..@weave.BuildConfig::default(),
        max_deg: 4,
        ef_construct: 8,
        order_mode: mode,
        track_per_label_mbr: false,
      })
      let lo0 = b0
      let hi0 = if w0 >= 0 && b0.to_int64() + w0.to_int64() <= 2147483647L {
        b0 + w0
      } else {
        b0
      }
      let lo1 = b1
      let hi1 = if w1 >= 0 && b1.to_int64() + w1.to_int64() <= 2147483647L {
        b1 + w1
      } else {
        b1
      }
      let shift = (tau_shift % 12 + 12) % 12
      let tau = 1UL << shift
      let cover = @weave.morton_cover(idx, [lo0, lo1], [hi0, hi1], tau)
      // 1. Cover ranges must be strictly sorted and non-overlapping.
      for i = 0; i < cover.length(); i = i + 1 {
        if cover[i].l < 0 || cover[i].r >= idx.n || cover[i].l > cover[i].r {
          return false
        }
        if i > 0 && cover[i - 1].r >= cover[i].l {
          return false
        }
      }
      // 2. Every qualifying object must be covered.
      let p = @weave.Predicate::And(
        NumRange(0, lo0, hi0),
        NumRange(1, lo1, hi1),
      )
      for pos = 0; pos < idx.n; pos = pos + 1 {
        if p.eval(idx.sorted_attrs[pos]) {
          let mut hit = false
          for rg in cover {
            if pos >= rg.l && pos <= rg.r {
              hit = true
              break
            }
          }
          if !hit {
            return false
          }
        }
      }
      true
    },
    max_success=100,
    seed=20261226UL,
  )
}

///|
test "quickcheck: TopK and MinHeap match exact sorted order" {
  @quickcheck.quick_check_fn(
    fn(input : (Array[(Int32, Int32)], Int32)) -> Bool {
      let (items, k_raw) = input
      let k = (k_raw % 16 + 16) % 16
      let topk = @heap.TopK::new(k)
      let mh = @heap.MinHeap::new()
      let expected : Array[(Int32, Float)] = []
      for pair in items {
        let (id, d_int) = pair
        let dist = Float::from_double((d_int % 1000).to_double())
        let _ = topk.try_push(id, dist)
        mh.push({ id, dist, })
        expected.push((id, dist))
      }
      expected.sort_by(fn(a, b) {
        if a.1 < b.1 {
          -1
        } else if a.1 > b.1 {
          1
        } else {
          a.0.compare(b.0)
        }
      })
      // MinHeap must pop exact sorted multiset of distances.
      let mut popped = 0
      while mh.pop() is Some(cur) {
        if popped >= expected.length() || cur.dist != expected[popped].1 {
          return false
        }
        popped = popped + 1
      }
      if popped != items.length() {
        return false
      }
      // TopK must match exact prefix of length min(n, k) by distance.
      let got = topk.into_sorted()
      let want_len = if items.length() < k { items.length() } else { k }
      if got.length() != want_len {
        return false
      }
      for i = 0; i < want_len; i = i + 1 {
        if got[i].dist != expected[i].1 {
          return false
        }
      }
      true
    },
    max_success=200,
    seed=20261227UL,
  )
}

///|
test "all metrics (L2Sq, Cosine, NegDot) x all OrderModes x all SearchModes satisfy predicate" {
  let (vectors, attrs) = @bench.generate_hybrid_dataset(180, 8, 6, 314159UL)
  let metrics : Array[@weave.Metric] = [L2Sq, Cosine, NegDot]
  let orders : Array[@weave.OrderMode] = [ZOrder, LabelFirst, ZFirst]
  let modes : Array[@weave.SearchMode] = [PostFilter, RangeBased, SummaryGuided]
  let pred = @weave.Predicate::And(
    LabelIn([0, 2, 4]),
    And(NumRange(0, 100, 700), CrossCmp(0, Le, 1)),
  )
  let query = vectors[5]
  for metric in metrics {
    for order_mode in orders {
      let idx = @weave.build(8, vectors, attrs, config={
        ..@weave.BuildConfig::default(),
        max_deg: 10,
        ef_construct: 32,
        order_mode,
        metric,
        track_per_label_mbr: true,
        max_per_label_cardinality: 16,
      })
      let scratch = @weave.new_scratch(idx)
      let truth = @weave.exact_search(idx, query, pred, 5)
      for mode in modes {
        let res = @weave.search(idx, scratch, query, pred, 5, config={
          ef_search: 32,
          mode,
          rho: 1.5,
          num_entries: 6,
          cross_hop: 2,
        })
        assert_true(res.neighbors.length() <= 5)
        // Check predicate satisfaction, valid IDs, uniqueness, and non-decreasing distance.
        for i = 0; i < res.neighbors.length(); i = i + 1 {
          let nb = res.neighbors[i]
          assert_true(nb.id >= 0 && nb.id < vectors.length())
          assert_true(pred.eval(attrs[nb.id]))
          if i > 0 {
            assert_true(res.neighbors[i - 1].dist <= nb.dist)
          }
          for j = 0; j < i; j = j + 1 {
            assert_true(res.neighbors[j].id != nb.id)
          }
        }
        let rec = @bench.recall_at_k(truth, res.neighbors)
        assert_true(rec >= 0.8)
      }
    }
  }
}
