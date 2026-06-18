# helpers.nim
import std/[atomics, os, strutils]

const MaxRecords = 10_000

type
  Record = object
    id: int
    data: array[64, char]

  LockFreeStore = object
    count: Atomic[int]
    locks: array[MaxRecords, Atomic[int]] # 0:Empty, 1:Writing, 2:Ready, 3:Updating, 4:Deleted
    records: array[MaxRecords, Record]

var 
  store*: LockFreeStore
  dirtyFlag*: Atomic[bool] # Triggers the disk flusher

# --- Initialization ---

proc initStore*() =
  store.count.store(0, moRelaxed)
  dirtyFlag.store(false, moRelaxed)
  for i in 0 ..< MaxRecords:
    store.locks[i].store(0, moRelaxed)

# --- The CRUD Interface (RAM Only, Lock-Free) ---

proc createItem*(newData: string): int =
  let newId = store.count.fetchAdd(1, moAcquire)
  if newId >= MaxRecords: return -1 # Apex limit
    
  var expected = 0
  while not store.locks[newId].compareExchange(expected, 1, moAcquire, moRelaxed):
    expected = 0 

  store.records[newId].id = newId
  let length = min(newData.len, 63)
  for i in 0 ..< length: store.records[newId].data[i] = newData[i]
  store.records[newId].data[length] = '\0'

  store.locks[newId].store(2, moRelease)
  dirtyFlag.store(true, moRelease) # Signal disk thread
  return newId

proc readItem*(id: int): string =
  if id < 0 or id >= store.count.load(moAcquire): return ""
  if store.locks[id].load(moAcquire) != 2: return "" # Not ready or deleted
  
  var res = ""
  for i in 0 ..< 64:
    if store.records[id].data[i] == '\0': break
    res.add(store.records[id].data[i])
  return res

proc updateItem*(id: int, newData: string): bool =
  if id < 0 or id >= store.count.load(moAcquire): return false
  
  # Spinlock: We can only update if state is exactly 2 (Ready)
  var expected = 2
  if not store.locks[id].compareExchange(expected, 3, moAcquire, moRelaxed):
    return false # Row is either deleted, or currently being written to
    
  let length = min(newData.len, 63)
  for i in 0 ..< length: store.records[id].data[i] = newData[i]
  store.records[id].data[length] = '\0'

  store.locks[id].store(2, moRelease) # Restore to Ready
  dirtyFlag.store(true, moRelease)
  return true

proc deleteItem*(id: int): bool =
  if id < 0 or id >= store.count.load(moAcquire): return false
  
  var expected = 2
  if not store.locks[id].compareExchange(expected, 4, moAcquire, moRelaxed):
    return false # Cannot delete if already deleted or locked
    
  # Memory remains, but state 4 means it's invisible to the system
  dirtyFlag.store(true, moRelease)
  return true

# --- Background Disk IO Thread ---

proc diskFlusherTask*() {.thread.} =
  echo "[Disk Thread] Storage daemon online. Awaiting memory mutations."
  while true:
    sleep(5000) # Check every 5 seconds
    
    var expected = true
    # Atomically check and reset the dirty flag
    if dirtyFlag.compareExchange(expected, false, moAcquire, moRelaxed):
      echo "[Disk Thread] Mutation detected. Flushing RAM to persistent CSV..."
      
      try:
        # We write to a temporary file first to prevent data corruption if the server crashes mid-write
        let f = open("storage_temp.csv", fmWrite)
        f.writeLine("id,data,state")
        
        let maxIdx = store.count.load(moAcquire)
        for i in 0 ..< maxIdx:
          let state = store.locks[i].load(moAcquire)
          if state == 2: # Only write active records
            f.writeLine($i & "," & readItem(i) & ",active")
        f.close()
        
        # Atomic file replace at the OS level
        moveFile("storage_temp.csv", "storage.csv")
        echo "[Disk Thread] Flush complete. System secured."
      except:
        echo "[Disk Thread] ERROR: I/O failure during CSV flush."