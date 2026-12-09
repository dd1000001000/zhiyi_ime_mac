# mac/control: the control channel over a Unix domain socket

The macOS transport of the control channel: the `ControlServer`,
`ControlClient`, `send_control_request` and `replace_user_config` of `ipc/include/cxxime/` over an
`AF_UNIX` stream socket. The messages, `ControlHeader`, the JSON payloads and `control_protocol.cc`
are the Windows ones; the Windows pipe sources (`control_server.cc`, `control_client.cc`) are not
built on macOS and were not touched.

| File | What |
|---|---|
| `ipc/src/control_socket_posix.{h,cc}` | the transport: framing, deadlines, the stop signal, the checks of folder, socket and peer, the listener (lock, stale socket) |
| `ipc/src/control_server_posix.cc` | `ControlServer` (accept thread, one thread per client, snapshots, handlers) |
| `ipc/src/control_client_posix.cc` | `ControlClient` (reconnecting subscriber) and the one-request calls |
| `ipc/include/cxxime/control_{server,client}.h` | `#ifndef _WIN32` overloads that take a socket path (and `const ControlSocketOptions*`) |
| `mac/control/CMakeLists.txt` | target `cxxime-control-socket` and the test `control_socket_test` (added by `cmake/ZhiyiMacos.cmake`) |
| `mac/control/tests/control_socket_test.cc` | the tests: real sockets, threads, child processes |

`cxxime-control-socket` is a separate static library on top of `cxxime-ipc-protocol`. It is part of
`zhiyi-bridge-bundle`: the input method serves the socket (`mac/bridge/README.md`, "The control
server") and the settings program is its client (`mac/settings`).

## Use

```cpp
// Input method process:
ControlServer server;
server.start(initial_config_json, mutation_handler, request_handler,
             control_socket_path("dev"));            // "release" for the release channel
// Settings app:
ControlClient client;  client.start(on_snapshot, control_socket_path("dev"));
send_control_request(kLexiconRequest, payload, kLexiconResult, &response, &error,
                     1500, control_socket_path("dev"), /*response_timeout_ms=*/30000);
```

* `control_socket_path(channel)` is `confstr(_CS_DARWIN_USER_TEMP_DIR)` + `zhiyi-<channel>.sock`
  (`/var/folders/../T/zhiyi-dev.sock`; per user, mode 0700; the folder is 49 bytes on a usual
  system, so the path is 63 bytes, 67 for `release`, of the 103 that `sun_path` allows). The
  channel is `dev` or `release` (`CHANNEL` of `mac/package/product.env`): lower case, digits and
  `-` only. Not the data directory: the socket must not follow a custom data directory. `control_socket_path(channel, temp_dir)` is for tests.
* The `std::wstring pipe_name` overloads of the Windows signatures exist on macOS and take the
  channel name; an empty or invalid one fails (`EINVAL`) instead of guessing a channel. Only ASCII
  is taken (`control_socket_path(std::wstring)`): a cast to `char` would turn U+0164 into `d` and
  so name the real `dev` channel. **The default `pipe_name = L""` therefore fails on macOS**
  (`ControlServer::start`, `ControlClient::start`, `send_control_request`, `replace_user_config`):
  there is no default channel, because guessing `dev` could talk to the wrong build. Pass the channel
  or use the `std::string` overloads with `control_socket_path(...)`.
* Errors are `errno` values (`ipc/include/cxxime/control_error_codes.h`): `ENOENT`/`ECONNREFUSED`
  nobody listens, `EACCES` not the user's folder or peer, `ETIMEDOUT`, `ECONNRESET` (the other
  side hung up, also in the middle of a frame), `EILSEQ` (not a control frame or a reply of the wrong
  kind), `EOVERFLOW` (over `CONTROL_MAX_PAYLOAD`), `EADDRINUSE` (another server owns the socket),
  `EEXIST` (something that is not a socket is at the path). `ControlServer::start` leaves the reason
  in `errno` when it returns false.
