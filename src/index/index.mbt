///|
pub(all) struct BuildConfig {
  max_deg : Int32
  ef_construct : Int32
  order_mode : @order.OrderMode
  metric : @dist.Metric
  track_per_label_mbr : Bool
  max_per_label_cardinality : Int32
  max_label_bitmap_bits : Int32
  keep_pruned : Bool
}

///|
pub fn BuildConfig::default() -> BuildConfig {
  {
    max_deg: 16,
    ef_construct: 64,
    order_mode: ZOrder,
    metric: L2Sq,
    track_per_label_mbr: true,
    max_per_label_cardinality: 32,
    max_label_bitmap_bits: 4096,
    keep_pruned: false,
  }
}

///|
/// Segment tree node covering inclusive sorted position range `[l, r]`.
pub struct SegNode {
  l : Int32
  r : Int32
  layer : Int32
  left_child : Int32
  right_child : Int32
  summary : @pred.SegmentSummary
}

///|
/// Composable hierarchical graph index (iPreGraph, Section 3.1 + Section 4.1).
///
/// Objects are reordered into sorted positions `0 .. n-1`. Each node of the binary
/// segment tree stores a conservative `SegmentSummary` and an approximate RNG base
/// graph whose adjacency lists are stored in `layer_adj[layer][pos]` for O(1) lookup.
pub struct WeaveIndex {
  n : Int32
  dim : Int32
  max_deg : Int32
  num_layers : Int32
  order_mode : @order.OrderMode
  vectors : @dist.VectorStore
  sorted_attrs : Array[@pred.Attrs]
  orig_ids : Array[Int32]
  zkeys_sorted : Array[UInt64]
  zspec : @order.ZOrderSpec
  nodes : Array[SegNode]
  layer_adj : Array[Array[Array[Int32]]]
}

///|
pub fn WeaveIndex::build(
  dim : Int32,
  vectors : Array[Array[Float]],
  attrs : Array[@pred.Attrs],
  config~ : BuildConfig = BuildConfig::default(),
) -> WeaveIndex {
  if config.max_deg <= 0 {
    abort("WeaveIndex::build: max_deg must be > 0")
  }
  let n = vectors.length()
  if n != attrs.length() {
    abort("WeaveIndex::build: vectors and attrs length mismatch")
  }
  // Enforce uniform numeric attribute arity so MBR summaries stay sound.
  if n > 0 {
    let arity = attrs[0].nums.length()
    for i = 1; i < n; i = i + 1 {
      if attrs[i].nums.length() != arity {
        abort("WeaveIndex::build: inconsistent numeric attribute arity")
      }
    }
  }
  let (ordering, zkeys_sorted, zspec) = @order.compute_ordering(
    attrs,
    config.order_mode,
  )
  let sorted_vecs : Array[Array[Float]] = Array::makei(n, fn(p) {
    vectors[ordering[p]]
  })
  let sorted_attrs : Array[@pred.Attrs] = Array::makei(n, fn(p) {
    attrs[ordering[p]]
  })
  let store = @dist.VectorStore::new(dim, sorted_vecs, metric=config.metric)

  if n == 0 {
    return {
      n: 0,
      dim,
      max_deg: config.max_deg,
      num_layers: 0,
      order_mode: config.order_mode,
      vectors: store,
      sorted_attrs,
      orig_ids: ordering,
      zkeys_sorted,
      zspec,
      nodes: [],
      layer_adj: [],
    }
  }

  // Compute label domain span in Int64 to prevent overflow and memory blow-up on sparse labels.
  let mut min_label = sorted_attrs[0].label
  let mut max_label = sorted_attrs[0].label
  for i = 1; i < n; i = i + 1 {
    let lbl = sorted_attrs[i].label
    if lbl < min_label {
      min_label = lbl
    }
    if lbl > max_label {
      max_label = lbl
    }
  }
  let span64 = max_label.to_int64() - min_label.to_int64() + 1L
  let max_bits = if config.max_label_bitmap_bits <= 0 {
    0
  } else {
    config.max_label_bitmap_bits
  }
  let num_labels = if span64 <= max_bits.to_int64() {
    span64.to_int()
  } else {
    0 // Disables label bitmap conservatively; Eval returns Unknown for label atoms.
  }
  let track_pl = config.track_per_label_mbr &&
    num_labels > 0 &&
    num_labels <= config.max_per_label_cardinality

  // Leaves never store base graphs, so we allocate `max_layers - 1` adjacency layers (min 1).
  let mut max_layers = 1
  let mut span = n
  while span > 1 {
    span = (span + 1) / 2
    max_layers = max_layers + 1
  }
  let adj_layers = if max_layers > 1 { max_layers - 1 } else { 1 }
  let layer_adj : Array[Array[Array[Int32]]] = Array::makei(adj_layers, fn(_) {
    Array::makei(n, fn(_) { [] })
  })
  let nodes : Array[SegNode] = []

  fn build_node(l : Int32, r : Int32, layer : Int32) -> Int32 {
    let my_idx = nodes.length()
    if l == r {
      let summary = @pred.SegmentSummary::from_leaf(
        sorted_attrs[l],
        num_labels,
        min_label,
        track_pl,
      )
      nodes.push({ l, r, layer, left_child: -1, right_child: -1, summary, })
      return my_idx
    }
    // Reserve slot before recursing so root is always index 0.
    let placeholder = @pred.SegmentSummary::from_leaf(
      sorted_attrs[l],
      0,
      0,
      false,
    )
    nodes.push({
      l,
      r,
      layer,
      left_child: -1,
      right_child: -1,
      summary: placeholder,
    })
    let mid = l + (r - l) / 2
    let lc = build_node(l, mid, layer + 1)
    let rc = build_node(mid + 1, r, layer + 1)
    let summary = @pred.SegmentSummary::merge(
      nodes[lc].summary,
      nodes[rc].summary,
      track_pl,
    )
    nodes[my_idx] = { l, r, layer, left_child: lc, right_child: rc, summary, }
    let seg_adj = build_segment_rng(
      store,
      l,
      r,
      config.max_deg,
      config.ef_construct,
      config.keep_pruned,
    )
    for i = 0; i < seg_adj.length(); i = i + 1 {
      layer_adj[layer][l + i] = seg_adj[i]
    }
    my_idx
  }

  let _ = build_node(0, n - 1, 0)
  {
    n,
    dim,
    max_deg: config.max_deg,
    num_layers: max_layers,
    order_mode: config.order_mode,
    vectors: store,
    sorted_attrs,
    orig_ids: ordering,
    zkeys_sorted,
    zspec,
    nodes,
    layer_adj,
  }
}

