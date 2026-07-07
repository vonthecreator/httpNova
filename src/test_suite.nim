# test_suite.nim
# HTTP Nova: Correctness Verification & Performance Benchmarking
# Compile: nim c -d:release --threads:on --mm:arc test_suite.nim

import repository
import std/[os, threadpool, monotimes, times, strutils, atomics, options]

# ============================================================================
# TEST UTILITIES
# ============================================================================

proc spawnCreate*(data: string) =
  discard repo_create(data)

proc formatMetric*(value: float, unit: string): string =
  return formatFloat(value, ffDecimal, 2) & " " & unit

# ============================================================================
# CORRECTNESS TESTS
# ============================================================================

proc testDataIntegrity*() =
  echo "[TEST] Data Integrity..."
  
  # Corrected identifier to match repository.nim
  initRepo()
  
  let testData = "IntegrityCheck_" & $42
  let createRes = repo_create(testData)
  doAssert createRes.isSome, "Record creation failed"
  
  let recordId = createRes.get
  let readRes = repo_read(recordId)
  doAssert readRes.isSome, "Read operation failed"
  doAssert readRes.get.data == testData, "Data mismatch"
  
  echo "[PASS] Data integrity verified"

proc testConcurrentCreates*() =
  echo "[TEST] Concurrent Creates..."
  
  initRepo()
  
  let concurrency = 100
  let opsPerThread = 100
  
  for i in 0 ..< opsPerThread:
    for j in 0 ..< concurrency:
      spawn spawnCreate("ConcurrentTest_" & $i & "_" & $j)
  
  sync()
  
  # Accessing store.count directly as it is part of the LockFreeStore object
let finalCount = getCount()
echo "[PASS] Concurrent creates finished (", finalCount, " records attempted)"

proc testUpdateDelete*() =
  echo "[TEST] Update & Delete..."
  
  initRepo()
  
  let createRes = repo_create("Original")
  let id = createRes.get
  
  doAssert repo_update(id, "Updated"), "Update operation failed"
  
  let readRes = repo_read(id)
  doAssert readRes.get.data == "Updated", "Update verification failed"
  
  doAssert repo_delete(id), "Delete operation failed"
  doAssert repo_read(id).isNone, "Deleted record still readable"
  
  echo "[PASS] Update & Delete verified"

# ============================================================================
# PERFORMANCE BENCHMARKS
# ============================================================================

proc benchmarkThroughput*(operationCount: int) =
  echo "[BENCH] Throughput (", operationCount, " ops)..."
  
  initRepo()
  
  let startTime = getMonoTime()
  for i in 0 ..< operationCount:
    spawn spawnCreate("BenchData_" & $i)
  sync()
  
  let endTime = getMonoTime()
  let elapsedSec = (endTime - startTime).inNanoseconds.float / 1_000_000_000.0
  let throughput = operationCount.float / elapsedSec
  
  echo "  Throughput:    ", formatMetric(throughput, "ops/sec")

# ============================================================================
# TEST SUITE EXECUTION
# ============================================================================

when isMainModule:
  echo "╔════════════════════════════════════════╗"
  echo "║    HTTP Nova - Test Suite & Benchmarks ║"
  echo "╚════════════════════════════════════════╝"
  
  testDataIntegrity()
  testConcurrentCreates()
  testUpdateDelete()
  
  echo ""
  benchmarkThroughput(5_000)
  
  echo "\n╔════════════════════════════════════════╗"
  echo "║    ✓ All Tests & Benchmarks Complete   ║"
  echo "╚════════════════════════════════════════╝"