# ONNX Runtime for the lyrics tools on Linux (plan 23 C4a): the Linux twin
# of windows/onnxruntime.cmake.
#
# "Fit to this recording" and "Hear the words" run their models through
# Microsoft's libonnxruntime.so, opened by lib/lyrics/onnx_runtime.dart only
# when the user uses them. The library is not kept in git: on the first
# configure on a PC this downloads Microsoft's release package for Linux x64
# (about 10 MB), checks its SHA-256, takes the library and its licence files
# out of it, checks those too and deletes the package. The three files
# (29 MB) stay in a cache outside the build folder ($XDG_CACHE_HOME or
# ~/.cache, folder ownsemble-build), so a clean build downloads nothing.
set(ONNXRUNTIME_VERSION "1.31.1")
set(ONNXRUNTIME_TGZ_SHA256
  "c849e36a1ef3e22d4ff217b9d1ce4a3cf5b9467b975610913ae959ad5b16bdc9")
set(ONNXRUNTIME_SO_SHA256
  "a96f132e5eb5ca04e23a7d2fc1078fb95aa591e8d71d0f237702ece3a1e0f4ea")
set(ONNXRUNTIME_LICENSE_SHA256
  "2f07c72751aed99790b8a4869cf2311df85a860b22ded05fa22803587a48922c")
set(ONNXRUNTIME_NOTICES_SHA256
  "143764b952fdb1a7c69ce653bfba74a7744d6a8a573bfb73e235fba356c83de3")

if(DEFINED ENV{XDG_CACHE_HOME} AND NOT "$ENV{XDG_CACHE_HOME}" STREQUAL "")
  set(ONNXRUNTIME_CACHE "$ENV{XDG_CACHE_HOME}/ownsemble-build")
elseif(DEFINED ENV{HOME})
  set(ONNXRUNTIME_CACHE "$ENV{HOME}/.cache/ownsemble-build")
else()
  set(ONNXRUNTIME_CACHE "${CMAKE_BINARY_DIR}")
endif()
set(ONNXRUNTIME_DIR "${ONNXRUNTIME_CACHE}/onnxruntime-linux-${ONNXRUNTIME_VERSION}")
# Kept under its SONAME, the name the library itself answers to.
set(ONNXRUNTIME_SO "${ONNXRUNTIME_DIR}/libonnxruntime.so.1")
set(ONNXRUNTIME_LICENSE "${ONNXRUNTIME_DIR}/LICENSE")
set(ONNXRUNTIME_NOTICES "${ONNXRUNTIME_DIR}/ThirdPartyNotices.txt")

# Whether FILE exists and has the SHA-256 in EXPECTED; sets OUT to TRUE/FALSE.
function(onnxruntime_file_ok FILE EXPECTED OUT)
  set(${OUT} FALSE PARENT_SCOPE)
  if(EXISTS "${FILE}")
    file(SHA256 "${FILE}" ACTUAL)
    if(ACTUAL STREQUAL EXPECTED)
      set(${OUT} TRUE PARENT_SCOPE)
    endif()
  endif()
endfunction()

onnxruntime_file_ok("${ONNXRUNTIME_SO}" "${ONNXRUNTIME_SO_SHA256}" SO_OK)
onnxruntime_file_ok("${ONNXRUNTIME_LICENSE}" "${ONNXRUNTIME_LICENSE_SHA256}"
  LICENSE_OK)
onnxruntime_file_ok("${ONNXRUNTIME_NOTICES}" "${ONNXRUNTIME_NOTICES_SHA256}"
  NOTICES_OK)
if(NOT (SO_OK AND LICENSE_OK AND NOTICES_OK))
  set(ORT_NAME "onnxruntime-linux-x64-${ONNXRUNTIME_VERSION}")
  set(TGZ "${ONNXRUNTIME_DIR}/${ORT_NAME}.tgz")
  message(STATUS "Downloading ONNX Runtime ${ONNXRUNTIME_VERSION} for Linux")
  # An earlier, complete download with the right hash is not fetched again.
  file(DOWNLOAD
    "https://github.com/microsoft/onnxruntime/releases/download/v${ONNXRUNTIME_VERSION}/${ORT_NAME}.tgz"
    "${TGZ}"
    EXPECTED_HASH SHA256=${ONNXRUNTIME_TGZ_SHA256}
    TLS_VERIFY ON
    SHOW_PROGRESS)
  set(UNPACKED "${ONNXRUNTIME_DIR}/unpacked")
  file(REMOVE_RECURSE "${UNPACKED}")
  file(MAKE_DIRECTORY "${UNPACKED}")
  # Only the named members; the library itself, not its symlinks.
  execute_process(
    COMMAND "${CMAKE_COMMAND}" -E tar xzf "${TGZ}"
      "${ORT_NAME}/lib/libonnxruntime.so.${ONNXRUNTIME_VERSION}"
      "${ORT_NAME}/LICENSE" "${ORT_NAME}/ThirdPartyNotices.txt"
    WORKING_DIRECTORY "${UNPACKED}"
    RESULT_VARIABLE UNPACK_RESULT)
  if(NOT UNPACK_RESULT EQUAL 0)
    message(FATAL_ERROR "Could not unpack ${TGZ}: ${UNPACK_RESULT}")
  endif()
  # A damaged cached file must really be replaced, not skipped for its time.
  file(REMOVE "${ONNXRUNTIME_SO}" "${ONNXRUNTIME_LICENSE}"
    "${ONNXRUNTIME_NOTICES}")
  file(RENAME
    "${UNPACKED}/${ORT_NAME}/lib/libonnxruntime.so.${ONNXRUNTIME_VERSION}"
    "${ONNXRUNTIME_SO}")
  file(RENAME "${UNPACKED}/${ORT_NAME}/LICENSE" "${ONNXRUNTIME_LICENSE}")
  file(RENAME "${UNPACKED}/${ORT_NAME}/ThirdPartyNotices.txt"
    "${ONNXRUNTIME_NOTICES}")
  file(REMOVE_RECURSE "${UNPACKED}")
  file(REMOVE "${TGZ}")
  onnxruntime_file_ok("${ONNXRUNTIME_SO}" "${ONNXRUNTIME_SO_SHA256}" SO_OK)
  onnxruntime_file_ok("${ONNXRUNTIME_LICENSE}" "${ONNXRUNTIME_LICENSE_SHA256}"
    LICENSE_OK)
  onnxruntime_file_ok("${ONNXRUNTIME_NOTICES}" "${ONNXRUNTIME_NOTICES_SHA256}"
    NOTICES_OK)
  if(NOT (SO_OK AND LICENSE_OK AND NOTICES_OK))
    message(FATAL_ERROR "ONNX Runtime files for Linux have unexpected hashes")
  endif()
endif()

# In lib/ beside the app's other libraries; the licence files named so they
# say whose they are.
install(PROGRAMS "${ONNXRUNTIME_SO}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)
install(FILES "${ONNXRUNTIME_LICENSE}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  RENAME "onnxruntime-LICENSE.txt" COMPONENT Runtime)
install(FILES "${ONNXRUNTIME_NOTICES}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  RENAME "onnxruntime-ThirdPartyNotices.txt" COMPONENT Runtime)
