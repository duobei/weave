///|
/// Build an approximate Relative Neighborhood Graph (RNG) over sorted positions `[seg_l, seg_r]`
/// with max out-degree `max_deg` and construction search breadth `ef_construct`.
///
/// For small segments (`size <= max_deg + 1`) we build exact RNG-pruned edges directly so
/// leaf-level neighborhoods remain high quality without graph-search warm-up overhead.
pub fn build_segment_rng(
  vectors : @dist.VectorStore,
  seg_l : Int32,
  seg_r : Int32,
  max_deg : Int32,
  ef_construct : Int32,
  keep_pruned : Bool,
) -> Array[Array[Int32]] {
  let size = seg_r - seg_l + 1
  let adj : Array[Array[Int32]] = Array::makei(size, fn(_) { [] })
  if size <= 1 || max_deg <= 0 {
    return adj
  }
  if size <= max_deg + 1 {
    // Exact RNG pruning over all peers in small segments.
    for i = 0; i < size; i = i + 1 {
      let u = seg_l + i
      let cands : Array[@heap.Neighbor] = []
      for j = 0; j < size; j = j + 1 {
        if i != j {
          let v = seg_l + j
          cands.push({ id: v, dist: vectors.distance_id(u, v), })
        }
      }
      adj[i] = rng_prune(vectors, cands, max_deg, keep_pruned)
    }
    return adj
  }

  // Incremental greedy beam search + RNG pruning (following HNSW/Vamana/iRangeGraph).
  let visited = FixedArray::make(size, 0)
  let mut stamp = 0
  let ef = if ef_construct < max_deg { max_deg } else { ef_construct }
  let cand_q = @heap.MinHeap::new()

  for i = 1; i < size; i = i + 1 {
    let cur = seg_l + i
    stamp = stamp + 1
    cand_q.clear()
    let results = @heap.TopK::new(ef)
    // Seed from the first already-inserted node (seg_l) plus a strided peer for connectivity.
    let ep0 = seg_l
    visited[0] = stamp
    let d0 = vectors.distance_id(cur, ep0)
    cand_q.push({ id: ep0, dist: d0, })
    let _ = results.try_push(ep0, d0)
    if i > 4 {
      let ep1_loc = i / 2
      if visited[ep1_loc] != stamp {
        visited[ep1_loc] = stamp
        let ep1 = seg_l + ep1_loc
        let d1 = vectors.distance_id(cur, ep1)
        cand_q.push({ id: ep1, dist: d1, })
        let _ = results.try_push(ep1, d1)
      }
    }

    while !cand_q.is_empty() {
      let best = cand_q.pop().unwrap()
      if results.is_full() && best.dist > results.worst_dist() {
        break
      }
      let loc = best.id - seg_l
      for nb in adj[loc] {
        let nb_loc = nb - seg_l
        if visited[nb_loc] != stamp {
          visited[nb_loc] = stamp
          let d = vectors.distance_id(cur, nb)
          if !results.is_full() || d < results.worst_dist() {
            cand_q.push({ id: nb, dist: d, })
            let _ = results.try_push(nb, d)
          }
        }
      }
    }

    let cands = results.into_sorted()
    let selected = rng_prune(vectors, cands, max_deg, keep_pruned)
    adj[i] = selected

    // Symmetrize edges and re-prune if a neighbor exceeds max_deg.
    for nb in selected {
      let nb_loc = nb - seg_l
      let nb_list = adj[nb_loc]
      let mut exists = false
      for x in nb_list {
        if x == cur {
          exists = true
          break
        }
      }
      if !exists {
        nb_list.push(cur)
        if nb_list.length() > max_deg {
          let nb_cands : Array[@heap.Neighbor] = []
          for x in nb_list {
            nb_cands.push({ id: x, dist: vectors.distance_id(nb, x), })
          }
          adj[nb_loc] = rng_prune(vectors, nb_cands, max_deg, keep_pruned)
        }
      }
    }
  }
  adj
}

///|
/// Standard RNG occlusion pruning: keep candidate `c` unless an already-selected
/// neighbor `s` is strictly closer to `c` than `c` is to the source node.
fn rng_prune(
  vectors : @dist.VectorStore,
  cands : Array[@heap.Neighbor],
  max_deg : Int32,
  keep_pruned : Bool,
) -> Array[Int32] {
  cands.sort_by(fn(a, b) {
    if a.dist < b.dist {
      -1
    } else if a.dist > b.dist {
      1
    } else {
      a.id.compare(b.id)
    }
  })
  let selected : Array[Int32] = []
  let overflow : Array[Int32] = []
  for c in cands {
    if selected.length() >= max_deg {
      break
    }
    let mut occluded = false
    for s in selected {
      if vectors.distance_id(c.id, s) < c.dist {
        occluded = true
        break
      }
    }
    if !occluded {
      selected.push(c.id)
    } else {
      overflow.push(c.id)
    }
  }
  if keep_pruned {
    let mut idx = 0
    while selected.length() < max_deg && idx < overflow.length() {
      selected.push(overflow[idx])
      idx = idx + 1
    }
  } else if selected.is_empty() && !overflow.is_empty() {
    selected.push(overflow[0])
  }
  selected
}
