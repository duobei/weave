///|
/// Conservative three-valued outcome for segment summary evaluation (Section 4.1.1).
#derive(Eq, Debug)
pub(all) enum Tri {
  True
  False
  Unknown
}

///|
pub fn Tri::and_(self : Tri, other : Tri) -> Tri {
  match (self, other) {
    (False, _) | (_, False) => False
    (True, True) => True
    _ => Unknown
  }
}

///|
pub fn Tri::or_(self : Tri, other : Tri) -> Tri {
  match (self, other) {
    (True, _) | (_, True) => True
    (False, False) => False
    _ => Unknown
  }
}

///|
pub fn Tri::not_(self : Tri) -> Tri {
  match self {
    True => False
    False => True
    Unknown => Unknown
  }
}

///|
/// Compact bitset for categorical labels inside a segment.
/// When `enabled` is false (e.g. sparse/huge label span), label predicates evaluate
/// conservatively to `Unknown` so pruning remains sound without memory blow-up.
pub struct LabelBitmap {
  enabled : Bool
  words : FixedArray[UInt64]
  num_labels : Int32
  min_label : Int32
}

///|
pub fn LabelBitmap::disabled() -> LabelBitmap {
  {
    enabled: false,
    words: FixedArray::make(0, 0UL),
    num_labels: 0,
    min_label: 0,
  }
}

///|
pub fn LabelBitmap::empty(num_labels : Int32, min_label : Int32) -> LabelBitmap {
  if num_labels <= 0 {
    return LabelBitmap::disabled()
  }
  let nwords = (num_labels + 63) / 64
  {
    enabled: true,
    words: FixedArray::make(nwords, 0UL),
    num_labels,
    min_label,
  }
}

///|
pub fn LabelBitmap::singleton(
  label : Int32,
  num_labels : Int32,
  min_label : Int32,
) -> LabelBitmap {
  if num_labels <= 0 {
    return LabelBitmap::disabled()
  }
  let idx64 = label.to_int64() - min_label.to_int64()
  if idx64 < 0L || idx64 >= num_labels.to_int64() {
    abort("LabelBitmap::singleton: label out of configured domain")
  }
  let idx = idx64.to_int()
  let bm = LabelBitmap::empty(num_labels, min_label)
  bm.words[idx / 64] = 1UL << (idx % 64)
  bm
}

///|
pub fn LabelBitmap::union(a : LabelBitmap, b : LabelBitmap) -> LabelBitmap {
  if !a.enabled ||
    !b.enabled ||
    a.min_label != b.min_label ||
    a.num_labels != b.num_labels ||
    a.words.length() != b.words.length() {
    return LabelBitmap::disabled()
  }
  let n = a.words.length()
  let words = FixedArray::make(n, 0UL)
  for i = 0; i < n; i = i + 1 {
    words[i] = a.words[i] | b.words[i]
  }
  { enabled: true, words, num_labels: a.num_labels, min_label: a.min_label, }
}

///|
pub fn LabelBitmap::contains(self : LabelBitmap, label : Int32) -> Bool {
  if !self.enabled {
    return true
  }
  let idx64 = label.to_int64() - self.min_label.to_int64()
  if idx64 < 0L || idx64 >= self.num_labels.to_int64() {
    return false
  }
  let idx = idx64.to_int()
  (self.words[idx / 64] & (1UL << (idx % 64))) != 0UL
}

///|
/// True iff this bitmap is enabled and has only the single bit `label` set.
pub fn LabelBitmap::is_only(self : LabelBitmap, label : Int32) -> Bool {
  if !self.enabled {
    return false
  }
  let idx64 = label.to_int64() - self.min_label.to_int64()
  if idx64 < 0L || idx64 >= self.num_labels.to_int64() {
    return false
  }
  let idx = idx64.to_int()
  let target_w = idx / 64
  let target_bit = 1UL << (idx % 64)
  for i = 0; i < self.words.length(); i = i + 1 {
    if i == target_w {
      if self.words[i] != target_bit {
        return false
      }
    } else if self.words[i] != 0UL {
      return false
    }
  }
  true
}

///|
/// Conservative summary of a segment: axis-aligned numeric MBR + label bitmap + optional per-label MBRs.
pub struct SegmentSummary {
  mbr_min : FixedArray[Int32]
  mbr_max : FixedArray[Int32]
  labels : LabelBitmap
  per_label_ids : Array[Int32]
  per_label_min : Array[FixedArray[Int32]]
  per_label_max : Array[FixedArray[Int32]]
}

///|
pub fn SegmentSummary::from_leaf(
  attrs : Attrs,
  num_labels : Int32,
  min_label : Int32,
  track_per_label : Bool,
) -> SegmentSummary {
  let m = attrs.nums.length()
  let mbr_min = FixedArray::make(m, 0)
  let mbr_max = FixedArray::make(m, 0)
  for i = 0; i < m; i = i + 1 {
    mbr_min[i] = attrs.nums[i]
    mbr_max[i] = attrs.nums[i]
  }
  let labels = LabelBitmap::singleton(attrs.label, num_labels, min_label)
  let per_label_ids : Array[Int32] = []
  let per_label_min : Array[FixedArray[Int32]] = []
  let per_label_max : Array[FixedArray[Int32]] = []
  if track_per_label && m > 0 {
    per_label_ids.push(attrs.label)
    per_label_min.push(mbr_min.copy())
    per_label_max.push(mbr_max.copy())
  }
  { mbr_min, mbr_max, labels, per_label_ids, per_label_min, per_label_max, }
}

