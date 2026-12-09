// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

#include "worker_loop.h"

#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <unistd.h>

#include <cerrno>
#include <condition_variable>
#include <exception>
#include <mutex>
#include <thread>
#include <utility>

#include "../asr_protocol.h"

namespace zhiyi {
namespace asr {

namespace {

constexpr int kEnded = 0;     // stdin closed, or the parent is gone
constexpr int kProtocol = 2;  // not a frame

struct Request {
    Header header{};
    std::vector<char> body;
};

struct Inbox {
    std::mutex mutex;
    std::condition_variable arrived;
    bool full = false;
    Request request;
};

int g_reply = -1;

// Ends the process when the input is over. The parent check covers a write end of the pipe that
// some other process still holds.
void read_exact(void* data, std::size_t size, pid_t parent) {
    char* at = static_cast<char*>(data);
    while (size > 0) {
        pollfd entry = {STDIN_FILENO, POLLIN, 0};
        const int ready = poll(&entry, 1, 500);
        if (getppid() != parent) _exit(kEnded);
        if (ready <= 0) {
            if (ready < 0 && errno != EINTR) _exit(kEnded);
            continue;
        }
        const ssize_t got = read(STDIN_FILENO, at, size);
        if (got == 0) _exit(kEnded);
        if (got < 0) {
            if (errno == EINTR || errno == EAGAIN) continue;
            _exit(kEnded);
        }
        at += got;
        size -= static_cast<std::size_t>(got);
    }
}

void read_requests(Inbox* inbox, pid_t parent) {
    for (;;) {
        Request request;
        read_exact(&request.header, sizeof(request.header), parent);
        if (!valid_header(request.header, kMaxRequestBody)) _exit(kProtocol);
        try {
            request.body.resize(request.header.body);
        } catch (const std::exception&) {
            _exit(kProtocol);
        }
        read_exact(request.body.data(), request.body.size(), parent);
        std::lock_guard<std::mutex> lock(inbox->mutex);
        if (inbox->full) _exit(kProtocol);  // one request at a time
        inbox->request = std::move(request);
        inbox->full = true;
        inbox->arrived.notify_one();
    }
}

void write_exact(const void* data, std::size_t size) {
    const char* at = static_cast<const char*>(data);
    while (size > 0) {
        const ssize_t written = write(g_reply, at, size);
        if (written < 0) {
            if (errno == EINTR) continue;
            _exit(kEnded);  // nobody reads: the parent is gone
        }
        at += written;
        size -= static_cast<std::size_t>(written);
    }
}

Result handle(Backend& backend, const Request& request) {
    Reader body(request.body.data(), request.body.size());
    switch (request.header.type) {
    case kLoad: {
        const std::uint32_t kind = body.u32();
        const int threads = body.i32();
        const int gpu_device = body.i32();
        const std::uint32_t count = body.u32();
        if (!body.ok() || count > kMaxFiles) _exit(kProtocol);
        std::vector<std::string> files;
        for (std::uint32_t i = 0; i < count; ++i) files.push_back(body.string(kMaxPath));
        if (!body.done()) _exit(kProtocol);
        return backend.load(kind, threads, gpu_device, files);
    }
    case kTranscribe: {
        const std::uint32_t language = body.u32();
        const std::uint32_t itn = body.u32();
        const std::vector<float> samples = body.samples();
        if (!body.done()) _exit(kProtocol);
        return backend.transcribe(language, itn != 0, samples);
    }
    case kStart: {
        const std::uint32_t language = body.u32();
        if (!body.done()) _exit(kProtocol);
        return backend.start(language);
    }
    case kPartial:
    case kFinish: {
        const std::vector<float> samples = body.samples();
        if (!body.done()) _exit(kProtocol);
        return request.header.type == kPartial ? backend.partial(samples) : backend.finish(samples);
    }
    default:
        _exit(kProtocol);
    }
}

}  // namespace

int reply_descriptor() { return g_reply; }

void serve(Backend& backend) {
    signal(SIGPIPE, SIG_IGN);
    const pid_t parent = getppid();
    g_reply = fcntl(STDOUT_FILENO, F_DUPFD_CLOEXEC, 3);
    const int null = open("/dev/null", O_WRONLY);
    if (g_reply < 0 || null < 0 || dup2(null, STDOUT_FILENO) < 0) _exit(kProtocol);
    if (null != STDOUT_FILENO) close(null);

    static Inbox inbox;
    std::thread(read_requests, &inbox, parent).detach();
    for (;;) {
        Request request;
        {
            std::unique_lock<std::mutex> lock(inbox.mutex);
            inbox.arrived.wait(lock, [] { return inbox.full; });
            request = std::move(inbox.request);
            inbox.full = false;
        }
        Result result;
        try {
            result = handle(backend, request);
        } catch (const std::exception& e) {  // out of memory and the like
            result = Result{false, {}, e.what()};
        }
        Writer body;
        body.u8(result.ok ? 1 : 0);
        body.string(result.text);
        body.string(result.error);
        if (body.data.size() > kMaxReplyBody) {
            body = Writer();
            body.u8(0);
            body.string({});
            body.string("the text is too long");
        }
        const Header header = make_header(static_cast<std::uint16_t>(request.header.type | kReply),
                                          request.header.id, body.data.size());
        write_exact(&header, sizeof(header));
        write_exact(body.data.data(), body.data.size());
    }
}

}  // namespace asr
}  // namespace zhiyi
