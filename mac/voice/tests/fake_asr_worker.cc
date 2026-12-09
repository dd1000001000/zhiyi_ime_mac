// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// zhiyi-asr-worker's loop (worker/worker_loop.cc, the real one) over a made-up recognizer, without
// ONNX Runtime. What it does is chosen by the test:
//  * at load, by the first file's name (fake_commands.h kLoad*); the second file is a folder for
//    the marks of the "once" cases;
//  * at load, also by a file beside the first one named kFolderLoadHang or kFolderLoadCrash
//    (for callers that choose the paths themselves);
//  * for a request with sound, by the first sample (fake_commands.h).
// Its answers describe what it was asked.

#include <fcntl.h>
#include <unistd.h>

#include <cstdio>
#include <string>
#include <vector>

#include "../asr_protocol.h"
#include "../worker/worker_loop.h"
#include "fake_commands.h"

namespace {

namespace asr = zhiyi::asr;

[[noreturn]] void hang() {
    for (;;) pause();
}

// True the first time for `name` in the folder.
bool first_time(const std::string& folder, const std::string& name) {
    const int fd = open((folder + "/" + name).c_str(), O_WRONLY | O_CREAT | O_EXCL, 0600);
    if (fd < 0) return false;
    close(fd);
    return true;
}

void send_raw(const void* data, std::size_t size) {
    if (write(asr::reply_descriptor(), data, size) < 0) _exit(9);
}

class Fake : public asr::Backend {
public:
    asr::Result load(std::uint32_t kind, int threads, int gpu_device,
                     const std::vector<std::string>& files) override {
        kind_ = kind;
        threads_ = threads;
        gpu_ = gpu_device;
        files_ = files;
        started_ = -1;
        const std::string what = files.empty() ? std::string() : files[0];
        const std::string folder = files.size() > 1 ? files[1] : std::string();
        if (what == fake::kLoadCrash) _exit(3);
        if (what == fake::kLoadHang) hang();
        if (what == fake::kLoadFail) return {false, {}, "made-up load error"};
        const std::string beside = what.substr(0, what.rfind('/') + 1);
        if (!beside.empty() && access((beside + fake::kFolderLoadHang).c_str(), F_OK) == 0) hang();
        if (!beside.empty() && access((beside + fake::kFolderLoadCrash).c_str(), F_OK) == 0) _exit(3);
        if (what == fake::kLoadCrashOnce && first_time(folder, "load-crash")) _exit(3);
        return {true, {}, {}};
    }

    asr::Result transcribe(std::uint32_t language, bool itn, const std::vector<float>& samples) override {
        return answer("transcribe", samples, " lang=" + std::to_string(language) + " itn=" + (itn ? "1" : "0"));
    }
    asr::Result start(std::uint32_t language) override {
        started_ = static_cast<int>(language);
        ++starts_;
        return {true, {}, {}};
    }
    asr::Result partial(const std::vector<float>& samples) override { return answer("partial", samples, ""); }
    asr::Result finish(const std::vector<float>& samples) override { return answer("finish", samples, ""); }

private:
    asr::Result answer(const char* operation, const std::vector<float>& samples, const std::string& more) {
        const int command = samples.empty() ? 0 : fake::command_of(samples[0]);
        const std::string folder = files_.size() > 1 ? files_[1] : std::string();
        // "once" commands: only while the mark is not there yet.
        const bool act = command < fake::kOnce || first_time(folder, "command-" + std::to_string(command));
        if (act) {
            switch (command % fake::kOnce) {
            case fake::kCrash:
                _exit(3);
            case fake::kHang:
                hang();
            case fake::kError:
                return {false, {}, "made-up model error"};
            case fake::kGarbage: {
                const char junk[] = "this is not a frame of the protocol";
                send_raw(junk, sizeof(junk));
                hang();
            }
            case fake::kHugeLength: {
                const asr::Header header = asr::make_header(asr::kTranscribe | asr::kReply, 0, 0xfffffff0u);
                send_raw(&header, sizeof(header));
                hang();
            }
            case fake::kTruncated: {
                const asr::Header header = asr::make_header(asr::kTranscribe | asr::kReply, 0, 100);
                send_raw(&header, sizeof(header));
                send_raw("only ten b", 10);
                _exit(0);
            }
            case fake::kWrongId:
            case fake::kBadBody:
                send_wrong(operation, command % fake::kOnce);
                hang();
            case fake::kStdoutNoise:
                std::printf("a library that prints to stdout\n");
                std::fflush(stdout);
                break;
            default:
                break;
            }
        }
        double sum = 0;
        for (float s : samples) sum += s;
        std::string files;
        for (const std::string& file : files_) files += "[" + file + "]";
        asr::Result result;
        result.ok = true;
        result.text = std::string(operation) + " pid=" + std::to_string(getpid()) +
                      " n=" + std::to_string(samples.size()) + " sum=" + std::to_string(static_cast<long long>(sum)) +
                      more + " started=" + std::to_string(started_) + " starts=" + std::to_string(starts_) +
                      " kind=" + std::to_string(kind_) + " threads=" + std::to_string(threads_) +
                      " gpu=" + std::to_string(gpu_) + " files=" + files;
        return result;
    }

    // A well formed header with the wrong id, or the right id (the proxy counts from 1 per worker)
    // with a body that is not a reply.
    void send_wrong(const std::string& operation, int what) {
        const std::uint16_t type = static_cast<std::uint16_t>(
            (operation == "transcribe" ? asr::kTranscribe
             : operation == "partial"  ? asr::kPartial
                                       : asr::kFinish) |
            asr::kReply);
        asr::Writer body;
        if (what == fake::kWrongId) {
            body.u8(1);
            body.string("an answer to another request");
            body.string({});
        } else {
            body.u8(1);
            body.u32(1000);  // a string longer than what follows
        }
        // load was request 1, and no start precedes these commands.
        const std::uint32_t id = what == fake::kWrongId ? 777 : 2;
        const asr::Header header = asr::make_header(type, id, body.data.size());
        send_raw(&header, sizeof(header));
        send_raw(body.data.data(), body.data.size());
    }

    std::uint32_t kind_ = 0;
    int threads_ = 0;
    int gpu_ = 0;
    std::vector<std::string> files_;
    int started_ = -1;
    int starts_ = 0;
};

}  // namespace

int main() {
    Fake fake;
    asr::serve(fake);
}
