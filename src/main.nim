import std/[json, strutils, options]
import mummy, mummy/routers
import service, models
import repository 



proc createResponse(statusCode: int, body: string): tuple[headers: HttpHeaders, content: string] =
  var h = emptyHttpHeaders() 
  h["Content-Type"] = "application/json"
  return (h, body)

# Example helper for ID extraction
proc extractRecordId(uri: string): int =
  let pathSegments = uri.split('/')
  if pathSegments.len < 3: return -1
  try: return parseInt(pathSegments[2])
  except: return -1

proc handlePostCreate(request: Request) =
  let payload = try: parseJson(request.body) except: nil
  if payload == nil or not payload.hasKey("data"):
    let (h, b) = createResponse(400, "{\"error\": \"Invalid payload\"}")
    request.respond(400, h, b)
    return
    
  let id = createNewItem(payload["data"].getStr())
  if id == -1: 
    let (h, b) = createResponse(503, "{\"error\": \"Store full\"}")
    request.respond(503, h, b)
  else: 
    let (h, b) = createResponse(201, $ %*{"id": id})
    request.respond(201, h, b)

proc handleGetRead(request: Request) =
  let id = extractRecordId(request.uri)
  let item = getItem(id)
  if item.isSome:
    let (h, b) = createResponse(200, $ %*item.get)
    request.respond(200, h, b)
  else:
    let (h, b) = createResponse(404, "{\"error\": \"Not found\"}")
    request.respond(404, h, b)

proc handlePutUpdate(request: Request) =
  let id = extractRecordId(request.uri)
  let payload = try: parseJson(request.body) except: nil
  if id < 0 or payload == nil or not payload.hasKey("data"):
    let (h, b) = createResponse(400, "{\"error\": \"Invalid ID or JSON\"}")
    request.respond(400, h, b)
    return
  
  if updateItem(id, payload["data"].getStr()):
    let (h, b) = createResponse(200, "{\"status\": \"updated\"}")
    request.respond(200, h, b)
  else:
    let (h, b) = createResponse(409, "{\"error\": \"Update failed\"}")
    request.respond(409, h, b)

proc handleDeleteDelete(request: Request) =
  let id = extractRecordId(request.uri)
  if id < 0:
    let (h, b) = createResponse(400, "{\"error\": \"Invalid ID\"}")
    request.respond(400, h, b)
    return
  
  if deleteItem(id):
    let (h, b) = createResponse(200, "{\"status\": \"deleted\"}")
    request.respond(200, h, b)
  else:
    let (h, b) = createResponse(404, "{\"error\": \"Record not found\"}")
    request.respond(404, h, b)

    
when isMainModule:
  echo "╔════════════════════════════════════════╗"
  echo "║   HTTP Nova - Lock-Free CRUD Server   ║"
  echo "╚════════════════════════════════════════╝"
  echo ""
  
  # Initialize lock-free data store
  echo "[•] Initializing lock-free data engine..."
  initRepo()
  
  # Spawn background disk I/O thread for persistence
  echo "[•] Spawning background disk I/O daemon..."
  var diskThread: Thread[void]
  createThread(diskThread, diskFlusherTask)
  
  # Configure HTTP routing
  echo "[•] Configuring HTTP routes..."
  var router: Router
  router.post("/items", handlePostCreate)
  router.get("/items/*", handleGetRead)
  router.put("/items/*", handlePutUpdate)
  router.delete("/items/*", handleDeleteDelete)
  
  # Start HTTP server
  let server = newServer(router)
  echo "[✓] Server ready - listening on port 8080"
  echo ""
  echo "Available Endpoints:"
  echo "  POST   /items          Create new record"
  echo "  GET    /items/{id}     Read record by ID"
  echo "  PUT    /items/{id}     Update existing record"
  echo "  DELETE /items/{id}     Delete record by ID"
  echo ""
  echo "Constraints:"
  echo "  • Max 10,000 records per instance"
  echo "  • Max 64 bytes per record"
  echo "  • Lock-free atomic operations"
  echo "  • Background CSV persistence"
  echo ""
  
  server.serve(Port(8080))