# helpers.nim
# Lock-Free In-Memory CRUD Engine with Background CSV Persistence
# Architecture: Atomic compare-exchange operations with row-level spinlocks
# Compile: nim c -d:release --threads:on --mm:arc

import std/[atomics, os, strutils]

# ============================================================================
# CONFIGURATION & CONSTANTS
# ============================================================================

const
  MAX_RECORDS = 10_000
  DATA_SIZE = 64
  PERSIST_INTERVAL_MS = 5_000

# ============================================================================
# RECORD STATE MACHINE
# ============================================================================
# Lock states represent record lifecycle:
# 0 (EMPTY)    → Slot is unused
# 1 (WRITING)  → Initial creation in progress
# 2 (READY)    → Valid record, available for read/update
# 3 (UPDATING) → Update operation in progress
# 4 (DELETED)  → Logically deleted, invisible to reads

const
  STATE_EMPTY = 0
  STATE_WRITING = 1
  STATE_READY = 2
  STATE_UPDATING = 3
  STATE_DELETED = 4

# ============================================================================
# DATA STRUCTURES
# ============================================================================

type
  Record* = object
    id: int
    data: array[DATA_SIZE, char]

  LockFreeStore* = object
    count*: Atomic[int]
    locks: array[MAX_RECORDS, Atomic[int]]
    records: array[MAX_RECORDS, Record]

# ============================================================================
# GLOBAL STATE
# ============================================================================

var
  store*: LockFreeStore
  dirtyFlag*: Atomic[bool]

# ============================================================================
# INITIALIZATION
# ============================================================================

proc initStore*() =
  ## Reset store to clean state
  ## Called once at startup before any CRUD operations
  store.count.store(0, moRelaxed)
  dirtyFlag.store(false, moRelaxed)
  for i in 0 ..< MAX_RECORDS:
    store.locks[i].store(STATE_EMPTY, moRelaxed)

# ============================================================================
# CREATE OPERATION - Lock-Free Atomic Write
# ============================================================================

proc createItem*(data: string): int =
  ## Create new record and return its ID
  ## Returns -1 if store is at capacity
  ## Thread-safe: Uses atomic fetch-add to reserve slot
  
  # Atomically reserve next available slot
  let recordId = store.count.fetchAdd(1, moAcquire)
  if recordId >= MAX_RECORDS:
    return -1
  
  # Acquire lock via compare-exchange (spinlock)
  var expected = STATE_EMPTY
  while not store.locks[recordId].compareExchange(expected, STATE_WRITING, moAcquire, moRelaxed):
    expected = STATE_EMPTY
  
  # Write record (safe now that we hold the lock)
  store.records[recordId].id = recordId
  let dataLen = min(data.len, DATA_SIZE - 1)
  for i in 0 ..< dataLen:
    store.records[recordId].data[i] = data[i]
  store.records[recordId].data[dataLen] = '\0'
  
  # Mark ready and signal dirty flag
  store.locks[recordId].store(STATE_READY, moRelease)
  dirtyFlag.store(true, moRelease)
  
  return recordId

# ============================================================================
# READ OPERATION - Wait-Free Atomic Read
# ============================================================================

proc readItem*(id: int): string =
  ## Read record by ID
  ## Returns empty string if not found, locked, or deleted
  ## Thread-safe: Never blocks writers (wait-free property)
  
  if id < 0 or id >= store.count.load(moAcquire):
    return ""
  
  if store.locks[id].load(moAcquire) != STATE_READY:
    return ""
  
  var result = ""
  for i in 0 ..< DATA_SIZE:
    if store.records[id].data[i] == '\0':
      break
    result.add(store.records[id].data[i])
  
  return result

# ============================================================================
# UPDATE OPERATION - Lock-Free Atomic Write
# ============================================================================

proc updateItem*(id: int, data: string): bool =
  ## Update existing record
  ## Returns false if record locked, deleted, or doesn't exist
  ## Thread-safe: Atomic state transition READY → UPDATING → READY
  
  if id < 0 or id >= store.count.load(moAcquire):
    return false
  
  # Acquire lock: transition READY → UPDATING
  var expected = STATE_READY
  if not store.locks[id].compareExchange(expected, STATE_UPDATING, moAcquire, moRelaxed):
    return false
  
  # Write new data
  let dataLen = min(data.len, DATA_SIZE - 1)
  for i in 0 ..< dataLen:
    store.records[id].data[i] = data[i]
  store.records[id].data[dataLen] = '\0'
  
  # Release lock and restore READY state
  store.locks[id].store(STATE_READY, moRelease)
  dirtyFlag.store(true, moRelease)
  
  return true

# ============================================================================
# DELETE OPERATION - Lock-Free Atomic Write
# ============================================================================

proc deleteItem*(id: int): bool =
  ## Logically delete record
  ## Returns false if not found or already deleted
  ## Thread-safe: Atomic state transition READY → DELETED
  
  if id < 0 or id >= store.count.load(moAcquire):
    return false
  
  # Acquire lock: transition READY → DELETED
  var expected = STATE_READY
  if not store.locks[id].compareExchange(expected, STATE_DELETED, moAcquire, moRelaxed):
    return false
  
  dirtyFlag.store(true, moRelease)
  return true

# ============================================================================
# BACKGROUND DISK PERSISTENCE
# ============================================================================

proc diskFlusherTask*() {.thread.} =
  ## Background thread that periodically flushes dirty records to disk
  ## Runs every PERSIST_INTERVAL_MS milliseconds
  ## Uses temporary file pattern for crash-safe writes
  
  echo "[Disk] Storage daemon initialized"
  
  while true:
    sleep(PERSIST_INTERVAL_MS)
    
    # Atomically check and reset dirty flag
    var expected = true
    if not dirtyFlag.compareExchange(expected, false, moAcquire, moRelaxed):
      continue
    
    try:
      # Write to temp file first (prevents corruption on crash)
      let tempFile = open("storage_temp.csv", fmWrite)
      tempFile.writeLine("id,data,state")
      
      let recordCount = store.count.load(moAcquire)
      for i in 0 ..< recordCount:
        let state = store.locks[i].load(moAcquire)
        if state == STATE_READY:
          let data = readItem(i)
          tempFile.writeLine($i & "," & data & ",active")
      
      tempFile.close()
      
      # Atomic OS-level file replacement
      moveFile("storage_temp.csv", "storage.csv")
      echo "[Disk] Persisted ", recordCount, " records"
      
    except IOError as e:
      echo "[Disk] ERROR - I/O failure: ", e.msg




proc getCount*(): int =
  ## Atomically retrieves the current record count from the store
  return store.count.load(moAcquire)
