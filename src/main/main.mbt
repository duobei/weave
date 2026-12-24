///|
fn main {
  println("=== Weave (iPreGraph) Hybrid Vector Search Benchmark ===")
  println(
    "Dataset: N=2000, dim=32, 2 numeric + 10 labels (~5% selectivity), k=10, ef=48",
  )
  let stats = @bench.run_hybrid_benchmark(2000, 32, 40, 10, 48, LabelFirst)
  for s in stats {
    println(
      "  \{s.name}: Recall@10=\{s.recall_at_k}, AvgDistComps=\{s.avg_dist_comps}",
    )
  }
}
