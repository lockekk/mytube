# MyTube Windows packaging (CPack), run by run_task.bat's "pack" task.
#
# Separate from the Flutter build on purpose: it builds nothing, only
# harvests build\windows\x64\runner\Release (exe, Flutter and libmpv DLLs,
# data\) into a portable ZIP, plus an MSI when WiX is on PATH.

cmake_minimum_required(VERSION 3.14)
project(MyTubePackaging LANGUAGES NONE)

set(SOURCE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../build/windows/x64/runner/Release")

# The version from pubspec.yaml, without the +build number: MSI wants
# a plain x.y.z, and the file name matches the other platforms'.
file(READ "${CMAKE_CURRENT_SOURCE_DIR}/../../pubspec.yaml" PUBSPEC_CONTENT)
string(REGEX MATCH "version: ([0-9\\.]+)" _VERSION_MATCH "${PUBSPEC_CONTENT}")
set(CPACK_PACKAGE_VERSION "${CMAKE_MATCH_1}")
if(NOT CPACK_PACKAGE_VERSION)
  message(FATAL_ERROR "No version found in pubspec.yaml")
endif()

set(CPACK_PACKAGE_NAME "MyTube")
set(CPACK_PACKAGE_VENDOR "MyTube")
set(CPACK_PACKAGE_DESCRIPTION_SUMMARY "A share-to-queue YouTube downloader and offline player.")

# The bundle as Flutter laid it out; every file in it has to ship.
install(DIRECTORY "${SOURCE_DIR}/"
        DESTINATION "."
        COMPONENT Runtime
        PATTERN "*.pdb" EXCLUDE)

# The licence, and what is bundled under which terms (libmpv-2.dll is
# redistributed under the LGPL) - for the terms to travel with the files.
install(FILES
        "${CMAKE_CURRENT_SOURCE_DIR}/../../LICENSE"
        "${CMAKE_CURRENT_SOURCE_DIR}/../../THIRD_PARTY.md"
        DESTINATION "."
        COMPONENT Runtime)

include(windows/deploy.cmake)

# Same naming as run_task.sh's finalize_artifact for the other platforms:
# MyTube_<version>_<os>_<arch>.<ext>
set(CPACK_PACKAGE_FILE_NAME "MyTube_${CPACK_PACKAGE_VERSION}_windows_x64")
message(STATUS "Package basename: ${CPACK_PACKAGE_FILE_NAME}")

include(CPack)
