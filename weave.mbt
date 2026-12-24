///|
/// Root facade for `duobei/weave` (iPreGraph composable hybrid vector search).
pub using @dist {type Metric}

///|
pub using @heap {type Neighbor}

///|
pub using @pred {type Attrs, type CmpOp, type Predicate, type Tri}

///|
pub using @order {type OrderMode, type PosRange}

///|
pub using @index {type BuildConfig, type SearchScratch, type WeaveIndex}

///|
pub using @search {type SearchConfig, type SearchMode, type SearchResult}

///|
pub fn build(
  dim : Int32,
  vectors : Array[Array[Float]],
  attrs : Array[Attrs],
  config~ : BuildConfig = BuildConfig::default(),
) -> WeaveIndex {
  WeaveIndex::build(dim, vectors, attrs, config~)
}

///|
pub fn new_scratch(idx : WeaveIndex) -> SearchScratch {
  SearchScratch::new(idx)
}

///|
pub fn search(
  idx : WeaveIndex,
  scratch : SearchScratch,
  query : Array[Float],
  predicate : Predicate,
  k : Int32,
  config~ : SearchConfig = SearchConfig::default(),
) -> SearchResult {
  @search.search(idx, scratch, query, predicate, k, config~)
}

///|
pub fn exact_search(
  idx : WeaveIndex,
  query : Array[Float],
  predicate : Predicate,
  k : Int32,
) -> Array[Neighbor] {
  @search.exact_filtered_search(idx, query, predicate, k)
}

///|
pub fn merge_ranges(ranges : Array[PosRange], rho : Double) -> Array[PosRange] {
  @order.merge_ranges(ranges, rho)
}

///|
pub fn morton_cover(
  idx : WeaveIndex,
  box_min : Array[Int32],
  box_max : Array[Int32],
  tau : UInt64,
) -> Array[PosRange] {
  @order.morton_conservative_cover(
    idx.zkeys_sorted,
    idx.zspec,
    idx.order_mode,
    box_min,
    box_max,
    tau,
  )
}