* Handlers run on the thread of the client being served. `stop()` waits for a handler that is
  running (it cannot be interrupted) and must not be called from a handler or from the snapshot
  handler of a `ControlClient` (it would join itself), as on Windows.

## What it does

**Framing.** macOS has no `SOCK_SEQPACKET`: a frame is the 28 byte `ControlHeader` (its
`payload_size` is the length) followed by the payload, written one after the other on the stream.
The reader takes exactly 28 bytes, checks magic, version and `payload_size <= CONTROL_MAX_PAYLOAD`
**before** it awaits or allocates the payload, then reads exactly `payload_size` bytes and gives the
packet to `parse_control_packet`. Partial reads and writes are looped; a write that finds the
peer's buffer full waits for it (8 KiB each way by default, so a 64 KiB snapshot is always several
writes). A frame has `io_timeout_ms` (2000) from its first byte to be complete, and a write the same
to be taken: a peer that sends one byte at a time or stops reading is dropped.

**Who may talk.** The folder of the socket must be a real directory (not a link) owned by the user
with no access for group and others (`lstat`, mode `& 077 == 0`): the server refuses to create
anything in another folder, the client refuses to connect (not retried: `EACCES` at once). Each end
checks the other with `getpeereid` against the effective user. The socket is chmod 0600.

**Stale sockets and two servers.** The server takes an exclusive `flock` on `<socket>.lock` for its
whole life (the lock file is opened with `O_NOFOLLOW`, so a link there, even a dangling one that
`O_CREAT` would otherwise create a file through, is refused with `ELOOP`; and it must be a regular
file of the user, else `EACCES`); the kernel drops it when the process dies, however it dies. A
socket file whose lock can be taken therefore has no living owner (the kill -9 case is tested with a
real child process): it is probed with a `connect` once more (a live listener that does not hold the
lock is still refused, `EADDRINUSE`), and only a socket nobody listens on is removed. Anything else
at the path (a file, a link, a directory) is refused with `EEXIST` and left alone; a socket file of
another owner with `EACCES` (also left alone); the freshly bound socket must be a socket of the
user. A control character (0x00..0x1f, 0x7f) in the name of the socket file is refused (`EINVAL`).
`stop()` removes the socket file only if it still is the file this server created (device and
inode), so a successor's socket is never removed. The `.lock` file stays (removing a lock file while
others may open it is the race the file is there to avoid): it is empty.

**Time.** A client that has not subscribed is dropped after `idle_timeout_ms` (30 s) without a
frame (each frame starts the time again); a subscriber may be silent for ever. At most
`max_clients` (64) connections are served; the rest are closed at once (each is a thread; a
one-request call to a full server fails with `ECONNRESET` or `EPIPE`, it is not retried). A
connection counts until its server thread has seen it close, so many short requests in a burst
count for a little longer than they last.
`publish_snapshot` never waits for a subscriber: the newest snapshot is queued per client and
written by that client's thread (a slow subscriber gets the latest one, not every one), and a
subscriber that does not read is dropped after `io_timeout_ms`. A snapshot is queued only if its
revision is newer than the last queued for that client (a subscriber's first snapshot and a
concurrent publication can meet in either order; the Windows server has no such guard, see below).
Client calls: `timeout_ms` covers the connection (waiting for a server that is not there yet) and
the write (a server that takes the connection and never reads makes a 64 KiB request fail with
`ETIMEDOUT` after `timeout_ms`; test `a_request_write_has_a_deadline`), `response_timeout_ms` the
answer (0: `timeout_ms`, negative: no limit); a request that times out may still have been
executed. `replace_user_config("")` fails with `EILSEQ` before anything is sent.

