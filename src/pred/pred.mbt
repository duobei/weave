///|
/// Structured attribute tuple for an indexed object: numeric columns + optional categorical label.
#derive(Eq, Debug)
pub(all) struct Attrs {
  nums : Array[Int32]
  label : Int32
}

///|
pub fn Attrs::numeric(nums : Array[Int32]) -> Attrs {
  { nums, label: 0, }
}

///|
pub fn Attrs::categorical(label : Int32) -> Attrs {
  { nums: [], label, }
}

///|
pub fn Attrs::hybrid(nums : Array[Int32], label : Int32) -> Attrs {
  { nums, label, }
}

///|
#derive(Eq, Debug)
pub(all) enum CmpOp {
  Eq
  Ne
  Lt
  Le
  Gt
  Ge
}

///|
/// General Boolean attribute predicate (Definition 2.1): atomic numeric/label/cross-attribute
/// comparisons combined via And, Or, and Not.
#derive(Eq, Debug)
pub(all) enum Predicate {
  AlwaysTrue
  AlwaysFalse
  NumCmp(Int32, CmpOp, Int32)
  NumRange(Int32, Int32, Int32)
  CrossCmp(Int32, CmpOp, Int32)
  LabelEq(Int32)
  LabelIn(Array[Int32])
  And(Predicate, Predicate)
  Or(Predicate, Predicate)
  Not(Predicate)
}

///|
fn eval_cmp(lhs : Int32, op : CmpOp, rhs : Int32) -> Bool {
  match op {
    Eq => lhs == rhs
    Ne => lhs != rhs
    Lt => lhs < rhs
    Le => lhs <= rhs
    Gt => lhs > rhs
    Ge => lhs >= rhs
  }
}

///|
/// Exact object-level predicate evaluation φ(a_i).
pub fn Predicate::eval(self : Predicate, attrs : Attrs) -> Bool {
  match self {
    AlwaysTrue => true
    AlwaysFalse => false
    NumCmp(col, op, val) =>
      if col >= 0 && col < attrs.nums.length() {
        eval_cmp(attrs.nums[col], op, val)
      } else {
        false
      }
    NumRange(col, lo, hi) =>
      if col >= 0 && col < attrs.nums.length() {
        let v = attrs.nums[col]
        v >= lo && v <= hi
      } else {
        false
      }
    CrossCmp(c1, op, c2) =>
      if c1 >= 0 &&
        c1 < attrs.nums.length() &&
        c2 >= 0 &&
        c2 < attrs.nums.length() {
        eval_cmp(attrs.nums[c1], op, attrs.nums[c2])
      } else {
        false
      }
    LabelEq(lbl) => attrs.label == lbl
    LabelIn(labels) => {
      for l in labels {
        if attrs.label == l {
          return true
        }
      }
      false
    }
    And(a, b) => a.eval(attrs) && b.eval(attrs)
    Or(a, b) => a.eval(attrs) || b.eval(attrs)
    Not(a) => !a.eval(attrs)
  }
}
