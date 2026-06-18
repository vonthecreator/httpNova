# test_suite.nim
import helpers, std/[os, threadpool, monotimes, times, strutils]

# Wrapper for spawn
proc spawnCreateItem(data: string) =
  discard createItem(data)

proc runBenchmark(count: int) =
  echo ">>> Initiating throughput benchmark: ", count, " operations..."
  
  # Reset store for clean benchmark
  initStore()
  
  let start = getMonoTime()
  
  for i in 0 ..< count:
    spawn spawnCreateItem("BenchData_" & $i)
  
  sync() # Wait for all threads to complete
  
  let finish = getMonoTime()
  let diff = finish - start
  
  # Convert nanoseconds to seconds for RPS calculation
  let seconds = diff.inNanoseconds.float / 1_000_000_000.0
  let rps = count.float / seconds
  
  echo "--------------------------------------------------------"
  echo "Benchmark Results:"
  echo "Total Time: ", seconds, " seconds"
  echo "Throughput: ", rps.formatFloat(ffDecimal, 0), " Ops/Sec"
  echo "Latency:    ", (seconds / count.float) * 1_000_000, " \u00b5s per Op"
  echo "--------------------------------------------------------"

when isMainModule:
  # 1. Logic Verification
  initStore()
  let id = createItem("ConsistencyCheck")
  doAssert readItem(id) == "ConsistencyCheck", "Data corruption detected"
  
  # 2. Performance Profiling
  runBenchmark(10_000)
  
  echo ">>> System validation complete. Baseline metrics established."