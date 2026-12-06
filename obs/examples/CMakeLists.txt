# COBOL -> libobs link proof. Needs gcobol (GCC 15) on PATH or -DGCOBOL=...
find_program(GCOBOL gcobol)
if(GCOBOL)
  set(_exe ${CMAKE_CURRENT_BINARY_DIR}/call_obs)
  add_custom_command(OUTPUT ${_exe}
    COMMAND ${GCOBOL} -o ${_exe} ${CMAKE_CURRENT_SOURCE_DIR}/call_obs.cbl
            -L$<TARGET_FILE_DIR:obs> -lobs -lstdc++ -Wl,-rpath,$<TARGET_FILE_DIR:obs>
    DEPENDS ${CMAKE_CURRENT_SOURCE_DIR}/call_obs.cbl obs VERBATIM)
  add_custom_target(call_obs ALL DEPENDS ${_exe})
  set(OBS_COBOL_EXAMPLE ${_exe} PARENT_SCOPE)
else()
  message(STATUS "obs: gcobol not found, skipping COBOL example")
endif()
