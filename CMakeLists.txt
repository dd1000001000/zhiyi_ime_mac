cmake_minimum_required(VERSION 3.15)

# The oldest macOS the port targets; must be set before project().
if(CMAKE_HOST_APPLE AND NOT CMAKE_OSX_DEPLOYMENT_TARGET)
    set(CMAKE_OSX_DEPLOYMENT_TARGET "14.0" CACHE STRING "Minimum macOS version" FORCE)
endif()

set_property(
    DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/VERSION"
)
file(STRINGS "${CMAKE_CURRENT_SOURCE_DIR}/VERSION" CXXIME_VERSION LIMIT_COUNT 1)
string(STRIP "${CXXIME_VERSION}" CXXIME_VERSION)
if(NOT CXXIME_VERSION MATCHES "^([0-9]+)\\.([0-9]+)\\.([0-9]+)(-[0-9A-Za-z.-]+)?$")
    message(FATAL_ERROR "VERSION must contain a valid semantic version")
endif()
set(CXXIME_VERSION_BASE "${CMAKE_MATCH_1}.${CMAKE_MATCH_2}.${CMAKE_MATCH_3}")

project(cxxime VERSION "${CXXIME_VERSION_BASE}" LANGUAGES C CXX)

set(CXXIME_GENERATED_INCLUDE_DIR "${CMAKE_BINARY_DIR}/generated/include")
file(MAKE_DIRECTORY "${CXXIME_GENERATED_INCLUDE_DIR}/cxxime")
configure_file(
    "${CMAKE_SOURCE_DIR}/cmake/version.h.in"
    "${CXXIME_GENERATED_INCLUDE_DIR}/cxxime/version.h"
    @ONLY
)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

option(CXXIME_BUILD_TESTS "Build tests" ON)
option(CXXIME_BUILD_TOOLS "Build development tools" ON)

# Data directory resolution:
#   Production (default): CXXIME_PRODUCTION_BUILD=ON  → <exe_dir>/data/
#   Development:          CXXIME_PRODUCTION_BUILD=OFF → ${CMAKE_SOURCE_DIR}/data/
option(CXXIME_PRODUCTION_BUILD "Build for production install" ON)

if(NOT CXXIME_PRODUCTION_BUILD)
    add_compile_definitions(CXXIME_DATA_DIR="${CMAKE_SOURCE_DIR}/data/")
endif()

# This repository builds on macOS only; cmake/ZhiyiMacos.cmake adds every target.
if(NOT APPLE)
    message(FATAL_ERROR "This repository builds on macOS only")
endif()
include(cmake/ZhiyiMacos.cmake)
