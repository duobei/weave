///|
/// Search strategy over the shared iPreGraph hierarchy.
#derive(Eq, Debug)
pub(all) enum SearchMode {
  /// Exact range set I_q + Algorithm 1 (intra) + Algorithm 2/3 (cross) + optional Range Merging (rho >= 1).
  RangeBased
  /// Algorithm 4 (CrossRange-Summary): summary-guided pruning without enumerating I_q.
  SummaryGuided
  /// Conventional post-filtering baseline: standard beam search over global root graph + predicate filter.
  PostFilter
}

///|
pub(all) struct SearchConfig {
  ef_search : Int32
  mode : SearchMode
  rho : Double
  num_entries : Int32
  cross_hop : Int32
}

///|
pub fn SearchConfig::default() -> SearchConfig {
  {
    ef_search: 64,
    mode: SummaryGuided,
    rho: 1.5,
    num_entries: 8,
    cross_hop: 2,
  }
}

///|
#derive(Debug)
pub(all) struct SearchResult {
  neighbors : Array[@heap.Neighbor]
  dist_comps : Int32
}

///|
fn range_intersects(a_l : Int32, a_r : Int32, b_l : Int32, b_r : Int32) -> Bool {
  a_l <= b_r && b_l <= a_r
}

///|
/// Binary search the range in sorted disjoint `ranges` containing `pos`, or -1.
fn find_containing_range(ranges : Array[@order.PosRange], pos : Int32) -> Int32 {
  let mut lo = 0
  let mut hi = ranges.length() - 1
  while lo <= hi {
    let mid = lo + (hi - lo) / 2
    if pos < ranges[mid].l {
      hi = mid - 1
    } else if pos > ranges[mid].r {
      lo = mid + 1
    } else {
      return mid
    }
  }
  -1
}

///|
/// Algorithm 1: Intra-Range Edge Selection (from iRangeGraph, reused in Section 3.2).
fn intra_range_select(
  idx : @index.WeaveIndex,
  scratch : @index.SearchScratch,
  o : Int32,
  count : Int32,
  ql : Int32,
  qr : Int32,
  out : Array[Int32],
) -> Unit {
  if count <= 0 || idx.n == 0 {
    return
  }
  let mut l = 0
  let mut r = idx.n - 1
  let mut lay = 0
  let mut added = 0
  while l < r && added < count {
    let mid = l + (r - l) / 2
    let (lc, rc) = if o <= mid { (l, mid) } else { (mid + 1, r) }
    let (sl, sr) = if o <= mid { (mid + 1, r) } else { (l, mid) }
    if range_intersects(sl, sr, ql, qr) {
      for u in idx.layer_adj[lay][o] {
        if u >= ql &&
          u <= qr &&
          !scratch.is_visited(u) &&
          scratch.mark_cand_if_new(u) {
          out.push(u)
          added = added + 1
          if added >= count {
            return
          }
        }
      }
    }
    if l >= ql && r <= qr {
      return
    }
    l = lc
    r = rc
    lay = lay + 1
  }
}

///|
/// Check whether any range in `iq[j_l .. j_r]` intersects `[sl, sr]`.
fn sibling_has_qualifying(
  iq : Array[@order.PosRange],
  j_l : Int32,
  j_r : Int32,
  sl : Int32,
  sr : Int32,
) -> Bool {
  let mut lo = j_l
  let mut hi = j_r
  let mut first = j_r + 1
  while lo <= hi {
    let mid = lo + (hi - lo) / 2
    if iq[mid].r >= sl {
      first = mid
      hi = mid - 1
    } else {
      lo = mid + 1
    }
  }
  first <= j_r && iq[first].l <= sr
}

