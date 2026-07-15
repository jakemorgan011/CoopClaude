cmake_minimum_required(VERSION 3.16)
project(coop_entity_gl CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

add_executable(entity_gl entity_gl.cpp)

find_library(OPENGL_FW OpenGL REQUIRED)
target_link_libraries(entity_gl ${OPENGL_FW})
