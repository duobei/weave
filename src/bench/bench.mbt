///|
/// Deterministic SplitMix64-style PRNG so benchmarks and tests are 100% reproducible.
pub struct Rng {
  mut state : UInt64
}

///|
pub fn Rng::new(seed : UInt64) -> Rng {
  { state: seed, }
}

///|
pub fn Rng::next_u64(self : Rng) -> UInt64 {
  self.state = self.state + 0x9e3779b97f4a7c15UL
  let mut z = self.state
  z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9UL
  z = (z ^ (z >> 27)) * 0x94d049bb133111ebUL
  z ^ (z >> 31)
}

///|
pub fn Rng::next_float(self : Rng) -> Float {
  let u = (self.next_u64() >> 40).to_double() / 16777216.0
  Float::from_double(u * 2.0 - 1.0)
}

///|
pub fn Rng::next_int(self : Rng, bound : Int32) -> Int32 {
  if bound <= 1 {
    return 0
  }
  (self.next_u64() % bound.to_int64().reinterpret_as_uint64()).to_int()
}

///|
#derive(Debug)
pub(all) struct BenchStats {
  name : String
  recall_at_k : Double
  avg_dist_comps : Double
  queries : Int32
}

///|
pub fn recall_at_k(
  truth : Array[@heap.Neighbor],
  got : Array[@heap.Neighbor],
) -> Double {
  if truth.is_empty() {
    return 1.0
  }
  // Account for distance ties by checking IDs or distance <= worst truth distance + eps.
  let worst_truth = truth[truth.length() - 1].dist
  let eps : Float = 1.0e-5
  let mut hits = 0
  for g in got {
    let mut matched = false
    for t in truth {
      if g.id == t.id {
        matched = true
        break
      }
    }
    if matched || g.dist <= worst_truth + eps {
      hits = hits + 1
    }
  }
  let denom = truth.length()
  let capped = if hits > denom { denom } else { hits }
  capped.to_double() / denom.to_double()
}

///|
/// Generate synthetic hybrid dataset: `n` vectors of dimension `dim`,
/// 2 numeric attributes in `[0, 999]`, and 1 categorical label in `[0, num_labels)`.
pub fn generate_hybrid_dataset(
  n : Int32,
  dim : Int32,
  num_labels : Int32,
  seed : UInt64,
) -> (Array[Array[Float]], Array[@pred.Attrs]) {
  let rng = Rng::new(seed)
  let vectors : Array[Array[Float]] = Array::makei(n, fn(_) {
    Array::makei(dim, fn(_) { rng.next_float() })
  })
  let attrs : Array[@pred.Attrs] = Array::makei(n, fn(_) {
    let a0 = rng.next_int(1000)
    let a1 = rng.next_int(1000)
    let lbl = rng.next_int(num_labels)
    @pred.Attrs::hybrid([a0, a1], lbl)
  })
  (vectors, attrs)
}

///|
/// Run a head-to-head comparison of PostFilter vs RangeBased vs SummaryGuided
/// on a hybrid workload (2 numeric range bounds AND categorical label).
pub fn run_hybrid_benchmark(
  n : Int32,
  dim : Int32,
  num_queries : Int32,
  k : Int32,
  ef_search : Int32,
  mode : @order.OrderMode,
) -> Array[BenchStats] {
  let num_labels = 10
  let (vectors, attrs) = generate_hybrid_dataset(n, dim, num_labels, 42UL)
  let idx = @index.WeaveIndex::build(dim, vectors, attrs, config={
    ..@index.BuildConfig::default(),
    max_deg: 16,
    ef_construct: 64,
    order_mode: mode,
    metric: L2Sq,
    track_per_label_mbr: true,
    max_per_label_cardinality: 32,
  })
  let rng = Rng::new(20261224UL)
  let queries : Array[(Array[Float], @pred.Predicate)] = []
  for qi = 0; qi < num_queries; qi = qi + 1 {
    let qv = Array::makei(dim, fn(_) { rng.next_float() })
    // ~5% selectivity: 1/10 label * ~70% * ~70% numeric box.
    let lo0 = rng.next_int(300)
    let lo1 = rng.next_int(300)
    let lbl = rng.next_int(num_labels)
    let p = @pred.Predicate::And(
      LabelEq(lbl),
      And(NumRange(0, lo0, lo0 + 700), NumRange(1, lo1, lo1 + 700)),
    )
    queries.push((qv, p))
  }
  let truths : Array[Array[@heap.Neighbor]] = []
  for q in queries {
    truths.push(@search.exact_filtered_search(idx, q.0, q.1, k))
  }

  let configs : Array[(String, @search.SearchConfig)] = [
    (
      "PostFilter",
      { ef_search, mode: PostFilter, rho: 1.0, num_entries: 8, cross_hop: 2, },
    ),
    (
      "iPreGraph-Range",
      { ef_search, mode: RangeBased, rho: 1.5, num_entries: 8, cross_hop: 2, },
    ),
    (
      "iPreGraph-Summary",
      {
        ef_search,
        mode: SummaryGuided,
        rho: 1.5,
        num_entries: 8,
        cross_hop: 2,
      },
    ),
  ]

  let scratch = @index.SearchScratch::new(idx)
  let stats : Array[BenchStats] = []
  for entry in configs {
    let (name, scfg) = entry
    let mut sum_recall = 0.0
    let mut sum_ndc : Int64 = 0L
    for i = 0; i < num_queries; i = i + 1 {
      let (qv, p) = queries[i]
      let res = @search.search(idx, scratch, qv, p, k, config=scfg)
      sum_recall = sum_recall + recall_at_k(truths[i], res.neighbors)
      sum_ndc = sum_ndc + res.dist_comps.to_int64()
    }
    stats.push({
      name,
      recall_at_k: sum_recall / num_queries.to_double(),
      avg_dist_comps: sum_ndc.to_double() / num_queries.to_double(),
      queries: num_queries,
    })
  }
  stats
}
