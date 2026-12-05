#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <algorithm>
#include <functional>
#include <string>

#include "flutter_window.h"
#include "utils.h"
#include "window_placement.h"

namespace {

// Finds the running copy whose window carries |id| (FlutterWindow's instance
// property) and asks it to show its window: a second start from the Start
// menu while the first plays in the tray opens the first (plan 13 D4).
void ShowRunningCopy(size_t id) {
  struct Search {
    size_t id;
    HWND found;
  } search{id, nullptr};
  EnumWindows(
      [](HWND window, LPARAM data) -> BOOL {
        auto* search = reinterpret_cast<Search*>(data);
        if (reinterpret_cast<size_t>(GetPropW(
                window, FlutterWindow::kInstanceProperty)) == search->id) {
          search->found = window;
          return FALSE;
        }
        return TRUE;
      },
      reinterpret_cast<LPARAM>(&search));
  if (!search.found) return;
  DWORD process = 0;
  GetWindowThreadProcessId(search.found, &process);
  // This start was the user's, so it may hand the front to the other copy.
  AllowSetForegroundWindow(process);
  PostMessageW(search.found, AppTray::ShowWindowMessage(), 0, 0);
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");
  // Impeller's OpenGL ES backend adds about one second to engine startup on
  // Windows (measured: window shown at ~1.3 s with Impeller, ~0.4 s with
  // Skia), which breaks the < 1 s cold start target.
  project.set_impeller_switch(flutter::ImpellerSwitch::Disabled);

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  const std::wstring placement_path = WindowPlacementPath(command_line_arguments);
  // Started by Windows at sign-in (the Start with Windows entry).
  const bool started_by_windows =
      std::find(command_line_arguments.begin(), command_line_arguments.end(),
                "--autostart") != command_line_arguments.end();

  // One copy of the app per data folder: two would play over each other and
  // write the same library. The placement file names the folder; agent
  // checks without one (empty path) are never stopped here. The mutex goes
  // with the process, also when it is ended at once (endProcessNow).
  size_t instance_id = 0;
  if (!placement_path.empty()) {
    std::wstring folder = placement_path;
    CharLowerBuffW(folder.data(), static_cast<DWORD>(folder.size()));
    instance_id = std::hash<std::wstring>{}(folder) | 1;
    const std::wstring name =
        L"Local\\Ownsemble-" + std::to_wstring(instance_id);
    CreateMutexW(nullptr, FALSE, name.c_str());
    if (GetLastError() == ERROR_ALREADY_EXISTS) {
      if (!started_by_windows) ShowRunningCopy(instance_id);
      ::CoUninitialize();
      return EXIT_SUCCESS;
    }
  }
  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project, placement_path);
  window.SetInstanceId(instance_id);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1100, 760);
  if (const auto placement = LoadWindowPlacement(placement_path)) {
    window.SetStartPlacement(placement->frame, placement->maximized);
  }
  // The launcher's minimized start (a shortcut set to "Run: Minimized", or
  // the install script reopening the app) is kept, as other apps do.
  window.SetStartMinimized(started_by_windows ||
                           show_command == SW_SHOWMINNOACTIVE ||
                           show_command == SW_SHOWMINIMIZED ||
                           show_command == SW_MINIMIZE);
  if (!window.Create(L"Ownsemble v2", origin, size)) {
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