///|
/// Algorithm 2 + Algorithm 3: CrossRange Edge Selection with Opt 1 (early termination),
/// Opt 2 (exact layer skipping), and per-expansion intermediate deduplication.
fn cross_range_select(
  idx : @index.WeaveIndex,
  scratch : @index.SearchScratch,
  o : Int32,
  budget : Int32,
  iq : Array[@order.PosRange],
  predicate : @pred.Predicate,
  hop : Int32,
  out : Array[Int32],
) -> Int32 {
  if hop <= 0 || budget <= 0 || iq.is_empty() || idx.n == 0 {
    return 0
  }
  let mut added = 0
  let mut l = 0
  let mut r = idx.n - 1
  let mut lay = 0
  let mut j_l = 0
  let mut j_r = iq.length() - 1

  while l < r && added < budget {
    while j_l <= j_r && iq[j_l].r < l {
      j_l = j_l + 1
    }
    while j_l <= j_r && iq[j_r].l > r {
      j_r = j_r - 1
    }
    if j_l > j_r {
      return added
    }
    let mid = l + (r - l) / 2
    let (lc, rc, sl, sr) = if o <= mid {
      (l, mid, mid + 1, r)
    } else {
      (mid + 1, r, l, mid)
    }
    if sibling_has_qualifying(iq, j_l, j_r, sl, sr) {
      for u in idx.layer_adj[lay][o] {
        if predicate.eval(idx.sorted_attrs[u]) {
          if !scratch.is_visited(u) && scratch.mark_cand_if_new(u) {
            out.push(u)
            added = added + 1
            if added >= budget {
              return added
            }
          }
        } else if hop > 1 && scratch.mark_inter_if_new(u) {
          let sub = cross_range_select(
            idx,
            scratch,
            u,
            budget - added,
            iq,
            predicate,
            hop - 1,
            out,
          )
          added = added + sub
          if added >= budget {
            return added
          }
        }
      }
    }
    l = lc
    r = rc
    lay = lay + 1
  }
  added
}

///|
/// Algorithm 4 (CrossRange-Summary): single-pass summary-guided edge selection that
/// coordinates direct 1-hop (`intra_budget`) and 2-hop (`cross_budget`) qualifying
/// neighbors while memoizing segment rejections per query and deduplicating intermediates.
fn cross_range_summary_hop(
  idx : @index.WeaveIndex,
  scratch : @index.SearchScratch,
  o : Int32,
  budget : Int32,
  hop : Int32,
  predicate : @pred.Predicate,
  out : Array[Int32],
) -> Int32 {
  if hop <= 0 || budget <= 0 || idx.nodes.is_empty() {
    return 0
  }
  let mut added = 0
  let mut node_idx = 0
  let mut lay = 0
  while node_idx >= 0 && added < budget {
    let node = idx.nodes[node_idx]
    if node.left_child < 0 {
      break
    }
    if scratch.node_rejected(idx, node_idx, predicate) {
      return added
    }
    let lc_node = idx.nodes[node.left_child]
    let (child_idx, sib_idx) = if o <= lc_node.r {
      (node.left_child, node.right_child)
    } else {
      (node.right_child, node.left_child)
    }
    if !scratch.node_rejected(idx, sib_idx, predicate) {
      for u in idx.layer_adj[lay][o] {
        if predicate.eval(idx.sorted_attrs[u]) {
          if !scratch.is_visited(u) && scratch.mark_cand_if_new(u) {
            out.push(u)
            added = added + 1
            if added >= budget {
              return added
            }
          }
        } else if hop > 1 && scratch.mark_inter_if_new(u) {
          let sub = cross_range_summary_hop(
            idx,
            scratch,
            u,
            budget - added,
            hop - 1,
            predicate,
            out,
          )
          added = added + sub
          if added >= budget {
            return added
          }
        }
      }
    }
    node_idx = child_idx
    lay = lay + 1
  }
  added
}

