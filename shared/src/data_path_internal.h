// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Between the sources of cxxime-shared; implemented outside Windows only (data_path.cc).
#ifndef CXXIME_SHARED_DATA_PATH_INTERNAL_H_
#define CXXIME_SHARED_DATA_PATH_INTERNAL_H_

#include <string>

namespace cxxime {
namespace internal {

// What set_user_data_dir() set, ending in '/'; empty when there is no override. The log
// directory follows it, so a test that moves the user data moves the logs with it.
std::string user_data_dir_override();

}  // namespace internal
}  // namespace cxxime

#endif  // CXXIME_SHARED_DATA_PATH_INTERNAL_H_
