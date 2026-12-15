discard """
  matrix: "--mm:arc; --mm:refc"
  joinable: false
"""

# Two more cases beside tasynchttpserver_smuggling (SEC-836): a chunk size
# that does not fit in an int is refused, not read modulo 2^64, and a request
# whose method the server does not know is refused with its connection
# closed, so a body it declared is never parsed as another request.

import std/[asynchttpserver, asyncdispatch, asyncnet, assertions, strutils]

proc serve(data: string): Future[(seq[string], string)] {.async.} =
  ## Sends `data` on one connection and returns the "METHOD path body" of
  ## every request the callback saw plus the raw response bytes (as
  ## tasynchttpserver_smuggling's helper does).
  let server = newAsyncHttpServer()
  var seen: seq[string] = @[]
  proc handler(request: Request) {.async, gcsafe.} =
    seen.add $request.reqMethod & " " & request.url.path & " " & request.body
    await request.respond(Http200, "ok")

  server.listen(Port(0), address = "127.0.0.1")
  defer: server.close()
  let client = newAsyncSocket()
  defer: client.close()
  let accepted = server.acceptRequest(handler)
  await client.connect("127.0.0.1", server.getPort())
  await accepted
  await client.send(data)
  var response = ""
  while true:
    let pending = client.recv(4096)
    doAssert await pending.withTimeout(2000)
    let chunk = await pending
    if chunk.len == 0: break
    response.add chunk
  result = (seen, response)

const smuggled = "GET /admin HTTP/1.1\r\nHost: x\r\n\r\n"
const last = "GET /last HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"

block: # a chunk size of 17 hex digits is refused, not truncated to its low bits
  # "1" and then the length of `smuggled` in 16 hex digits does not fit in an
  # int; read modulo 2^64 it is exactly that length, so `smuggled` would then
  # be taken as the chunk's data.
  let size = "1" & toHex(smuggled.len, 16)
  doAssert size.len == 17
  let (seen, response) = waitFor serve("POST /a HTTP/1.1\r\nHost: x\r\n" &
    "Transfer-Encoding: chunked\r\n\r\n" & size & "\r\n" & smuggled &
    "\r\n0\r\n\r\n" & last)
  doAssert seen.len == 0, $seen
  doAssert response.startsWith("HTTP/1.1 400"), response
  doAssert response.count("HTTP/1.1") == 1, response

block: # an unknown method with a body: refused, its body never read as a request
  let (seen, response) = waitFor serve("PROPFIND /a HTTP/1.1\r\nHost: x\r\n" &
    "Content-Length: " & $smuggled.len & "\r\n\r\n" & smuggled & last)
  doAssert seen.len == 0, $seen
  doAssert response.count("HTTP/1.1") == 1, response
