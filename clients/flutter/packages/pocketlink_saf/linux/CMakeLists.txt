cmake_minimum_required(VERSION 3.10)
set(PROJECT_NAME "pocketlink_saf")
project(${PROJECT_NAME} LANGUAGES CXX)

set(PLUGIN_NAME "pocketlink_saf_plugin")

add_library(${PLUGIN_NAME} SHARED
  "pocketlink_saf_plugin.cc"
)
apply_standard_settings(${PLUGIN_NAME})
set_target_properties(${PLUGIN_NAME} PROPERTIES
  CXX_VISIBILITY_PRESET hidden
)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)
target_compile_features(${PLUGIN_NAME} PUBLIC cxx_std_17)
target_include_directories(${PLUGIN_NAME} INTERFACE "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter)
target_link_libraries(${PLUGIN_NAME} PRIVATE PkgConfig::GTK)
list(APPEND FLUTTER_PLUGIN_LIST ${PLUGIN_NAME})
