# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# zhiyi-plugin-guard (plugin_guard.c): <build>/plugin_guard/Helpers/zhiyi-plugin-guard, which
# packaging copies to the application's Contents/Helpers. Included by cmake/ZhiyiMacos.cmake.
add_executable(zhiyi-plugin-guard plugin_guard.c)
set_target_properties(zhiyi-plugin-guard PROPERTIES
    C_STANDARD 11
    RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/plugin_guard/Helpers")
target_compile_options(zhiyi-plugin-guard PRIVATE -Wall -Wextra -Werror)