///|
pub fn SegmentSummary::merge(
  a : SegmentSummary,
  b : SegmentSummary,
  track_per_label : Bool,
) -> SegmentSummary {
  let m = a.mbr_min.length()
  if m != b.mbr_min.length() {
    abort("SegmentSummary::merge: numeric attribute arity mismatch")
  }
  let mbr_min = FixedArray::make(m, 0)
  let mbr_max = FixedArray::make(m, 0)
  for i = 0; i < m; i = i + 1 {
    mbr_min[i] = if a.mbr_min[i] < b.mbr_min[i] {
      a.mbr_min[i]
    } else {
      b.mbr_min[i]
    }
    mbr_max[i] = if a.mbr_max[i] > b.mbr_max[i] {
      a.mbr_max[i]
    } else {
      b.mbr_max[i]
    }
  }
  let labels = LabelBitmap::union(a.labels, b.labels)
  let per_label_ids : Array[Int32] = []
  let per_label_min : Array[FixedArray[Int32]] = []
  let per_label_max : Array[FixedArray[Int32]] = []
  // Only preserve per-label MBRs when BOTH children are tracked, so the partition stays complete.
  if track_per_label &&
    m > 0 &&
    !a.per_label_ids.is_empty() &&
    !b.per_label_ids.is_empty() {
    let mut ia = 0
    let mut ib = 0
    let na = a.per_label_ids.length()
    let nb = b.per_label_ids.length()
    while ia < na && ib < nb {
      let la = a.per_label_ids[ia]
      let lb = b.per_label_ids[ib]
      if la == lb {
        let mn = FixedArray::make(m, 0)
        let mx = FixedArray::make(m, 0)
        for d = 0; d < m; d = d + 1 {
          mn[d] = if a.per_label_min[ia][d] < b.per_label_min[ib][d] {
            a.per_label_min[ia][d]
          } else {
            b.per_label_min[ib][d]
          }
          mx[d] = if a.per_label_max[ia][d] > b.per_label_max[ib][d] {
            a.per_label_max[ia][d]
          } else {
            b.per_label_max[ib][d]
          }
        }
        per_label_ids.push(la)
        per_label_min.push(mn)
        per_label_max.push(mx)
        ia = ia + 1
        ib = ib + 1
      } else if la < lb {
        per_label_ids.push(la)
        per_label_min.push(a.per_label_min[ia].copy())
        per_label_max.push(a.per_label_max[ia].copy())
        ia = ia + 1
      } else {
        per_label_ids.push(lb)
        per_label_min.push(b.per_label_min[ib].copy())
        per_label_max.push(b.per_label_max[ib].copy())
        ib = ib + 1
      }
    }
    while ia < na {
      per_label_ids.push(a.per_label_ids[ia])
      per_label_min.push(a.per_label_min[ia].copy())
      per_label_max.push(a.per_label_max[ia].copy())
      ia = ia + 1
    }
    while ib < nb {
      per_label_ids.push(b.per_label_ids[ib])
      per_label_min.push(b.per_label_min[ib].copy())
      per_label_max.push(b.per_label_max[ib].copy())
      ib = ib + 1
    }
  }
  { mbr_min, mbr_max, labels, per_label_ids, per_label_min, per_label_max, }
}

///|
fn eval_interval_cmp(lo : Int32, hi : Int32, op : CmpOp, val : Int32) -> Tri {
  match op {
    Eq =>
      if lo == val && hi == val {
        True
      } else if val < lo || val > hi {
        False
      } else {
        Unknown
      }
    Ne =>
      if val < lo || val > hi {
        True
      } else if lo == val && hi == val {
        False
      } else {
        Unknown
      }
    Lt => if hi < val { True } else if lo >= val { False } else { Unknown }
    Le => if hi <= val { True } else if lo > val { False } else { Unknown }
    Gt => if lo > val { True } else if hi <= val { False } else { Unknown }
    Ge => if lo >= val { True } else if hi < val { False } else { Unknown }
  }
}

///|
fn eval_cross_interval(
  l1 : Int32,
  u1 : Int32,
  op : CmpOp,
  l2 : Int32,
  u2 : Int32,
) -> Tri {
  match op {
    Eq =>
      if l1 == u1 && l2 == u2 && l1 == l2 {
        True
      } else if u1 < l2 || u2 < l1 {
        False
      } else {
        Unknown
      }
    Ne =>
      if u1 < l2 || u2 < l1 {
        True
      } else if l1 == u1 && l2 == u2 && l1 == l2 {
        False
      } else {
        Unknown
      }
    Lt => if u1 < l2 { True } else if l1 >= u2 { False } else { Unknown }
    Le => if u1 <= l2 { True } else if l1 > u2 { False } else { Unknown }
    Gt => if l1 > u2 { True } else if u1 <= l2 { False } else { Unknown }
    Ge => if l1 >= u2 { True } else if u1 < l2 { False } else { Unknown }
  }
}

