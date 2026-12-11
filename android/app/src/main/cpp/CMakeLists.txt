cmake_minimum_required(VERSION 3.22.1)
project(nikxel_whisper C CXX)

set(CMAKE_C_STANDARD 11)
set(CMAKE_CXX_STANDARD 17)

# whisper.cpp does the transcription on the phone. Fetched at a pinned tag
# rather than copied into the repository.
# Keep this machine's folder names out of the built library (assert messages carry source paths).
add_compile_options("-ffile-prefix-map=$ENV{HOME}=.")

include(FetchContent)
set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
set(WHISPER_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
set(WHISPER_BUILD_TESTS OFF CACHE BOOL "" FORCE)
set(WHISPER_BUILD_SERVER OFF CACHE BOOL "" FORCE)
set(GGML_OPENMP OFF CACHE BOOL "" FORCE)
set(GGML_NATIVE OFF CACHE BOOL "" FORCE)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
FetchContent_Declare(whisper
    GIT_REPOSITORY https://github.com/ggml-org/whisper.cpp
    GIT_TAG v1.9.6
    GIT_SHALLOW TRUE)
FetchContent_MakeAvailable(whisper)

add_library(nikxel_whisper SHARED whisper_jni.cpp)
target_link_libraries(nikxel_whisper PRIVATE whisper log)
target_link_options(nikxel_whisper PRIVATE "-Wl,-z,max-page-size=16384")
