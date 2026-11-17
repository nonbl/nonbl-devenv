# SPDX-FileCopyrightText: 2026 Crown Orange, Bulgaria
#
# SPDX-License-Identifier: Apache-2.0

# A minimal Qt Quick program: one QML module, linked against each of the Qt
# modules the full image installs. smoke/full-desktop.sh builds it with
# qt-cmake and runs it offscreen.
cmake_minimum_required(VERSION 3.21)
project(devenv-qt-smoke LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 23)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

find_package(Qt6 REQUIRED COMPONENTS Quick Svg WebSockets ShaderTools)
qt_standard_project_setup(REQUIRES 6.8)

qt_add_executable(qt-smoke main.cpp)
qt_add_qml_module(qt-smoke
    URI DevenvSmoke
    VERSION 1.0
    QML_FILES Main.qml
)
target_link_libraries(qt-smoke PRIVATE
    Qt6::Quick
    Qt6::Svg
    Qt6::WebSockets
)
# qsb, the shader baker of Qt Shader Tools, turns the fragment shader into a
# resource of the program.
qt_add_shaders(qt-smoke "shaders"
    PREFIX "/"
    FILES fill.frag
)