///|
/// Evaluates `pred` against numeric bounds and either an exact `single_label` (zero allocation
/// for per-label MBRs) or a segment `LabelBitmap`.
fn eval_with_bounds(
  mbr_min : FixedArray[Int32],
  mbr_max : FixedArray[Int32],
  labels : LabelBitmap,
  single_label : Int32?,
  pred : Predicate,
) -> Tri {
  match pred {
    AlwaysTrue => True
    AlwaysFalse => False
    NumCmp(col, op, val) =>
      if col >= 0 && col < mbr_min.length() {
        eval_interval_cmp(mbr_min[col], mbr_max[col], op, val)
      } else {
        False
      }
    NumRange(col, lo, hi) =>
      if col >= 0 && col < mbr_min.length() {
        if lo > hi {
          return False
        }
        let smin = mbr_min[col]
        let smax = mbr_max[col]
        if smax < lo || smin > hi {
          False
        } else if smin >= lo && smax <= hi {
          True
        } else {
          Unknown
        }
      } else {
        False
      }
    CrossCmp(c1, op, c2) =>
      if c1 >= 0 && c1 < mbr_min.length() && c2 >= 0 && c2 < mbr_min.length() {
        eval_cross_interval(
          mbr_min[c1],
          mbr_max[c1],
          op,
          mbr_min[c2],
          mbr_max[c2],
        )
      } else {
        False
      }
    LabelEq(lbl) =>
      match single_label {
        Some(sl) => if sl == lbl { True } else { False }
        None =>
          if !labels.enabled {
            Unknown
          } else if !labels.contains(lbl) {
            False
          } else if labels.is_only(lbl) {
            True
          } else {
            Unknown
          }
      }
    LabelIn(allowed) => {
      if allowed.is_empty() {
        return False
      }
      match single_label {
        Some(sl) => {
          for l in allowed {
            if l == sl {
              return True
            }
          }
          False
        }
        None => {
          if !labels.enabled {
            return Unknown
          }
          let nwords = labels.words.length()
          let allow_words = FixedArray::make(nwords, 0UL)
          for l in allowed {
            let idx64 = l.to_int64() - labels.min_label.to_int64()
            if idx64 >= 0L && idx64 < labels.num_labels.to_int64() {
              let idx = idx64.to_int()
              allow_words[idx / 64] = allow_words[idx / 64] |
                (1UL << (idx % 64))
            }
          }
          let mut any_overlap = false
          let mut all_contained = true
          for i = 0; i < nwords; i = i + 1 {
            let sw = labels.words[i]
            if (sw & allow_words[i]) != 0UL {
              any_overlap = true
            }
            if (sw & allow_words[i].lnot()) != 0UL {
              all_contained = false
            }
          }
          if !any_overlap {
            False
          } else if all_contained {
            True
          } else {
            Unknown
          }
        }
      }
    }
    And(a, b) =>
      eval_with_bounds(mbr_min, mbr_max, labels, single_label, a).and_(
        eval_with_bounds(mbr_min, mbr_max, labels, single_label, b),
      )
    Or(a, b) =>
      eval_with_bounds(mbr_min, mbr_max, labels, single_label, a).or_(
        eval_with_bounds(mbr_min, mbr_max, labels, single_label, b),
      )
    Not(a) => eval_with_bounds(mbr_min, mbr_max, labels, single_label, a).not_()
  }
}

///|
/// Conservative summary evaluation Eval(S, φ). Uses tighter per-label MBRs when present.
pub fn SegmentSummary::eval(self : SegmentSummary, pred : Predicate) -> Tri {
  let n_pl = self.per_label_ids.length()
  if n_pl == 0 {
    return eval_with_bounds(self.mbr_min, self.mbr_max, self.labels, None, pred)
  }
  // Across disjoint label groups in S:
  // S is False iff all groups are False; S is True iff all groups are True; else Unknown.
  let mut all_true = true
  let mut all_false = true
  for i = 0; i < n_pl; i = i + 1 {
    let res = eval_with_bounds(
      self.per_label_min[i],
      self.per_label_max[i],
      self.labels,
      Some(self.per_label_ids[i]),
      pred,
    )
    match res {
      True => all_false = false
      False => all_true = false
      Unknown => {
        all_true = false
        all_false = false
      }
    }
    if !all_true && !all_false {
      return Unknown
    }
  }
  if all_false {
    False
  } else if all_true {
    True
  } else {
    Unknown
  }
}

///|
/// Equation (2): Reject(S) iff Eval(S, φ) == False.
pub fn SegmentSummary::reject(self : SegmentSummary, pred : Predicate) -> Bool {
  self.eval(pred) == False
}
