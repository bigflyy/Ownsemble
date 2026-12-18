cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME}
  "app_tray.cc"
  "main.cc"
  "my_application.cc"
  "secret_key.cc"
  "vk_login_window.cc"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add preprocessor definitions for the application ID.
add_definitions(-DAPPLICATION_ID="${APPLICATION_ID}")

# Add dependency libraries. Add any application-specific dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::GTK)

# The VK login window (WebKitGTK) and the keyring key for kept logins
# (libsecret), plan 23.
pkg_check_modules(WEBKIT REQUIRED IMPORTED_TARGET webkit2gtk-4.1)
pkg_check_modules(SECRET REQUIRED IMPORTED_TARGET libsecret-1)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::WEBKIT PkgConfig::SECRET)

# The tray icon in the top bar (AppIndicator, plan 23 C1).
pkg_check_modules(APPINDICATOR REQUIRED IMPORTED_TARGET ayatana-appindicator3-0.1)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::APPINDICATOR)

target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")
