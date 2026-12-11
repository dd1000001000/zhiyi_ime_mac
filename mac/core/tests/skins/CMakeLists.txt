# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# The tests of user skins: management (import, remove, rename; archives are untrusted), the
# pictures and their crash guard, the loader of the running input method, the look the shell gets
# and the zhiyi-skin command. Made-up skins (data/skins/templates) in temporary folders; nothing
# is put into the Trash. Included by mac/core/CMakeLists.txt.

add_executable(mac_skin_test skin_test.cc)
target_link_libraries(mac_skin_test PRIVATE cxxime-skin-tool-lib cxxime-session miniz nlohmann_json)
target_include_directories(mac_skin_test PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/..
                           ${CMAKE_SOURCE_DIR}/shared/src)
target_compile_definitions(mac_skin_test PRIVATE ZHIYI_SOURCE_DATA="${CMAKE_SOURCE_DIR}/data")
# miniz.h defines static inline stand-ins for zlib's names.
target_compile_options(mac_skin_test PRIVATE -Wall -Wextra -Werror -Wno-unused-function
                       -Wno-unused-parameter -Wno-missing-field-initializers
                       -Wno-unused-lambda-capture)
add_test(NAME mac_skin_test COMMAND mac_skin_test)
set_tests_properties(mac_skin_test PROPERTIES TIMEOUT 120)
