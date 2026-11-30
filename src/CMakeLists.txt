# The Flutter tooling requires that developers have CMake 3.10 or later
# installed. You should not increase this version, as doing so will cause
# the plugin to fail to compile for some customers of the plugin.
cmake_minimum_required(VERSION 3.10)

project(native_file_encryption_library VERSION 0.1.0 LANGUAGES CXX)

add_library(native_file_encryption SHARED
  "aes_native.cpp"
)

set_target_properties(native_file_encryption PROPERTIES
  OUTPUT_NAME "native_file_encryption"
)

target_link_libraries(native_file_encryption PRIVATE bcrypt)

# Always link the static release CRT, in every configuration. A Debug build
# imports VCRUNTIME140D.dll / ucrtbased.dll, which exist only on machines with
# Visual Studio installed and are not redistributable, so the DLL fails to load
# with error 126 on end-user machines. With the static CRT the only imports are
# KERNEL32.dll and bcrypt.dll, and no Visual C++ redistributable is required.
#
# Safe here because no allocation crosses the DLL boundary: Dart owns its own
# buffers, and AesContext is allocated in aes_gcm_init and freed in
# aes_gcm_free, both inside this DLL.
set_property(TARGET native_file_encryption PROPERTY MSVC_RUNTIME_LIBRARY "MultiThreaded")

# The property above is honoured only under policy CMP0091, which is fixed by
# the app's top-level cmake_minimum_required. Flutter apps declare 3.14, so the
# policy is OLD there and /MD or /MDd comes from the default flags instead.
# Strip those for this directory and force /MT so both cases link the same CRT.
if(MSVC)
  foreach(flag_var
      CMAKE_CXX_FLAGS CMAKE_CXX_FLAGS_DEBUG CMAKE_CXX_FLAGS_PROFILE
      CMAKE_CXX_FLAGS_RELEASE CMAKE_CXX_FLAGS_MINSIZEREL CMAKE_CXX_FLAGS_RELWITHDEBINFO)
    string(REGEX REPLACE "/MDd?" "" ${flag_var} "${${flag_var}}")
  endforeach()
  target_compile_options(native_file_encryption PRIVATE /MT)
endif()
