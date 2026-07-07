import std/[atomics, os, options]
import models

const 
  MAX_RECORDS = 10_000
  DATA_SIZE = 64
  STATE_EMPTY = 0
  STATE_WRITING = 1
  STATE_READY = 2
  STATE_UPDATING = 3
  STATE_DELETED = 4

type
  RawRecord = object
    id: int
    data: array[DATA_SIZE, char]

  LockFreeStore = object
    count: Atomic[int]
    locks: array[MAX_RECORDS, Atomic[int]]
    seqLocks: array[MAX_RECORDS, Atomic[int]]
    records: array[MAX_RECORDS, RawRecord]

var 
  store: LockFreeStore
  dirtyFlag*: Atomic[bool]

# Add this to repository.nim
proc getCount*(): int = 
  return store.count.load(moAcquire)

proc initRepo*() =
  store.count.store(0, moRelaxed)
  for i in 0 ..< MAX_RECORDS:
    store.locks[i].store(STATE_EMPTY, moRelaxed)
    store.seqLocks[i].store(0, moRelaxed)

proc repo_create*(data: string): Option[int] =
  let id = store.count.fetchAdd(1, moAcquire)
  if id >= MAX_RECORDS: return none(int)
  
  var expected = STATE_EMPTY
  if not store.locks[id].compareExchange(expected, STATE_WRITING, moAcquire, moRelaxed): 
    return none(int)
  
  store.records[id].id = id
  let dataLen = min(data.len, DATA_SIZE - 1)
  for i in 0 ..< dataLen: store.records[id].data[i] = data[i]
  store.records[id].data[dataLen] = '\0'
  
  store.locks[id].store(STATE_READY, moRelease)
  dirtyFlag.store(true, moRelease)
  return some(id)

proc repo_read*(id: int): Option[Record] =
  if id < 0 or id >= store.count.load(moAcquire) or store.locks[id].load(moAcquire) != STATE_READY:
    return none(Record)
  
  while true:
    let s1 = store.seqLocks[id].load(moAcquire)
    if (s1 and 1) == 1: continue
    
    var res = ""
    for i in 0 ..< DATA_SIZE:
      if store.records[id].data[i] == '\0': break
      res.add(store.records[id].data[i])
      
    if s1 == store.seqLocks[id].load(moAcquire):
      return some(Record(id: id, data: res))

proc repo_update*(id: int, data: string): bool =
  if id < 0 or id >= store.count.load(moAcquire): return false
  var expected = STATE_READY
  if not store.locks[id].compareExchange(expected, STATE_UPDATING, moAcquire, moRelaxed): 
    return false
  
  discard store.seqLocks[id].fetchAdd(1, moRelease)
  let dataLen = min(data.len, DATA_SIZE - 1)
  for i in 0 ..< dataLen: store.records[id].data[i] = data[i]
  store.records[id].data[dataLen] = '\0'
  discard store.seqLocks[id].fetchAdd(1, moRelease)
  
  store.locks[id].store(STATE_READY, moRelease)
  dirtyFlag.store(true, moRelease)
  return true

proc repo_delete*(id: int): bool =
  if id < 0 or id >= store.count.load(moAcquire): return false
  
  var expected = STATE_READY
  if not store.locks[id].compareExchange(expected, STATE_DELETED, moAcquire, moRelaxed):
    return false
  
  dirtyFlag.store(true, moRelease)
  return true

proc diskFlusherTask*() {.thread.} =
  while true:
    sleep(5000)
    var expected = true
    if not dirtyFlag.compareExchange(expected, false, moAcquire, moRelaxed):
      continue
      
    try:
      let tempFile = open("storage_temp.csv", fmWrite)
      tempFile.writeLine("id,data,state")
      let recordCount = store.count.load(moAcquire)
      for i in 0 ..< recordCount:
        if store.locks[i].load(moAcquire) == STATE_READY:
          let item = repo_read(i)
          if item.isSome:
            tempFile.writeLine($i & "," & item.get.data & ",active")
      tempFile.close()
      moveFile("storage_temp.csv", "storage.csv")
      echo "[Disk] Persisted ", recordCount, " records"
      
    except IOError as e:
      echo "[Disk] ERROR - I/O failure: ", e.msg
