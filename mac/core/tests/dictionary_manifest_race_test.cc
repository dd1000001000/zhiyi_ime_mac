// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The manifest and its dictionaries, when a new generation is put in place while they are being
// loaded (shared/include/cxxime/dictionary_manifest.h, "Opening each file once").
//
// A generation is replaced file by file (each by a rename: a new inode), the manifest last. A
// loader that validates the files by path and then opens them by path again can see the old
// manifest, an old file that passes the check, and then open a NEW file for another role: a mix
// that the manifest vouches for in neither generation. open_validated_dictionary_files() opens each
// file once and takes its size and SHA-256 from that descriptor; what is mapped from it is the very
// inode that was checked. The checks, on made-up files (no dictionary bundle, so it runs anywhere):
//
//  1. Control: validate by path, replace one file, open by path: the set is a mix (this is the
//     defect, and the test shows it can be seen).
//  2. Validate and open once, replace one file (and the next), map from the descriptors: all three
//     are the OLD generation, byte for byte; the paths hold the new files; the new files are what
//     a by-path open would have given.
//  3. The same errors, with the same words, as validate_dictionary_manifest_files for a file that is
//     missing, too short, or has other bytes; an optional file that is missing is fine; the set
//     is empty after a failure.
//  4. The scope the engine uses: a path of the set is mapped from the descriptor (old bytes) while
//     the path holds new bytes; other paths are "not pinned"; scopes nest.
//  5. A writer thread puts new generations in place (files first, the manifest last) while a reader
//     loads the manifest and opens and checks the files again and again: every set it gets is ONE
//     generation, the one of its manifest, each file with the hash the manifest says. A reader that
//     fails during a swap is fine ("either the old consistent set or the new one, never a mix").

#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <thread>
#include <vector>

#include <cxxime/dictionary_manifest.h>
#include <zhiyi/file.h>
#include <zhiyi/sha256.h>

#include "test_support.h"

