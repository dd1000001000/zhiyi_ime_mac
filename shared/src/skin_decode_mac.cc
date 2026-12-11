// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

#include <cxxime/skin_decode.h>

#include <CoreGraphics/CoreGraphics.h>
#include <ImageIO/ImageIO.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <cerrno>
#include <cstdint>
#include <cstring>
#include <mutex>
#include <set>

#include <zhiyi/unicode.h>

// Recorded in the object file, so that every link of this static library gets the frameworks (the
// Swift link lines name their libraries by hand).
__asm__(".linker_option \"-framework\", \"ImageIO\"");
__asm__(".linker_option \"-framework\", \"CoreGraphics\"");
__asm__(".linker_option \"-framework\", \"CoreFoundation\"");

namespace cxxime {
namespace {

// The file the package was read from: a plain file (never through a link, no waiting on a pipe) of
// the same size and time.
bool read_image(const SkinImage& image, std::vector<std::uint8_t>* bytes) {
    if (image.file_size == 0 || image.file_size > kSkinMaxImageBytes) return false;
    const std::string path = zhiyi::platform::wide_to_utf8(image.file);
    if (path.empty() || path.find('\0') != std::string::npos) return false;
    const int file = ::open(path.c_str(), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (file < 0) return false;
    struct stat status {};
    bool ok = ::fstat(file, &status) == 0 && S_ISREG(status.st_mode) &&
              static_cast<std::uint64_t>(status.st_size) == image.file_size &&
              static_cast<std::uint64_t>(status.st_mtimespec.tv_sec) * 1000000000ULL +
                      static_cast<std::uint64_t>(status.st_mtimespec.tv_nsec) ==
                  image.write_time;
    if (ok) bytes->resize(static_cast<std::size_t>(image.file_size));
    for (std::size_t done = 0; ok && done < bytes->size();) {
        const ssize_t got = ::read(file, bytes->data() + done, bytes->size() - done);
        if (got < 0 && errno == EINTR) continue;
        if (got <= 0) ok = false;
        else done += static_cast<std::size_t>(got);
    }
    ::close(file);
    return ok;
}

template <typename T>
class Owned {
public:
    explicit Owned(T ref) : ref_(ref) {}
    ~Owned() {
        if (ref_) CFRelease(ref_);
    }
    Owned(const Owned&) = delete;
    Owned& operator=(const Owned&) = delete;
    T get() const { return ref_; }
    explicit operator bool() const { return ref_ != nullptr; }

private:
    T ref_;
};

// Every pixel of a 32-bit little-endian, alpha-first bitmap: the alpha is the fourth byte.
bool opaque(CGContextRef context, int width, int height) {
    const auto* pixels = static_cast<const std::uint8_t*>(CGBitmapContextGetData(context));
    if (!pixels) return false;
    const std::size_t row = CGBitmapContextGetBytesPerRow(context);
    for (std::size_t y = 0; y < static_cast<std::size_t>(height); ++y) {
        for (std::size_t x = 0; x < static_cast<std::size_t>(width); ++x) {
            if (pixels[y * row + x * 4 + 3] != 255) return false;
        }
    }
    return true;
}

bool decode_bytes(const std::vector<std::uint8_t>& bytes, const SkinImage& image) {
    const Owned<CFDataRef> data(CFDataCreateWithBytesNoCopy(
        kCFAllocatorDefault, bytes.data(), static_cast<CFIndex>(bytes.size()), kCFAllocatorNull));
    if (!data) return false;
    // The codec of the sniffed format only, never whatever the content or a name would pick.
    const CFStringRef type = image.jpeg ? CFSTR("public.jpeg") : CFSTR("public.png");
    const void* keys[] = {kCGImageSourceTypeIdentifierHint, kCGImageSourceShouldCache};
    const void* values[] = {type, kCFBooleanFalse};
    const Owned<CFDictionaryRef> options(CFDictionaryCreate(
        kCFAllocatorDefault, keys, values, 2, &kCFTypeDictionaryKeyCallBacks,
        &kCFTypeDictionaryValueCallBacks));
    if (!options) return false;
    const Owned<CGImageSourceRef> source(CGImageSourceCreateWithData(data.get(), options.get()));
    if (!source) return false;
    const CFStringRef found = CGImageSourceGetType(source.get());
    if (!found || !CFEqual(found, type)) return false;
    const Owned<CGImageRef> decoded(CGImageSourceCreateImageAtIndex(source.get(), 0, options.get()));
    if (!decoded) return false;
    // The package gives the size as shown; the file has the stored one.
    const bool turned = image.orientation >= 5 && image.orientation <= 8;
    const int width = turned ? image.height : image.width;
    const int height = turned ? image.width : image.height;
    if (width <= 0 || height <= 0 || width > kSkinMaxImageSide || height > kSkinMaxImageSide ||
        CGImageGetWidth(decoded.get()) != static_cast<std::size_t>(width) ||
        CGImageGetHeight(decoded.get()) != static_cast<std::size_t>(height)) {
        return false;
    }
    // Drawn once: ImageIO decodes the pixels only when they are asked for.
    const Owned<CGColorSpaceRef> colors(CGColorSpaceCreateWithName(kCGColorSpaceSRGB));
    if (!colors) return false;
    const Owned<CGContextRef> context(CGBitmapContextCreate(
        nullptr, static_cast<std::size_t>(width), static_cast<std::size_t>(height), 8, 0, colors.get(),
        static_cast<std::uint32_t>(kCGImageAlphaPremultipliedFirst) |
            static_cast<std::uint32_t>(kCGBitmapByteOrder32Little)));
    if (!context) return false;
    CGContextDrawImage(context.get(), CGRectMake(0, 0, width, height), decoded.get());
    if (CGImageSourceGetStatusAtIndex(source.get(), 0) != kCGImageStatusComplete) return false;
    // A JPEG has no alpha: a pixel of the cleared bitmap left see-through was never drawn. ImageIO
    // gives up like that, and still calls the image complete, on a file of very many scans.
    return !image.jpeg || opaque(context.get(), width, height);
}

// ---- the crash guard ----

struct Guard {
    std::mutex mutex;
    std::vector<std::string> active;  // the signatures being decoded or drawn
    std::string leftover;             // what an earlier run left in the file
    std::set<std::string> verified;   // signatures that prepare_skin_images got through
};

Guard& guard() {
    static Guard value;
    return value;
}

// The marker for as long as this lives (an exception is not a crash).
class MarkerScope {
public:
    MarkerScope(const std::string& path, const std::string& signature)
        : path_(path), signature_(signature) {
        enter_skin_marker(path_, signature_);
    }
    ~MarkerScope() { leave_skin_marker(path_, signature_); }
    MarkerScope(const MarkerScope&) = delete;
    MarkerScope& operator=(const MarkerScope&) = delete;

private:
    const std::string path_, signature_;
};

template <typename Visit>
void each_image(const SkinPackage& package, Visit visit) {
    for (const SkinCandidate* look : {&package.horizontal, &package.vertical}) {
        if (look->background_image) visit(look->background_image->image);
        if (look->highlight_image) visit(look->highlight_image->image);
        if (look->preedit_icon) visit(look->preedit_icon->image);
        for (const SkinDecoration& decoration : look->decorations) visit(decoration.image);
    }
}

}  // namespace

bool decode_skin_image(const SkinImage& image) {
    std::vector<std::uint8_t> bytes;
    try {
        // ImageIO draws a damaged file as far as it gets: the whole file is checked first.
        return read_image(image, &bytes) && check_skin_image(bytes.data(), bytes.size(), image.jpeg).ok &&
               decode_bytes(bytes, image);
    } catch (const std::exception&) {  // out of memory
        return false;
    }
}

std::vector<std::string> undecodable_skin_images(const SkinPackage& package) {
    std::vector<std::string> failed;
    std::set<std::wstring> seen;
    each_image(package, [&](const SkinImage& image) {
        if (seen.insert(image.file).second && !decode_skin_image(image)) failed.push_back(image.path);
    });
    return failed;
}

void enter_skin_marker(const std::string& marker_path, const std::string& signature) {
    if (marker_path.empty() || signature.empty()) return;
    Guard& state = guard();
    const std::lock_guard<std::mutex> lock(state.mutex);
    if (state.active.empty()) state.leftover = read_skin_loading_marker(marker_path);
    state.active.push_back(signature);
    write_skin_loading_marker(marker_path, signature);
}

void leave_skin_marker(const std::string& marker_path, const std::string& signature) {
    if (marker_path.empty() || signature.empty()) return;
    Guard& state = guard();
    const std::lock_guard<std::mutex> lock(state.mutex);
    const auto found = std::find(state.active.begin(), state.active.end(), signature);
    if (found == state.active.end()) return;
    state.active.erase(found);
    // A marker an earlier run left for other pictures stays.
    if (!state.active.empty()) {
        write_skin_loading_marker(marker_path, state.active.back());
    } else if (!state.leftover.empty() && state.leftover != signature) {
        write_skin_loading_marker(marker_path, state.leftover);
    } else {
        remove_skin_loading_marker(marker_path);
    }
}

bool prepare_skin_images(const SkinPackage& package, const std::string& marker_path,
                         std::string* error) {
    if (package.image_signature.empty()) return true;  // nothing to decode
    static std::mutex preparing;  // one preparation at a time
    const std::lock_guard<std::mutex> lock(preparing);
    bool verified = false;
    {
        const std::lock_guard<std::mutex> guard_lock(guard().mutex);
        verified = guard().verified.count(package.image_signature) != 0;
    }
    // A version that got through once is not guarded again (a crash now would not be its fault),
    // but it is still read: the files may have changed behind the same signature.
    std::vector<std::string> failed;
    if (verified) {
        failed = undecodable_skin_images(package);
    } else {
        const MarkerScope mark(marker_path, package.image_signature);
        failed = undecodable_skin_images(package);
    }
    if (!failed.empty()) {
        if (error) *error = failed.front();
        return false;
    }
    const std::lock_guard<std::mutex> guard_lock(guard().mutex);
    guard().verified.insert(package.image_signature);
    return true;
}

}  // namespace cxxime
