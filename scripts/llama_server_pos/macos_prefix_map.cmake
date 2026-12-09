# Zhiyi IME: the paths of the build machine stay out of the binary. build_macos.sh passes this file
# as CMAKE_PROJECT_INCLUDE: CMake quotes these options itself, so a space or another character the
# shell treats specially in a folder name stays part of the path (in CMAKE_C_FLAGS, one string on
# the compiler's command line, it does not).

# Included after every project() call; once, at the top, covers all the folders below.
if(CMAKE_CURRENT_SOURCE_DIR STREQUAL CMAKE_SOURCE_DIR)
    add_compile_options(
        "-ffile-prefix-map=${CMAKE_SOURCE_DIR}=llama.cpp"
        "-ffile-prefix-map=${CMAKE_BINARY_DIR}=build")
endif()
