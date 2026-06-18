# test_suite.nim
# Correctness Verification & Performance Benchmarking
# Tests: Data integrity, concurrent operations, throughput
# Compile: nim c -d:release --threads:on --mm:arc test_suite.nim

import helpers
import std/[os, threadpool, monotimes, times, strutils, atomics]

# ============================================================================
# TEST UTILITIES
# ============================================================================

proc spawnCreateItem*(data: string) =
  ## Wrapper for threadpool spawn compatibility
  discard createItem(data)

proc formatMetric*(value: float, unit: string): string =
  ## Format performance metrics with proper units
  return formatFloat(value, ffDecimal, 2) & " " & unit

# ============================================================================
# CORRECTNESS TESTS
# ============================================================================

proc testDataIntegrity*() =
  ## Verify that written data is read back correctly
  ## Tests: Basic CRUD cycle consistency
  echo "[TEST] Data Integrity..."
  
  initStore()
  
  let testData = "IntegrityCheck_" & $42
  let recordId = createItem(testData)
  doAssert recordId >= 0, "Record creation failed"
  
  let readData = readItem(recordId)
  doAssert readData == testData, "Data mismatch: expected " & testData & ", got " & readData
  
  echo "[PASS] Data integrity verified"

proc testConcurrentCreates*() =
  ## Verify concurrent creates don't corrupt state
  ## Tests: Multiple threads creating records simultaneously
  echo "[TEST] Concurrent Creates..."
  
  initStore()
  
  let concurrency = 100
  let opsPerThread = 100
  
  for i in 0 ..< opsPerThread:
    for j in 0 ..< concurrency:
      spawn spawnCreateItem("ConcurrentTest_" & $i & "_" & $j)
  
  sync()
  
  # Using the exported getter function to avoid visibility errors
  let finalCount = getCount()
  doAssert finalCount == (concurrency * opsPerThread), 
    "Expected " & $(concurrency * opsPerThread) & " records, got " & $finalCount
  
  echo "[PASS] Concurrent creates verified (", finalCount, " records)"

proc testUpdateDelete*() =
  ## Verify update and delete operations
  ## Tests: State transitions and record visibility
  echo "[TEST] Update & Delete..."
  
  initStore()
  
  let id = createItem("Original")
  doAssert readItem(id) == "Original", "Initial read failed"
  
  let updateSuccess = updateItem(id, "Updated")
  doAssert updateSuccess, "Update operation failed"
  doAssert readItem(id) == "Updated", "Update verification failed"
  
  let deleteSuccess = deleteItem(id)
  doAssert deleteSuccess, "Delete operation failed"
  doAssert readItem(id) == "", "Deleted record still readable"
  
  echo "[PASS] Update & Delete verified"

# ============================================================================
# PERFORMANCE BENCHMARKS
# ============================================================================

proc benchmarkThroughput*(operationCount: int) =
  ## Measure operations per second
  ## Metric: Throughput (ops/sec)
  echo "[BENCH] Throughput (", operationCount, " ops)..."
  
  initStore()
  
  let startTime = getMonoTime()
  
  for i in 0 ..< operationCount:
    spawn spawnCreateItem("BenchData_" & $i)
  
  sync()
  
  let endTime = getMonoTime()
  let elapsedNs = (endTime - startTime).inNanoseconds
  let elapsedSec = elapsedNs.float / 1_000_000_000.0
  let throughputOpsPerSec = operationCount.float / elapsedSec
  
  echo "  Total Time:    ", formatMetric(elapsedSec, "seconds")
  echo "  Throughput:    ", formatMetric(throughputOpsPerSec, "ops/sec")
  echo "  Latency:       ", formatMetric((elapsedSec / operationCount.float) * 1_000_000, "µs/op")

proc benchmarkLatency*(operationCount: int) =
  ## Measure latency per operation
  ## Metric: Average time per operation (microseconds)
  echo "[BENCH] Latency (", operationCount, " ops)..."
  
  initStore()
  
  let startTime = getMonoTime()
  
  for i in 0 ..< operationCount:
    discard createItem("LatencyTest_" & $i)
  
  let endTime = getMonoTime()
  let elapsedNs = (endTime - startTime).inNanoseconds
  let latencyUs = elapsedNs.float / operationCount.float / 1_000.0
  
  echo "  Average Latency: ", formatMetric(latencyUs, "µs")

proc benchmarkMemoryUsage*() =
  ## Measure memory footprint of lock-free store
  ## Metric: Bytes per record
  echo "[BENCH] Memory Usage..."
  
  let recordSize = sizeof(Record)
  let lockSize = sizeof(Atomic[int])
  let bytesPerRecord = recordSize + lockSize
  
  # Qualify with 'helpers.' to resolve ambiguity with atomics.store
  let totalMemoryKb = sizeof(helpers.store) div 1024
  
  echo "  Record Size:     ", bytesPerRecord, " bytes"
  echo "  Total Capacity:  ", totalMemoryKb, " KB"

  
# ============================================================================
# TEST SUITE EXECUTION
# ============================================================================

when isMainModule:
  echo "╔════════════════════════════════════════╗"
  echo "║    HTTP Nova - Test Suite & Benchmarks  ║"
  echo "╚════════════════════════════════════════╝"
  echo ""
  
  # Correctness verification
  echo "[SECTION] Correctness Tests"
  testDataIntegrity()
  testConcurrentCreates()
  testUpdateDelete()
  echo ""
  
  # Performance profiling
  echo "[SECTION] Performance Benchmarks"
  benchmarkMemoryUsage()
  echo ""
  benchmarkThroughput(10_000)
  echo ""
  benchmarkLatency(10_000)
  echo ""
  
  echo "╔════════════════════════════════════════╗"
  echo "║    ✓ All Tests & Benchmarks Complete    ║"
  echo "╚════════════════════════════════════════╝"