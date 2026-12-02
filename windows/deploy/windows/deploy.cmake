# Generators and installer settings for the MyTube Windows pack.

configure_file(
  ${CMAKE_CURRENT_LIST_DIR}/wix-patch.xml.in
  ${CMAKE_CURRENT_BINARY_DIR}/wix-patch.xml @ONLY
)
set(CPACK_WIX_PATCH_FILE "${CMAKE_CURRENT_BINARY_DIR}/wix-patch.xml")

# Portable ZIP, always.
list(APPEND CPACK_GENERATOR "ZIP")

# MSI too, when WiX (v4 or later CLI) is installed.
find_program(WIX_APP wix)
# find_program leaves WIX_APP-NOTFOUND, not "", when it finds nothing;
# if() treats *-NOTFOUND as false.
if(WIX_APP)
  message(STATUS "WiX Toolset found. Enabling MSI generation.")
  set(CPACK_WIX_VERSION 4)
  list(APPEND CPACK_GENERATOR "WIX")
endif()

# Never change this GUID: it is how a newer MSI finds and replaces an
# installed older one. A new GUID installs side by side instead.
set(CPACK_WIX_UPGRADE_GUID "119C775F-9392-4055-8057-96F26001F78E")
# The packaging project enables no compiler (LANGUAGES NONE), so CPack
# cannot tell the app is 64-bit and would build an x86 MSI that installs
# into "Program Files (x86)". Say so explicitly.
set(CPACK_SYSTEM_NAME "win64")
set(CPACK_WIX_ARCHITECTURE "x64")
set(CPACK_WIX_PROGRAM_MENU_FOLDER "MyTube")
set(CPACK_PACKAGE_INSTALL_DIRECTORY "MyTube")

# Start menu shortcut: (binary name without .exe, label).
set(CPACK_PACKAGE_EXECUTABLES "mytube" "MyTube")

set(CPACK_WIX_PRODUCT_ICON "${CMAKE_CURRENT_LIST_DIR}/../../runner/resources/app_icon.ico")

# The installer's licence page. WiX takes only .txt or .rtf, and without
# this CPack shows a generic placeholder licence instead of the GPL.
configure_file(
  ${CMAKE_CURRENT_LIST_DIR}/../../../LICENSE
  ${CMAKE_CURRENT_BINARY_DIR}/LICENSE.txt COPYONLY
)
set(CPACK_RESOURCE_FILE_LICENSE "${CMAKE_CURRENT_BINARY_DIR}/LICENSE.txt")

# For the "Launch MyTube now" checkbox in wix-patch.xml.in.
list(APPEND CPACK_WIX_EXTENSIONS "WixToolset.Util.wixext" "WixToolset.UI.wixext")
list(APPEND CPACK_WIX_CUSTOM_XMLNS "util=http://wixtoolset.org/schemas/v4/wxs/util")
