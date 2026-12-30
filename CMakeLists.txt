cmake_minimum_required(VERSION 3.24)
project(openscopy VERSION 0.1.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

option(OPENSCOPY_WITH_ORT "Enable ONNX Runtime V5 single-stage recognition module" OFF)
option(OPENSCOPY_COMMERCIAL_BUILD "Enforce commercial license gate when loading model packages" OFF)
set(OPENSCOPY_ORT_FLAVOR "directml" CACHE STRING "ONNX Runtime EP flavor: directml | cuda | cpu")
set(OPENSCOPY_ORT_ROOT "" CACHE PATH "Root directory of prebuilt ONNX Runtime (contains include/ and lib/)")
set(OPENSCOPY_CUDA_RUNTIME_DIR "" CACHE PATH "Optional directory with CUDA/cuDNN runtime DLLs for cuda flavor")

find_package(OpenCV REQUIRED COMPONENTS core imgproc imgcodecs videoio video)

add_library(openscopy_core STATIC
    src/frame_source.cpp
    src/gpu_accelerator.cpp
    src/isp_color_tone.cpp
    src/micro_isp.cpp
    src/focus_stacker.cpp
    src/live_stabilizer.cpp
    src/timelapse_engine.cpp
    src/scale_bar.cpp
    src/infer_session.cpp
    src/model_package.cpp
    src/micro_recognizer.cpp
    src/media_advisor.cpp
    third_party/dng_gtm/gtm_auto_tune.cpp
    third_party/dng_gtm/gtm_base_function.cpp
    third_party/dng_gtm/gtm_brightness.cpp
)

add_library(openscopy_c_api SHARED
    src/openscopy_c_api.cpp
)
target_link_libraries(openscopy_c_api PRIVATE openscopy_core)
target_include_directories(openscopy_c_api PUBLIC ${CMAKE_CURRENT_SOURCE_DIR}/include)
target_compile_definitions(openscopy_c_api PRIVATE OPENSCOPY_C_API_EXPORTS=1)
if(MSVC)
    target_compile_options(openscopy_c_api PRIVATE /W4 /utf-8 /EHsc)
    target_compile_definitions(openscopy_c_api PRIVATE _CRT_SECURE_NO_WARNINGS NOMINMAX)
endif()

target_include_directories(openscopy_core PUBLIC
    ${CMAKE_CURRENT_SOURCE_DIR}/include
)
target_include_directories(openscopy_core PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/third_party/dng_gtm
)

target_link_libraries(openscopy_core PUBLIC
    ${OpenCV_LIBS}
)

if(OPENSCOPY_COMMERCIAL_BUILD)
    target_compile_definitions(openscopy_core PUBLIC OPENSCOPY_COMMERCIAL_BUILD=1)
endif()

set(OPENSCOPY_ORT_RUNTIME_DLLS "")
if(OPENSCOPY_WITH_ORT)
    if(NOT OPENSCOPY_ORT_ROOT)
        if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/third_party/onnxruntime-directml/include/onnxruntime_cxx_api.h")
            set(OPENSCOPY_ORT_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/third_party/onnxruntime-directml")
        endif()
    endif()

    find_path(ORT_INCLUDE_DIR
        NAMES onnxruntime_cxx_api.h
        HINTS "${OPENSCOPY_ORT_ROOT}/include"
        REQUIRED
    )
    find_library(ORT_LIBRARY
        NAMES onnxruntime
        HINTS "${OPENSCOPY_ORT_ROOT}/lib"
        REQUIRED
    )

    add_library(onnxruntime::onnxruntime UNKNOWN IMPORTED)
    set_target_properties(onnxruntime::onnxruntime PROPERTIES
        IMPORTED_LOCATION "${ORT_LIBRARY}"
        INTERFACE_INCLUDE_DIRECTORIES "${ORT_INCLUDE_DIR}"
    )

    target_link_libraries(openscopy_core PRIVATE onnxruntime::onnxruntime)
    target_compile_definitions(openscopy_core PUBLIC OPENSCOPY_WITH_ORT=1)

    string(TOLOWER "${OPENSCOPY_ORT_FLAVOR}" _ort_flavor)
    if(_ort_flavor STREQUAL "directml" AND EXISTS "${ORT_INCLUDE_DIR}/dml_provider_factory.h")
        target_compile_definitions(openscopy_core PRIVATE OPENSCOPY_ORT_HAS_DML=1)
    elseif(_ort_flavor STREQUAL "cuda")
        target_compile_definitions(openscopy_core PRIVATE OPENSCOPY_ORT_HAS_CUDA=1)
    endif()

    if(WIN32)
        file(GLOB _ort_dlls
            "${OPENSCOPY_ORT_ROOT}/lib/onnxruntime*.dll"
            "${OPENSCOPY_ORT_ROOT}/lib/DirectML.dll"
        )
        list(APPEND OPENSCOPY_ORT_RUNTIME_DLLS ${_ort_dlls})
        if(_ort_flavor STREQUAL "cuda" AND OPENSCOPY_CUDA_RUNTIME_DIR AND EXISTS "${OPENSCOPY_CUDA_RUNTIME_DIR}")
            file(GLOB _cuda_dlls
                "${OPENSCOPY_CUDA_RUNTIME_DIR}/cudart64_*.dll"
                "${OPENSCOPY_CUDA_RUNTIME_DIR}/cublas64_*.dll"
                "${OPENSCOPY_CUDA_RUNTIME_DIR}/cublasLt64_*.dll"
                "${OPENSCOPY_CUDA_RUNTIME_DIR}/cufft64_*.dll"
                "${OPENSCOPY_CUDA_RUNTIME_DIR}/cudnn*64_9.dll"
                "${OPENSCOPY_CUDA_RUNTIME_DIR}/nvrtc*.dll"
                "${OPENSCOPY_CUDA_RUNTIME_DIR}/zlibwapi.dll"
            )
            list(APPEND OPENSCOPY_ORT_RUNTIME_DLLS ${_cuda_dlls})
        endif()
    endif()
endif()

if(MSVC)
    target_compile_options(openscopy_core PRIVATE /W4 /utf-8 /EHsc)
    target_compile_definitions(openscopy_core PRIVATE _CRT_SECURE_NO_WARNINGS NOMINMAX)
else()
    target_compile_options(openscopy_core PRIVATE -Wall -Wextra -O3)
endif()

add_executable(openscopy_cli cli/main.cpp)
target_link_libraries(openscopy_cli PRIVATE openscopy_core openscopy_c_api)
target_compile_definitions(openscopy_cli PRIVATE OPENSCOPY_C_API_SHARED=1)
if(MSVC)
    target_compile_options(openscopy_cli PRIVATE /W4 /utf-8 /EHsc)
    target_compile_definitions(openscopy_cli PRIVATE _CRT_SECURE_NO_WARNINGS NOMINMAX)
endif()

enable_testing()
add_executable(openscopy_tests tests/test_core.cpp)
target_link_libraries(openscopy_tests PRIVATE openscopy_core openscopy_c_api)
target_compile_definitions(openscopy_tests PRIVATE OPENSCOPY_C_API_SHARED=1)
if(MSVC)
    target_compile_options(openscopy_tests PRIVATE /W4 /utf-8 /EHsc)
    target_compile_definitions(openscopy_tests PRIVATE _CRT_SECURE_NO_WARNINGS NOMINMAX)
endif()
add_test(NAME openscopy_unit_and_golden COMMAND openscopy_tests)

if(WIN32 AND OPENSCOPY_ORT_RUNTIME_DLLS)
    foreach(_tgt openscopy_c_api openscopy_cli openscopy_tests)
        add_custom_command(TARGET ${_tgt} POST_BUILD
            COMMAND ${CMAKE_COMMAND} -E copy_if_different
                ${OPENSCOPY_ORT_RUNTIME_DLLS}
                $<TARGET_FILE_DIR:${_tgt}>
            COMMENT "Copying ONNX Runtime DLLs for ${_tgt}"
        )
    endforeach()
endif()
