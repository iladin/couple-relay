find_package(GTest QUIET)
if(NOT GTest_FOUND)
  FetchContent_Declare(googletest
    GIT_REPOSITORY https://github.com/google/googletest.git
    GIT_TAG v1.15.2 GIT_SHALLOW TRUE)
  set(INSTALL_GTEST OFF CACHE BOOL "" FORCE)
  FetchContent_MakeAvailable(googletest)
  add_library(GTest::gtest ALIAS gtest)
  add_library(GTest::gtest_main ALIAS gtest_main)
endif()
find_package(Threads REQUIRED)

# 1. pure logic: allowlist, traceparent, scrub_string
add_executable(test_core test_core.cpp)
target_link_libraries(test_core PRIVATE obs_core GTest::gtest_main)
add_test(NAME core COMMAND test_core)

# 2. Sentry event scrubbing (compiles the Sentry backend directly)
if(OBS_WITH_SENTRY)
  add_executable(test_sentry_scrub test_sentry_scrub.cpp ../src/backend_sentry.cpp)
  target_include_directories(test_sentry_scrub PRIVATE ../src)
  target_compile_definitions(test_sentry_scrub PRIVATE OBS_HAVE_SENTRY=1)
  target_link_libraries(test_sentry_scrub PRIVATE obs_core ${OBS_SENTRY_TARGET} GTest::gtest_main Threads::Threads)
  add_test(NAME sentry_scrub COMMAND test_sentry_scrub)
endif()

# 3. no-op guarantee (links the real shared library, env cleared in main)
add_executable(test_noop test_noop.cpp)
target_link_libraries(test_noop PRIVATE obs GTest::gtest)
add_test(NAME noop COMMAND test_noop)

add_executable(bench_noop bench_noop.cpp)
target_link_libraries(bench_noop PRIVATE obs)

# 4. end to end against the capture harness
add_executable(obs_driver obs_driver.cpp)
target_link_libraries(obs_driver PRIVATE obs)
add_executable(test_capture test_capture.cpp)
target_link_libraries(test_capture PRIVATE GTest::gtest_main Threads::Threads)
target_compile_definitions(test_capture PRIVATE
  DRIVER_PATH="$<TARGET_FILE:obs_driver>"
  SERVER_PATH="${CMAKE_CURRENT_SOURCE_DIR}/capture_server.py")
if(OBS_COBOL_EXAMPLE)
  target_compile_definitions(test_capture PRIVATE COBOL_EXAMPLE="${OBS_COBOL_EXAMPLE}")
  add_dependencies(test_capture call_obs)
endif()
add_test(NAME capture COMMAND test_capture)
set_tests_properties(capture PROPERTIES TIMEOUT 120)
