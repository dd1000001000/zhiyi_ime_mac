// Copyright (c) 2026 CxxIME Contributors. Apache License 2.0.

#ifndef CXXIME_DICTIONARY_MANIFEST_H_
#define CXXIME_DICTIONARY_MANIFEST_H_

#include <cstddef>
#include <cstdint>
#include <string>
#include <utility>
#include <vector>

namespace cxxime {

struct DictionaryManifestFile {
    std::string role;
    std::string path;
    std::string absolute_path;
    std::string sha256;
    uint64_t size = 0;
    bool required = true;
};

// Bundled includes older single-directory installations and developer data.
enum class HantPackStatus { kBundled, kMissing, kReady, kDamaged, kIncompatible };

struct DictionaryManifest {
    std::string manifest_path;
    std::string directory;
    std::string generation;
    std::vector<DictionaryManifestFile> files;
    HantPackStatus hant_pack = HantPackStatus::kBundled;
    std::string hant_pack_root;
    std::string hant_pack_marker;
    std::string hant_content_id;

    const DictionaryManifestFile* find_role(const std::string& role) const;
};

std::string dictionary_manifest_path_for_dict(const std::string& dict_path);
std::string dictionary_manifest_default_path();
// Check the optional package without publishing a new resource location.
// Includes the marker and the expected data files even before installation.
// Can run on the monitor thread before acquiring session locks.
std::vector<std::string> check_hant_pack(const std::string& manifest_path);
// Resolve a built-in Hant-only file such as a word-count list or n-gram.
// Call only for factory defaults. Custom paths and disabled models stay untouched.
std::string hant_resource_path(const std::string& relative, const std::string& bundled);

bool compute_file_sha256(const std::string& path, std::string& out, std::string* error = nullptr);
bool load_dictionary_manifest(const std::string& manifest_path,
                              DictionaryManifest& out,
                              std::string* error = nullptr);
bool validate_dictionary_manifest_files(const DictionaryManifest& manifest,
                                        const std::vector<std::string>& roles,
                                        std::string* error = nullptr);

// ---- Opening each file once (macOS) ------------------------------------------------------------
//
// validate_dictionary_manifest_files() checks the files BY PATH; whoever then opens them opens
// them by path again. Between the two a new generation of the dictionaries can be put in place
// (every file is replaced by a rename, the manifest last): the check passed on the old files and
// the open maps a new one, so the process would run on a mix of two generations that the manifest
// vouches for in neither. open_validated_dictionary_files() closes that gap: it opens each file
// of the roles ONCE, takes the size and the SHA-256 from that descriptor, and keeps the descriptor.
// Whatever is mapped from it afterwards is the very inode that was checked (a file that is
// replaced by a rename stays what it was for every descriptor that is open on it).
//
// How the engine gets at it without a change in every loader: ScopedVerifiedDictionaryFiles makes
// the set the current one of this thread, and MappedFile::open() (engine/src/mapped_file.cc) asks
// map_verified_dictionary_file() first. A path that is in the set is mapped from the descriptor of
// the set; any other path is opened by path as before. On Windows the files are checked by path,
// as before, the set stays empty and map_verified_dictionary_file() answers kNotPinned.
class VerifiedDictionaryFiles {
public:
    VerifiedDictionaryFiles() = default;
    ~VerifiedDictionaryFiles();
    VerifiedDictionaryFiles(const VerifiedDictionaryFiles&) = delete;
    VerifiedDictionaryFiles& operator=(const VerifiedDictionaryFiles&) = delete;
    VerifiedDictionaryFiles(VerifiedDictionaryFiles&& other) noexcept;
    VerifiedDictionaryFiles& operator=(VerifiedDictionaryFiles&& other) noexcept;

    bool has_path(const std::string& absolute_path) const;
    // A NEW read-only mapping of the file that was checked for `absolute_path` (the caller unmaps
    // it: zhiyi::platform::unmap_file, munmap). False when the path is not in the set or the file
    // is not what was checked (its size changed).
    bool map(const std::string& absolute_path, const void** data, std::size_t* size) const;
    std::size_t count() const { return entries_.size(); }
    void clear();

private:
    friend bool open_validated_dictionary_files(const DictionaryManifest&,
                                                const std::vector<std::string>&,
                                                VerifiedDictionaryFiles*, std::string*);
    struct Entry {
        std::string path;
        int descriptor = -1;
        std::uint64_t size = 0;
    };
    std::vector<Entry> entries_;
};

// validate_dictionary_manifest_files() on descriptors it keeps in `*out` (replaced; cleared on
// failure). The same checks and the same messages as the by-path function.
bool open_validated_dictionary_files(const DictionaryManifest& manifest,
                                     const std::vector<std::string>& roles,
                                     VerifiedDictionaryFiles* out,
                                     std::string* error = nullptr);

// The current set of this thread while it lives (scopes nest: the inner set is asked first, then
// the ones outside it). `files` must outlive the scope.
class ScopedVerifiedDictionaryFiles {
public:
    explicit ScopedVerifiedDictionaryFiles(const VerifiedDictionaryFiles* files);
    ~ScopedVerifiedDictionaryFiles();
    ScopedVerifiedDictionaryFiles(const ScopedVerifiedDictionaryFiles&) = delete;
    ScopedVerifiedDictionaryFiles& operator=(const ScopedVerifiedDictionaryFiles&) = delete;

private:
    const VerifiedDictionaryFiles* files_;
    const ScopedVerifiedDictionaryFiles* previous_;

public:
    const VerifiedDictionaryFiles* files() const { return files_; }
    const ScopedVerifiedDictionaryFiles* previous() const { return previous_; }
};

enum class VerifiedMap {
    kNotPinned, // no set of this thread knows the path: open it by path
    kMapped,    // *data / *size are a new mapping of the checked file
    kFailed,    // the path is in a set but the checked file cannot be mapped: do not open by path
};
VerifiedMap map_verified_dictionary_file(const std::string& absolute_path, const void** data,
                                         std::size_t* size);

} // namespace cxxime

#endif // CXXIME_DICTIONARY_MANIFEST_H_
