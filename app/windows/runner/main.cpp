#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <cstdlib>
#include <string>

#include "flutter_window.h"
#include "utils.h"

namespace {

bool CanWriteToDirectory(const std::wstring& dir) {
  if (dir.empty()) return false;
  std::wstring base = dir;
  if (base.back() != L'\\' && base.back() != L'/') base.push_back(L'\\');

  // Verify both subdirectory creation and file write (Low-IL %TEMP% blocks subdir creation with errno=5,
  // while DENY-Delete-Child ACLs can reject FILE_FLAG_DELETE_ON_CLOSE on otherwise writable folders).
  const std::wstring sub = base + L".os_probe_dir_" + std::to_wstring(::GetCurrentProcessId());
  if (!::CreateDirectoryW(sub.c_str(), nullptr)) {
    const DWORD err = ::GetLastError();
    if (err != ERROR_ALREADY_EXISTS) return false;
  }

  const std::wstring probe = sub + L"\\.os_probe_file";
  HANDLE h = ::CreateFileW(probe.c_str(), GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE,
                           nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_TEMPORARY, nullptr);
  if (h == INVALID_HANDLE_VALUE) {
    ::RemoveDirectoryW(sub.c_str());
    return false;
  }
  DWORD written = 0;
  const char kByte = '1';
  const BOOL ok = ::WriteFile(h, &kByte, 1, &written, nullptr);
  ::CloseHandle(h);
  // Best-effort cleanup; ignore failure on folders with DENY FILE_DELETE_CHILD ACLs.
  ::DeleteFileW(probe.c_str());
  ::RemoveDirectoryW(sub.c_str());
  return ok == TRUE && written == 1;
}

bool TryRedirectProcessTempTo(const std::wstring& candidate_tmp) {
  if (candidate_tmp.empty()) return false;
  ::CreateDirectoryW(candidate_tmp.c_str(), nullptr);
  if (!CanWriteToDirectory(candidate_tmp)) return false;
  ::SetEnvironmentVariableW(L"TMP", candidate_tmp.c_str());
  ::SetEnvironmentVariableW(L"TEMP", candidate_tmp.c_str());
  _wputenv_s(L"TMP", candidate_tmp.c_str());
  _wputenv_s(L"TEMP", candidate_tmp.c_str());
  return true;
}

// Redirects TMP/TEMP before Dart VM startup when inherited temp is blocked (e.g. Low-IL repo dir),
// preventing Directory.systemTemp / media_kit playlist temp creation from failing with errno=5.
void EnsureWritableProcessTempDir() {
  wchar_t work_buf[MAX_PATH] = {};
  DWORD work_len = ::GetEnvironmentVariableW(L"OPENSCOPY_WORK_ROOT", work_buf, MAX_PATH);
  if (work_len > 0 && work_len < MAX_PATH) {
    const std::wstring work_root(work_buf, work_len);
    ::CreateDirectoryW(work_root.c_str(), nullptr);
    if (TryRedirectProcessTempTo(work_root + L"\\tmp")) {
      return;
    }
  }

  wchar_t tmp_buf[MAX_PATH] = {};
  DWORD len = ::GetTempPathW(MAX_PATH, tmp_buf);
  if (len > 0 && len < MAX_PATH && CanWriteToDirectory(std::wstring(tmp_buf, len))) {
    return;
  }

  wchar_t local_buf[MAX_PATH] = {};
  DWORD local_len = ::GetEnvironmentVariableW(L"LOCALAPPDATA", local_buf, MAX_PATH);
  if (local_len > 0 && local_len < MAX_PATH) {
    const std::wstring app_root = std::wstring(local_buf, local_len) + L"\\OpenScopyStudio";
    ::CreateDirectoryW(app_root.c_str(), nullptr);
    if (TryRedirectProcessTempTo(app_root + L"\\tmp")) {
      return;
    }
  }

  wchar_t profile_buf[MAX_PATH] = {};
  DWORD prof_len = ::GetEnvironmentVariableW(L"USERPROFILE", profile_buf, MAX_PATH);
  if (prof_len > 0 && prof_len < MAX_PATH) {
    const std::wstring low_root =
        std::wstring(profile_buf, prof_len) + L"\\AppData\\LocalLow\\OpenScopyStudio";
    ::CreateDirectoryW(low_root.c_str(), nullptr);
    if (TryRedirectProcessTempTo(low_root + L"\\tmp")) {
      return;
    }
  }

  wchar_t exe_buf[MAX_PATH] = {};
  DWORD exe_len = ::GetModuleFileNameW(nullptr, exe_buf, MAX_PATH);
  if (exe_len > 0 && exe_len < MAX_PATH) {
    std::wstring exe_dir(exe_buf, exe_len);
    const size_t slash = exe_dir.find_last_of(L"\\/");
    if (slash != std::wstring::npos) {
      exe_dir.resize(slash);
      const std::wstring ws_dir = exe_dir + L"\\workspace";
      ::CreateDirectoryW(ws_dir.c_str(), nullptr);
      TryRedirectProcessTempTo(ws_dir + L"\\tmp");
    }
  }
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  EnsureWritableProcessTempDir();

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  // Disable Windows Impeller OpenGLES so BGRA8 DXGI shared-handle video textures render properly.
  project.set_impeller_switch(flutter::ImpellerSwitch::Disabled);

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"openscopy_studio", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
