// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// ContinuationWorker and NextWordsWorker (server/src/continuation_worker.*, next_words_worker.*)
// on their own, with no dictionaries and no model: what a submit replaces, what runs when, what
// stop() waits for and drops, and that nothing is reported after stop() has returned, however
// the submits and the stop interleave. Run it under ThreadSanitizer too (platform/README.md):
// the stress tests are written for it.
//
// Nothing here is timed against the wall clock to pass, except lower bounds that the code
// guarantees (a job does not start before its delay) and "this call is still blocked" checks that
// can only miss a bug, never invent one. Every wait has a limit, and a watchdog ends the process
// when the whole test hangs.

#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <cstdio>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <random>
#include <string>
#include <thread>
#include <vector>

#include <cxxime/engine_runtime.h>

#include "continuation_worker.h"
#include "fake_laya_rerank.h"  // only for the layout of cxxime::ContinuationWork
#include "next_words_worker.h"
#include "test_support.h"
#include "watchdog.h"

namespace {

using namespace std::chrono_literals;
using Clock = std::chrono::steady_clock;

// An EngineRuntimeState needs dictionaries; the workers only pass the pointer on, so a block of
// the right size and alignment stands in for it. Nothing reads it.
struct alignas(cxxime::EngineRuntimeState) RuntimeSlot {
    unsigned char bytes[sizeof(cxxime::EngineRuntimeState)];
};

std::shared_ptr<const cxxime::EngineRuntimeState> make_runtime() {
    auto slot = std::make_shared<RuntimeSlot>();
    const cxxime::EngineRuntimeState* pointer =
        reinterpret_cast<const cxxime::EngineRuntimeState*>(slot.get());
    return std::shared_ptr<const cxxime::EngineRuntimeState>(slot, pointer);
}

// The work carries what the test wants to see in the compute function: `context` is its label.
std::shared_ptr<const cxxime::ContinuationWork> make_work(const std::string& label) {
    auto work = std::make_shared<cxxime::ContinuationWork>();
    work->context = label;
    return work;
}

// Holds a compute function until the test lets it go.
class Gate {
public:
    void arrive_and_wait() {
        std::unique_lock<std::mutex> lock(mutex_);
        arrived_ = true;
        signal_.notify_all();
        signal_.wait(lock, [&] { return open_; });
    }
    bool wait_arrived(int milliseconds = 10000) {
        std::unique_lock<std::mutex> lock(mutex_);
        return signal_.wait_for(lock, std::chrono::milliseconds(milliseconds), [&] { return arrived_; });
    }
    void open() {
        std::lock_guard<std::mutex> lock(mutex_);
        open_ = true;
        signal_.notify_all();
    }

private:
    std::mutex mutex_;
    std::condition_variable signal_;
    bool arrived_ = false;
    bool open_ = false;
};

bool wait_true(const std::function<bool()>& condition, int milliseconds = 10000) {
    const auto deadline = Clock::now() + std::chrono::milliseconds(milliseconds);
    while (Clock::now() < deadline) {
        if (condition()) return true;
        std::this_thread::sleep_for(1ms);
    }
    return condition();
}

// A list that a test thread can wait on.
template <typename T>
class Log {
public:
    void add(T value) {
        std::lock_guard<std::mutex> lock(mutex_);
        items_.push_back(std::move(value));
        signal_.notify_all();
    }
    bool wait_size(std::size_t size, int milliseconds = 10000) {
        std::unique_lock<std::mutex> lock(mutex_);
        return signal_.wait_for(lock, std::chrono::milliseconds(milliseconds),
                                [&] { return items_.size() >= size; });
    }
    std::vector<T> items() {
        std::lock_guard<std::mutex> lock(mutex_);
        return items_;
    }
    std::size_t size() {
        std::lock_guard<std::mutex> lock(mutex_);
        return items_.size();
    }

private:
    std::mutex mutex_;
    std::condition_variable signal_;
    std::vector<T> items_;
};

constexpr int kStressRounds =
#if defined(__has_feature)
#if __has_feature(address_sanitizer) || __has_feature(thread_sanitizer)
    80;
#else
    300;
#endif
#else
    300;
#endif

// ---------------------------------------------------------------------------------------------
// ContinuationWorker

void test_continuation_delivers_on_its_own_thread() {
    Log<std::string> events;
    std::atomic<const cxxime::ContinuationWork*> seen_work{nullptr};
    std::atomic<const cxxime::EngineRuntimeState*> seen_runtime{nullptr};
    std::atomic<std::thread::id> compute_thread{std::thread::id()};
    std::atomic<std::thread::id> done_thread{std::thread::id()};
    ContinuationWorker worker(
        [&](const cxxime::ContinuationWork& work, const cxxime::EngineRuntimeState& runtime,
            const ContinuationWorker::Stale&, bool) {
            seen_work = &work;
            seen_runtime = &runtime;
            compute_thread = std::this_thread::get_id();
            events.add("compute");
            return true;
        },
        [&](std::uint32_t session, const std::string& key) {
            done_thread = std::this_thread::get_id();
            events.add("done " + std::to_string(session) + " " + key);
        });
    const auto work = make_work("a");
    const auto runtime = make_runtime();
    worker.submit(7, "key-1", work, runtime);
    CHECK(events.wait_size(2));
    const auto items = events.items();
    CHECK(items.size() == 2 && items[0] == "compute" && items[1] == "done 7 key-1");
    CHECK(seen_work.load() == work.get());
    CHECK(seen_runtime.load() == runtime.get());
    CHECK(compute_thread.load() != std::this_thread::get_id());
    CHECK(compute_thread.load() == done_thread.load());  // one worker thread does both
    worker.stop();
}

void test_continuation_waits_for_the_delay() {
    Log<Clock::time_point> computed;
    ContinuationWorker worker(
        [&](const cxxime::ContinuationWork&, const cxxime::EngineRuntimeState&,
            const ContinuationWorker::Stale&, bool) {
            computed.add(Clock::now());
            return true;
        },
        [](std::uint32_t, const std::string&) {});
    const auto work = make_work("a");
    const auto runtime = make_runtime();
    const auto before = Clock::now();
    worker.submit(1, "k", work, runtime, 150ms);
    CHECK(computed.wait_size(1));
    const auto items = computed.items();
    // The job is due 150 ms after the call: never earlier (it may be later on a busy machine).
    CHECK(!items.empty() && items[0] - before >= 150ms);
    worker.stop();
}

void test_continuation_replaces_what_waits_for_a_session() {
    Gate gate;
    Log<std::string> computed;
    Log<std::string> done;
    ContinuationWorker worker(
        [&](const cxxime::ContinuationWork& work, const cxxime::EngineRuntimeState&,
            const ContinuationWorker::Stale&, bool) {
            if (work.context == "gate") gate.arrive_and_wait();
            computed.add(work.context);
            return true;
        },
        [&](std::uint32_t session, const std::string& key) {
            done.add(std::to_string(session) + ":" + key);
        });
    const auto runtime = make_runtime();
    // The worker is busy with session 1; meanwhile session 2 composes 100 times, 3 once.
    worker.submit(1, "gate", make_work("gate"), runtime);
    CHECK(gate.wait_arrived());
    for (int i = 0; i < 100; ++i) {
        worker.submit(2, "k" + std::to_string(i), make_work("k" + std::to_string(i)), runtime);
    }
    worker.submit(3, "only", make_work("only"), runtime);
    gate.open();
    CHECK(done.wait_size(3));
    worker.stop();
    // Only the latest composition of session 2 was computed and reported; nothing else.
    std::vector<std::string> sorted = computed.items();
    std::sort(sorted.begin(), sorted.end());
    CHECK((sorted == std::vector<std::string>{"gate", "k99", "only"}));
    std::vector<std::string> reported = done.items();
    std::sort(reported.begin(), reported.end());
    CHECK((reported == std::vector<std::string>{"1:gate", "2:k99", "3:only"}));
}

void test_continuation_runs_the_earliest_due_first() {
    Gate gate;
    Log<std::string> computed;
    ContinuationWorker worker(
        [&](const cxxime::ContinuationWork& work, const cxxime::EngineRuntimeState&,
            const ContinuationWorker::Stale&, bool) {
            if (work.context == "gate") gate.arrive_and_wait();
            computed.add(work.context);
            return true;
        },
        [](std::uint32_t, const std::string&) {});
    const auto runtime = make_runtime();
    worker.submit(1, "gate", make_work("gate"), runtime);
    CHECK(gate.wait_arrived());
    const auto before = Clock::now();
    worker.submit(10, "late", make_work("late"), runtime, 400ms);
    worker.submit(11, "early", make_work("early"), runtime, 0ms);
    const bool conclusive = Clock::now() - before < 300ms;  // early is due before late for certain
    gate.open();
    CHECK(computed.wait_size(3));
    worker.stop();
    const auto items = computed.items();
    if (conclusive) CHECK((items == std::vector<std::string>{"gate", "early", "late"}));
    if (!conclusive) std::printf("  (the order check was skipped: the machine stalled)\n");
}

void test_continuation_a_failed_compute_reports_nothing_and_goes_on() {
    Log<std::string> computed;
    Log<std::string> done;
    ContinuationWorker worker(
        [&](const cxxime::ContinuationWork& work, const cxxime::EngineRuntimeState&,
            const ContinuationWorker::Stale&, bool) {
            computed.add(work.context);
            return work.context != "no model";  // the model is not ready for the first one
        },
        [&](std::uint32_t, const std::string& key) { done.add(key); });
    const auto runtime = make_runtime();
    worker.submit(1, "no model", make_work("no model"), runtime);
    worker.submit(2, "next", make_work("next"), runtime);
    CHECK(done.wait_size(1));
    worker.stop();
    CHECK((done.items() == std::vector<std::string>{"next"}));
    CHECK(computed.size() == 2);
}

void test_continuation_ignores_a_submit_without_work_or_runtime() {
    Log<std::string> computed;
    ContinuationWorker worker(
        [&](const cxxime::ContinuationWork& work, const cxxime::EngineRuntimeState&,
            const ContinuationWorker::Stale&, bool) {
            computed.add(work.context);
            return true;
        },
        [](std::uint32_t, const std::string&) {});
    worker.submit(1, "a", nullptr, make_runtime());
    worker.submit(1, "b", make_work("b"), nullptr);
    worker.submit(2, "ok", make_work("ok"), make_runtime());
    CHECK(computed.wait_size(1));
    worker.stop();
    CHECK((computed.items() == std::vector<std::string>{"ok"}));
}

void test_continuation_every_session_is_served_once() {
    Log<std::uint32_t> done;
    std::mutex mutex;
    std::map<std::uint32_t, int> counts;
    ContinuationWorker worker(
        [](const cxxime::ContinuationWork&, const cxxime::EngineRuntimeState&,
            const ContinuationWorker::Stale&, bool) { return true; },
        [&](std::uint32_t session, const std::string&) {
            std::lock_guard<std::mutex> lock(mutex);
            ++counts[session];
            done.add(session);
        });
    const auto runtime = make_runtime();
    constexpr int kSessions = 1000;
    for (int i = 1; i <= kSessions; ++i) {
        worker.submit(static_cast<std::uint32_t>(i), "k", make_work("k"), runtime);
    }
    CHECK(done.wait_size(kSessions));
    worker.stop();
    std::lock_guard<std::mutex> lock(mutex);
    CHECK(static_cast<int>(counts.size()) == kSessions);
    bool all_once = true;
    for (const auto& item : counts) all_once = all_once && item.second == 1;
    CHECK(all_once);
}

// stop() waits for the computation that runs, drops what waits, and reports nothing.
void test_continuation_stop_waits_for_the_running_job_and_drops_the_rest() {
    Gate gate;
    std::atomic<int> computes{0};
    std::atomic<int> reports{0};
    auto worker = std::make_unique<ContinuationWorker>(
        [&](const cxxime::ContinuationWork&, const cxxime::EngineRuntimeState&,
            const ContinuationWorker::Stale&, bool) {
            ++computes;
            gate.arrive_and_wait();
            return true;
        },
        [&](std::uint32_t, const std::string&) { ++reports; });
    const auto runtime = make_runtime();
    worker->submit(1, "running", make_work("running"), runtime);
    CHECK(gate.wait_arrived());
    worker->submit(2, "waiting", make_work("waiting"), runtime);
    std::atomic<bool> stopped{false};
    std::thread stopper([&] {
        worker->stop();
        stopped = true;
    });
    std::this_thread::sleep_for(50ms);
    CHECK(!stopped.load());  // it is waiting for the model call
    gate.open();
    stopper.join();
    CHECK(stopped.load());
    CHECK(computes.load() == 1);  // the waiting job was never computed
    CHECK(reports.load() == 0);   // and the finished one is not reported: it was stopped
}

// The destructor is stop(): the same wait.
void test_continuation_destroying_the_worker_waits_too() {
    Gate gate;
    std::atomic<int> reports{0};
    auto worker = std::make_unique<ContinuationWorker>(
        [&](const cxxime::ContinuationWork&, const cxxime::EngineRuntimeState&,
            const ContinuationWorker::Stale&, bool) {
            gate.arrive_and_wait();
            return true;
        },
        [&](std::uint32_t, const std::string&) { ++reports; });
    worker->submit(1, "running", make_work("running"), make_runtime());
    CHECK(gate.wait_arrived());
    std::atomic<bool> destroyed{false};
    std::thread destroyer([&] {
        worker.reset();
        destroyed = true;
    });
    std::this_thread::sleep_for(50ms);
    CHECK(!destroyed.load());
    gate.open();
    destroyer.join();
    CHECK(destroyed.load() && reports.load() == 0);
}

// What stop() drops, it lets go of: a waiting job holds the runtime (the dictionaries) and the
// work, and must not keep them until the worker object dies.
void test_continuation_stop_releases_what_it_dropped() {
    ContinuationWorker worker(
        [](const cxxime::ContinuationWork&, const cxxime::EngineRuntimeState&,
            const ContinuationWorker::Stale&, bool) { return true; },
        [](std::uint32_t, const std::string&) {});
    std::weak_ptr<const cxxime::EngineRuntimeState> weak_runtime;
    std::weak_ptr<const cxxime::ContinuationWork> weak_work;
    {
        auto runtime = make_runtime();
        auto work = make_work("a");
        weak_runtime = runtime;
        weak_work = work;
        worker.submit(1, "k", work, runtime, 60s);  // not due for a minute
        CHECK(!weak_runtime.expired());
    }
    CHECK(!weak_runtime.expired() && !weak_work.expired());  // the worker holds them
    worker.stop();
    CHECK(weak_runtime.expired());
    CHECK(weak_work.expired());
}

void test_continuation_submit_after_stop_is_ignored_and_holds_nothing() {
    std::atomic<int> computes{0};
    ContinuationWorker worker(
        [&](const cxxime::ContinuationWork&, const cxxime::EngineRuntimeState&,
            const ContinuationWorker::Stale&, bool) {
            ++computes;
            return true;
        },
        [](std::uint32_t, const std::string&) {});
    worker.stop();
    worker.stop();  // twice: nothing
    std::weak_ptr<const cxxime::EngineRuntimeState> weak_runtime;
    {
        auto runtime = make_runtime();
        weak_runtime = runtime;
        worker.submit(1, "k", make_work("a"), runtime);
    }
    CHECK(weak_runtime.expired());
    CHECK(computes.load() == 0);
}

// stop() while the worker waits for a job that is not due yet: the worker wakes to a map that is
// empty. (run() once handed the node's own time point to wait_until, which read it again after
// the wake: a use after free that only the address sanitizer sees.)
void test_continuation_stop_while_waiting_for_a_delayed_job() {
    for (int round = 0; round < 40; ++round) {
        ContinuationWorker worker(
            [](const cxxime::ContinuationWork&, const cxxime::EngineRuntimeState&,
                const ContinuationWorker::Stale&, bool) { return true; },
            [](std::uint32_t, const std::string&) { CHECK(false); });
        worker.submit(1, "later", make_work("later"), make_runtime(), 60s);
        worker.submit(2, "later too", make_work("later too"), make_runtime(), 90s);
        std::this_thread::sleep_for(3ms);  // the worker is in its timed wait (if it is not yet, it will be)
        worker.stop();
    }
}

// A newer composition for the session being waited for while the worker waits for it: the wait
// is for the new due time, and the old key is never computed.
void test_continuation_replacing_the_job_it_waits_for() {
    Log<std::string> computed;
    ContinuationWorker worker(
        [&](const cxxime::ContinuationWork& work, const cxxime::EngineRuntimeState&,
            const ContinuationWorker::Stale&, bool) {
            computed.add(work.context);
            return true;
        },
        [](std::uint32_t, const std::string&) {});
    const auto runtime = make_runtime();
    worker.submit(1, "old", make_work("old"), runtime, 60s);
    std::this_thread::sleep_for(3ms);
    worker.submit(1, "new", make_work("new"), runtime, 0ms);
    CHECK(computed.wait_size(1));
    worker.stop();
    CHECK((computed.items() == std::vector<std::string>{"new"}));
}

// A report may submit again (the session manager does not, but nothing forbids it): no lock of the
// worker is held while `done` runs.
void test_continuation_done_may_submit_again() {
    Log<std::string> done;
    ContinuationWorker* self = nullptr;
    ContinuationWorker worker(
        [](const cxxime::ContinuationWork&, const cxxime::EngineRuntimeState&,
            const ContinuationWorker::Stale&, bool) { return true; },
        [&](std::uint32_t session, const std::string& key) {
            done.add(key);
            if (key == "first") self->submit(session, "second", make_work("second"), make_runtime());
        });
    self = &worker;
    worker.submit(1, "first", make_work("first"), make_runtime());
    CHECK(done.wait_size(2));
    worker.stop();
    CHECK((done.items() == std::vector<std::string>{"first", "second"}));
}

// Submits from several threads race a stop() at a random moment. Whatever happens: the worker
// thread runs one callback at a time; for a session the keys reported only go forward (a
// replaced composition is never reported after a newer one); and nothing is reported once stop()
// has returned.
void test_continuation_stress_submits_against_stop() {
    std::mt19937 random(12345);
    for (int round = 0; round < kStressRounds; ++round) {
        constexpr int kProducers = 3;
        std::atomic<bool> stopped{false};
        std::atomic<int> in_callback{0};
        std::atomic<int> reports{0};
        std::mutex mutex;
        std::map<std::uint32_t, int> last_reported;
        ContinuationWorker worker(
            [&](const cxxime::ContinuationWork&, const cxxime::EngineRuntimeState&,
                const ContinuationWorker::Stale&, bool) {
                CHECK(in_callback.fetch_add(1) == 0);
                in_callback.fetch_sub(1);
                return true;
            },
            [&](std::uint32_t session, const std::string& key) {
                CHECK(in_callback.fetch_add(1) == 0);
                CHECK(!stopped.load());  // stop() has returned: nothing may be reported
                const int sequence = std::stoi(key);
                {
                    std::lock_guard<std::mutex> lock(mutex);
                    int& last = last_reported[session];
                    CHECK(sequence > last);
                    last = sequence;
                }
                ++reports;
                in_callback.fetch_sub(1);
            });
        std::atomic<bool> go{false};
        std::vector<std::thread> producers;
        for (int p = 0; p < kProducers; ++p) {
            producers.emplace_back([&, p] {
                while (!go.load()) std::this_thread::yield();
                const auto runtime = make_runtime();
                const auto work = make_work("w");
                for (int sequence = 1; sequence <= 60; ++sequence) {
                    // Two sessions per producer, each with its own increasing sequence.
                    worker.submit(static_cast<std::uint32_t>(p * 2 + 1 + sequence % 2),
                                  std::to_string(sequence), work, runtime,
                                  std::chrono::milliseconds(sequence % 3));
                    if (sequence % 8 == 0) std::this_thread::yield();
                }
            });
        }
        go = true;
        std::this_thread::sleep_for(std::chrono::microseconds(random() % 3000));
        worker.stop();
        stopped = true;
        for (auto& producer : producers) producer.join();
        // After stop() nothing more may arrive, whatever the producers still submit.
        const int at_stop = reports.load();
        std::this_thread::sleep_for(1ms);
        CHECK(reports.load() == at_stop);
    }
}

// ---------------------------------------------------------------------------------------------
// NextWordsWorker

NextWordsWorker::Request make_request(std::uint64_t generation, const std::string& context,
                                      const std::string& lang = "zh", std::size_t count = 3) {
    NextWordsWorker::Request request;
    request.generation = generation;
    request.context = context;
    request.lang = lang;
    request.count = count;
    request.runtime = make_runtime();
    return request;
}

struct NextDone {
    std::uint32_t session;
    std::uint64_t generation;
    std::vector<std::string> words;
};

void test_next_words_delivers_the_request_with_its_generation() {
    Log<NextDone> done;
    std::atomic<std::thread::id> compute_thread{std::thread::id()};
    NextWordsWorker::Request seen;
    std::mutex seen_mutex;
    NextWordsWorker worker(
        [&](const NextWordsWorker::Request& request) {
            compute_thread = std::this_thread::get_id();
            {
                std::lock_guard<std::mutex> lock(seen_mutex);
                seen = request;
            }
            return std::vector<std::string>{request.context + "1", request.context + "2"};
        },
        [&](std::uint32_t session, std::uint64_t generation, std::vector<std::string> words) {
            done.add({session, generation, std::move(words)});
        });
    NextWordsWorker::Request request = make_request(41, "ctx", "en", 5);
    const auto* runtime_pointer = request.runtime.get();
    worker.submit(9, std::move(request));
    CHECK(done.wait_size(1));
    worker.stop();
    const auto items = done.items();
    CHECK(items.size() == 1 && items[0].session == 9 && items[0].generation == 41);
    CHECK((items[0].words == std::vector<std::string>{"ctx1", "ctx2"}));
    std::lock_guard<std::mutex> lock(seen_mutex);
    CHECK(seen.context == "ctx" && seen.lang == "en" && seen.count == 5);
    CHECK(seen.runtime.get() == runtime_pointer);
    CHECK(compute_thread.load() != std::this_thread::get_id());
}

void test_next_words_ignores_an_empty_request() {
    Log<std::string> computed;
    NextWordsWorker worker(
        [&](const NextWordsWorker::Request& request) {
            computed.add(request.context);
            return std::vector<std::string>{"w"};
        },
        [](std::uint32_t, std::uint64_t, std::vector<std::string>) {});
    NextWordsWorker::Request no_runtime = make_request(1, "no runtime");
    no_runtime.runtime = nullptr;
    worker.submit(1, std::move(no_runtime));
    NextWordsWorker::Request no_count = make_request(2, "no count", "zh", 0);
    worker.submit(1, std::move(no_count));
    worker.submit(2, make_request(3, "ok"));
    CHECK(computed.wait_size(1));
    worker.stop();
    CHECK((computed.items() == std::vector<std::string>{"ok"}));
}

// Windows 1.9.4: a late answer of the user's own model asks again for its place; the words of a later place wait on.
void test_next_words_of_an_earlier_place_replace_nothing() {
    Gate gate;
    Log<std::string> computed;
    NextWordsWorker worker(
        [&](const NextWordsWorker::Request& request) {
            if (request.context == "gate") gate.arrive_and_wait();
            computed.add(request.context);
            return std::vector<std::string>{"w"};
        },
        [](std::uint32_t, std::uint64_t, std::vector<std::string>) {});
    worker.submit(1, make_request(1, "gate"));
    CHECK(gate.wait_arrived());
    worker.submit(2, make_request(5, "later"));
    worker.submit(2, make_request(4, "earlier"));
    worker.submit(3, make_request(6, "first"));
    worker.submit(3, make_request(6, "same place"));  // the late answer is in this one
    gate.open();
    CHECK(computed.wait_size(3));
    worker.stop();
    CHECK((computed.items() == std::vector<std::string>{"gate", "later", "same place"}));
}

void test_next_words_replaces_what_waits_for_a_session() {
    Gate gate;
    Log<std::string> computed;
    Log<NextDone> done;
    NextWordsWorker worker(
        [&](const NextWordsWorker::Request& request) {
            if (request.context == "gate") gate.arrive_and_wait();
            computed.add(request.context);
            return std::vector<std::string>{request.context};
        },
        [&](std::uint32_t session, std::uint64_t generation, std::vector<std::string> words) {
            done.add({session, generation, std::move(words)});
        });
    worker.submit(1, make_request(1, "gate"));
    CHECK(gate.wait_arrived());
    for (std::uint64_t i = 1; i <= 50; ++i) {
        worker.submit(2, make_request(i, "g" + std::to_string(i)));
    }
    worker.submit(3, make_request(7, "other"));
    gate.open();
    CHECK(done.wait_size(3));
    worker.stop();
    std::vector<std::string> sorted = computed.items();
    std::sort(sorted.begin(), sorted.end());
    CHECK((sorted == std::vector<std::string>{"g50", "gate", "other"}));
    for (const NextDone& item : done.items()) {
        if (item.session == 2) CHECK(item.generation == 50);  // the generation of the request kept
    }
}

void test_next_words_empty_answer_is_still_reported() {
    // The worker does not judge the words: SessionManager::next_words_done drops an empty answer.
    Log<NextDone> done;
    NextWordsWorker worker(
        [](const NextWordsWorker::Request&) { return std::vector<std::string>(); },
        [&](std::uint32_t session, std::uint64_t generation, std::vector<std::string> words) {
            done.add({session, generation, std::move(words)});
        });
    worker.submit(4, make_request(2, "c"));
    CHECK(done.wait_size(1));
    worker.stop();
    CHECK(done.items()[0].words.empty() && done.items()[0].generation == 2);
}

// Which waiting session is served first: the one with the lowest id, not the one that asked
// first (the waiting jobs are a map keyed by session id). Written down as a behaviour, not as a
// wish: with a few sessions it only decides who sees the words first. When the worker serves the
// oldest request first, this test says so and is to be changed.
void test_next_words_waiting_sessions_are_served_by_session_id() {
    Gate gate;
    Log<NextDone> done;
    NextWordsWorker worker(
        [&](const NextWordsWorker::Request& request) {
            if (request.context == "gate") gate.arrive_and_wait();
            return std::vector<std::string>{request.context};
        },
        [&](std::uint32_t session, std::uint64_t generation, std::vector<std::string> words) {
            done.add({session, generation, std::move(words)});
        });
    worker.submit(1, make_request(1, "gate"));
    CHECK(gate.wait_arrived());
    for (std::uint32_t session : {9u, 3u, 7u, 5u}) worker.submit(session, make_request(1, "c"));
    gate.open();
    CHECK(done.wait_size(5));
    worker.stop();
    std::vector<std::uint32_t> order;
    for (const NextDone& item : done.items()) order.push_back(item.session);
    CHECK((order == std::vector<std::uint32_t>{1, 3, 5, 7, 9}));
}

void test_next_words_every_session_is_served_once() {
    Log<std::uint32_t> done;
    std::mutex mutex;
    std::map<std::uint32_t, int> counts;
    NextWordsWorker worker(
        [](const NextWordsWorker::Request&) { return std::vector<std::string>{"w"}; },
        [&](std::uint32_t session, std::uint64_t, std::vector<std::string>) {
            std::lock_guard<std::mutex> lock(mutex);
            ++counts[session];
            done.add(session);
        });
    constexpr int kSessions = 1000;
    for (int i = 1; i <= kSessions; ++i) {
        worker.submit(static_cast<std::uint32_t>(i), make_request(1, "c"));
    }
    CHECK(done.wait_size(kSessions));
    worker.stop();
    std::lock_guard<std::mutex> lock(mutex);
    CHECK(static_cast<int>(counts.size()) == kSessions);
    bool all_once = true;
    for (const auto& item : counts) all_once = all_once && item.second == 1;
    CHECK(all_once);
}

void test_next_words_stop_waits_for_the_running_job_and_drops_the_rest() {
    Gate gate;
    std::atomic<int> computes{0};
    std::atomic<int> reports{0};
    NextWordsWorker worker(
        [&](const NextWordsWorker::Request&) {
            ++computes;
            gate.arrive_and_wait();
            return std::vector<std::string>{"w"};
        },
        [&](std::uint32_t, std::uint64_t, std::vector<std::string>) { ++reports; });
    worker.submit(1, make_request(1, "running"));
    CHECK(gate.wait_arrived());
    worker.submit(2, make_request(1, "waiting"));
    std::atomic<bool> stopped{false};
    std::thread stopper([&] {
        worker.stop();
        stopped = true;
    });
    std::this_thread::sleep_for(50ms);
    CHECK(!stopped.load());
    gate.open();
    stopper.join();
    CHECK(stopped.load() && computes.load() == 1 && reports.load() == 0);
}

void test_next_words_stop_releases_what_it_dropped() {
    Gate gate;
    NextWordsWorker worker(
        [&](const NextWordsWorker::Request&) {
            gate.arrive_and_wait();
            return std::vector<std::string>{"w"};
        },
        [](std::uint32_t, std::uint64_t, std::vector<std::string>) {});
    worker.submit(1, make_request(1, "running"));
    CHECK(gate.wait_arrived());
    std::weak_ptr<const cxxime::EngineRuntimeState> weak_runtime;
    {
        NextWordsWorker::Request waiting = make_request(1, "waiting");
        weak_runtime = waiting.runtime;
        worker.submit(2, std::move(waiting));
    }
    CHECK(!weak_runtime.expired());  // queued behind the running one
    std::thread stopper([&] { worker.stop(); });
    // stop() clears the queue before it waits for the running job: wait for that, not for the end.
    CHECK(wait_true([&] { return weak_runtime.expired(); }));
    gate.open();
    stopper.join();
    CHECK(weak_runtime.expired());
}

void test_next_words_submit_after_stop_is_ignored_and_holds_nothing() {
    std::atomic<int> computes{0};
    NextWordsWorker worker(
        [&](const NextWordsWorker::Request&) {
            ++computes;
            return std::vector<std::string>{"w"};
        },
        [](std::uint32_t, std::uint64_t, std::vector<std::string>) {});
    worker.stop();
    worker.stop();
    std::weak_ptr<const cxxime::EngineRuntimeState> weak_runtime;
    {
        NextWordsWorker::Request request = make_request(1, "c");
        weak_runtime = request.runtime;
        worker.submit(1, std::move(request));
    }
    CHECK(weak_runtime.expired());
    CHECK(computes.load() == 0);
}

void test_next_words_done_may_submit_again() {
    Log<std::uint64_t> done;
    NextWordsWorker* self = nullptr;
    NextWordsWorker worker(
        [](const NextWordsWorker::Request&) { return std::vector<std::string>{"w"}; },
        [&](std::uint32_t session, std::uint64_t generation, std::vector<std::string>) {
            done.add(generation);
            if (generation == 1) self->submit(session, make_request(2, "again"));
        });
    self = &worker;
    worker.submit(1, make_request(1, "c"));
    CHECK(done.wait_size(2));
    worker.stop();
    CHECK((done.items() == std::vector<std::uint64_t>{1, 2}));
}

void test_next_words_stress_submits_against_stop() {
    std::mt19937 random(54321);
    for (int round = 0; round < kStressRounds; ++round) {
        constexpr int kProducers = 3;
        std::atomic<bool> stopped{false};
        std::atomic<int> in_callback{0};
        std::atomic<int> reports{0};
        std::mutex mutex;
        std::map<std::uint32_t, std::uint64_t> last_generation;
        NextWordsWorker worker(
            [&](const NextWordsWorker::Request&) {
                CHECK(in_callback.fetch_add(1) == 0);
                in_callback.fetch_sub(1);
                return std::vector<std::string>{"w"};
            },
            [&](std::uint32_t session, std::uint64_t generation, std::vector<std::string>) {
                CHECK(in_callback.fetch_add(1) == 0);
                CHECK(!stopped.load());
                {
                    std::lock_guard<std::mutex> lock(mutex);
                    std::uint64_t& last = last_generation[session];
                    CHECK(generation > last);  // a replaced request is never reported after a newer
                    last = generation;
                }
                ++reports;
                in_callback.fetch_sub(1);
            });
        std::atomic<bool> go{false};
        std::vector<std::thread> producers;
        for (int p = 0; p < kProducers; ++p) {
            producers.emplace_back([&, p] {
                while (!go.load()) std::this_thread::yield();
                for (std::uint64_t generation = 1; generation <= 60; ++generation) {
                    worker.submit(static_cast<std::uint32_t>(p + 1), make_request(generation, "c"));
                    if (generation % 8 == 0) std::this_thread::yield();
                }
            });
        }
        go = true;
        std::this_thread::sleep_for(std::chrono::microseconds(random() % 3000));
        worker.stop();
        stopped = true;
        for (auto& producer : producers) producer.join();
        const int at_stop = reports.load();
        std::this_thread::sleep_for(1ms);
        CHECK(reports.load() == at_stop);
    }
}

}  // namespace

