# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# cxxime-control-socket: the macOS transport of the control channel: the
# ControlServer, ControlClient, send_control_request and replace_user_config of ipc/include over
# a Unix domain socket. The sources are in ipc/src (control_socket_posix.*, control_server_posix.cc,
# control_client_posix.cc, and mcp_control.cc for zhiyi-mcp); the Windows pipe sources are in the Windows repository. Included by
# cmake/ZhiyiMacos.cmake. See README.md.

add_library(cxxime-control-socket STATIC
    ${CMAKE_SOURCE_DIR}/ipc/src/control_socket_posix.cc
    ${CMAKE_SOURCE_DIR}/ipc/src/control_server_posix.cc
    ${CMAKE_SOURCE_DIR}/ipc/src/control_client_posix.cc
    ${CMAKE_SOURCE_DIR}/ipc/src/mcp_control.cc
)
# The public headers are ipc/include/cxxime/control_server.h and control_client.h; ipc/src is public
# too, for control_socket_posix.h (the options and the framing helpers the tests use).
target_include_directories(cxxime-control-socket PUBLIC
    ${CMAKE_SOURCE_DIR}/ipc/include
    ${CMAKE_SOURCE_DIR}/ipc/src
)
target_link_libraries(cxxime-control-socket PUBLIC cxxime-ipc-protocol)
target_compile_options(cxxime-control-socket PRIVATE -Wall -Wextra -Werror)

if(CXXIME_BUILD_TESTS)
    # Real sockets in a temporary folder of their own (TMPDIR if it is short, else /private/tmp),
    # no dictionaries. Threads and processes: run it under TSan as well (scripts/mac_sanitize.sh).
    add_executable(control_socket_test tests/control_socket_test.cc)
    target_link_libraries(control_socket_test PRIVATE cxxime-control-socket)
    target_compile_options(control_socket_test PRIVATE -Wall -Wextra -Werror)
    add_test(NAME control_socket_test COMMAND control_socket_test)
    set_tests_properties(control_socket_test PROPERTIES TIMEOUT 600)
endif()
