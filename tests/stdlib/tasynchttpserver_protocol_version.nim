discard """
  matrix: "--mm:refc; --mm:orc"
"""

# A request line whose protocol ends right after its major version
# ("HTTP/1", no ".minor") is answered, and the server goes on serving: the
# next well-formed request gets its 200. Without the bound in `parseProtocol`
# reading the minor version went past the end of the string, the defect
# failed the connection's task, and that failure ended the server's loop.
#
# Real sockets on an ephemeral loopback port; every wait is bounded.

import std/[asyncdispatch, asynchttpserver, asyncnet, strutils, assertions]

const WaitMs = 2000

proc handler(req: Request) {.async, gcsafe.} =
  await req.respond(Http200, "ok")

proc statusLine(port: Port; request: string): Future[string] {.async.} =
  let client = newAsyncSocket()
  defer: client.close()
  let connected = client.connect("127.0.0.1", port)
  doAssert await connected.withTimeout(WaitMs), "could not connect"
  await connected
  await client.send(request)
  let line = client.recvLine()
  if await line.withTimeout(WaitMs): result = line.read
  else: result = ""

proc accepting(server: AsyncHttpServer) {.async.} =
  # As `serve` does, after its own `listen`: each connection's task is
  # started with `asyncCheck`, so its failure surfaces from the dispatcher.
  while true:
    await server.acceptRequest(handler)

proc main() {.async.} =
  let server = newAsyncHttpServer()
  server.listen(Port(0), address = "127.0.0.1")
  let port = server.getPort()
  asyncCheck accepting(server)
  let malformed = await statusLine(port, "GET / HTTP/1\r\nHost: localhost\r\n\r\n")
  doAssert malformed.startsWith("HTTP/1.1 "),
    "a request line ending in HTTP/1 got no answer: '" & malformed & "'"
  let next = await statusLine(port, "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n")
  doAssert next.startsWith("HTTP/1.1 200"),
    "the server did not serve the next request: '" & next & "'"
  # Not closed: closing the listener would fail the pending accept, and
  # `asyncCheck` would raise that. The process ends here instead.

waitFor main()