int main() {
    test_support::start_watchdog(240, "worker_test");
    const std::vector<std::pair<const char*, std::function<void()>>> tests = {
        {"continuation: delivers on its thread", test_continuation_delivers_on_its_own_thread},
        {"continuation: waits for the delay", test_continuation_waits_for_the_delay},
        {"continuation: replaces per session", test_continuation_replaces_what_waits_for_a_session},
        {"continuation: earliest due first", test_continuation_runs_the_earliest_due_first},
        {"continuation: failed compute", test_continuation_a_failed_compute_reports_nothing_and_goes_on},
        {"continuation: empty submit", test_continuation_ignores_a_submit_without_work_or_runtime},
        {"continuation: every session once", test_continuation_every_session_is_served_once},
        {"continuation: stop waits, drops", test_continuation_stop_waits_for_the_running_job_and_drops_the_rest},
        {"continuation: destructor waits", test_continuation_destroying_the_worker_waits_too},
        {"continuation: stop releases", test_continuation_stop_releases_what_it_dropped},
        {"continuation: submit after stop", test_continuation_submit_after_stop_is_ignored_and_holds_nothing},
        {"continuation: stop in a timed wait", test_continuation_stop_while_waiting_for_a_delayed_job},
        {"continuation: replace while waiting", test_continuation_replacing_the_job_it_waits_for},
        {"continuation: done may submit", test_continuation_done_may_submit_again},
        {"continuation: stress vs stop", test_continuation_stress_submits_against_stop},
        {"next words: delivers", test_next_words_delivers_the_request_with_its_generation},
        {"next words: empty request", test_next_words_ignores_an_empty_request},
        {"next words: replaces per session", test_next_words_replaces_what_waits_for_a_session},
        {"next words: earlier place", test_next_words_of_an_earlier_place_replace_nothing},
        {"next words: empty answer reported", test_next_words_empty_answer_is_still_reported},
        {"next words: every session once", test_next_words_every_session_is_served_once},
        {"next words: served by session id", test_next_words_waiting_sessions_are_served_by_session_id},
        {"next words: stop waits, drops", test_next_words_stop_waits_for_the_running_job_and_drops_the_rest},
        {"next words: stop releases", test_next_words_stop_releases_what_it_dropped},
        {"next words: submit after stop", test_next_words_submit_after_stop_is_ignored_and_holds_nothing},
        {"next words: done may submit", test_next_words_done_may_submit_again},
        {"next words: stress vs stop", test_next_words_stress_submits_against_stop},
    };
    const char* only = std::getenv("ZHIYI_TEST_ONLY");
    for (const auto& [name, run] : tests) {
        if (only && *only && std::string(name).find(only) == std::string::npos) continue;
        const int before = test_support::failures().load();
        run();
        std::printf("%-40s %s\n", name, test_support::failures().load() == before ? "ok" : "FAILED");
    }
    if (test_support::failures().load() != 0) {
        std::printf("%d check(s) failed\n", test_support::failures().load());
        return 1;
    }
    std::printf("all worker checks passed\n");
    return 0;
}
