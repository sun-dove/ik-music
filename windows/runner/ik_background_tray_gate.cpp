#include "ik_desktop_host.h"
#include "windows_desktop_policy.h"

#include <shellapi.h>

#include <iostream>
#include <stdexcept>
#include <string>
#include <vector>

namespace {
constexpr UINT kTrayMessage = WM_APP + 0x494;
constexpr UINT kTrayId = 0x494B;
IkDesktopHost* current_host = nullptr;
WindowsDesktopPolicy* current_policy = nullptr;
HWND main_window = nullptr;
HWND command_menu_owner = nullptr;
UINT_PTR menu_timer = 0;
bool main_was_visible = false;
bool menu_was_seen = false;
bool menu_owner_was_foreground = false;
int menu_ticks = 0;

LRESULT CALLBACK GateProcedure(HWND window, UINT message, WPARAM wparam,
                               LPARAM lparam) {
  if (current_host) {
    if (auto result = current_host->HandleMessage(message, wparam, lparam)) {
      return *result;
    }
  }
  if (current_policy) {
    if (auto result = current_policy->HandleMessage(window, message, wparam,
                                                   lparam)) {
      return *result;
    }
  }
  return DefWindowProcW(window, message, wparam, lparam);
}

BOOL CALLBACK FindMenuOwner(HWND window, LPARAM) {
  wchar_t title[80]{};
  GetWindowTextW(window, title, 80);
  DWORD process = 0;
  GetWindowThreadProcessId(window, &process);
  if (process == GetCurrentProcessId() &&
      std::wstring(title) == L"IK Music tray menu") {
    command_menu_owner = window;
    return FALSE;
  }
  return TRUE;
}

void CALLBACK MenuTimer(HWND, UINT, UINT_PTR timer, DWORD) {
  ++menu_ticks;
  main_was_visible = main_was_visible || IsWindowVisible(main_window);
  const HWND foreground = GetForegroundWindow();
  const bool active_owner = foreground == command_menu_owner;
  menu_owner_was_foreground = menu_owner_was_foreground || active_owner;
  GUITHREADINFO info{};
  info.cbSize = sizeof(info);
  const bool tracking = GetGUIThreadInfo(GetCurrentThreadId(), &info) &&
                        (info.flags & GUI_INMENUMODE) != 0;
  menu_was_seen = menu_was_seen || tracking;
  if ((tracking && menu_ticks >= 2) || menu_ticks >= 100) {
    EndMenu();
  } else {
    return;
  }
  KillTimer(nullptr, timer);
  menu_timer = 0;
}

void Check(bool passed, const char* name) {
  if (!passed) throw std::runtime_error(name);
  std::cout << "PASS " << name << std::endl;
}

void PumpMessages() {
  MSG message{};
  while (PeekMessageW(&message, nullptr, 0, 0, PM_REMOVE)) {
    TranslateMessage(&message);
    DispatchMessageW(&message);
  }
}

void CheckContextMenu(HWND window) {
  menu_ticks = 0;
  main_was_visible = false;
  menu_was_seen = false;
  menu_owner_was_foreground = false;
  menu_timer = SetTimer(nullptr, 0, 20, MenuTimer);
  Check(menu_timer != 0, "TR-NATIVE context menu deadline timer exists");
  SendMessageW(window, kTrayMessage, 0, WM_CONTEXTMENU);
  if (menu_timer) {
    KillTimer(nullptr, menu_timer);
    menu_timer = 0;
  }
  Check(menu_was_seen, "TR-NATIVE actual context menu entered modal tracking");
  Check(menu_owner_was_foreground,
        "TR-NATIVE independent menu owner actually became foreground");
  Check(!main_was_visible && !IsWindowVisible(window),
        "TR-NATIVE opening and cancelling menu never reveals main window");
}
}

