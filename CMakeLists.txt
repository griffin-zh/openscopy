cmake_minimum_required(VERSION 3.24)
project(openscope VERSION 0.1.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

option(OPENSCOPE_WITH_ORT "Enable ONNX Runtime V5 single-stage recognition module" OFF)
option(OPENSCOPE_COMMERCIAL_BUILD "Enforce commercial license gate when loading model packages" OFF)
set(OPENSCOPE_ORT_FLAVOR "directml" CACHE STRING "ONNX Runtime EP flavor: directml | cuda | cpu")
set(OPENSCOPE_ORT_ROOT "" CACHE PATH "Root directory of prebuilt ONNX Runtime (contains include/ and lib/)")
set(OPENSCOPE_CUDA_RUNTIME_DIR "" CACHE PATH "Optional directory with CUDA/cuDNN runtime DLLs for cuda flavor")

find_package(OpenCV REQUIRED COMPONENTS core imgproc imgcodecs videoio video)

add_library(openscope_core STATIC
    src/frame_source.cpp
    src/micro_isp.cpp
    src/simple_isp.cpp
    src/focus_stacker.cpp
    src/live_stabilizer.cpp
    src/timelapse_engine.cpp
    src/scale_bar.cpp
    src/infer_session.cpp
    src/model_package.cpp
    src/micro_recognizer.cpp
    src/media_advisor.cpp
)

add_library(openscope_c_api SHARED
    src/openscope_c_api.cpp
)
target_link_libraries(openscope_c_api PRIVATE openscope_core)
target_include_directories(openscope_c_api PUBLIC ${CMAKE_CURRENT_SOURCE_DIR}/include)
target_compile_definitions(openscope_c_api PRIVATE OPENSCOPE_C_API_EXPORTS=1)
if(MSVC)
    target_compile_options(openscope_c_api PRIVATE /W4 /utf-8 /EHsc)
    target_compile_definitions(openscope_c_api PRIVATE _CRT_SECURE_NO_WARNINGS NOMINMAX)
endif()

target_include_directories(openscope_core PUBLIC
    ${CMAKE_CURRENT_SOURCE_DIR}/include
)

target_link_libraries(openscope_core PUBLIC
    ${OpenCV_LIBS}
)

if(OPENSCOPE_COMMERCIAL_BUILD)
    target_compile_definitions(openscope_core PUBLIC OPENSCOPE_COMMERCIAL_BUILD=1)
endif()

set(OPENSCOPE_ORT_RUNTIME_DLLS "")
if(OPENSCOPE_WITH_ORT)
    if(NOT OPENSCOPE_ORT_ROOT)
        if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/third_party/onnxruntime-directml/include/onnxruntime_cxx_api.h")
            set(OPENSCOPE_ORT_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/third_party/onnxruntime-directml")
        endif()
    endif()

    find_path(ORT_INCLUDE_DIR
        NAMES onnxruntime_cxx_api.h
        HINTS "${OPENSCOPE_ORT_ROOT}/include"
        REQUIRED
    )
    find_library(ORT_LIBRARY
        NAMES onnxruntime
        HINTS "${OPENSCOPE_ORT_ROOT}/lib"
        REQUIRED
    )

    add_library(onnxruntime::onnxruntime UNKNOWN IMPORTED)
    set_target_properties(onnxruntime::onnxruntime PROPERTIES
        IMPORTED_LOCATION "${ORT_LIBRARY}"
        INTERFACE_INCLUDE_DIRECTORIES "${ORT_INCLUDE_DIR}"
    )

    target_link_libraries(openscope_core PRIVATE onnxruntime::onnxruntime)
    target_compile_definitions(openscope_core PUBLIC OPENSCOPE_WITH_ORT=1)

    string(TOLOWER "${OPENSCOPE_ORT_FLAVOR}" _ort_flavor)
    if(_ort_flavor STREQUAL "directml" AND EXISTS "${ORT_INCLUDE_DIR}/dml_provider_factory.h")
        target_compile_definitions(openscope_core PRIVATE OPENSCOPE_ORT_HAS_DML=1)
    elseif(_ort_flavor STREQUAL "cuda")
        target_compile_definitions(openscope_core PRIVATE OPENSCOPE_ORT_HAS_CUDA=1)
    endif()

    if(WIN32)
        file(GLOB _ort_dlls
            "${OPENSCOPE_ORT_ROOT}/lib/onnxruntime*.dll"
            "${OPENSCOPE_ORT_ROOT}/lib/DirectML.dll"
        )
        list(APPEND OPENSCOPE_ORT_RUNTIME_DLLS ${_ort_dlls})
        if(_ort_flavor STREQUAL "cuda" AND OPENSCOPE_CUDA_RUNTIME_DIR AND EXISTS "${OPENSCOPE_CUDA_RUNTIME_DIR}")
            file(GLOB _cuda_dlls
                "${OPENSCOPE_CUDA_RUNTIME_DIR}/cudart64_*.dll"
                "${OPENSCOPE_CUDA_RUNTIME_DIR}/cublas64_*.dll"
                "${OPENSCOPE_CUDA_RUNTIME_DIR}/cublasLt64_*.dll"
                "${OPENSCOPE_CUDA_RUNTIME_DIR}/cufft64_*.dll"
                "${OPENSCOPE_CUDA_RUNTIME_DIR}/cudnn*64_9.dll"
                "${OPENSCOPE_CUDA_RUNTIME_DIR}/nvrtc*.dll"
                "${OPENSCOPE_CUDA_RUNTIME_DIR}/zlibwapi.dll"
            )
            list(APPEND OPENSCOPE_ORT_RUNTIME_DLLS ${_cuda_dlls})
        endif()
    endif()
endif()

if(MSVC)
    target_compile_options(openscope_core PRIVATE /W4 /utf-8 /EHsc)
    target_compile_definitions(openscope_core PRIVATE _CRT_SECURE_NO_WARNINGS NOMINMAX)
else()
    target_compile_options(openscope_core PRIVATE -Wall -Wextra -O3)
endif()

add_executable(openscope_cli cli/main.cpp)
target_link_libraries(openscope_cli PRIVATE openscope_core openscope_c_api)
target_compile_definitions(openscope_cli PRIVATE OPENSCOPE_C_API_SHARED=1)
if(MSVC)
    target_compile_options(openscope_cli PRIVATE /W4 /utf-8 /EHsc)
    target_compile_definitions(openscope_cli PRIVATE _CRT_SECURE_NO_WARNINGS NOMINMAX)
endif()

enable_testing()
add_executable(openscope_tests tests/test_core.cpp)
target_link_libraries(openscope_tests PRIVATE openscope_core openscope_c_api)
target_compile_definitions(openscope_tests PRIVATE OPENSCOPE_C_API_SHARED=1)
if(MSVC)
    target_compile_options(openscope_tests PRIVATE /W4 /utf-8 /EHsc)
    target_compile_definitions(openscope_tests PRIVATE _CRT_SECURE_NO_WARNINGS NOMINMAX)
endif()
add_test(NAME openscope_unit_and_golden COMMAND openscope_tests)

if(WIN32 AND OPENSCOPE_ORT_RUNTIME_DLLS)
    foreach(_tgt openscope_c_api openscope_cli openscope_tests)
        add_custom_command(TARGET ${_tgt} POST_BUILD
            COMMAND ${CMAKE_COMMAND} -E copy_if_different
                ${OPENSCOPE_ORT_RUNTIME_DLLS}
                $<TARGET_FILE_DIR:${_tgt}>
            COMMENT "Copying ONNX Runtime DLLs for ${_tgt}"
        )
    endforeach()
endif()
