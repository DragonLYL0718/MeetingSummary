cmake_minimum_required(VERSION 3.14...3.25)
project(installer_tests LANGUAGES CXX)

# Compile the real launcher as an older app without linking Flutter or adding
# any testing switches to the distributed runner.
add_executable(installer_test installer_test.cpp ../../windows/runner/updates.cpp)
target_compile_features(installer_test PRIVATE cxx_std_17)
target_compile_options(installer_test PRIVATE /W4 /WX /EHsc)
target_compile_definitions(installer_test PRIVATE NOMINMAX
  FLUTTER_VERSION_MAJOR=0 FLUTTER_VERSION_MINOR=0
  FLUTTER_VERSION_PATCH=0 FLUTTER_VERSION_BUILD=0)
target_include_directories(installer_test PRIVATE ../../windows/runner)
target_link_libraries(installer_test PRIVATE bcrypt version)
