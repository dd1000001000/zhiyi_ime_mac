// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// One model plugin's process and its three pipes. The program runs without a window, at below
// normal priority, in a job that ends it (and whatever it started) with this object or this
// process; it inherits nothing but its standard handles. Each pipe has a thread of its own, so
// write() never waits for the program: lines are queued for the writer, the lines of stdout are
// handed to `on_line`, and stderr is appended to a size-capped log file.
//
// macOS (plugin_process_mac.cc) has no job object: zhiyi-plugin-guard (mac/plugin_guard) stands
// between, starts the program responsible for itself (none of this process's privacy grants is its
// own) and ends it and what it started when this object or this process goes. The environment is the
// one given, nothing of this process's. A program's priority is not changed.
#ifndef CXXIME_SERVER_PLUGIN_PROCESS_H_
#define CXXIME_SERVER_PLUGIN_PROCESS_H_

#include <atomic>
#include <condition_variable>
#include <cstddef>
#include <cstdint>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#ifdef _WIN32
#include <windows.h>
#else
#include <sys/types.h>
#endif

namespace cxxime::plugin {

#ifdef _WIN32
struct ProcessSpec {
    std::wstring program;       // the .exe's absolute path
    std::wstring command_line;  // quoted, the program first
    std::wstring folder;        // the current directory
    std::vector<std::pair<std::wstring, std::wstring>> env;  // over this process's, in order
    std::wstring log_path;                                   // stderr; empty = discarded
    std::size_t max_line = 1024 * 1024;                      // of stdout, without the line break
    std::size_t log_cap = 1024 * 1024;
    // F3 (6.4): called on the writer thread after each line was written (the host then hands over the next
    // packets of a voice stream). Empty = not called.
    std::function<void()> on_written;
};
#else
struct ProcessSpec {
    std::string guard;                // zhiyi-plugin-guard
    std::string program;              // the program's absolute path
    std::vector<std::string> argv;    // argv[0] first
    std::string folder;               // the current directory (absolute)
    std::vector<std::pair<std::string, std::string>> env;  // the whole environment, a later name wins
    // A folder held open, taken over (closed with the process): stderr goes to plugin.log in it.
    // -1 = discarded. By descriptor: a link put in its place later changes nothing.
    int log_folder = -1;
    std::size_t max_line = 1024 * 1024;  // of stdout, without the line break
    std::size_t log_cap = 1024 * 1024;
    // F3 (6.4): as on Windows, on the writer thread after each line was written.
    std::function<void()> on_written;
    // Once, on a thread of the Process, when the program has ended (exited() is then true).
    std::function<void()> on_exit;
};
#endif

class Process {
public:
    // Called on the reader thread with each non-empty line of stdout, without its "\n" or "\r\n".
    using LineHandler = std::function<void(std::string line)>;
    // Called on the reader thread once when a line is over max_line; nothing more is read.
    using FaultHandler = std::function<void()>;

#ifdef _WIN32
    // nullptr when the program cannot be started (`error`: the Win32 code).
    static std::unique_ptr<Process> start(const ProcessSpec& spec, LineHandler on_line,
                                          FaultHandler on_fault, unsigned long* error);
#else
    // nullptr when the program cannot be started (`error`: why, for the user). Waits for the guard's
    // answer, at most a few seconds.
    static std::unique_ptr<Process> start(const ProcessSpec& spec, LineHandler on_line,
                                          FaultHandler on_fault, std::string* error);
#endif
    // Ends the program and joins the threads; never waits for the program to cooperate.
    ~Process();

    Process(const Process&) = delete;
    Process& operator=(const Process&) = delete;