**Reconnecting (`ControlClient`).** Before every connection attempt after the first there is a
pause: `reconnect_min_ms` (100 ms), doubled after every attempt that brought no snapshot, up to
`reconnect_max_ms` (2 s). An attempt that brought no snapshot is a refused connection **or a
connection that was accepted and closed again** (a full server does exactly that, as does a socket
that is no control server). Only a connection over which a valid snapshot arrived (a healthy one)
sets the pause back to 100 ms, and even then there is that one pause before the next attempt: the
client never reconnects in a loop.
Patches go one at a time; a result is matched with the patch in flight (the server's frame is read
before the next patch is sent, so a second result for the same patch arrives when no patch is in
flight and is refused: the connection ends). A patch whose result did not come before the
connection ended is sent again on the next connection (at least once: a merge patch applied twice
gives the same configuration). An empty patch or one over `CONTROL_MAX_PAYLOAD` is ignored by
`patch_user_config` (it could never be delivered and would block the queue).

**Stop.** One self-pipe wakes the accept thread and every client thread, whatever they wait for
(accept, a frame, also half of one, a write, a connection attempt, the retry pause of a
`ControlClient`): `stop()` returns when the handlers that were running have returned. Nothing waits
for a poll interval.

macOS quirks that the code handles: `setsockopt` and `fcntl` fail with
`EINVAL` on an accepted socket whose client has already gone (that client is dropped, it is not a
listener error, so a burst of such clients does not make the accept loop back off);
`recv`/`send` on a socket whose peer closed in the same instant can report `ENOTCONN` instead of
the end of the stream / `EPIPE` (reported as `ECONNRESET` / `EPIPE`); a listening socket whose queue is full answers
`ECONNREFUSED` (the client retries it, the queue is 128).

Descriptors are close-on-exec; sockets have `SO_NOSIGPIPE` (a write to a hung-up peer is `EPIPE`,
not a signal that kills the input method); all descriptors are closed on every path (a test counts
them).

## Tests

```sh
cmake -S . -B build-mac/control -DCMAKE_OSX_SYSROOT=macosx -DCMAKE_C_COMPILER=/usr/bin/cc \
      -DCMAKE_CXX_COMPILER=/usr/bin/c++ -DCMAKE_BUILD_TYPE=Release
cmake --build build-mac/control --target control_socket_test -j
build-mac/control/mac/control/control_socket_test              # all (about 50 s)
build-mac/control/mac/control/control_socket_test --list       # the names
```

The sockets are made in a new folder under `$TMPDIR` (if its path is at most 80 bytes) or
`/private/tmp`; nothing else is written and the real user temporary folder (the default socket
path) is never bound. The test never ignores `SIGPIPE`. A wait that must end is run through
`must_finish`: when it does not, the test prints `HANG` and exits with status 3 (it does not wait for
ctest). Run it under ASan+UBSan and TSan with `scripts/mac_sanitize.sh --regex control_socket_test`.
It also builds and passes through the real CMake path (`cmake/ZhiyiMacos.cmake` -> `mac/control`,
`ctest -R control_socket_test`).

