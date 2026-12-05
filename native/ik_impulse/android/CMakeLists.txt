cmake_minimum_required(VERSION 3.22)
project(ik_impulse CXX)
add_library(ik_impulse SHARED ik_impulse_jni.cpp ik_impulse.cpp ik_impulse_import.cpp
    fftconvolver/FFTConvolver.cpp fftconvolver/AudioFFT.cpp fftconvolver/Utilities.cpp)
target_compile_features(ik_impulse PRIVATE cxx_std_11)
target_compile_options(ik_impulse PRIVATE -O3 -Wall -Wextra -Werror)
target_link_libraries(ik_impulse PRIVATE m)