int main() {
  const std::wstring registry_key =
      L"Software\\sun-dove\\YueyinMusic\\IkBackgroundTrayGate-" +
      std::to_wstring(GetCurrentProcessId());
  WNDCLASSW cls{};
  cls.lpfnWndProc = GateProcedure;
  cls.hInstance = GetModuleHandleW(nullptr);
  cls.lpszClassName = L"IkBackgroundTrayGateWindow";
  try {
    Check(RegisterClassW(&cls) != 0, "TR-NATIVE isolated class registered");
    main_window = CreateWindowExW(
        0, cls.lpszClassName, L"IK tray isolated gate", WS_OVERLAPPEDWINDOW,
        30, 40, 1000, 700, nullptr, nullptr, cls.hInstance, nullptr);
    Check(main_window != nullptr, "TR-NATIVE isolated main window exists");
    WindowsDesktopPolicy policy;
    policy.Activate();
    current_policy = &policy;
    std::vector<std::string> commands;
    {
      IkDesktopHost host(
          main_window,
          [&](const std::string& command) { commands.push_back(command); },
          [&]() { policy.RequestExit(main_window); }, registry_key);
      current_host = &host;
      host.Initialize();
      host.ShowInitial();
      Check(host.tray_available(),
            "TR-NATIVE real Shell tray capability required, no silent skip");
      Check(host.ConfigureBackground(true), "TR-NATIVE background opt-in enabled");
      EnumWindows(FindMenuOwner, 0);
      Check(command_menu_owner != nullptr,
            "TR-NATIVE independent top-level menu owner exists");
      host.Update(L"测试歌曲", L"测试歌手", true, false);
      ShowWindow(main_window, SW_MINIMIZE);
      Check(IsWindow(main_window) && !IsWindowVisible(main_window),
            "TR-NATIVE minimizing hides the window without destroying it");
      CheckContextMenu(main_window);
      CheckContextMenu(main_window);
      host.DispatchCommand(IkDesktopHost::Command::kPrevious);
      host.DispatchCommand(IkDesktopHost::Command::kToggle);
      host.DispatchCommand(IkDesktopHost::Command::kNext);
      Check(commands == std::vector<std::string>{"previous", "toggle", "next"},
            "TR-NATIVE hidden commands are dispatched once each");
      Check(!IsWindowVisible(main_window),
            "TR-NATIVE transport commands do not reveal the window");
      SendMessageW(main_window, kTrayMessage, 0, NIN_SELECT);
      Check(IsWindowVisible(main_window) && !IsIconic(main_window),
            "TR-NATIVE tray primary action restores main window");
      RECT before{};
      GetWindowRect(main_window, &before);
      SendMessageW(main_window, WM_CLOSE, 0, 0);
      Check(IsWindow(main_window) && !IsWindowVisible(main_window),
            "TR-NATIVE existing close-minimize policy reaches hidden mode");
      host.DispatchCommand(IkDesktopHost::Command::kShow);
      RECT restored{};
      GetWindowRect(main_window, &restored);
      Check(IsWindowVisible(main_window) && !IsIconic(main_window) &&
                EqualRect(&before, &restored),
            "TR-NATIVE explicit show preserves window placement");
      ShowWindow(main_window, SW_MINIMIZE);
      host.ConfigureBackground(false);
      Check(IsWindowVisible(main_window),
            "TR-NATIVE disabling background mode restores a hidden window");
      Check(host.ConfigureBackground(true), "TR-NATIVE background mode re-enabled");
      ShowWindow(main_window, SW_MINIMIZE);
      NOTIFYICONDATAW icon{};
      icon.cbSize = sizeof(icon);
      icon.hWnd = main_window;
      icon.uID = kTrayId;
      Check(Shell_NotifyIconW(NIM_DELETE, &icon) != FALSE,
            "TR-NATIVE only this gate tray icon removed for failure injection");
      host.Update(L"托盘失效场景", L"测试歌手", true, true);
      Check(!host.tray_available() && IsWindowVisible(main_window),
            "TR-NATIVE failed tray update cannot strand a hidden window");
      host.DispatchCommand(IkDesktopHost::Command::kExit);
      PumpMessages();
      Check(!IsWindow(main_window), "TR-NATIVE explicit exit bypasses hiding");
      current_host = nullptr;
    }
    current_policy = nullptr;
    main_window = nullptr;
    Check(!IsWindow(command_menu_owner), "TR-NATIVE menu owner disposed");
    UnregisterClassW(cls.lpszClassName, cls.hInstance);
    RegDeleteTreeW(HKEY_CURRENT_USER, registry_key.c_str());
    return 0;
  } catch (const std::exception& error) {
    if (menu_timer) KillTimer(nullptr, menu_timer);
    current_host = nullptr;
    current_policy = nullptr;
    if (main_window && IsWindow(main_window)) DestroyWindow(main_window);
    UnregisterClassW(cls.lpszClassName, cls.hInstance);
    RegDeleteTreeW(HKEY_CURRENT_USER, registry_key.c_str());
    std::cerr << "FAIL " << error.what() << std::endl;
    return 1;
  }
}
