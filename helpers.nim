# helpers.nim
# Lock-free in-memory CRUD engine with background CSV persistence
import std/[atomics, os, strutils]

# ============================================================================
# CONSTANTS & CONFIGURATION
# ============================================================================

const
  MAX_RECORDS = 10_000
  DATA_SIZE = 64  # Max bytes per record

# ============================================================================
# RECORD STATE MACHINE
# ============================================================================
# State values for the locks array:
const
  STATE_EMPTY = 0      # Slot is unused
  STATE_WRITING = 1    # Thread is currently writing this record
  STATE_READY = 2      # Record is valid and can be read/updated
  STATE_UPDATING = 3   # Thread is currently updating this record
  STATE_DELETED = 4    # Record is logically deleted (invisible to reads)

# ============================================================================
# DATA STRUCTURES
# ============================================================================

type
  Record = object
    id: int                      # Unique identifier
    data: array[DATA_SIZE, char] # 64-byte data storage (includes null terminator)

  LockFreeStore = object
    count: Atomic[int]                        # How many records have been created
    locks: array[MAX_RECORDS, Atomic[int]]    # State flags: one per record
    records: array[MAX_RECORDS, Record]       # Actual data: one per record

# ============================================================================
# GLOBAL STATE
# ============================================================================

var
  store*: LockFreeStore           # The in-memory database
  dirtyFlag*: Atomic[bool]        # Signals that data has changed and needs disk flush

# ============================================================================
# INITIALIZATION
# ============================================================================

proc initStore*() =
  ## Initialize the lock-free store to a clean state
  store.count.store(0, moRelaxed)
  dirtyFlag.store(false, moRelaxed)
  
  # Reset all locks to STATE_EMPTY
  for i in 0 ..< MAX_RECORDS:
    store.locks[i].store(STATE_EMPTY, moRelaxed)

# ============================================================================
# CREATE OPERATION
# ============================================================================

proc createItem*(newData: string): int =
  ## Create a new record and return its ID
  ## Returns -1 if the store is full
  
  # Step 1: Atomically reserve the next slot
  let recordId = store.count.fetchAdd(1, moAcquire)
  if recordId >= MAX_RECORDS:
    return -1  # Store is full
  
  # Step 2: Acquire the lock for this slot (spinlock with atomic compare-exchange)
  var expected = STATE_EMPTY
  while not store.locks[recordId].compareExchange(expected, STATE_WRITING, moAcquire, moRelaxed):
    expected = STATE_EMPTY  # Reset and retry
  
  # Step 3: Write the data (safe now that we have the lock)
  store.records[recordId].id = recordId
  let dataLen = min(newData.len, DATA_SIZE - 1)  # Leave room for null terminator
  for i in 0 ..< dataLen:
    store.records[recordId].data[i] = newData[i]
  store.records[recordId].data[dataLen] = '\0'  # Null-terminate the string
  
  # Step 4: Mark as ready and signal dirty flag
  store.locks[recordId].store(STATE_READY, moRelease)
  dirtyFlag.store(true, moRelease)
  
  return recordId

# ============================================================================
# READ OPERATION
# ============================================================================

proc readItem*(id: int): string =
  ## Read a record by ID
  ## Returns empty string if record doesn't exist, is being modified, or is deleted
  
  # Check bounds and count
  if id < 0 or id >= store.count.load(moAcquire):
    return ""
  
  # Only read if record is in READY state
  if store.locks[id].load(moAcquire) != STATE_READY:
    return ""
  
  # Copy data until null terminator
  var result = ""
  for i in 0 ..< DATA_SIZE:
    if store.records[id].data[i] == '\0':
      break
    result.add(store.records[id].data[i])
  
  return result

# ============================================================================
# UPDATE OPERATION
# ============================================================================

proc updateItem*(id: int, newData: string): bool =
  ## Update an existing record
  ## Returns false if record doesn't exist, is deleted, or is being modified
  
  # Check bounds and count
  if id < 0 or id >= store.count.load(moAcquire):
    return false
  
  # Acquire lock: only proceed if record is in READY state
  # Atomically transition from READY → UPDATING
  var expected = STATE_READY
  if not store.locks[id].compareExchange(expected, STATE_UPDATING, moAcquire, moRelaxed):
    return false  # Record is deleted, being written, or already being updated
  
  # Now we have exclusive access to this record
  let dataLen = min(newData.len, DATA_SIZE - 1)
  for i in 0 ..< dataLen:
    store.records[id].data[i] = newData[i]
  store.records[id].data[dataLen] = '\0'
  
  # Release lock and restore to READY state
  store.locks[id].store(STATE_READY, moRelease)
  dirtyFlag.store(true, moRelease)
  
  return true

# ============================================================================
# DELETE OPERATION
# ============================================================================

proc deleteItem*(id: int): bool =
  ## Logically delete a record
  ## Returns false if record doesn't exist or is already deleted
  
  # Check bounds and count
  if id < 0 or id >= store.count.load(moAcquire):
    return false
  
  # Acquire lock: only proceed if record is in READY state
  # Atomically transition from READY → DELETED
  var expected = STATE_READY
  if not store.locks[id].compareExchange(expected, STATE_DELETED, moAcquire, moRelaxed):
    return false  # Record is already deleted or being modified
  
  # Memory remains allocated but record is now invisible
  dirtyFlag.store(true, moRelease)
  return true

# ============================================================================
# BACKGROUND DISK FLUSHER
# ============================================================================

proc diskFlusherTask*() {.thread.} =
  ## Background thread that periodically flushes dirty records to disk
  ## Runs continuously and checks for changes every 5 seconds
  
  echo "[Disk Thread] Storage daemon online. Awaiting memory mutations."
  
  while true:
    sleep(5000)  # Check every 5 seconds
    
    # Atomically check if data has changed
    # If dirtyFlag is true, reset it to false and proceed with flush
    var expected = true
    if not dirtyFlag.compareExchange(expected, false, moAcquire, moRelaxed):
      continue  # No changes, check again later
    
    echo "[Disk Thread] Mutation detected. Flushing RAM to persistent CSV..."
    
    try:
      # Write to temporary file first (crash-safe pattern)
      # If server crashes mid-write, we don't corrupt storage.csv
      let tempFile = open("storage_temp.csv", fmWrite)
      tempFile.writeLine("id,data,state")
      
      # Iterate through all created records
      let recordCount = store.count.load(moAcquire)
      for recordId in 0 ..< recordCount:
        let state = store.locks[recordId].load(moAcquire)
        
        # Only persist records that are currently READY (not deleted)
        if state == STATE_READY:
          let data = readItem(recordId)
          tempFile.writeLine($recordId & "," & data & ",active")
      
      tempFile.close()
      
      # Atomically replace old file with new one (OS-level atomic operation)
      moveFile("storage_temp.csv", "storage.csv")
      echo "[Disk Thread] Flush complete. Persistent storage secured."
      
    except IOError as e:
      echo "[Disk Thread] ERROR: Failed to flush to disk - " & e.msg