    void write(std::string line);  // queued; "\n" is added
    // F3: the same with a tag (the request's id), so that a line not begun yet can be taken back
    // (drop_unwritten). Tag 0 = untagged.
    void write(std::string line, std::uint64_t tag);
    // F3 (6.3): one line in two parts, written one after the other and then "\n": a large body (a
    // recording) is neither copied into the head nor grown by the line break.
    void write(std::string head, std::string body, std::uint64_t tag);
    // F3 (8.7): ahead of every line still queued ("cancel"); never ahead of the line being written,
    // which has left the queue.
    void write_front(std::string line);
    // F3 (8.7 step 1): removes the queued line tagged `tag` that has not begun to be written; true when
    // one was removed (the program never sees any of it), false when it is being written, written or unknown.
    bool drop_unwritten(std::uint64_t tag);
    // F3 (6.4): the same for every queued line tagged `tag` (a voice stream's audio); how many were removed.
    std::size_t drop_all_unwritten(std::uint64_t tag);
    // The lines queued and not begun yet (tests); of them, those tagged `tag` (a voice stream's audio).
    std::size_t queued() const;
    std::size_t queued(std::uint64_t tag) const;
    void close_input();            // after what is queued
#ifdef _WIN32
    HANDLE handle() const { return process_; }
#else
    pid_t pid() const { return pid_; }  // the program's, not the guard's
    // Before the program is told to stop: the guard notes what it has started, which cannot be
    // told apart once the program is gone. Waits for the guard briefly.
    void note_descendants();
#endif
    bool exited() const;
    // F3 (D11): normal priority while a voice session waits for the program, below normal otherwise.
    void set_priority(bool normal);
    unsigned long exit_code() const;
    // After the program exited: ends what it left behind and reads the rest of its output.
    void drain();

private:
    Process() = default;
    void write_loop();
    void read_loop();
    void error_loop();
#ifdef _WIN32
    void append_log(HANDLE log, const char* data, std::size_t size);
    void join(std::thread& thread, DWORD grace_ms);

    HANDLE job_ = nullptr;
    HANDLE process_ = nullptr;
    HANDLE input_ = nullptr;  // our ends of the pipes
    HANDLE output_ = nullptr;
    HANDLE errors_ = nullptr;
#else
    void wait_loop();
    void append_log(int log, const char* data, std::size_t size);
    // False when the stop pipe was written (or the descriptor failed) before `fd` was ready.
    bool wait_ready(int fd, short events) const;
    void signal_stop();
    void kill_program();  // by its pid and start time, with its process group

    pid_t guard_ = -1;
    pid_t pid_ = -1;
    unsigned long long started_seconds_ = 0;  // of pid_: a number used again is not the program
    unsigned long long started_microseconds_ = 0;
    int lifeline_ = -1;  // to the guard
    int answer_ = -1;    // from the guard
    int input_ = -1;     // our ends of the pipes
    int output_ = -1;
    int errors_ = -1;
    int stop_read_ = -1;  // readable once the threads must end
    int stop_write_ = -1;
    int log_folder_ = -1;
#endif
    LineHandler on_line_;
    FaultHandler on_fault_;
    std::function<void()> on_written_;
#ifdef _WIN32
    std::wstring log_path_;
#endif
    std::size_t max_line_ = 0;
    std::size_t log_cap_ = 0;

    // A queued line: head, body, then "\n" (a plain line is all head, its "\n" included).
    struct Line {
        std::string head;
        std::string body;
        std::uint64_t tag = 0;
    };
    void push(Line line, bool front);

    mutable std::mutex mutex_;
    std::condition_variable wake_;
    std::deque<Line> queue_;
    bool closing_ = false;
    std::atomic<bool> stopping_{false};
    std::thread writer_;
    std::thread reader_;
    std::thread error_reader_;
#ifndef _WIN32
    std::function<void()> on_exit_;
    std::thread waiter_;
    std::condition_variable done_;  // with mutex_
    bool reaped_ = false;           // the guard was waited for (mutex_)
    bool output_done_ = false;      // the readers are at their ends (mutex_)
    bool errors_done_ = false;
    std::atomic<bool> exited_{false};
    std::atomic<unsigned long> exit_code_{0};
#endif
};

}  // namespace cxxime::plugin

#endif  // CXXIME_SERVER_PLUGIN_PROCESS_H_
