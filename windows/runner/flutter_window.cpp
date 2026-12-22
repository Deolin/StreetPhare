#include "flutter_window.h"

#include <optional>

#include "flutter/generated_plugin_registrant.h"

namespace {

/// Exclut la fenêtre de toute capture d'écran par une application externe
/// (assistants IA « screen-aware », enregistreurs, outils de streaming…) —
/// `SetWindowDisplayAffinity(WDA_EXCLUDEFROMCAPTURE)` (Windows 10 2004+),
/// avec repli `WDA_MONITOR` (la fenêtre apparaît noire dans les captures).
///
/// Activé uniquement en build Release (`NDEBUG`) pour conserver les captures
/// d'écran en développement. Chargé dynamiquement (user32) pour rester
/// compatible avec les SDK Windows anciens.
void ExcludeWindowFromCaptureIfRelease(HWND hwnd) {
#if defined(NDEBUG)
  if (hwnd == nullptr) return;
  using SetWindowDisplayAffinityFn = BOOL(WINAPI*)(HWND, DWORD);
  HMODULE user32_module = LoadLibraryA("User32.dll");
  if (user32_module == nullptr) return;
  auto set_affinity = reinterpret_cast<SetWindowDisplayAffinityFn>(
      GetProcAddress(user32_module, "SetWindowDisplayAffinity"));
  if (set_affinity != nullptr) {
    constexpr DWORD kWdaExcludeFromCapture = 0x00000011;
    constexpr DWORD kWdaMonitor = 0x00000001;
    if (!set_affinity(hwnd, kWdaExcludeFromCapture)) {
      set_affinity(hwnd, kWdaMonitor);
    }
  }
  FreeLibrary(user32_module);
#else
  UNREFERENCED_PARAMETER(hwnd);
#endif
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  // Show the window immediately so it is visible regardless of whether the
  // first Dart frame fires the callback (e.g. in release mode where a plugin
  // initialisation error can silently prevent the first frame from rendering).
  this->Show();

  // Protection « anti-lecture d'écran » (production uniquement) : la fenêtre
  // est exclue des captures / diffusions d'écran par des applications tierces.
  ExcludeWindowFromCaptureIfRelease(GetHandle());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    // Idempotent second call — ensures the window stays visible after the
    // first frame is painted (handles any edge-case hide/restore).
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
