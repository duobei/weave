///|
/// Attribute ordering strategy for mapping multi-attribute tuples to scalar keys π(a_i) (Section 3.1).
#derive(Eq, Debug)
pub(all) enum OrderMode {
  ZOrder
  LabelFirst
  ZFirst
}

///|
/// Inclusive sorted position range [l, r].
#derive(Eq, Debug)
pub(all) struct PosRange {
  l : Int32
  r : Int32
}

///|
pub fn PosRange::len(self : PosRange) -> Int32 {
  if self.r < self.l {
    0
  } else {
    self.r - self.l + 1
  }
}

///|
/// Normalized integer bounds used for Morton / Z-order encoding.
pub struct ZOrderSpec {
  mins : Array[Int32]
  maxs : Array[Int32]
  bits_per_dim : Int32
}

///|
pub fn ZOrderSpec::from_attrs(attrs : Array[@pred.Attrs]) -> ZOrderSpec {
  if attrs.is_empty() {
    return { mins: [], maxs: [], bits_per_dim: 0, }
  }
  let raw_m = attrs[0].nums.length()
  if raw_m == 0 {
    return { mins: [], maxs: [], bits_per_dim: 0, }
  }
  // Cap interleaved dimensions at 60 so total_bits = m * bits_per_dim <= 60 fits in UInt64.
  let m = if raw_m > 60 { 60 } else { raw_m }
  let mins = Array::make(m, attrs[0].nums[0])
  let maxs = Array::make(m, attrs[0].nums[0])
  for d = 0; d < m; d = d + 1 {
    mins[d] = attrs[0].nums[d]
    maxs[d] = attrs[0].nums[d]
  }
  for i = 1; i < attrs.length(); i = i + 1 {
    let nums = attrs[i].nums
    for d = 0; d < m; d = d + 1 {
      if nums[d] < mins[d] {
        mins[d] = nums[d]
      }
      if nums[d] > maxs[d] {
        maxs[d] = nums[d]
      }
    }
  }
  let bpd = if 60 / m > 20 { 20 } else if 60 / m < 1 { 1 } else { 60 / m }
  { mins, maxs, bits_per_dim: bpd, }
}

///|
fn normalize_coord(val : Int32, mn : Int32, mx : Int32, bits : Int32) -> UInt64 {
  if mx <= mn || bits <= 0 {
    return 0UL
  }
  let max_grid = (1UL << bits) - 1UL
  let clamped = if val <= mn { mn } else if val >= mx { mx } else { val }
  // Widen to Int64 before subtracting so extreme Int32 spans cannot overflow.
  let num = (clamped.to_int64() - mn.to_int64()).reinterpret_as_uint64()
  let den = (mx.to_int64() - mn.to_int64()).reinterpret_as_uint64()
  num * max_grid / den
}

///|
/// Interleave normalized coordinates into a Morton (Z-order) key.
pub fn ZOrderSpec::encode(self : ZOrderSpec, nums : Array[Int32]) -> UInt64 {
  let m = self.mins.length()
  if m == 0 || self.bits_per_dim <= 0 {
    return 0UL
  }
  let coords = FixedArray::make(m, 0UL)
  for d = 0; d < m; d = d + 1 {
    coords[d] = normalize_coord(
      nums[d],
      self.mins[d],
      self.maxs[d],
      self.bits_per_dim,
    )
  }
  let mut code = 0UL
  let bpd = self.bits_per_dim
  for bit = bpd - 1; bit >= 0; bit = bit - 1 {
    for d = 0; d < m; d = d + 1 {
      code = (code << 1) | ((coords[d] >> bit) & 1UL)
    }
  }
  code
}

