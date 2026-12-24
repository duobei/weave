///|
#derive(Eq, Debug)
pub(all) enum Metric {
  L2Sq
  Cosine
  NegDot
}

///|
/// Contiguous row-major float32 vector store to keep cache locality tight during graph traversal.
pub struct VectorStore {
  dim : Int32
  count : Int32
  data : FixedArray[Float]
  metric : Metric
}

///|

///|
fn is_finite_float(x : Float) -> Bool {
  x == x && x - x == (0.0 : Float)
}

///|
pub fn VectorStore::new(
  dim : Int32,
  vectors : Array[Array[Float]],
  metric~ : Metric = L2Sq,
) -> VectorStore {
  if dim <= 0 {
    abort("VectorStore::new: dim must be > 0")
  }
  let count = vectors.length()
  let data = FixedArray::make(count * dim, (0.0 : Float))
  for i = 0; i < count; i = i + 1 {
    let v = vectors[i]
    if v.length() != dim {
      abort("VectorStore::new: vector length mismatch")
    }
    let base = i * dim
    for d = 0; d < dim; d = d + 1 {
      let x = v[d]
      if !is_finite_float(x) {
        abort("VectorStore::new: non-finite float value")
      }
      data[base + d] = x
    }
  }
  { dim, count, data, metric, }
}

///|
pub fn VectorStore::from_flat(
  dim : Int32,
  data : FixedArray[Float],
  metric~ : Metric = L2Sq,
) -> VectorStore {
  if dim <= 0 || data.length() % dim != 0 {
    abort("VectorStore::from_flat: invalid dim or flat buffer length")
  }
  for i = 0; i < data.length(); i = i + 1 {
    if !is_finite_float(data[i]) {
      abort("VectorStore::from_flat: non-finite float value")
    }
  }
  { dim, count: data.length() / dim, data, metric, }
}

///|
pub fn VectorStore::l2_sq_id(self : VectorStore, a : Int32, b : Int32) -> Float {
  let dim = self.dim
  let ba = a * dim
  let bb = b * dim
  let mut acc : Float = 0.0
  let mut d = 0
  let limit = dim - 3
  while d < limit {
    let d0 = self.data[ba + d] - self.data[bb + d]
    let d1 = self.data[ba + d + 1] - self.data[bb + d + 1]
    let d2 = self.data[ba + d + 2] - self.data[bb + d + 2]
    let d3 = self.data[ba + d + 3] - self.data[bb + d + 3]
    acc = acc + d0 * d0 + d1 * d1 + d2 * d2 + d3 * d3
    d = d + 4
  }
  while d < dim {
    let diff = self.data[ba + d] - self.data[bb + d]
    acc = acc + diff * diff
    d = d + 1
  }
  acc
}

///|
pub fn VectorStore::l2_sq_query(
  self : VectorStore,
  query : Array[Float],
  id : Int32,
) -> Float {
  let dim = self.dim
  let base = id * dim
  let mut acc : Float = 0.0
  let mut d = 0
  let limit = dim - 3
  while d < limit {
    let d0 = query[d] - self.data[base + d]
    let d1 = query[d + 1] - self.data[base + d + 1]
    let d2 = query[d + 2] - self.data[base + d + 2]
    let d3 = query[d + 3] - self.data[base + d + 3]
    acc = acc + d0 * d0 + d1 * d1 + d2 * d2 + d3 * d3
    d = d + 4
  }
  while d < dim {
    let diff = query[d] - self.data[base + d]
    acc = acc + diff * diff
    d = d + 1
  }
  acc
}

///|
pub fn VectorStore::distance_id(
  self : VectorStore,
  a : Int32,
  b : Int32,
) -> Float {
  match self.metric {
    L2Sq => self.l2_sq_id(a, b)
    NegDot => {
      let dim = self.dim
      let ba = a * dim
      let bb = b * dim
      let mut dot : Float = 0.0
      for d = 0; d < dim; d = d + 1 {
        dot = dot + self.data[ba + d] * self.data[bb + d]
      }
      -dot
    }
    Cosine => {
      let dim = self.dim
      let ba = a * dim
      let bb = b * dim
      let mut dot : Float = 0.0
      let mut na : Float = 0.0
      let mut nb : Float = 0.0
      for d = 0; d < dim; d = d + 1 {
        let va = self.data[ba + d]
        let vb = self.data[bb + d]
        dot = dot + va * vb
        na = na + va * va
        nb = nb + vb * vb
      }
      let denom = Float::from_double(
        na.to_double().sqrt() * nb.to_double().sqrt(),
      )
      if denom == (0.0 : Float) {
        (1.0 : Float)
      } else {
        (1.0 : Float) - dot / denom
      }
    }
  }
}

///|
pub fn VectorStore::distance_query(
  self : VectorStore,
  query : Array[Float],
  id : Int32,
) -> Float {
  if query.length() != self.dim {
    abort("VectorStore::distance_query: query length mismatch")
  }
  match self.metric {
    L2Sq => self.l2_sq_query(query, id)
    NegDot => {
      let dim = self.dim
      let base = id * dim
      let mut dot : Float = 0.0
      for d = 0; d < dim; d = d + 1 {
        dot = dot + query[d] * self.data[base + d]
      }
      -dot
    }
    Cosine => {
      let dim = self.dim
      let base = id * dim
      let mut dot : Float = 0.0
      let mut na : Float = 0.0
      let mut nb : Float = 0.0
      for d = 0; d < dim; d = d + 1 {
        let va = query[d]
        let vb = self.data[base + d]
        dot = dot + va * vb
        na = na + va * va
        nb = nb + vb * vb
      }
      let denom = Float::from_double(
        na.to_double().sqrt() * nb.to_double().sqrt(),
      )
      if denom == (0.0 : Float) {
        (1.0 : Float)
      } else {
        (1.0 : Float) - dot / denom
      }
    }
  }
}
