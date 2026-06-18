# main.nim
# HTTP Server Entry Point - Multi-threaded Lock-Free CRUD API
# Compile: nim c -d:release --threads:on --mm:arc main.nim

import std/[json, strutils]
import mummy, mummy/routers
import helpers  # Import lock-free CRUD engine

# ============================================================================
# HTTP RESPONSE UTILITIES
# ============================================================================

proc createJsonResponse(status: int, body: JsonNode): tuple[headers: HttpHeaders, content: string] =
  ## Helper to create consistent JSON responses
  var headers: HttpHeaders
  headers["Content-Type"] = "application/json"
  return (headers, $body)

# ============================================================================
# POST /items - CREATE OPERATION
# ============================================================================

proc postCreate(request: Request) =
  ## Create a new record
  ## Request body: {"data": "your string"}
  ## Response: {"status": "created", "id": <id>}
  
  # Parse incoming JSON
  let payload = try:
    parseJson(request.body)
  except:
    let (headers, content) = createJsonResponse(400, %*{"error": "Invalid JSON"})
    request.respond(400, headers, content)
    return
  
  # Extract data field
  if not payload.hasKey("data"):
    let (headers, content) = createJsonResponse(400, %*{"error": "Missing 'data' field"})
    request.respond(400, headers, content)
    return
  
  let dataStr = payload["data"].getStr()
  
  # Attempt to create record
  let newId = createItem(dataStr)
  
  if newId == -1:
    # Store is at maximum capacity
    let (headers, content) = createJsonResponse(503, %*{"error": "Database full (max 10,000 records)"})
    request.respond(503, headers, content)
  else:
    # Successfully created
    let (headers, content) = createJsonResponse(201, %*{"status": "created", "id": newId})
    request.respond(201, headers, content)

# ============================================================================
# GET /items/{id} - READ OPERATION
# ============================================================================

proc getRead(request: Request) =
  ## Retrieve a record by ID
  ## URL: /items/{id}
  ## Response: {"id": <id>, "data": "<content>"}
  
  # Extract ID from URL path
  let pathParts = request.uri.split('/')
  if pathParts.len < 3:
    let (headers, content) = createJsonResponse(400, %*{"error": "Invalid URL format. Use /items/{id}"})
    request.respond(400, headers, content)
    return
  
  let recordId = try:
    parseInt(pathParts[2])
  except:
    -1
  
  if recordId < 0:
    let (headers, content) = createJsonResponse(400, %*{"error": "ID must be a non-negative integer"})
    request.respond(400, headers, content)
    return
  
  # Read from store
  let dataStr = readItem(recordId)
  
  if dataStr == "":
    # Record doesn't exist, is being modified, or is deleted
    let (headers, content) = createJsonResponse(404, %*{"error": "Record not found (may be deleted or locked)"})
    request.respond(404, headers, content)
  else:
    let (headers, content) = createJsonResponse(200, %*{"id": recordId, "data": dataStr})
    request.respond(200, headers, content)

# ============================================================================
# PUT /items/{id} - UPDATE OPERATION
# ============================================================================

proc putUpdate(request: Request) =
  ## Update an existing record
  ## URL: /items/{id}
  ## Request body: {"data": "new content"}
  ## Response: {"status": "updated"}
  
  # Extract ID from URL path
  let pathParts = request.uri.split('/')
  let recordId = try:
    parseInt(pathParts[2])
  except:
    -1
  
  if recordId < 0:
    let (headers, content) = createJsonResponse(400, %*{"error": "ID must be a non-negative integer"})
    request.respond(400, headers, content)
    return
  
  # Parse incoming JSON
  let payload = try:
    parseJson(request.body)
  except:
    let (headers, content) = createJsonResponse(400, %*{"error": "Invalid JSON"})
    request.respond(400, headers, content)
    return
  
  let dataStr = payload.getOrDefault("data").getStr()
  
  # Attempt update
  if updateItem(recordId, dataStr):
    let (headers, content) = createJsonResponse(200, %*{"status": "updated"})
    request.respond(200, headers, content)
  else:
    # Update failed (record locked, deleted, or doesn't exist)
    let (headers, content) = createJsonResponse(409, %*{"error": "Update failed - record may be locked or deleted"})
    request.respond(409, headers, content)

# ============================================================================
# DELETE /items/{id} - DELETE OPERATION
# ============================================================================

proc delDelete(request: Request) =
  ## Logically delete a record
  ## URL: /items/{id}
  ## Response: {"status": "deleted"}
  
  # Extract ID from URL path
  let pathParts = request.uri.split('/')
  let recordId = try:
    parseInt(pathParts[2])
  except:
    -1
  
  if recordId < 0:
    let (headers, content) = createJsonResponse(400, %*{"error": "ID must be a non-negative integer"})
    request.respond(400, headers, content)
    return
  
  # Attempt deletion
  if deleteItem(recordId):
    let (headers, content) = createJsonResponse(200, %*{"status": "deleted"})
    request.respond(200, headers, content)
  else:
    # Delete failed (record doesn't exist or already deleted)
    let (headers, content) = createJsonResponse(404, %*{"error": "Record not found or already deleted"})
    request.respond(404, headers, content)

# ============================================================================
# SERVER INITIALIZATION & BOOT SEQUENCE
# ============================================================================

when isMainModule:
  echo "╔════════════════════════════════════════╗"
  echo "║   HTTP Nova - Lock-Free CRUD Server   ║"
  echo "╚════════════════════════════════════════╝"
  
  # Initialize the lock-free store
  echo "[*] Initializing lock-free data engine..."
  initStore()
  
  # Start background disk flusher thread
  echo "[*] Spawning background disk I/O daemon..."
  var diskThread: Thread[void]
  createThread(diskThread, diskFlusherTask)
  
  # Configure HTTP routes
  echo "[*] Configuring HTTP routes..."
  var router: Router
  router.post("/items", postCreate)          # POST /items → Create new record
  router.get("/items/*", getRead)            # GET /items/{id} → Read record
  router.put("/items/*", putUpdate)          # PUT /items/{id} → Update record
  router.delete("/items/*", delDelete)       # DELETE /items/{id} → Delete record
  
  # Start HTTP server
  let server = newServer(router)
  echo "[*] Starting HTTP server on port 8080..."
  echo "[✓] Worker pool engaged. Ready for requests."
  echo ""
  echo "API Endpoints:"
  echo "  POST   /items              - Create new record"
  echo "  GET    /items/{id}         - Read record"
  echo "  PUT    /items/{id}         - Update record"
  echo "  DELETE /items/{id}         - Delete record"
  echo ""
  
  server.serve(Port(8080))