///|
/// Produce sorted original indices (position -> orig_id) and their Z-order keys.
pub fn compute_ordering(
  attrs : Array[@pred.Attrs],
  mode : OrderMode,
) -> (Array[Int32], Array[UInt64], ZOrderSpec) {
  let n = attrs.length()
  let zspec = ZOrderSpec::from_attrs(attrs)
  let zkeys_orig = Array::make(n, 0UL)
  for i = 0; i < n; i = i + 1 {
    zkeys_orig[i] = zspec.encode(attrs[i].nums)
  }
  let order = Array::makei(n, fn(i) { i })
  order.sort_by(fn(a, b) {
    let cmp = match mode {
      ZOrder => zkeys_orig[a].compare(zkeys_orig[b])
      LabelFirst => {
        let lc = attrs[a].label.compare(attrs[b].label)
        if lc != 0 {
          lc
        } else {
          zkeys_orig[a].compare(zkeys_orig[b])
        }
      }
      ZFirst => {
        let zc = zkeys_orig[a].compare(zkeys_orig[b])
        if zc != 0 {
          zc
        } else {
          attrs[a].label.compare(attrs[b].label)
        }
      }
    }
    if cmp != 0 {
      cmp
    } else {
      a.compare(b)
    }
  })
  let zkeys_sorted = Array::makei(n, fn(p) { zkeys_orig[order[p]] })
  (order, zkeys_sorted, zspec)
}

///|
/// Extract exact maximal contiguous sorted position ranges I_q = Ψ(φ_q).
pub fn extract_exact_ranges(
  sorted_attrs : Array[@pred.Attrs],
  predicate : @pred.Predicate,
) -> (Array[PosRange], Int32) {
  let ranges : Array[PosRange] = []
  let n = sorted_attrs.length()
  let mut total_qual = 0
  let mut i = 0
  while i < n {
    if predicate.eval(sorted_attrs[i]) {
      let start = i
      while i < n && predicate.eval(sorted_attrs[i]) {
        i = i + 1
      }
      let len = i - start
      total_qual = total_qual + len
      ranges.push({ l: start, r: i - 1, })
    } else {
      i = i + 1
    }
  }
  (ranges, total_qual)
}

///|
/// Section 4.2 Range Merging: starting from I_min, split at the largest internal gaps
/// (via a max-heap) until total covered positions <= rho * |D_phi|.
pub fn merge_ranges(ranges : Array[PosRange], rho : Double) -> Array[PosRange] {
  let t = ranges.length()
  if t <= 1 {
    return ranges.copy()
  }
  let mut qual_count = 0
  for rg in ranges {
    qual_count = qual_count + rg.len()
  }
  let eff_rho = if rho < 1.0 { 1.0 } else { rho }
  let budget = (eff_rho * qual_count.to_double()).to_int()
  let min_l = ranges[0].l
  let max_r = ranges[t - 1].r
  let mut covered = max_r - min_l + 1
  if covered <= budget {
    return [{ l: min_l, r: max_r, }]
  }
  // Collect internal gaps (gap_len, gap_index between ranges[g] and ranges[g+1]).
  let gaps : Array[(Int32, Int32)] = []
  for g = 0; g < t - 1; g = g + 1 {
    let gap_len = ranges[g + 1].l - ranges[g].r - 1
    if gap_len > 0 {
      gaps.push((gap_len, g))
    }
  }
  // Sort gaps descending by length (equivalent to extracting from a max-heap).
  gaps.sort_by(fn(a, b) {
    let c = b.0.compare(a.0)
    if c != 0 {
      c
    } else {
      a.1.compare(b.1)
    }
  })
  let split_after = FixedArray::make(t - 1, false)
  for pair in gaps {
    if covered <= budget {
      break
    }
    let (gap_len, g) = pair
    split_after[g] = true
    covered = covered - gap_len
  }
  let merged : Array[PosRange] = []
  let mut cur_l = ranges[0].l
  for g = 0; g < t - 1; g = g + 1 {
    if split_after[g] {
      merged.push({ l: cur_l, r: ranges[g].r, })
      cur_l = ranges[g + 1].l
    }
  }
  merged.push({ l: cur_l, r: ranges[t - 1].r, })
  merged
}

///|
fn lower_bound_u64(arr : Array[UInt64], target : UInt64) -> Int32 {
  let mut lo = 0
  let mut hi = arr.length()
  while lo < hi {
    let mid = lo + (hi - lo) / 2
    if arr[mid] < target {
      lo = mid + 1
    } else {
      hi = mid
    }
  }
  lo
}

///|
fn upper_bound_u64(arr : Array[UInt64], target : UInt64) -> Int32 {
  let mut lo = 0
  let mut hi = arr.length()
  while lo < hi {
    let mid = lo + (hi - lo) / 2
    if arr[mid] <= target {
      lo = mid + 1
    } else {
      hi = mid
    }
  }
  lo
}

