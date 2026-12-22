cmake_minimum_required(VERSION 3.21)
project(OpenSidePad VERSION 1.5.0 LANGUAGES CXX RC)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
# One exe that runs without the Visual C++ redistributable.
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")

add_library(host STATIC src/capture.cpp src/displays.cpp src/encoder.cpp src/host.cpp src/protocol.cpp src/touch.cpp)
target_compile_definitions(host PUBLIC UNICODE _UNICODE NOMINMAX WIN32_LEAN_AND_MEAN _WIN32_WINNT=0x0A00 WINVER=0x0A00)
target_compile_options(host PUBLIC /W4 /WX /utf-8 /permissive- /EHsc)
target_link_libraries(host PUBLIC bcrypt d3d11 dxgi iphlpapi mfplat mfuuid mf ole32 strmiids user32 windowsapp ws2_32 wmcodecdspuuid)

add_executable(OpenSidePad WIN32 src/main.cpp src/app.rc src/app.manifest)
target_link_libraries(OpenSidePad PRIVATE host comctl32 gdi32)

# The host without a window, for tests/e2e.py.
add_executable(headless tests/headless.cpp src/app.manifest)
target_link_libraries(headless PRIVATE host)

add_executable(protocol_test tests/protocol_test.cpp)
target_link_libraries(protocol_test PRIVATE host)
enable_testing()
add_test(NAME protocol COMMAND protocol_test)