///|
/// Reusable per-query scratchpad with stamp-based visited/candidate/intermediate dedup
/// and a per-query segment summary reject cache.
pub struct SearchScratch {
  n : Int32
  num_nodes : Int32
  visited : FixedArray[Int32]
  mut stamp : Int32
  seen_cand : FixedArray[Int32]
  seen_inter : FixedArray[Int32]
  mut cand_stamp : Int32
  // Encoded as `stamp * 2` (not rejected) or `stamp * 2 + 1` (rejected); anything else = miss.
  reject_cache : FixedArray[Int32]
  cand_q : @heap.MinHeap
}

///|
pub fn SearchScratch::new(idx : WeaveIndex) -> SearchScratch {
  let n = idx.n
  let num_nodes = idx.nodes.length()
  {
    n,
    num_nodes,
    visited: FixedArray::make(n, 0),
    stamp: 0,
    seen_cand: FixedArray::make(n, 0),
    seen_inter: FixedArray::make(n, 0),
    cand_stamp: 0,
    reject_cache: FixedArray::make(num_nodes, 0),
    cand_q: @heap.MinHeap::new(),
  }
}

///|
pub fn SearchScratch::reset_query(self : SearchScratch) -> Unit {
  self.stamp = self.stamp + 1
  // Keep `stamp * 2 + 1` safely below Int32 max.
  if self.stamp <= 0 || self.stamp >= 1000000000 {
    for i = 0; i < self.visited.length(); i = i + 1 {
      self.visited[i] = 0
    }
    for i = 0; i < self.reject_cache.length(); i = i + 1 {
      self.reject_cache[i] = 0
    }
    self.stamp = 1
  }
  self.cand_q.clear()
}

///|
pub fn SearchScratch::is_visited(self : SearchScratch, pos : Int32) -> Bool {
  self.visited[pos] == self.stamp
}

///|
pub fn SearchScratch::mark_visited(self : SearchScratch, pos : Int32) -> Unit {
  self.visited[pos] = self.stamp
}

///|
pub fn SearchScratch::reset_expand(self : SearchScratch) -> Unit {
  self.cand_stamp = self.cand_stamp + 1
  if self.cand_stamp <= 0 {
    for i = 0; i < self.seen_cand.length(); i = i + 1 {
      self.seen_cand[i] = 0
      self.seen_inter[i] = 0
    }
    self.cand_stamp = 1
  }
}

///|
pub fn SearchScratch::mark_cand_if_new(
  self : SearchScratch,
  pos : Int32,
) -> Bool {
  if self.seen_cand[pos] == self.cand_stamp {
    false
  } else {
    self.seen_cand[pos] = self.cand_stamp
    true
  }
}

///|
/// Deduplicates non-qualifying intermediate nodes during 2-hop DFS within a single expansion.
pub fn SearchScratch::mark_inter_if_new(
  self : SearchScratch,
  pos : Int32,
) -> Bool {
  if self.seen_inter[pos] == self.cand_stamp {
    false
  } else {
    self.seen_inter[pos] = self.cand_stamp
    true
  }
}

///|
/// Per-query memoized `node.summary.reject(predicate)`.
pub fn SearchScratch::node_rejected(
  self : SearchScratch,
  idx : WeaveIndex,
  node_idx : Int32,
  predicate : @pred.Predicate,
) -> Bool {
  let base = self.stamp * 2
  let cached = self.reject_cache[node_idx]
  if cached == base {
    return false
  }
  if cached == base + 1 {
    return true
  }
  let rej = idx.nodes[node_idx].summary.reject(predicate)
  self.reject_cache[node_idx] = if rej { base + 1 } else { base }
  rej
}
