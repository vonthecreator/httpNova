import repository, models, options

proc createNewItem*(data: string): int =
  if data.len > 64: raise newException(ValueError, "Data exceeds 64 bytes")
  let res = repo_create(data)
  return if res.isSome: res.get else: -1

proc getItem*(id: int): Option[Record] =
  return repo_read(id)

proc updateItem*(id: int, data: string): bool =
  if data.len > 64: return false
  return repo_update(id, data)

proc deleteItem*(id: int): bool =
  return repo_delete(id)