# main.nim
# HTTP Server Entry Point - Multi-threaded Lock-Free CRUD API
# Compile: nim c -d:release --threads:on --mm:arc main.nim

import std/[json, strutils]
import mummy, mummy/routers
import helpers

# ============================================================================
# UTILITIES - Response Construction & Request Parsing
# ============================================================================

proc createResponse(statusCode: int, body: JsonNode): tuple[headers: HttpHeaders, content: string] =
  ## Build HTTP response with JSON body
  var headers: HttpHeaders
  headers["Content-Type"] = "application/json"
  return (headers, $body)

proc createErrorResponse(statusCode: int, errorMsg: string): tuple[headers: HttpHeaders, content: string] =
  ## Build standardized error response
  return createResponse(statusCode, %*{"error": errorMsg})

proc extractRecordId(uri: string): int =
  ## Extract numeric ID from URI path /items/{id}
  ## Returns -1 if ID is invalid
  let pathSegments = uri.split('/')
  if pathSegments.len < 3:
    return -1
  try:
    return parseInt(pathSegments[2])
  except:
    return -1

# ============================================================================
# HTTP HANDLERS - CREATE, READ, UPDATE, DELETE
# ============================================================================

proc handlePostCreate(request: Request) =
  ## POST /items - Create new record
  ## Request body: {"data": "string content"}
  ## Response: 201 {"status": "created", "id": <id>}
  
  # Parse JSON payload
  let payload = try:
    parseJson(request.body)
  except:
    let (headers, content) = createErrorResponse(400, "Invalid JSON in request body")
    request.respond(400, headers, content)
    return
  
  # Validate required field
  if not payload.hasKey("data"):
    let (headers, content) = createErrorResponse(400, "Missing required field: 'data'")
    request.respond(400, headers, content)
    return
  
  # Attempt record creation
  let dataString = payload["data"].getStr()
  let recordId = createItem(dataString)
  
  if recordId == -1:
    let (headers, content) = createErrorResponse(503, "Database capacity exceeded (10,000 record limit)")
    request.respond(503, headers, content)
  else:
    let (headers, content) = createResponse(201, %*{"status": "created", "id": recordId})
    request.respond(201, headers, content)

proc handleGetRead(request: Request) =
  ## GET /items/{id} - Retrieve record by ID
  ## URL format: /items/{id}
  ## Response: 200 {"id": <id>, "data": "<content>"}
  
  # Extract and validate ID from URL
  let recordId = extractRecordId(request.uri)
  if recordId < 0:
    let (headers, content) = createErrorResponse(400, "Invalid record ID format (must be non-negative integer)")
    request.respond(400, headers, content)
    return
  
  # Attempt record retrieval
  let dataString = readItem(recordId)
  if dataString == "":
    let (headers, content) = createErrorResponse(404, "Record not found (may be deleted or currently locked)")
    request.respond(404, headers, content)
  else:
    let (headers, content) = createResponse(200, %*{"id": recordId, "data": dataString})
    request.respond(200, headers, content)

proc handlePutUpdate(request: Request) =
  ## PUT /items/{id} - Update existing record
  ## URL format: /items/{id}
  ## Request body: {"data": "new content"}
  ## Response: 200 {"status": "updated"}
  
  # Extract and validate ID
  let recordId = extractRecordId(request.uri)
  if recordId < 0:
    let (headers, content) = createErrorResponse(400, "Invalid record ID format (must be non-negative integer)")
    request.respond(400, headers, content)
    return
  
  # Parse JSON payload
  let payload = try:
    parseJson(request.body)
  except:
    let (headers, content) = createErrorResponse(400, "Invalid JSON in request body")
    request.respond(400, headers, content)
    return
  
  # Attempt record update
  let dataString = payload.getOrDefault("data").getStr()
  if updateItem(recordId, dataString):
    let (headers, content) = createResponse(200, %*{"status": "updated"})
    request.respond(200, headers, content)
  else:
    let (headers, content) = createErrorResponse(409, "Update failed - record is locked, deleted, or does not exist")
    request.respond(409, headers, content)

proc handleDeleteDelete(request: Request) =
  ## DELETE /items/{id} - Delete record by ID
  ## URL format: /items/{id}
  ## Response: 200 {"status": "deleted"}
  
  # Extract and validate ID
  let recordId = extractRecordId(request.uri)
  if recordId < 0:
    let (headers, content) = createErrorResponse(400, "Invalid record ID format (must be non-negative integer)")
    request.respond(400, headers, content)
    return
  
  # Attempt record deletion
  if deleteItem(recordId):
    let (headers, content) = createResponse(200, %*{"status": "deleted"})
    request.respond(200, headers, content)
  else:
    let (headers, content) = createErrorResponse(404, "Record not found (may already be deleted)")
    request.respond(404, headers, content)

# ============================================================================
# SERVER INITIALIZATION & BOOT SEQUENCE
# ============================================================================

when isMainModule:
  echo "╔════════════════════════════════════════╗"
  echo "║   HTTP Nova - Lock-Free CRUD Server   ║"
  echo "╚════════════════════════════════════════╝"
  echo ""
  
  # Initialize lock-free data store
  echo "[•] Initializing lock-free data engine..."
  initStore()
  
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