Covered: paths and limits (also control
characters in the file name, non-ASCII `wstring` channels); every request kind;
protocol rules of the server; subscribers, patches in order, burst of snapshots; frames split at
every kind of boundary, two frames in one write, one byte at a time (both directions); the exact
payload limit and one over; bad magic, bad version, huge `payload_size`, text, random bytes (a
bad header is refused with no payload sent, on a server that would wait a minute for it); bad
replies to a client (garbage, over the limit, wrong kind, cut, stalled); a subscriber given bad
snapshots reconnects; waiting for a server that starts late; stale socket after `SIGKILL` of a
child server, bare stale file, file / link / folder at the path; second server (same process and
another process); lock alone; live listener without the lock; folder modes, owner, link, missing,
file, relative, too long; client refuses a folder that changed; peer check both ways (the other user
is simulated by `ControlSocketOptions::{directory_uid, peer_uid}`; see "not proven"); slow handler
against `response_timeout_ms` (a handler held until the client has given up; another client served
meanwhile); server writing to a client that has gone (no SIGPIPE); half frames, trickled frames, idle
clients, quiet subscribers; a subscriber that does not read; stop with nothing connected, with
clients blocked in reads, with a write blocked, with a handler running, a client stopped while
reconnecting / connected / writing; 24 threads of mixed requests with 10 subscribers; the client
limit (also `max_clients` 0); clients that die in the middle of frames (also with a reset); handler
failures, exceptions and bad answers; reconnect and delivery of queued patches; the reconnect pause
(counted connections and their gaps against a listener that accepts and closes, CPU time against a
full server, the cap, the reset after a healthy connection, pauses of 0 or less); patches that
cannot be sent (empty, over the limit) and exactly the limit; a patch sent again after the server
went away before answering; a second result for one patch; a second Subscribe on one connection;
the write deadline of a request; stop in the middle of a half-received snapshot;
`replace_user_config("")`; the lock file (link, dangling link, FIFO, folder, owner) and the socket
file checks (stale socket of another owner, live socket, file; the bound socket's owner and type);
descriptors do not leak and are close-on-exec.

## Limits of the tests

* The **peer check** is proven to be evaluated and obeyed (`ControlSocketOptions::peer_uid` makes
  the expected user another one; the server hangs up without a word, the client refuses the
  server), but not against a really different user: that needs a second account or root, which the
  test does not use. The same for the owner of the folder (`directory_uid`); a real foreign owner
  is covered only by `/private/var/empty` (owned by root, mode 0755: it fails on the owner and the
  mode together).
* The **default socket path** (`confstr(_CS_DARWIN_USER_TEMP_DIR)`) is checked as a string only. No
  test binds or connects there: it is the real folder of the user, and a running input method
  would answer.
* The tests have **not been run on macOS 14**. The functions used (`getpeereid`, `flock`, `poll`,
  `SO_NOSIGPIPE`, `confstr`) are in the 14 SDK, but that is not a test.
* **Sandbox** (App Sandbox, containers): the port runs unsandboxed; a sandboxed process would see
  another `_CS_DARWIN_USER_TEMP_DIR`. Not tried.
* A server that is stopped by `SIGSTOP` (not dead, not answering) is not detected by a
  `ControlClient`: it has no keep-alive ping (the Windows client has none either); calls with a
  response timeout do notice.
* The mapping of `ENOTCONN` to the end of the stream / `EPIPE` (see the macOS quirks above) has
  no deterministic test.
* A few conditions cannot be made by a test on macOS: a refusal of a freshly bound socket that is
  not the user's (it needs a second user or a race; `check_bound_socket` itself is tested directly),
  a live listener with a full queue (it answers `ECONNREFUSED` like no listener; the lock is what
  protects a live server), and `connect` answering `EINPROGRESS` on a local socket.
* A handler cannot be interrupted: `stop()` waits for it (`stop_waits_for_a_handler_and_then_finishes`
  shows that). A handler that never returns blocks the quit of the input method.
* A few assertions are about time and can in principle fail on a machine that stops the process for
  a second: `client_stop_during_the_reconnect_pause` (stop within 1 s of a pause of 1.6 s), the
  lower bounds of `server_time_limits` and `client_waits_for_a_server_that_is_not_there_yet`, and
  the upper bounds of `client_pause_is_capped_and_reset` (ten connections within 4 s where 0.9 s
  are needed; the next connection within 500 ms of a healthy one where 20 ms are needed),
  `a_request_write_has_a_deadline` (under 2.5 s for a 300 ms limit),
  `client_stop_during_a_half_received_snapshot` (stop within 2 s) and the CPU bound of the
  back-off tests (under 0.5 s of CPU in 2 s). The lower bounds on the gaps between connections
  cannot fail from load (a pause is never shorter than asked). Everything that could hang is run
  through `must_finish` and is decided by "finishes at all".

## A note on the Windows server

`ControlServer::Impl::handle_message` of `ipc/src/control_server.cc` queues a new subscriber's first
snapshot after reading it under the state lock but outside the client lock, so a `publish_snapshot`
between the two can queue a newer one that the older then replaces: the subscriber keeps a stale
configuration until the next change. (From reading the source; not run on Windows.) The POSIX server
guards it by revision (`ClientContext::queue_snapshot`, test `many_clients_at_once`).
