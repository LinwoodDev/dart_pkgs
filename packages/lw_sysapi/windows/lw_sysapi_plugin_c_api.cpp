#include "include/lw_sysapi/lw_sysapi_plugin_c_api.h"

#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>
#include <shellscalingapi.h>

#include <memory>
#include <cstdint>
#include <string>
#include <vector>
#include "drop_target.h"
#include "windows_file_dialogs.h"

namespace {

flutter::EncodableValue GetTextOutline(const flutter::EncodableValue* args) {
  const auto* map = std::get_if<flutter::EncodableMap>(args);
  if (!map) return {};
  const auto arg = [map](const char* key) -> const flutter::EncodableValue* {
    const auto it = map->find(flutter::EncodableValue(key));
    return it == map->end() ? nullptr : &it->second;
  };
  const auto wide = [&](const char* key, wchar_t* buffer, int size) {
    const auto* value = std::get_if<std::string>(arg(key));
    return value && MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
        value->c_str(), -1, buffer, size) > 0;
  };
  LOGFONTW spec{};
  wchar_t text[4097];
  const auto* weight = std::get_if<int32_t>(arg("weight"));
  const auto* dx = std::get_if<std::vector<int32_t>>(arg("advances"));
  if (!weight || !wide("family", spec.lfFaceName, LF_FACESIZE) ||
      !wide("text", text, 4097) || !*text || (dx && dx->size() != wcslen(text))) return {};
  spec.lfHeight = -1024;
  spec.lfWeight = *weight;
  spec.lfCharSet = DEFAULT_CHARSET;
  HDC dc = CreateCompatibleDC(nullptr);
  if (!dc) return {};
  HFONT font = CreateFontIndirectW(&spec);
  const auto previous = font ? SelectObject(dc, font) : nullptr;
  std::vector<POINT> points;
  std::vector<BYTE> types;
  if (previous && SetBkMode(dc, TRANSPARENT) &&
      SetTextAlign(dc, TA_BASELINE) != GDI_ERROR && BeginPath(dc) &&
      ExtTextOutW(dc, 0, 0, 0, nullptr, text, static_cast<UINT>(wcslen(text)),
                  dx ? dx->data() : nullptr) && EndPath(dc)) {
    const int count = GetPath(dc, nullptr, nullptr, 0);
    if (count > 0 && count <= 1000000) {
      points.resize(count);
      types.resize(count);
      if (GetPath(dc, points.data(), types.data(), count) != count) types.clear();
    }
  }
  if (previous) SelectObject(dc, previous);
  if (font) DeleteObject(font);
  DeleteDC(dc);
  if (types.empty()) return {};

  std::vector<double> path;
  for (size_t i = 0; i < types.size();) {
    const int verb = types[i] & ~PT_CLOSEFIGURE;
    if (verb != PT_MOVETO && verb != PT_LINETO && verb != PT_BEZIERTO) return {};
    path.push_back(verb == PT_MOVETO ? 0 : verb == PT_LINETO ? 1 : 2);
    const int count = verb == PT_BEZIERTO ? 3 : 1;
    for (int j = 0; j < count; ++j, ++i) {
      if (i >= types.size() || (types[i] & ~PT_CLOSEFIGURE) != verb) return {};
      path.push_back(points[i].x);
      path.push_back(points[i].y);
    }
    if (types[i - 1] & PT_CLOSEFIGURE) path.push_back(3);
  }
  return flutter::EncodableValue(std::move(path));
}

class LwSysapiPlugin : public flutter::Plugin {
 public:
  explicit LwSysapiPlugin(flutter::PluginRegistrarWindows* registrar)
      : registrar_(registrar),
        channel_(std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
            registrar->messenger(), "linwood.dev/lw_sysapi",
            &flutter::StandardMethodCodec::GetInstance())) {
    channel_->SetMethodCallHandler(
        [this](const auto& call, auto result) {
          if (call.method_name() == "pickFiles" || call.method_name() == "pickDirectory" ||
              call.method_name() == "getSavePath") {
            if (file_dialog_open_) { result->Error("dialog_in_progress", "A file dialog is already open"); return; }
            file_dialog_open_ = true;
            const HWND owner = registrar_->GetView() ? GetAncestor(registrar_->GetView()->GetNativeWindow(), GA_ROOT) : nullptr;
            LwSysapiFileDialog(call, std::move(result), owner);
            file_dialog_open_ = false;
          } else if (call.method_name() == "getTextOutline") {
            result->Success(GetTextOutline(call.arguments()));
          } else if (call.method_name() == "getDisplayMetrics") {
            result->Success(GetDisplayMetrics());
          } else {
            result->NotImplemented();
          }
        });
    drop_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
        registrar->messenger(), "linwood.dev/lw_sysapi/drop",
        &flutter::StandardMethodCodec::GetInstance());
    if (registrar->GetView() != nullptr) {
      drop_target_ = new LwSysapiDropTarget(registrar->GetView()->GetNativeWindow(), drop_channel_.get());
    }
    drop_channel_->SetMethodCallHandler([this](const auto& call, auto result) {
      if (call.method_name() == "setEnabled") {
        const auto* enabled = call.arguments() == nullptr ? nullptr : std::get_if<bool>(call.arguments());
        if (drop_target_ != nullptr) drop_target_->SetEnabled(enabled != nullptr && *enabled);
        result->Success(flutter::EncodableValue(drop_target_ != nullptr && drop_target_->registered()));
      } else {
        result->NotImplemented();
      }
    });
  }

  ~LwSysapiPlugin() override {
    if (drop_target_ != nullptr) {
      drop_target_->Detach();
      drop_target_->Release();
    }
    // Flutter has already disconnected the messenger at engine shutdown.
    // The registrar releases both channel handlers with the plugin.
  }

 private:
  flutter::EncodableValue GetDisplayMetrics() {
    auto* view = registrar_->GetView();
    if (view == nullptr) return flutter::EncodableValue();
    const HWND window = view->GetNativeWindow();
    const HMONITOR monitor = MonitorFromWindow(window, MONITOR_DEFAULTTONULL);
    if (monitor == nullptr) return flutter::EncodableValue();
    UINT dpi_x = 0;
    UINT dpi_y = 0;
    // RAW_DPI excludes the user's desktop UI scaling percentage.
    if (FAILED(GetDpiForMonitor(monitor, MDT_RAW_DPI, &dpi_x, &dpi_y)) ||
        dpi_x == 0 || dpi_y == 0) {
      return flutter::EncodableValue();
    }
    flutter::EncodableMap metrics = {
        {flutter::EncodableValue("dpiX"), flutter::EncodableValue(static_cast<double>(dpi_x))},
        {flutter::EncodableValue("dpiY"), flutter::EncodableValue(static_cast<double>(dpi_y))},
        {flutter::EncodableValue("displayId"), flutter::EncodableValue(
            std::to_string(reinterpret_cast<std::uintptr_t>(monitor)))},
    };
    return flutter::EncodableValue(metrics);
  }

  bool file_dialog_open_ = false;
  flutter::PluginRegistrarWindows* registrar_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> drop_channel_;
  LwSysapiDropTarget* drop_target_ = nullptr;
};

}  // namespace

void LwSysapiPluginCApiRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar) {
  auto* windows_registrar = flutter::PluginRegistrarManager::GetInstance()
      ->GetRegistrar<flutter::PluginRegistrarWindows>(registrar);
  windows_registrar->AddPlugin(std::make_unique<LwSysapiPlugin>(windows_registrar));
}