///|
/// Single-pass coordinated summary-guided expansion: collects direct qualifying edges
/// up to `intra_budget`, while deferring non-qualifying intermediates for 2-hop DFS
/// up to `cross_budget`, avoiding a redundant second root-to-leaf walk for `o`.
fn expand_summary_guided(
  idx : @index.WeaveIndex,
  scratch : @index.SearchScratch,
  o : Int32,
  intra_budget : Int32,
  cross_budget : Int32,
  cross_hop : Int32,
  predicate : @pred.Predicate,
  out : Array[Int32],
) -> Unit {
  if idx.nodes.is_empty() {
    return
  }
  let mut direct_added = 0
  let deferred_inters : Array[Int32] = []
  let mut node_idx = 0
  let mut lay = 0
  while node_idx >= 0 &&
        (
          direct_added < intra_budget ||
          (cross_hop > 1 && deferred_inters.length() < cross_budget * 2)
        ) {
    let node = idx.nodes[node_idx]
    if node.left_child < 0 {
      break
    }
    if scratch.node_rejected(idx, node_idx, predicate) {
      break
    }
    let lc_node = idx.nodes[node.left_child]
    let (child_idx, sib_idx) = if o <= lc_node.r {
      (node.left_child, node.right_child)
    } else {
      (node.right_child, node.left_child)
    }
    if !scratch.node_rejected(idx, sib_idx, predicate) {
      for u in idx.layer_adj[lay][o] {
        if predicate.eval(idx.sorted_attrs[u]) {
          if direct_added < intra_budget &&
            !scratch.is_visited(u) &&
            scratch.mark_cand_if_new(u) {
            out.push(u)
            direct_added = direct_added + 1
          }
        } else if cross_hop > 1 &&
          deferred_inters.length() < cross_budget * 2 &&
          scratch.mark_inter_if_new(u) {
          deferred_inters.push(u)
        }
      }
    }
    node_idx = child_idx
    lay = lay + 1
  }
  if cross_hop > 1 && cross_budget > 0 {
    let mut cross_added = 0
    for inter in deferred_inters {
      if cross_added >= cross_budget {
        break
      }
      let sub = cross_range_summary_hop(
        idx,
        scratch,
        inter,
        cross_budget - cross_added,
        cross_hop - 1,
        predicate,
        out,
      )
      cross_added = cross_added + sub
    }
  }
}

///|
/// Collect entry positions for SummaryGuided mode from non-rejected tree segments
/// without scanning the entire dataset. Uses even stride across the frontier and
/// descends further on sparse segments to locate qualifying seeds reliably.
fn sample_summary_entries(
  idx : @index.WeaveIndex,
  scratch : @index.SearchScratch,
  predicate : @pred.Predicate,
  max_entries : Int32,
) -> Array[Int32] {
  if idx.nodes.is_empty() || max_entries <= 0 {
    return []
  }
  if scratch.node_rejected(idx, 0, predicate) {
    return []
  }
  let target_frontier = if max_entries * 4 > 16 { max_entries * 4 } else { 16 }
  let mut frontier : Array[Int32] = [0]
  while frontier.length() < target_frontier {
    let next : Array[Int32] = []
    let mut expanded_any = false
    for ni in frontier {
      let node = idx.nodes[ni]
      if node.left_child < 0 {
        next.push(ni)
      } else {
        expanded_any = true
        if !scratch.node_rejected(idx, node.left_child, predicate) {
          next.push(node.left_child)
        }
        if !scratch.node_rejected(idx, node.right_child, predicate) {
          next.push(node.right_child)
        }
      }
    }
    if !expanded_any || next.is_empty() {
      if next.is_empty() {
        return []
      }
      break
    }
    frontier = next
  }
  let entries : Array[Int32] = []
  let nf = frontier.length()
  let count = if nf < max_entries { nf } else { max_entries }
  for i = 0; i < count; i = i + 1 {
    let ni = frontier[i * nf / count]
    let node = idx.nodes[ni]
    let mid = node.l + (node.r - node.l) / 2
    // Probe within the non-rejected segment (bounded) to prefer a qualifying seed.
    let mut chosen = mid
    let max_probe = 32
    let mut found = false
    let mut offset = 0
    while offset < max_probe && !found {
      let p_hi = mid + offset
      if p_hi <= node.r && predicate.eval(idx.sorted_attrs[p_hi]) {
        chosen = p_hi
        found = true
      } else if offset > 0 {
        let p_lo = mid - offset
        if p_lo >= node.l && predicate.eval(idx.sorted_attrs[p_lo]) {
          chosen = p_lo
          found = true
        }
      }
      offset = offset + 1
    }
    entries.push(chosen)
  }
  entries
}

