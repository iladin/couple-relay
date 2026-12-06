cmake_minimum_required(VERSION 3.20)
project(libobs VERSION 0.1.0 LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
  set(CMAKE_BUILD_TYPE Release)
endif()

# ---------------------------------------------------------------- options
option(OBS_FETCH_DEPS "Always FetchContent opentelemetry-cpp and sentry-native (OFF: try find_package first, fetch only if missing)" OFF)
option(OBS_WITH_OTEL   "Build the OpenTelemetry backend" ON)
option(OBS_WITH_SENTRY "Build the Sentry Native backend" ON)
option(OBS_BUILD_TESTS "Build GoogleTest suite and benchmark" ON)
option(OBS_BUILD_EXAMPLES "Build examples (COBOL example needs gcobol)" ON)
set(OBS_OTEL_TAG   "v1.30.0" CACHE STRING "opentelemetry-cpp tag used when fetching")
set(OBS_SENTRY_TAG "0.17.7"  CACHE STRING "sentry-native tag used when fetching")
set(OBS_SENTRY_TRANSPORT "curl" CACHE STRING "Sentry transport: curl or none")

include(FetchContent)
set(FETCHCONTENT_QUIET ON)

# ---------------------------------------------------------------- OpenTelemetry
set(OBS_OTEL_TARGETS "")
if(OBS_WITH_OTEL)
  set(_otel_found FALSE)
  if(NOT OBS_FETCH_DEPS)
    find_package(opentelemetry-cpp CONFIG QUIET)
    if(opentelemetry-cpp_FOUND)
      set(_otel_found TRUE)
      message(STATUS "obs: using system opentelemetry-cpp ${opentelemetry-cpp_VERSION}")
    endif()
  endif()
  if(_otel_found)
    set(OBS_OTEL_TARGETS
      opentelemetry-cpp::trace opentelemetry-cpp::otlp_http_exporter
      opentelemetry-cpp::otlp_file_exporter opentelemetry-cpp::resources)
  else()
    message(STATUS "obs: fetching opentelemetry-cpp ${OBS_OTEL_TAG}")
    set(BUILD_TESTING OFF CACHE BOOL "" FORCE)
    set(WITH_EXAMPLES OFF CACHE BOOL "" FORCE)
    set(WITH_BENCHMARK OFF CACHE BOOL "" FORCE)
    set(WITH_FUNC_TESTS OFF CACHE BOOL "" FORCE)
    set(WITH_OTLP_HTTP ON CACHE BOOL "" FORCE)
    set(WITH_OTLP_FILE ON CACHE BOOL "" FORCE)
    set(WITH_OTLP_GRPC OFF CACHE BOOL "" FORCE)
    set(WITH_PROMETHEUS OFF CACHE BOOL "" FORCE)
    set(WITH_ZIPKIN OFF CACHE BOOL "" FORCE)
    set(WITH_ELASTICSEARCH OFF CACHE BOOL "" FORCE)
    set(WITH_METRICS_PREVIEW OFF CACHE BOOL "" FORCE)
    set(WITH_LOGS_PREVIEW OFF CACHE BOOL "" FORCE)
    set(WITH_ABSEIL OFF CACHE BOOL "" FORCE)
    set(OPENTELEMETRY_INSTALL OFF CACHE BOOL "" FORCE)
    set(OPENTELEMETRY_INSTALL OFF CACHE BOOL "" FORCE)
    set(WITH_DEPRECATED_SDK_FACTORY OFF CACHE BOOL "" FORCE)
    set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
    FetchContent_Declare(opentelemetry-cpp
      GIT_REPOSITORY https://github.com/open-telemetry/opentelemetry-cpp.git
      GIT_TAG ${OBS_OTEL_TAG} GIT_SHALLOW TRUE GIT_SUBMODULES "")
    FetchContent_MakeAvailable(opentelemetry-cpp)
    set(OBS_OTEL_TARGETS
      opentelemetry_trace opentelemetry_exporter_otlp_http
      opentelemetry_exporter_otlp_file opentelemetry_resources)
  endif()
endif()

# ---------------------------------------------------------------- Sentry Native
set(OBS_SENTRY_TARGET "")
if(OBS_WITH_SENTRY)
  set(_sentry_found FALSE)
  if(NOT OBS_FETCH_DEPS)
    find_package(sentry CONFIG QUIET)
    if(sentry_FOUND)
      set(_sentry_found TRUE)
      message(STATUS "obs: using system sentry-native")
    endif()
  endif()
  if(_sentry_found)
    set(OBS_SENTRY_TARGET sentry::sentry)
  else()
    message(STATUS "obs: fetching sentry-native ${OBS_SENTRY_TAG}")
    set(SENTRY_BACKEND inproc CACHE STRING "" FORCE)       # no crashpad / breakpad
    set(SENTRY_TRANSPORT ${OBS_SENTRY_TRANSPORT} CACHE STRING "" FORCE)
    set(SENTRY_BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
    set(SENTRY_BUILD_TESTS OFF CACHE BOOL "" FORCE)
    set(SENTRY_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
    set(SENTRY_BUILD_BENCHMARKS OFF CACHE BOOL "" FORCE)
    set(SENTRY_INSTALL OFF CACHE BOOL "" FORCE)
    FetchContent_Declare(sentry-native
      GIT_REPOSITORY https://github.com/getsentry/sentry-native.git
      GIT_TAG ${OBS_SENTRY_TAG} GIT_SHALLOW TRUE GIT_SUBMODULES "")
    FetchContent_MakeAvailable(sentry-native)
    set(OBS_SENTRY_TARGET sentry)
  endif()
endif()

# ---------------------------------------------------------------- libobs
execute_process(COMMAND git rev-parse --short=12 HEAD
  WORKING_DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR}
  OUTPUT_VARIABLE OBS_GIT_SHA OUTPUT_STRIP_TRAILING_WHITESPACE ERROR_QUIET)
if(NOT OBS_GIT_SHA)
  set(OBS_GIT_SHA unknown)
endif()
# Pure logic (allowlist, traceparent, scrubbing): no third-party deps.
add_library(obs_core STATIC src/core.cpp)
target_include_directories(obs_core PUBLIC include src)
target_compile_options(obs_core PRIVATE -Wall -Wextra)

# libobs.so: the library COBOL links against. Only the C API, allowlist and
# trace-context logic live here; it has no SDK dependencies, so a process with
# telemetry unconfigured pays nothing for protobuf/curl/OTel/Sentry.
add_library(obs SHARED src/obs.cpp)
target_include_directories(obs PUBLIC include PRIVATE src)
target_compile_options(obs PRIVATE -Wall -Wextra)
set_target_properties(obs PROPERTIES CXX_VISIBILITY_PRESET hidden VISIBILITY_INLINES_HIDDEN ON)
target_link_libraries(obs PRIVATE obs_core ${CMAKE_DL_LIBS})
target_link_options(obs PRIVATE -Wl,--exclude-libs,ALL)
target_compile_definitions(obs PRIVATE OBS_GIT_SHA="${OBS_GIT_SHA}")

# libobs_backend.so: dlopen()ed by libobs.so only when telemetry is configured.
add_library(obs_backend SHARED src/backend_otel.cpp src/backend_sentry.cpp src/backend_entry.cpp)
target_include_directories(obs_backend PRIVATE src include)
target_compile_options(obs_backend PRIVATE -Wall -Wextra)
set_target_properties(obs_backend PROPERTIES CXX_VISIBILITY_PRESET hidden VISIBILITY_INLINES_HIDDEN ON
  OUTPUT_NAME obs_backend)
target_link_libraries(obs_backend PRIVATE obs_core)
if(OBS_WITH_OTEL)
  target_compile_definitions(obs_backend PRIVATE OBS_HAVE_OTEL=1)
  target_link_libraries(obs_backend PRIVATE ${OBS_OTEL_TARGETS})
endif()
if(OBS_WITH_SENTRY)
  target_compile_definitions(obs_backend PRIVATE OBS_HAVE_SENTRY=1)
  target_link_libraries(obs_backend PRIVATE ${OBS_SENTRY_TARGET})
endif()
target_link_options(obs_backend PRIVATE -Wl,--exclude-libs,ALL)
add_dependencies(obs obs_backend)

install(TARGETS obs obs_backend LIBRARY DESTINATION lib)
install(FILES include/obs.h DESTINATION include)

if(OBS_BUILD_EXAMPLES)
  add_subdirectory(examples)   # sets OBS_COBOL_EXAMPLE when gcobol is found
endif()
if(OBS_BUILD_TESTS)
  enable_testing()
  add_subdirectory(tests)
endif()
