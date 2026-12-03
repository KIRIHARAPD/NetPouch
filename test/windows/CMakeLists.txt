cmake_minimum_required(VERSION 3.14)
# 独立验证 Windows 托盘消息，不加载 Flutter，也不操作真实通知区。
project(desktop_tray_tests LANGUAGES CXX)
enable_testing()
add_executable(desktop_tray_test desktop_tray_test.cpp ../../windows/runner/desktop_tray.cpp)
target_compile_features(desktop_tray_test PRIVATE cxx_std_17)
target_compile_definitions(desktop_tray_test PRIVATE UNICODE _UNICODE NOMINMAX)
target_compile_options(desktop_tray_test PRIVATE /utf-8 /W4 /WX /wd4100)
target_link_libraries(desktop_tray_test PRIVATE shell32 user32)
add_test(NAME desktop_tray COMMAND desktop_tray_test)

# 自建子进程验证真正的进程间互斥与激活，子进程不启动 Flutter 或真实托盘。
add_executable(single_instance_test single_instance_test.cpp ../../windows/runner/single_instance.cpp)
target_compile_features(single_instance_test PRIVATE cxx_std_17)
target_compile_definitions(single_instance_test PRIVATE UNICODE _UNICODE NOMINMAX)
target_compile_options(single_instance_test PRIVATE /utf-8 /W4 /WX /wd4100)
target_link_libraries(single_instance_test PRIVATE user32 advapi32)
add_test(NAME single_instance COMMAND single_instance_test)
set_tests_properties(single_instance PROPERTIES TIMEOUT 40)
