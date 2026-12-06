cmake_minimum_required(VERSION 3.10.2)
project(traceroute C)
add_library(traceroute SHARED traceroute.c)
add_library(xtrlauncher SHARED launcher.c)
