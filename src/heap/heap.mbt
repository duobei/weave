///|
#derive(Eq, Debug)
pub(all) struct Neighbor {
  id : Int32
  dist : Float
}

///|
pub struct MinHeap {
  items : Array[Neighbor]
}

///|
pub fn MinHeap::new() -> MinHeap {
  { items: [], }
}

///|
pub fn MinHeap::clear(self : MinHeap) -> Unit {
  self.items.clear()
}

///|
pub fn MinHeap::is_empty(self : MinHeap) -> Bool {
  self.items.is_empty()
}

///|
pub fn MinHeap::len(self : MinHeap) -> Int32 {
  self.items.length()
}

///|
pub fn MinHeap::push(self : MinHeap, item : Neighbor) -> Unit {
  self.items.push(item)
  let mut i = self.items.length() - 1
  while i > 0 {
    let p = (i - 1) / 2
    if self.items[i].dist < self.items[p].dist {
      let tmp = self.items[i]
      self.items[i] = self.items[p]
      self.items[p] = tmp
      i = p
    } else {
      break
    }
  }
}

///|
pub fn MinHeap::pop(self : MinHeap) -> Neighbor? {
  let n = self.items.length()
  if n == 0 {
    return None
  }
  let top = self.items[0]
  let last = self.items.pop().unwrap()
  if n > 1 {
    self.items[0] = last
    let len = n - 1
    let mut i = 0
    while true {
      let l = 2 * i + 1
      let r = l + 1
      let mut best = i
      if l < len && self.items[l].dist < self.items[best].dist {
        best = l
      }
      if r < len && self.items[r].dist < self.items[best].dist {
        best = r
      }
      if best == i {
        break
      }
      let tmp = self.items[i]
      self.items[i] = self.items[best]
      self.items[best] = tmp
      i = best
    }
  }
  Some(top)
}

///|
pub struct MaxHeap {
  items : Array[Neighbor]
}

///|
pub fn MaxHeap::new() -> MaxHeap {
  { items: [], }
}

///|
pub fn MaxHeap::clear(self : MaxHeap) -> Unit {
  self.items.clear()
}

///|
pub fn MaxHeap::len(self : MaxHeap) -> Int32 {
  self.items.length()
}

///|
pub fn MaxHeap::peek(self : MaxHeap) -> Neighbor? {
  if self.items.is_empty() {
    None
  } else {
    Some(self.items[0])
  }
}

///|
pub fn MaxHeap::push(self : MaxHeap, item : Neighbor) -> Unit {
  self.items.push(item)
  let mut i = self.items.length() - 1
  while i > 0 {
    let p = (i - 1) / 2
    if self.items[i].dist > self.items[p].dist {
      let tmp = self.items[i]
      self.items[i] = self.items[p]
      self.items[p] = tmp
      i = p
    } else {
      break
    }
  }
}

///|
pub fn MaxHeap::pop(self : MaxHeap) -> Neighbor? {
  let n = self.items.length()
  if n == 0 {
    return None
  }
  let top = self.items[0]
  let last = self.items.pop().unwrap()
  if n > 1 {
    self.items[0] = last
    let len = n - 1
    let mut i = 0
    while true {
      let l = 2 * i + 1
      let r = l + 1
      let mut best = i
      if l < len && self.items[l].dist > self.items[best].dist {
        best = l
      }
      if r < len && self.items[r].dist > self.items[best].dist {
        best = r
      }
      if best == i {
        break
      }
      let tmp = self.items[i]
      self.items[i] = self.items[best]
      self.items[best] = tmp
      i = best
    }
  }
  Some(top)
}

///|
/// Bounded Top-K result accumulator backed by a MaxHeap so worst-distance pruning is O(1).
pub struct TopK {
  capacity : Int32
  heap : MaxHeap
}

///|
pub fn TopK::new(capacity : Int32) -> TopK {
  { capacity, heap: MaxHeap::new(), }
}

///|
pub fn TopK::len(self : TopK) -> Int32 {
  self.heap.len()
}

///|
pub fn TopK::is_full(self : TopK) -> Bool {
  self.heap.len() >= self.capacity
}

///|
pub fn TopK::worst_dist(self : TopK) -> Float {
  match self.heap.peek() {
    Some(n) => n.dist
    None => (3.4028235e38 : Float)
  }
}

///|
pub fn TopK::try_push(self : TopK, id : Int32, dist : Float) -> Bool {
  if self.capacity <= 0 {
    return false
  }
  if self.heap.len() < self.capacity {
    self.heap.push({ id, dist, })
    true
  } else if dist < self.worst_dist() {
    let _ = self.heap.pop()
    self.heap.push({ id, dist, })
    true
  } else {
    false
  }
}

///|
/// Drain into ascending-distance order (tie-broken by id for deterministic results).
pub fn TopK::into_sorted(self : TopK) -> Array[Neighbor] {
  let out = self.heap.items.copy()
  out.sort_by(fn(a, b) {
    if a.dist < b.dist {
      -1
    } else if a.dist > b.dist {
      1
    } else {
      a.id.compare(b.id)
    }
  })
  out
}