///|
/// Section 4.2 Morton-prefix conservative cover for numeric box predicates:
/// stops spatial cell subdivision once z_max - z_min + 1 <= tau, then maps code
/// intervals to sorted object-position ranges without enumerating exact runs.
pub fn morton_conservative_cover(
  zkeys_sorted : Array[UInt64],
  zspec : ZOrderSpec,
  order_mode : OrderMode,
  box_min : Array[Int32],
  box_max : Array[Int32],
  tau : UInt64,
) -> Array[PosRange] {
  if order_mode == LabelFirst {
    abort("morton_conservative_cover: requires ZOrder or ZFirst ordering")
  }
  let n = zkeys_sorted.length()
  if n == 0 {
    return []
  }
  let m = zspec.mins.length()
  if m == 0 {
    return [{ l: 0, r: n - 1, }]
  }
  if box_min.length() < m || box_max.length() < m {
    abort("morton_conservative_cover: box dimension mismatch")
  }
  let q_lo = FixedArray::make(m, 0UL)
  let q_hi = FixedArray::make(m, 0UL)
  for d = 0; d < m; d = d + 1 {
    if box_min[d] > box_max[d] {
      return []
    }
    if box_max[d] < zspec.mins[d] || box_min[d] > zspec.maxs[d] {
      return []
    }
    q_lo[d] = normalize_coord(
      box_min[d],
      zspec.mins[d],
      zspec.maxs[d],
      zspec.bits_per_dim,
    )
    q_hi[d] = normalize_coord(
      box_max[d],
      zspec.mins[d],
      zspec.maxs[d],
      zspec.bits_per_dim,
    )
  }
  let total_bits = m * zspec.bits_per_dim
  let max_coord = (1UL << zspec.bits_per_dim) - 1UL
  let raw : Array[PosRange] = []
  let eff_tau = if tau < 1UL { 1UL } else { tau }

  fn recurse(
    bit_idx : Int32,
    z_min : UInt64,
    z_max : UInt64,
    c_lo : FixedArray[UInt64],
    c_hi : FixedArray[UInt64],
  ) -> Unit {
    // Disjoint check
    let mut contained = true
    for d = 0; d < m; d = d + 1 {
      if c_hi[d] < q_lo[d] || c_lo[d] > q_hi[d] {
        return
      }
      if c_lo[d] < q_lo[d] || c_hi[d] > q_hi[d] {
        contained = false
      }
    }
    // Prune empty Morton cells immediately to avoid exponential splits on sparse regions.
    let pl = lower_bound_u64(zkeys_sorted, z_min)
    let pr = upper_bound_u64(zkeys_sorted, z_max) - 1
    if pl > pr || pl >= n {
      return
    }
    if contained || bit_idx < 0 || z_max - z_min + 1UL <= eff_tau {
      raw.push({ l: pl, r: pr, })
      return
    }
    let dim = (total_bits - 1 - bit_idx) % m
    let coord_bit = bit_idx / m
    let half = 1UL << coord_bit
    let z_mid = z_min + (1UL << bit_idx) - 1UL

    // Left child (bit = 0)
    let orig_hi = c_hi[dim]
    c_hi[dim] = c_lo[dim] + half - 1UL
    recurse(bit_idx - 1, z_min, z_mid, c_lo, c_hi)
    c_hi[dim] = orig_hi

    // Right child (bit = 1)
    let orig_lo = c_lo[dim]
    c_lo[dim] = c_lo[dim] + half
    recurse(bit_idx - 1, z_mid + 1UL, z_max, c_lo, c_hi)
    c_lo[dim] = orig_lo
  }

  let root_lo = FixedArray::make(m, 0UL)
  let root_hi = FixedArray::make(m, max_coord)
  let root_z_max = (1UL << total_bits) - 1UL
  recurse(total_bits - 1, 0UL, root_z_max, root_lo, root_hi)

  if raw.is_empty() {
    return []
  }
  raw.sort_by(fn(a, b) { a.l.compare(b.l) })
  let coalesced : Array[PosRange] = [raw[0]]
  for i = 1; i < raw.length(); i = i + 1 {
    let last_idx = coalesced.length() - 1
    if raw[i].l <= coalesced[last_idx].r + 1 {
      if raw[i].r > coalesced[last_idx].r {
        coalesced[last_idx] = { l: coalesced[last_idx].l, r: raw[i].r, }
      }
    } else {
      coalesced.push(raw[i])
    }
  }
  coalesced
}
