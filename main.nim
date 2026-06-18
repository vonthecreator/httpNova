# main.nim
# Compile: nim c -d:release --threads:on --mm:arc main.nim
import std/[json, strutils]
import mummy, mummy/routers
import helpers # Import our engine block

# --- HTTP Handlers ---

proc postCreate(request: Request) =
  var headers: HttpHeaders
  headers["Content-Type"] = "application/json"
  
  let payload = try: parseJson(request.body)
                except: %*{"error": "Invalid JSON"}
  
  if payload.hasKey("error"):
    request.respond(400, headers, $payload)
    return

  let dataStr = payload.getOrDefault("data").getStr()
  let newId = createItem(dataStr)
  
  if newId == -1:
    request.respond(503, headers, $ %*{"error": "Thermodynamic apex limit reached"})
  else:
    request.respond(201, headers, $ %*{"status": "created", "id": newId})

proc getRead(request: Request) =
  var headers: HttpHeaders
  headers["Content-Type"] = "application/json"
  
  # Extract ID from URI (assuming manual extraction for simplicity here)
  let pathParts = request.uri.split('/')
  if pathParts.len < 3: 
    request.respond(400, headers, $ %*{"error": "Missing ID"})
    return 
    
  let id = try: parseInt(pathParts[2]) except: -1
  let dataStr = readItem(id)
  
  if dataStr == "":
    request.respond(404, headers, $ %*{"error": "Record not found or deleted"})
  else:
    request.respond(200, headers, $ %*{"id": id, "data": dataStr})

proc putUpdate(request: Request) =
  var headers: HttpHeaders
  headers["Content-Type"] = "application/json"
  
  let pathParts = request.uri.split('/')
  let id = try: parseInt(pathParts[2]) except: -1
  
  let payload = try: parseJson(request.body) except: %*{}
  let dataStr = payload.getOrDefault("data").getStr()
  
  if updateItem(id, dataStr):
    request.respond(200, headers, $ %*{"status": "updated"})
  else:
    request.respond(400, headers, $ %*{"error": "Update failed (locked or deleted)"})

proc delDelete(request: Request) =
  var headers: HttpHeaders
  headers["Content-Type"] = "application/json"
  
  let pathParts = request.uri.split('/')
  let id = try: parseInt(pathParts[2]) except: -1
  
  if deleteItem(id):
    request.respond(200, headers, $ %*{"status": "deleted"})
  else:
    request.respond(404, headers, $ %*{"error": "Record not found"})

# --- Boot Sequence ---

when isMainModule:
  echo ">>> Booting Protocol Engine..."
  initStore()
  
  # Spawn the detached background Disk I/O thread
  var diskThread: Thread[void]
  createThread(diskThread, diskFlusherTask)
  
  var router: Router
  router.post("/items", postCreate)
  router.get("/items/*", getRead)   # Matches /items/0, /items/1, etc.
  router.put("/items/*", putUpdate)
  router.delete("/items/*", delDelete)
  
  let server = newServer(router)
  echo ">>> Worker pool engaged. Multiplexing on Port 8080."
  server.serve(Port(8080))