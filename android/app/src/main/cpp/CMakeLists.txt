cmake_minimum_required(VERSION 3.10.2)
project(traceroute C)
add_library(traceroute SHARED traceroute.c)
add_library(xtrlauncher SHARED launcher.c)
# v2.66.0: sin BTI -> el proceso hijo nace con IBT desactivado y el
# busybox (sin endbr, de Termux) no recibe SIGILL en saltos indirectos.
if(ANDROID_ABI STREQUAL "arm64-v8a")
  target_compile_options(xtrlauncher PRIVATE -mbranch-protection=none)
endif()
