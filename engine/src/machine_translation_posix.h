// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What machine_translation.cc and llama_process.cc need from the system outside Windows (macOS): llama-server as a
// child process, and HTTP to it on 127.0.0.1. The counterparts of the Windows build's job object,
// CreateProcessW and WinHTTP.
#ifndef CXXIME_MACHINE_TRANSLATION_POSIX_H_
#define CXXIME_MACHINE_TRANSLATION_POSIX_H_

#include <sys/types.h>

#include <atomic>
#include <cstdint>
#include <functional>
#include <mutex>
#include <string>
#include <vector>

namespace cxxime {
namespace mt {
namespace posix {

// Set once and never cleared; ends every wait of the objects that hold it. Thread-safe.
class CancelSignal {
public:
    CancelSignal();
    ~CancelSignal();
    CancelSignal(const CancelSignal&) = delete;
    CancelSignal& operator=(const CancelSignal&) = delete;

    void cancel();
    bool cancelled() const { return cancelled_.load(std::memory_order_acquire); }
    int fd() const { return pipe_[0]; }  // readable once cancelled
    bool sleep_ms(int milliseconds) const;  // false: cancelled

private:
    std::atomic<bool> cancelled_{false};
    int pipe_[2] = {-1, -1};
};

// One child process. Thread-safe. Only this object reaps it, so its process id stays its own
// for as long as it is kept here.
class ChildProcess {
public:
    ChildProcess() = default;
    ~ChildProcess() { stop(); }
    ChildProcess(const ChildProcess&) = delete;
    ChildProcess& operator=(const ChildProcess&) = delete;

    // posix_spawn of `program` (no shell, no PATH search) with these arguments after argv[0].
    // The child gets /dev/null as standard input, output and error and no other descriptor,
    // default signal handling and an empty signal mask, a lower priority, and an environment of
    // HOME, TMPDIR, the locale, a fixed PATH and `environment` ("NAME=value"): nothing else of
    // ours (llama-server reads many LLAMA_ARG_* variables). Nothing is started once `cancel`
    // is set.
    bool start(const std::string& program, const std::vector<std::string>& arguments,
               const std::vector<std::string>& environment, const CancelSignal& cancel,
               std::string* error, const std::string& working_folder = {});
    bool running();   // reaps a child that has exited
    void kill_now();  // SIGKILL without waiting (cancel)
    void stop();      // SIGKILL and reap
    int pid();        // 0 when there is none
    // The last child ended by itself with an error: not through this object, not with exit code 0
    // and not by SIGTERM (how the settings program ends a model server before it changes files).
    bool crashed();

    // Whose is the other end of our connection from 127.0.0.1:client_port to
    // 127.0.0.1:server_port? kChild: the child holds the accepted socket. kNotYet: the child
    // listens on the port but has not accepted it yet (or cannot be looked at). kForeign: the
    // connection was accepted by a listener although the child has none on that port.
    enum class Peer { kChild, kNotYet, kForeign };
    Peer peer_of(int server_port, int client_port);

private:
    void reap_locked();

    std::mutex mutex_;
    pid_t pid_ = 0;
    bool killed_ = false;   // by kill_now() or stop()
    bool crashed_ = false;
};

// A port nobody listens on now (the system picks it); 0 on failure.
int free_port();

// HTTP/1.1 on 127.0.0.1, one connection per request. Nothing is sent, neither the key nor a
// typed word, until the child is seen to hold the other end of that very connection, so another
// local process that took the port gets an empty connection and its answers are never read.
// request() may run from several threads; set the members before.
class LoopbackHttp {
public:
    int port = 0;
    std::string key;
    ChildProcess* child = nullptr;
    const CancelSignal* cancel = nullptr;
    std::atomic<std::uint64_t> responses{0};  // complete answers received
    std::atomic<bool> foreign{false};         // another process answered on the port

    // POST (or GET when body is null); the response body, or empty with *status 0 on failure.
    // The whole exchange takes at most timeout_ms; it ends early when *stop is set.
    std::string request(const char* path, const std::string* body, int timeout_ms, int* status,
                        const std::atomic<bool>* stop = nullptr);

    // POST with the answer's body handed over line by line (without its line end) as it comes.
    // Ends early when *stop is set, after timeout_ms in all, or when on_line returns false; the
    // connection is then closed. *status is 0 when no answer began.
    void stream(const char* path, const std::string& body, int timeout_ms, const std::atomic<bool>* stop,
                const std::function<bool(const std::string& line)>& on_line, int* status);

private:
    // A connection the child holds the other end of, with the request sent; -1 on failure.
    int open_and_send(const char* path, const std::string* body, std::int64_t deadline_ns,
                      const std::atomic<bool>* stop);
};

}  // namespace posix
}  // namespace mt
}  // namespace cxxime

#endif  // CXXIME_MACHINE_TRANSLATION_POSIX_H_