namespace {

namespace platform = zhiyi::platform;

const char* const kRoles[] = {"pinyin_dict", "pinyin_idx", "pinyin_topn"};
const char* const kNames[] = {"pinyin.dict.bin", "pinyin.dict.idx", "pinyin.topn.bin"};
constexpr int kFiles = 3;

// The contents of file `index` in generation `generation`: a line that says which, then filler of
// a size that differs with both, so that a mix is seen in the size as well as in the bytes.
std::string contents_of(int generation, int index) {
    std::string text = "generation " + std::to_string(generation) + " file " + std::to_string(index) + "\n";
    const std::size_t size = 3000 + static_cast<std::size_t>(generation) * 37 + static_cast<std::size_t>(index) * 11;
    while (text.size() < size) text += "x";
    return text;
}

std::string manifest_text(int generation) {
    std::string text = "{\"schema\": 1, \"generation\": \"g" + std::to_string(generation) + "\", \"files\": [";
    for (int i = 0; i < kFiles; ++i) {
        const std::string body = contents_of(generation, i);
        text += std::string(i ? "," : "") + "{\"role\": \"" + kRoles[i] + "\", \"path\": \"" + kNames[i] +
                "\", \"sha256\": \"" + platform::sha256_hex(body) + "\", \"size\": " + std::to_string(body.size()) + "}";
    }
    return text + "]}";
}

bool write_file(const std::string& dir, int index, int generation) {
    return platform::write_file_atomically(dir + "/" + kNames[index], contents_of(generation, index));
}

// The files of the generation first, the manifest last: every one by a rename (new inode).
bool write_generation(const std::string& dir, int generation) {
    for (int i = 0; i < kFiles; ++i) {
        if (!write_file(dir, i, generation)) return false;
    }
    return platform::write_file_atomically(dir + "/dictionary_manifest.json", manifest_text(generation));
}

std::vector<std::string> roles() { return {kRoles[0], kRoles[1], kRoles[2]}; }

bool load(const std::string& dir, cxxime::DictionaryManifest* manifest) {
    return cxxime::load_dictionary_manifest(dir + "/dictionary_manifest.json", *manifest);
}

std::string hash_of(const void* data, std::size_t size) {
    return platform::sha256_hex(std::string_view(static_cast<const char*>(data), size));
}

// The generation number written in the first line of a mapped file, or -1.
int generation_in(const void* data, std::size_t size) {
    const std::string text(static_cast<const char*>(data), std::min<std::size_t>(size, 32));
    int generation = -1;
    return std::sscanf(text.c_str(), "generation %d", &generation) == 1 ? generation : -1;
}

// Maps every file of the set; `regions` get what was mapped (to unmap).
struct Mapped {
    const void* data = nullptr;
    std::size_t size = 0;
};

void unmap(Mapped& region) {
    platform::MappedRegion mapped{region.data, region.size};
    platform::unmap_file(&mapped);
    region = Mapped{};
}

// ---------------------------------------------------------------------------------------------

void test_control_validate_by_path_then_open_by_path_gives_a_mix(const std::string& dir) {
    CHECK(write_generation(dir, 1));
    cxxime::DictionaryManifest manifest;
    CHECK(load(dir, &manifest));
    std::string error;
    CHECK(cxxime::validate_dictionary_manifest_files(manifest, roles(), &error));
    // A new generation arrives between the check and the open (the manifest in memory is the old one).
    CHECK(write_file(dir, 1, 2));
    int old_ones = 0, other_ones = 0;
    for (int i = 0; i < kFiles; ++i) {
        const auto* entry = manifest.find_role(kRoles[i]);
        platform::MappedRegion region;
        CHECK(entry && platform::map_file_read_only(entry->absolute_path, &region));
        if (hash_of(region.data, region.size) == entry->sha256) ++old_ones; else ++other_ones;
        platform::unmap_file(&region);
    }
    std::printf("control: opened by path after the check: %d files of the manifest, %d of another generation\n",
                old_ones, other_ones);
    CHECK(old_ones == 2 && other_ones == 1);  // the mix: this is what the descriptors prevent
}

void test_validate_and_open_once_then_replace(const std::string& dir) {
    CHECK(write_generation(dir, 1));
    cxxime::DictionaryManifest manifest;
    CHECK(load(dir, &manifest));
    cxxime::VerifiedDictionaryFiles verified;
    std::string error;
    CHECK(cxxime::open_validated_dictionary_files(manifest, roles(), &verified, &error));
    CHECK(error.empty());
    CHECK(verified.count() == kFiles);
    // The same moment as the control: two of the three files are replaced.
    CHECK(write_file(dir, 1, 2));
    CHECK(write_file(dir, 2, 2));
    for (int i = 0; i < kFiles; ++i) {
        const auto* entry = manifest.find_role(kRoles[i]);
        CHECK(entry && verified.has_path(entry->absolute_path));
        Mapped region;
        CHECK(entry && verified.map(entry->absolute_path, &region.data, &region.size));
        CHECK(region.size == contents_of(1, i).size());
        CHECK(region.data && hash_of(region.data, region.size) == entry->sha256);
        CHECK(region.data && generation_in(region.data, region.size) == 1);
        unmap(region);
        // ... while the path itself holds the new file for the replaced ones.
        std::string now;
        CHECK(platform::read_file(entry->absolute_path, 1 << 20, &now));
        CHECK((i == 0) == (platform::sha256_hex(now) == entry->sha256));
    }
    // Mapped twice, and after the file is gone altogether: still the checked inode.
    Mapped again;
    const auto* first = manifest.find_role(kRoles[0]);
    CHECK(first && ::unlink(first->absolute_path.c_str()) == 0);
    CHECK(first && verified.map(first->absolute_path, &again.data, &again.size));
    CHECK(again.data && generation_in(again.data, again.size) == 1);
    unmap(again);
    // After the descriptors are closed nothing is left to map.
    verified.clear();
    CHECK(verified.count() == 0 && !verified.map(first ? first->absolute_path : "", &again.data, &again.size));
}

void test_same_errors_as_the_path_check(const std::string& dir) {
    CHECK(write_generation(dir, 1));
    cxxime::DictionaryManifest manifest;
    CHECK(load(dir, &manifest));

    auto both = [&](const char* what, bool expected_ok, const char* expected_text) {
        std::string by_path_error, by_fd_error;
        cxxime::VerifiedDictionaryFiles verified;
        const bool by_path = cxxime::validate_dictionary_manifest_files(manifest, roles(), &by_path_error);
        const bool by_fd = cxxime::open_validated_dictionary_files(manifest, roles(), &verified, &by_fd_error);
        if (by_path != expected_ok || by_fd != expected_ok || by_path_error != by_fd_error ||
            (expected_text[0] && by_fd_error.find(expected_text) == std::string::npos) ||
            (!expected_ok && verified.count() != 0)) {
            std::printf("%s: by path %d \"%s\", by descriptor %d \"%s\" (set %zu)\n", what, by_path,
                        by_path_error.c_str(), by_fd, by_fd_error.c_str(), verified.count());
            CHECK(false);
        }
    };
    both("intact", true, "");
    // Other bytes of the same size.
    std::string other = contents_of(1, 2);
    other[other.size() - 1] = 'y';
    CHECK(platform::write_file_atomically(dir + "/" + kNames[2], other));
    both("other bytes", false, "manifest hash mismatch: pinyin.topn.bin");
    // A shorter file.
    CHECK(platform::write_file_atomically(dir + "/" + kNames[2], other.substr(0, other.size() - 5)));
    both("shorter", false, "manifest size mismatch: pinyin.topn.bin");
    // No file.
    CHECK(::unlink((dir + "/" + kNames[2]).c_str()) == 0);
    both("missing", false, "manifest file not found: pinyin.topn.bin");
    // A folder in the place of the file.
    CHECK(::mkdir((dir + "/" + kNames[2]).c_str(), 0700) == 0);
    both("folder", false, "manifest file not found: pinyin.topn.bin");
    CHECK(::rmdir((dir + "/" + kNames[2]).c_str()) == 0);
    CHECK(write_file(dir, 2, 1));
    both("restored", true, "");
    // A role that the manifest does not have, and one that is optional.
    cxxime::VerifiedDictionaryFiles verified;
    std::string error;
    CHECK(!cxxime::open_validated_dictionary_files(manifest, {"nothing"}, &verified, &error) &&
          error == "manifest missing nothing");
    manifest.files[2].required = false;
    CHECK(::unlink(manifest.files[2].absolute_path.c_str()) == 0);
    CHECK(!cxxime::open_validated_dictionary_files(manifest, roles(), &verified, &error) &&
          error == "manifest required role marked optional: pinyin_topn");
    // An optional file that is missing is fine when its role is not asked for by name... and the
    // set then has the other two.
    CHECK(cxxime::open_validated_dictionary_files(manifest, {kRoles[0], kRoles[1]}, &verified, &error) &&
          verified.count() == 2);
}

void test_scope_of_the_engine(const std::string& dir) {
    CHECK(write_generation(dir, 1));
    cxxime::DictionaryManifest manifest;
    CHECK(load(dir, &manifest));
    cxxime::VerifiedDictionaryFiles outer, inner;
    CHECK(cxxime::open_validated_dictionary_files(manifest, {kRoles[0], kRoles[1]}, &outer));
    CHECK(cxxime::open_validated_dictionary_files(manifest, {kRoles[2]}, &inner));
    const std::string path0 = manifest.find_role(kRoles[0])->absolute_path;
    const std::string path2 = manifest.find_role(kRoles[2])->absolute_path;

    const void* data = nullptr;
    std::size_t size = 0;
    // No scope: every path is opened by path.
    CHECK(cxxime::map_verified_dictionary_file(path0, &data, &size) == cxxime::VerifiedMap::kNotPinned);
    CHECK(write_generation(dir, 2));  // the path holds the new generation from here on
    {
        cxxime::ScopedVerifiedDictionaryFiles outer_scope(&outer);
        CHECK(cxxime::map_verified_dictionary_file(path0, &data, &size) == cxxime::VerifiedMap::kMapped);
        CHECK(data && generation_in(data, size) == 1 && size == contents_of(1, 0).size());
        platform::MappedRegion region{data, size};
        platform::unmap_file(&region);
        // A path that is not in the set is not the set's business.
        CHECK(cxxime::map_verified_dictionary_file(path2, &data, &size) == cxxime::VerifiedMap::kNotPinned);
        CHECK(cxxime::map_verified_dictionary_file(dir + "/other.bin", &data, &size) == cxxime::VerifiedMap::kNotPinned);
        {
            cxxime::ScopedVerifiedDictionaryFiles inner_scope(&inner);
            CHECK(cxxime::map_verified_dictionary_file(path2, &data, &size) == cxxime::VerifiedMap::kMapped);
            CHECK(data && generation_in(data, size) == 1);
            region = platform::MappedRegion{data, size};
            platform::unmap_file(&region);
            // the outer set is still asked
            CHECK(cxxime::map_verified_dictionary_file(path0, &data, &size) == cxxime::VerifiedMap::kMapped);
            region = platform::MappedRegion{data, size};
            platform::unmap_file(&region);
        }
        CHECK(cxxime::map_verified_dictionary_file(path2, &data, &size) == cxxime::VerifiedMap::kNotPinned);
    }
    CHECK(cxxime::map_verified_dictionary_file(path0, &data, &size) == cxxime::VerifiedMap::kNotPinned);
    // The scope is per thread.
    cxxime::ScopedVerifiedDictionaryFiles here(&outer);
    cxxime::VerifiedMap other_thread = cxxime::VerifiedMap::kMapped;
    std::thread([&] {
        const void* d = nullptr;
        std::size_t s = 0;
        other_thread = cxxime::map_verified_dictionary_file(path0, &d, &s);
    }).join();
    CHECK(other_thread == cxxime::VerifiedMap::kNotPinned);
}

// A file that is shortened IN PLACE under a descriptor (which no writer of the product does) is
// not mapped, and the answer is "failed", not "open it by path".
void test_a_file_shortened_in_place_is_not_mapped(const std::string& dir) {
    CHECK(write_generation(dir, 1));
    cxxime::DictionaryManifest manifest;
    CHECK(load(dir, &manifest));
    cxxime::VerifiedDictionaryFiles verified;
    CHECK(cxxime::open_validated_dictionary_files(manifest, roles(), &verified));
    const std::string path = manifest.find_role(kRoles[0])->absolute_path;
    CHECK(::truncate(path.c_str(), 10) == 0);
    cxxime::ScopedVerifiedDictionaryFiles scope(&verified);
    const void* data = nullptr;
    std::size_t size = 0;
    CHECK(cxxime::map_verified_dictionary_file(path, &data, &size) == cxxime::VerifiedMap::kFailed);
    CHECK(!verified.map(path, &data, &size));
}

void test_generations_swapped_while_loading(const std::string& dir) {
    CHECK(write_generation(dir, 1));
    std::atomic<bool> done{false};
    std::atomic<int> written{1};
    std::thread writer([&] {
        for (int generation = 2; generation <= 400; ++generation) {
            if (!write_generation(dir, generation)) CHECK(false);
            written = generation;
        }
        done = true;
    });
    int opened = 0, refused = 0, mixed = 0, loops = 0, legacy_opened = 0, legacy_mixed = 0;
    std::vector<int> seen;
    while (!done || loops < 20) {
        ++loops;
        cxxime::DictionaryManifest manifest;
        if (!load(dir, &manifest)) { ++refused; continue; }
        // For comparison only (not asserted: it depends on the timing): the old way, validate by
        // path and map by path, and how often that gave files that the manifest does not vouch for.
        if (cxxime::validate_dictionary_manifest_files(manifest, roles())) {
            ++legacy_opened;
            for (int i = 0; i < kFiles; ++i) {
                const auto* entry = manifest.find_role(kRoles[i]);
                platform::MappedRegion region;
                if (!entry || !platform::map_file_read_only(entry->absolute_path, &region)) { ++legacy_mixed; break; }
                const bool same = hash_of(region.data, region.size) == entry->sha256;
                platform::unmap_file(&region);
                if (!same) { ++legacy_mixed; break; }
            }
        }
        cxxime::VerifiedDictionaryFiles verified;
        if (!cxxime::open_validated_dictionary_files(manifest, roles(), &verified)) { ++refused; continue; }
        ++opened;
        // The set is the generation of its manifest, every file with the hash the manifest says.
        int generation = -2;
        std::sscanf(manifest.generation.c_str(), "g%d", &generation);
        bool consistent = true;
        for (int i = 0; i < kFiles; ++i) {
            const auto* entry = manifest.find_role(kRoles[i]);
            Mapped region;
            if (!entry || !verified.map(entry->absolute_path, &region.data, &region.size)) { consistent = false; continue; }
            if (hash_of(region.data, region.size) != entry->sha256 ||
                generation_in(region.data, region.size) != generation) consistent = false;
            unmap(region);
        }
        if (!consistent) ++mixed;
    }
    writer.join();
    std::printf("swapped while loading: %d sets opened, %d refused during a swap, %d mixed (%d loops, %d generations)\n",
                opened, refused, mixed, loops, written.load());
    std::printf("  for comparison, validate by path then map by path: %d sets passed the check, %d of them were not what the manifest vouches for\n",
                legacy_opened, legacy_mixed);
    CHECK(mixed == 0);
    // How many sets a reader gets WHILE the writer rewrites is timing: the writer has no pause, a
    // set is complete only between the manifest of one generation and the first file of the next,
    // and a slow reader (a sanitizer build) may never be inside that gap. So "opened > 0" is not
    // asserted on the race; the liveness check is made on the quiet directory after the writer.
    cxxime::DictionaryManifest final_manifest;
    cxxime::VerifiedDictionaryFiles final_verified;
    CHECK(load(dir, &final_manifest));
    CHECK(cxxime::open_validated_dictionary_files(final_manifest, roles(), &final_verified));
    CHECK(final_manifest.generation == "g" + std::to_string(written.load()));
}

} // namespace

int main() {
    const std::string root = test_support::make_temp_dir("zhiyi-manifest-race");
    auto fresh = [&](const char* name) {
        const std::string dir = root + "/" + name;
        CHECK(platform::create_directories(dir));
        return dir;
    };
    test_control_validate_by_path_then_open_by_path_gives_a_mix(fresh("control"));
    test_validate_and_open_once_then_replace(fresh("once"));
    test_same_errors_as_the_path_check(fresh("errors"));
    test_scope_of_the_engine(fresh("scope"));
    test_a_file_shortened_in_place_is_not_mapped(fresh("inplace"));
    test_generations_swapped_while_loading(fresh("swap"));
    test_support::remove_tree(root);
    if (test_support::failures().load() != 0) {
        std::printf("%d CHECK(s) failed\n", test_support::failures().load());
        return 1;
    }
    std::printf("dictionary_manifest_race_test: all checks passed\n");
    return 0;
}