///|
/// Sample evenly spaced qualifying entry points from exact ranges `iq`.
fn sample_range_entries(
  iq : Array[@order.PosRange],
  max_entries : Int32,
) -> Array[Int32] {
  let t = iq.length()
  if t == 0 || max_entries <= 0 {
    return []
  }
  let entries : Array[Int32] = []
  if t >= max_entries {
    for i = 0; i < max_entries; i = i + 1 {
      let idx_r = (i.to_int64() * t.to_int64() / max_entries.to_int64()).to_int()
      let rg = iq[idx_r]
      entries.push(rg.l + (rg.r - rg.l) / 2)
    }
  } else {
    for rg in iq {
      entries.push(rg.l + (rg.r - rg.l) / 2)
    }
    let mut r_idx = 0
    while entries.length() < max_entries && r_idx < t {
      let rg = iq[r_idx]
      if rg.len() >= 3 {
        entries.push(rg.l)
        if entries.length() < max_entries {
          entries.push(rg.r)
        }
      }
      r_idx = r_idx + 1
    }
  }
  entries
}

///|
/// Unified hybrid ANN search on the composed PDG (Section 3.2.2 & Section 4).
pub fn search(
  idx : @index.WeaveIndex,
  scratch : @index.SearchScratch,
  query : Array[Float],
  predicate : @pred.Predicate,
  k : Int32,
  config~ : SearchConfig = SearchConfig::default(),
) -> SearchResult {
  if idx.n == 0 || k <= 0 {
    return { neighbors: [], dist_comps: 0, }
  }
  if query.length() != idx.dim {
    abort("search: query dimension mismatch")
  }
  for x in query {
    if !(x == x && x - x == (0.0 : Float)) {
      abort("search: non-finite float in query")
    }
  }
  if scratch.n != idx.n || scratch.num_nodes != idx.nodes.length() {
    abort("search: SearchScratch does not match index size")
  }
  if config.num_entries <= 0 {
    abort("search: num_entries must be > 0")
  }
  let ef = if config.ef_search < k { k } else { config.ef_search }
  scratch.reset_query()
  let mut dist_comps = 0
  let retained = @heap.TopK::new(ef)
  let intra_budget = idx.max_deg
  let cross_budget = (idx.max_deg + 1) / 2

  match config.mode {
    PostFilter => {
      // Standard post-filtering baseline: run an unfiltered beam search with an expanded
      // beam `ef_post` over the global layer-0 graph, then retain qualifying objects.
      let ef_post = if ef.to_int64() * 4L < idx.n.to_int64() {
        ef * 4
      } else {
        idx.n
      }
      let beam = @heap.TopK::new(ef_post)
      let ep = idx.n / 2
      scratch.mark_visited(ep)
      let d0 = idx.vectors.distance_query(query, ep)
      dist_comps = dist_comps + 1
      scratch.cand_q.push({ id: ep, dist: d0, })
      let _ = beam.try_push(ep, d0)
      if predicate.eval(idx.sorted_attrs[ep]) {
        let _ = retained.try_push(ep, d0)
      }
      while scratch.cand_q.pop() is Some(cur) {
        if beam.is_full() && cur.dist > beam.worst_dist() {
          break
        }
        for u in idx.layer_adj[0][cur.id] {
          if !scratch.is_visited(u) {
            scratch.mark_visited(u)
            let d = idx.vectors.distance_query(query, u)
            dist_comps = dist_comps + 1
            if !beam.is_full() || d < beam.worst_dist() {
              scratch.cand_q.push({ id: u, dist: d, })
              let _ = beam.try_push(u, d)
              if predicate.eval(idx.sorted_attrs[u]) {
                let _ = retained.try_push(u, d)
              }
            }
          }
        }
      }
    }
    RangeBased => {
      let (iq, _) = @order.extract_exact_ranges(idx.sorted_attrs, predicate)
      if iq.is_empty() {
        return { neighbors: [], dist_comps: 0, }
      }
      // Per Section 4.2: intra-range selection uses merged `nav_ranges` to broaden local
      // refinement, while cross-range Opt 1/Opt 2 layer decisions use exact `iq`.
      let nav_ranges = if config.rho > 1.0 {
        @order.merge_ranges(iq, config.rho)
      } else {
        iq
      }
      let entries = sample_range_entries(iq, config.num_entries)
      for ep in entries {
        if !scratch.is_visited(ep) {
          scratch.mark_visited(ep)
          let d = idx.vectors.distance_query(query, ep)
          dist_comps = dist_comps + 1
          scratch.cand_q.push({ id: ep, dist: d, })
          if predicate.eval(idx.sorted_attrs[ep]) {
            let _ = retained.try_push(ep, d)
          }
        }
      }
      let expanded : Array[Int32] = []
      while scratch.cand_q.pop() is Some(cur) {
        if retained.is_full() && cur.dist > retained.worst_dist() {
          break
        }
        scratch.reset_expand()
        expanded.clear()
        let r_idx = find_containing_range(nav_ranges, cur.id)
        if r_idx >= 0 {
          let rg = nav_ranges[r_idx]
          intra_range_select(
            idx,
            scratch,
            cur.id,
            intra_budget,
            rg.l,
            rg.r,
            expanded,
          )
        }
        let _ = cross_range_select(
          idx,
          scratch,
          cur.id,
          cross_budget,
          iq,
          predicate,
          config.cross_hop,
          expanded,
        )
        for u in expanded {
          if !scratch.is_visited(u) {
            scratch.mark_visited(u)
            let d = idx.vectors.distance_query(query, u)
            dist_comps = dist_comps + 1
            if !retained.is_full() || d < retained.worst_dist() {
              scratch.cand_q.push({ id: u, dist: d, })
              if predicate.eval(idx.sorted_attrs[u]) {
                let _ = retained.try_push(u, d)
              }
            }
          }
        }
      }
    }
    SummaryGuided => {
      let entries = sample_summary_entries(
        idx,
        scratch,
        predicate,
        config.num_entries,
      )
      if entries.is_empty() {
        return { neighbors: [], dist_comps: 0, }
      }
      for ep in entries {
        if !scratch.is_visited(ep) {
          scratch.mark_visited(ep)
          let d = idx.vectors.distance_query(query, ep)
          dist_comps = dist_comps + 1
          scratch.cand_q.push({ id: ep, dist: d, })
          if predicate.eval(idx.sorted_attrs[ep]) {
            let _ = retained.try_push(ep, d)
          }
        }
      }
      let expanded : Array[Int32] = []
      while scratch.cand_q.pop() is Some(cur) {
        if retained.is_full() && cur.dist > retained.worst_dist() {
          break
        }
        scratch.reset_expand()
        expanded.clear()
        expand_summary_guided(
          idx,
          scratch,
          cur.id,
          intra_budget,
          cross_budget,
          config.cross_hop,
          predicate,
          expanded,
        )
        for u in expanded {
          if !scratch.is_visited(u) {
            scratch.mark_visited(u)
            let d = idx.vectors.distance_query(query, u)
            dist_comps = dist_comps + 1
            if !retained.is_full() || d < retained.worst_dist() {
              scratch.cand_q.push({ id: u, dist: d, })
              let _ = retained.try_push(u, d)
            }
          }
        }
      }
    }
  }

  let sorted = retained.into_sorted()
  let out : Array[@heap.Neighbor] = []
  let limit = if sorted.length() < k { sorted.length() } else { k }
  for i = 0; i < limit; i = i + 1 {
    let item = sorted[i]
    out.push({ id: idx.orig_ids[item.id], dist: item.dist, })
  }
  { neighbors: out, dist_comps, }
}

///|
/// Exact brute-force filtered search (ground truth for Recall@K verification).
pub fn exact_filtered_search(
  idx : @index.WeaveIndex,
  query : Array[Float],
  predicate : @pred.Predicate,
  k : Int32,
) -> Array[@heap.Neighbor] {
  if idx.n == 0 || k <= 0 {
    return []
  }
  if query.length() != idx.dim {
    abort("exact_filtered_search: query dimension mismatch")
  }
  let topk = @heap.TopK::new(k)
  for p = 0; p < idx.n; p = p + 1 {
    if predicate.eval(idx.sorted_attrs[p]) {
      let d = idx.vectors.distance_query(query, p)
      let _ = topk.try_push(idx.orig_ids[p], d)
    }
  }
  topk.into_sorted()
}
