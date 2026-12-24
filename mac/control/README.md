# mac/control: the control channel over a Unix domain socket

The macOS transport between the input method (server) and the settings program and `zhiyi-mcp` (clients).
Messages, `ControlHeader` and `control_protocol.cc` are shared with Windows, which uses a named pipe.

| File | What |
|---|---|
| `ipc/src/control_socket_posix.{h,cc}` | framing, deadlines, the stop signal, the checks of folder, socket and peer, the listener |
| `ipc/src/control_server_posix.cc` | `ControlServer`: an accept thread, one thread per client, snapshots, handlers |
| `ipc/src/control_client_posix.cc` | `ControlClient` (a subscriber that reconnects) and the one-request calls |
| `ipc/src/mcp_control.cc` | `send_mcp_request`, what `zhiyi-mcp` asks with |
| `ipc/include/cxxime/control_{server,client}.h` | the interfaces; on macOS with overloads that take a socket path |
| `mac/control/tests/control_socket_test.cc` | the tests: real sockets, threads, child processes |

The target is `cxxime-control-socket`, part of `zhiyi-bridge-bundle`. What the requests do is in
[mac/bridge/README.md](../bridge/README.md), "The control server". The settings program has its own Swift
client (`mac/settings/Sources/Core/ControlWire.swift`): change both when the protocol changes.

## Use

```cpp
// Input method:
ControlServer server;
server.start(initial_config_json, mutation_handler, request_handler,
             control_socket_path("dev"));            // "release" for the release channel
// Client:
ControlClient client;  client.start(on_snapshot, control_socket_path("dev"));
send_control_request(kLexiconRequest, payload, kLexiconResult, &response, &error,
                     1500, control_socket_path("dev"), /*response_timeout_ms=*/30000);
```

* `control_socket_path(channel)` is the user's temporary folder (`confstr(_CS_DARWIN_USER_TEMP_DIR)`) plus
  `zhiyi-<channel>.sock`. It is not in the data folder, because that can be moved, and it fits the 103
  bytes a socket path may have.
* **There is no default channel.** The Windows signatures take a pipe name; on macOS that is the channel
  name, and an empty or invalid one fails with `EINVAL`. Guessing `dev` could reach the wrong build.
* `stop()` waits for a handler that is running. Never call it from a handler or from a client's snapshot
  handler.
* Message numbers up to 99 belong to Windows, those from 100 on are the Mac's own.

Errors are `errno` values:

| Value | Meaning |
|---|---|
| `ENOENT`, `ECONNREFUSED` | nobody listens |
| `EACCES` | the folder, the socket or the other end is not the user's |
| `ETIMEDOUT` | no answer in time. The request **may still have been carried out** |
| `ECONNRESET`, `EPIPE` | the other end hung up, or the server is full |
| `EILSEQ` | not a control frame, or an answer of the wrong kind |
| `EOVERFLOW` | over `CONTROL_MAX_PAYLOAD` (64 KiB) |
| `EADDRINUSE` | another server owns the socket |
| `EEXIST` | something that is not a socket is at the path |

## How it works

**Frames.** macOS has no `SOCK_SEQPACKET`, so a frame is the 28-byte header followed by the payload on a
stream. The header is checked before the payload is awaited or allocated. A frame has 2 s from its first
byte to be complete, and a write 2 s to be taken.

**Who may talk.** The socket's folder must be a real folder of the user, closed to group and others; the
socket is 0600; each end checks the other's user with `getpeereid`.

**Stale sockets and two servers.** The server holds an exclusive `flock` on `<socket>.lock` for its whole
life, and the kernel drops it however the process dies. So a socket whose lock is free has no owner; it is
probed once more and then removed. Anything else at the path is left alone. `stop()` removes the socket
only if it is still the file this server made. The empty `.lock` file stays: removing it would open the
race it exists to prevent.

**Limits.** A client that has not subscribed is dropped after 30 s without a frame. At most 64 connections
are served.

**Snapshots.** `publish_snapshot` never waits. Each client gets the newest snapshot, not every one, and one
that does not read is dropped. A snapshot is queued only if its revision is newer than the last one for
that client, because the first snapshot and a publication can meet in either order.

**Reconnecting.** `ControlClient` pauses before every attempt after the first: 100 ms, doubled up to 2 s
while no snapshot arrives. Only a connection that brought a snapshot resets the pause; a full server
accepts and closes, which must not become a busy loop. A patch without an answer is sent again on the next
connection, which is harmless for a merge patch.

**Stopping.** One pipe wakes every thread, whatever it waits for.

**macOS quirks handled in the code.** `setsockopt` and `fcntl` fail with `EINVAL` on an accepted socket
whose client has already gone: that is not a listener error. `recv` and `send` can report `ENOTCONN` when
the peer closes in the same instant. A listening socket with a full queue answers `ECONNREFUSED`. Sockets
have `SO_NOSIGPIPE`, so a hung-up peer cannot kill the input method.

## Tests

```sh
cmake -S . -B build-mac/control -DCMAKE_OSX_SYSROOT=macosx -DCMAKE_C_COMPILER=/usr/bin/cc \
      -DCMAKE_CXX_COMPILER=/usr/bin/c++ -DCMAKE_BUILD_TYPE=Release
cmake --build build-mac/control --target control_socket_test -j
build-mac/control/mac/control/control_socket_test              # all, about a minute
build-mac/control/mac/control/control_socket_test --list       # the names
scripts/mac_sanitize.sh --regex control_socket_test            # ASan + UBSan, and TSan
```

The sockets are in a new folder under `$TMPDIR` or `/private/tmp`; the user's real folder is never bound.
A wait that must end is run through `must_finish`, which prints `HANG` and exits with 3. A few checks have
time limits and can fail on a machine that stops the process for a second.

Not covered:

* a really different user at the other end (the expected user is changed by an option instead);
* the default socket path, which is checked as a string only: a running input method would answer there;
* macOS 14, and a sandboxed process, which would see another temporary folder.

Known limits: a `ControlClient` has no keep-alive, so it does not notice a server stopped with `SIGSTOP`. A
handler that never returns blocks the end of the input method.
