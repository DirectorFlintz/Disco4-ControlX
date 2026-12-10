# DCX CAN gateway firmware (ESP32-C6, ESP-IDF v6.1).
# Build: idf.py set-target esp32c6 && idf.py build
cmake_minimum_required(VERSION 3.22)
include($ENV{IDF_PATH}/tools/cmake/project.cmake)
project(dcx-gateway)
