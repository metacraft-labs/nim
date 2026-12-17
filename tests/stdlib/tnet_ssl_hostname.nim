discard """
  matrix: "-d:ssl"
  joinable: false
"""

# The blocking std/net client checks that the server's certificate names the
# host it connected to, on every platform (Windows included: the check used
# to be skipped there), as tasyncnet_ssl.nim checks for std/asyncnet. The
# certificates are the ones those tests use: CN=localhost and CN=wrong.example,
# each trusted as its own CA, so the chain verifies and only the name decides.

import std/[net, os, strutils, assertions, typedthreads]

const
  localhostCert = "tests/stdlib/thttpclient_ssl_cert.pem" # CN=localhost
  localhostKey = "tests/stdlib/thttpclient_ssl_key.pem"
  wrongCert = "tests/stdlib/tasyncnet_ssl_wrong_cert.pem"  # CN=wrong.example, key included

proc freePort(): Port =
  let s = newSocket()
  s.bindAddr(Port(0), "127.0.0.1")
  result = s.getLocalAddr()[1]
  s.close()

type ServeArgs = tuple[port: Port; cert, key: string]

proc serveOnce(a: ServeArgs) {.thread.} =
  ## One TLS connection: handshake, then "hello". A client that refuses the
  ## certificate ends the handshake, which is not an error here.
  let ctx = newContext(certFile = a.cert, keyFile = a.key)
  let server = newSocket()
  server.setSockOpt(OptReuseAddr, true)
  server.bindAddr(a.port, "127.0.0.1")
  server.listen()
  var client: Socket
  server.accept(client)
  try:
    ctx.wrapConnectedSocket(client, handshakeAsServer)
    client.send("hello\n")
  except CatchableError:
    discard
  client.close()
  server.close()

proc fetch(trust: SslContext; cert, key: string; host = "localhost"): string =
  ## Starts a server with `cert`, connects to `host` with `trust`, reads a line.
  let port = freePort()
  var th: Thread[ServeArgs]
  createThread(th, serveOnce, (port, cert, key))
  defer: joinThread(th)
  let s = newSocket()
  defer: s.close()
  trust.wrapSocket(s)
  var connected = false
  for _ in 0 ..< 50:            # until the server listens
    try:
      s.connect(host, port, timeout = 2000)
      connected = true
      break
    except SslError:
      raise
    except OSError:
      sleep(50)
  doAssert connected, "the test server never listened"
  s.recvLine(timeout = 5000)

proc rejected(trust: SslContext; cert, key: string; host = "localhost"): bool =
  try:
    discard fetch(trust, cert, key, host)
    false
  except SslError as e:
    echo "  refused as expected: ", e.msg.splitLines[0]
    true

proc trusting(cert: string): SslContext =
  newContext(verifyMode = CVerifyPeer, caFile = cert)

block: # the right name: accepted (the control)
  doAssert fetch(trusting(localhostCert), localhostCert, localhostKey) == "hello"
  echo "  right name accepted"

block: # a certificate for another name, from a trusted CA: refused
  doAssert rejected(trusting(wrongCert), wrongCert, wrongCert)

block: # the same certificate with verification off: accepted, so the refusal
       # above is the name check and not the chain or the stand
  doAssert fetch(newContext(verifyMode = CVerifyNone), wrongCert, wrongCert) == "hello"
  echo "  verification off: accepted"

echo "tnet_ssl_hostname: OK"
