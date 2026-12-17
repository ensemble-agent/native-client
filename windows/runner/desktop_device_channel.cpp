#include "desktop_device_channel.h"

#include <windows.h>
#include <objbase.h>
#include <wincodec.h>

#include <flutter/standard_method_codec.h>

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <string>
#include <variant>
#include <vector>

namespace {

constexpr char kDesktopDeviceChannelName[] =
    "dev.ensemble.ensemble_client/desktop_device";

template <typename T>
class ComPtr {
 public:
  ComPtr() = default;
  ~ComPtr() { Reset(); }
  ComPtr(const ComPtr&) = delete;
  ComPtr& operator=(const ComPtr&) = delete;

  T* Get() const { return ptr_; }
  T** GetAddressOf() {
    Reset();
    return &ptr_;
  }
  T* operator->() const { return ptr_; }
  explicit operator bool() const { return ptr_ != nullptr; }

  void Reset() {
    if (ptr_) {
      ptr_->Release();
      ptr_ = nullptr;
    }
  }

 private:
  T* ptr_ = nullptr;
};

struct MonitorRect {
  int x;
  int y;
  int width;
  int height;
  bool primary;
};

BOOL CALLBACK MonitorEnumProc(HMONITOR monitor,
                              HDC /*hdc*/,
                              LPRECT /*rect*/,
                              LPARAM data) {
  auto* list = reinterpret_cast<std::vector<MonitorRect>*>(data);
  MONITORINFOEXW info{};
  info.cbSize = sizeof(info);
  if (::GetMonitorInfoW(monitor, &info)) {
    MonitorRect mr{
        info.rcMonitor.left,
        info.rcMonitor.top,
        info.rcMonitor.right - info.rcMonitor.left,
        info.rcMonitor.bottom - info.rcMonitor.top,
        (info.dwFlags & MONITORINFOF_PRIMARY) != 0,
    };
    if (mr.primary) {
      list->insert(list->begin(), mr);
    } else {
      list->push_back(mr);
    }
  }
  return TRUE;
}

std::vector<MonitorRect> EnumerateMonitors() {
  std::vector<MonitorRect> monitors;
  ::EnumDisplayMonitors(
      nullptr, nullptr, MonitorEnumProc, reinterpret_cast<LPARAM>(&monitors));
  if (monitors.empty()) {
    monitors.push_back(MonitorRect{
        0,
        0,
        ::GetSystemMetrics(SM_CXSCREEN),
        ::GetSystemMetrics(SM_CYSCREEN),
        true,
    });
  }
  return monitors;
}

bool GetMapArg(const flutter::EncodableValue* args,
               const flutter::EncodableMap** out_map) {
  if (!args) return false;
  const auto* map = std::get_if<flutter::EncodableMap>(args);
  if (!map) return false;
  *out_map = map;
  return true;
}

const flutter::EncodableValue* LookupMapKey(const flutter::EncodableMap& map,
                                            const char* key) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) return nullptr;
  return &it->second;
}

bool GetIntArg(const flutter::EncodableMap& map, const char* key, int* out) {
  const auto* val = LookupMapKey(map, key);
  if (!val) return false;
  if (const auto* i32 = std::get_if<int32_t>(val)) {
    *out = *i32;
    return true;
  }
  if (const auto* i64 = std::get_if<int64_t>(val)) {
    *out = static_cast<int>(*i64);
    return true;
  }
  if (const auto* d = std::get_if<double>(val)) {
    *out = static_cast<int>(std::llround(*d));
    return true;
  }
  return false;
}

bool GetDoubleArg(const flutter::EncodableMap& map,
                  const char* key,
                  double* out) {
  const auto* val = LookupMapKey(map, key);
  if (!val) return false;
  if (const auto* d = std::get_if<double>(val)) {
    *out = *d;
    return true;
  }
  if (const auto* i32 = std::get_if<int32_t>(val)) {
    *out = static_cast<double>(*i32);
    return true;
  }
  if (const auto* i64 = std::get_if<int64_t>(val)) {
    *out = static_cast<double>(*i64);
    return true;
  }
  return false;
}

bool GetStringArg(const flutter::EncodableMap& map,
                  const char* key,
                  std::string* out) {
  const auto* val = LookupMapKey(map, key);
  if (!val) return false;
  if (const auto* s = std::get_if<std::string>(val)) {
    *out = *s;
    return true;
  }
  return false;
}

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) return std::wstring();
  int len = ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                                  static_cast<int>(utf8.size()), nullptr, 0);
  if (len <= 0) return std::wstring();
  std::wstring out(static_cast<size_t>(len), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                        out.data(), len);
  return out;
}

bool EncodeBitmapToJpeg(IWICImagingFactory* factory,
                        IWICBitmapSource* source,
                        UINT width,
                        UINT height,
                        float quality,
                        std::vector<uint8_t>* out_bytes) {
  ComPtr<IStream> stream;
  if (FAILED(::CreateStreamOnHGlobal(nullptr, TRUE, stream.GetAddressOf()))) {
    return false;
  }

  ComPtr<IWICBitmapEncoder> encoder;
  if (FAILED(factory->CreateEncoder(
          GUID_ContainerFormatJpeg, nullptr, encoder.GetAddressOf()))) {
    return false;
  }
  if (FAILED(encoder->Initialize(stream.Get(), WICBitmapEncoderNoCache))) {
    return false;
  }

  ComPtr<IWICBitmapFrameEncode> frame;
  ComPtr<IPropertyBag2> props;
  if (FAILED(encoder->CreateNewFrame(
          frame.GetAddressOf(), props.GetAddressOf()))) {
    return false;
  }

  if (props) {
    PROPBAG2 option{};
    option.pstrName = const_cast<LPOLESTR>(L"ImageQuality");
    VARIANT var_value;
    ::VariantInit(&var_value);
    var_value.vt = VT_R4;
    var_value.fltVal = quality;
    props->Write(1, &option, &var_value);
  }

  if (FAILED(frame->Initialize(props.Get()))) return false;
  if (FAILED(frame->SetSize(width, height))) return false;

  WICPixelFormatGUID pixel_format = GUID_WICPixelFormat24bppBGR;
  frame->SetPixelFormat(&pixel_format);

  if (FAILED(frame->WriteSource(source, nullptr))) return false;
  if (FAILED(frame->Commit())) return false;
  if (FAILED(encoder->Commit())) return false;

  STATSTG stat{};
  if (FAILED(stream->Stat(&stat, STATFLAG_NONAME))) return false;
  const uint64_t byte_size = stat.cbSize.QuadPart;
  if (byte_size == 0 || byte_size > 64ULL * 1024ULL * 1024ULL) return false;

  HGLOBAL hglobal = nullptr;
  if (FAILED(::GetHGlobalFromStream(stream.Get(), &hglobal)) || !hglobal) {
    return false;
  }
  void* locked = ::GlobalLock(hglobal);
  if (!locked) return false;
  const auto* ptr = static_cast<const uint8_t*>(locked);
  out_bytes->assign(ptr, ptr + static_cast<size_t>(byte_size));
  ::GlobalUnlock(hglobal);
  return true;
}

void HandleCaptureScreen(
    const flutter::EncodableValue* arguments,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  int display = 0;
  int max_width = 1600;
  int max_bytes = 1572864;

  const flutter::EncodableMap* args = nullptr;
  if (GetMapArg(arguments, &args)) {
    GetIntArg(*args, "display", &display);
    GetIntArg(*args, "maxWidth", &max_width);
    GetIntArg(*args, "maxBytes", &max_bytes);
  }

  const std::vector<MonitorRect> monitors = EnumerateMonitors();
  if (display < 0 || display >= static_cast<int>(monitors.size())) {
    result->Error("invalid_args", "Display index out of range.");
    return;
  }

  const MonitorRect target = monitors[static_cast<size_t>(display)];
  if (target.width <= 0 || target.height <= 0) {
    result->Error("execution_failed", "Monitor has zero dimensions.");
    return;
  }

  HDC screen_dc = ::GetDC(nullptr);
  if (!screen_dc) {
    result->Error("execution_failed", "GetDC(nullptr) failed.");
    return;
  }
  HDC mem_dc = ::CreateCompatibleDC(screen_dc);
  if (!mem_dc) {
    ::ReleaseDC(nullptr, screen_dc);
    result->Error("execution_failed", "CreateCompatibleDC failed.");
    return;
  }
  HBITMAP hbm =
      ::CreateCompatibleBitmap(screen_dc, target.width, target.height);
  if (!hbm) {
    ::DeleteDC(mem_dc);
    ::ReleaseDC(nullptr, screen_dc);
    result->Error("execution_failed", "CreateCompatibleBitmap failed.");
    return;
  }

  HGDIOBJ old_obj = ::SelectObject(mem_dc, hbm);
  BOOL blt_ok = ::BitBlt(mem_dc, 0, 0, target.width, target.height, screen_dc,
                         target.x, target.y, SRCCOPY | CAPTUREBLT);
  ::SelectObject(mem_dc, old_obj);
  ::DeleteDC(mem_dc);
  ::ReleaseDC(nullptr, screen_dc);

  if (!blt_ok) {
    ::DeleteObject(hbm);
    result->Error("execution_failed", "BitBlt failed.");
    return;
  }

  ComPtr<IWICImagingFactory> factory;
  HRESULT hr = ::CoCreateInstance(CLSID_WICImagingFactory, nullptr,
                                  CLSCTX_INPROC_SERVER,
                                  IID_PPV_ARGS(factory.GetAddressOf()));
  if (FAILED(hr) || !factory) {
    ::DeleteObject(hbm);
    result->Error("execution_failed", "CoCreateInstance(WICImagingFactory) failed.");
    return;
  }

  ComPtr<IWICBitmap> wic_bitmap;
  hr = factory->CreateBitmapFromHBITMAP(
      hbm, nullptr, WICBitmapIgnoreAlpha, wic_bitmap.GetAddressOf());
  ::DeleteObject(hbm);
  if (FAILED(hr) || !wic_bitmap) {
    result->Error("execution_failed", "CreateBitmapFromHBITMAP failed.");
    return;
  }

  int target_w = target.width;
  int target_h = target.height;
  if (max_width > 0 && target_w > max_width) {
    target_w = max_width;
    target_h = std::max(
        1, static_cast<int>(std::llround(static_cast<double>(target.height) *
                                        target_w / target.width)));
  }

  const int base_w = target_w;
  const int base_h = target_h;
  double scale_factor = 1.0;
  const float qualities[] = {0.85f, 0.70f, 0.55f, 0.40f, 0.25f};
  std::vector<uint8_t> jpeg_bytes;
  int final_w = target_w;
  int final_h = target_h;
  bool encoded = false;

  for (int scale_attempt = 0; scale_attempt < 4 && !encoded; ++scale_attempt) {
    target_w = std::max(1, static_cast<int>(std::llround(base_w * scale_factor)));
    target_h = std::max(1, static_cast<int>(std::llround(base_h * scale_factor)));
    ComPtr<IWICBitmapSource> source_to_encode;
    ComPtr<IWICBitmapScaler> scaler;
    if (target_w == target.width && target_h == target.height) {
      wic_bitmap->QueryInterface(IID_PPV_ARGS(source_to_encode.GetAddressOf()));
    } else {
      if (SUCCEEDED(factory->CreateBitmapScaler(scaler.GetAddressOf()))) {
        if (SUCCEEDED(scaler->Initialize(
                wic_bitmap.Get(), static_cast<UINT>(target_w),
                static_cast<UINT>(target_h), WICBitmapInterpolationModeFant))) {
          scaler->QueryInterface(IID_PPV_ARGS(source_to_encode.GetAddressOf()));
        }
      }
    }

    if (!source_to_encode) break;

    for (float q : qualities) {
      std::vector<uint8_t> candidate;
      if (!EncodeBitmapToJpeg(factory.Get(), source_to_encode.Get(),
                              static_cast<UINT>(target_w),
                              static_cast<UINT>(target_h), q, &candidate)) {
        break;
      }
      if (max_bytes <= 0 || static_cast<int>(candidate.size()) <= max_bytes) {
        jpeg_bytes = std::move(candidate);
        final_w = target_w;
        final_h = target_h;
        encoded = true;
        break;
      }
    }

    scale_factor *= 0.75;
    if (base_w * scale_factor < 16.0 || base_h * scale_factor < 16.0) {
      break;
    }
  }

  if (!encoded) {
    result->Error("execution_failed",
                  "Failed to encode screenshot as JPEG within byte limit.");
    return;
  }

  flutter::EncodableMap resp;
  resp[flutter::EncodableValue("bytes")] =
      flutter::EncodableValue(std::move(jpeg_bytes));
  resp[flutter::EncodableValue("width")] = flutter::EncodableValue(final_w);
  resp[flutter::EncodableValue("height")] = flutter::EncodableValue(final_h);
  resp[flutter::EncodableValue("nativeWidth")] =
      flutter::EncodableValue(static_cast<double>(target.width));
  resp[flutter::EncodableValue("nativeHeight")] =
      flutter::EncodableValue(static_cast<double>(target.height));
  resp[flutter::EncodableValue("originX")] =
      flutter::EncodableValue(static_cast<double>(target.x));
  resp[flutter::EncodableValue("originY")] =
      flutter::EncodableValue(static_cast<double>(target.y));
  resp[flutter::EncodableValue("display")] = flutter::EncodableValue(display);
  resp[flutter::EncodableValue("displayCount")] =
      flutter::EncodableValue(static_cast<int>(monitors.size()));
  result->Success(flutter::EncodableValue(std::move(resp)));
}

void MapToVirtualAbsolute(double px, double py, LONG* out_x, LONG* out_y) {
  const int vx = ::GetSystemMetrics(SM_XVIRTUALSCREEN);
  const int vy = ::GetSystemMetrics(SM_YVIRTUALSCREEN);
  const int vw = std::max(1, ::GetSystemMetrics(SM_CXVIRTUALSCREEN));
  const int vh = std::max(1, ::GetSystemMetrics(SM_CYVIRTUALSCREEN));

  const double nx =
      vw > 1 ? ((px - vx) * 65535.0) / static_cast<double>(vw - 1) : 0.0;
  const double ny =
      vh > 1 ? ((py - vy) * 65535.0) / static_cast<double>(vh - 1) : 0.0;

  *out_x = std::clamp(static_cast<LONG>(std::llround(nx)), 0L, 65535L);
  *out_y = std::clamp(static_cast<LONG>(std::llround(ny)), 0L, 65535L);
}

INPUT MakeMouseInput(DWORD flags, LONG dx = 0, LONG dy = 0, DWORD data = 0) {
  INPUT inp{};
  inp.type = INPUT_MOUSE;
  inp.mi.dx = dx;
  inp.mi.dy = dy;
  inp.mi.mouseData = data;
  inp.mi.dwFlags = flags;
  return inp;
}

INPUT MakeKeyInput(WORD vk, bool key_up, bool extended = false) {
  INPUT inp{};
  inp.type = INPUT_KEYBOARD;
  inp.ki.wVk = vk;
  inp.ki.wScan = static_cast<WORD>(::MapVirtualKeyW(vk, MAPVK_VK_TO_VSC));
  DWORD flags = 0;
  if (key_up) flags |= KEYEVENTF_KEYUP;
  if (extended) flags |= KEYEVENTF_EXTENDEDKEY;
  inp.ki.dwFlags = flags;
  return inp;
}

bool LookupWinVirtualKey(const std::string& key,
                         WORD* out_vk,
                         bool* out_extended,
                         WORD* out_extra_mod_mask) {
  *out_extended = false;
  *out_extra_mod_mask = 0;

  if (key == "enter") {
    *out_vk = VK_RETURN;
    return true;
  }
  if (key == "tab") {
    *out_vk = VK_TAB;
    return true;
  }
  if (key == "esc") {
    *out_vk = VK_ESCAPE;
    return true;
  }
  if (key == "backspace") {
    *out_vk = VK_BACK;
    return true;
  }
  if (key == "delete") {
    *out_vk = VK_DELETE;
    *out_extended = true;
    return true;
  }
  if (key == "up") {
    *out_vk = VK_UP;
    *out_extended = true;
    return true;
  }
  if (key == "down") {
    *out_vk = VK_DOWN;
    *out_extended = true;
    return true;
  }
  if (key == "left") {
    *out_vk = VK_LEFT;
    *out_extended = true;
    return true;
  }
  if (key == "right") {
    *out_vk = VK_RIGHT;
    *out_extended = true;
    return true;
  }
  if (key == "home") {
    *out_vk = VK_HOME;
    *out_extended = true;
    return true;
  }
  if (key == "end") {
    *out_vk = VK_END;
    *out_extended = true;
    return true;
  }
  if (key == "pageup") {
    *out_vk = VK_PRIOR;
    *out_extended = true;
    return true;
  }
  if (key == "pagedown") {
    *out_vk = VK_NEXT;
    *out_extended = true;
    return true;
  }
  if (key == "space") {
    *out_vk = VK_SPACE;
    return true;
  }
  if (key.size() >= 2 && key.size() <= 3 && key[0] == 'f') {
    bool all_digits = true;
    for (size_t i = 1; i < key.size(); ++i) {
      if (!std::isdigit(static_cast<unsigned char>(key[i]))) {
        all_digits = false;
        break;
      }
    }
    if (all_digits) {
      int fn = std::atoi(key.c_str() + 1);
      if (fn >= 1 && fn <= 12) {
        *out_vk = static_cast<WORD>(VK_F1 + (fn - 1));
        return true;
      }
    }
  }

  std::wstring wide = Utf8ToWide(key);
  if (wide.size() == 1) {
    wchar_t wc = wide[0];
    if (wc >= L'a' && wc <= L'z') {
      *out_vk = static_cast<WORD>(L'A' + (wc - L'a'));
      return true;
    }
    if (wc >= L'0' && wc <= L'9') {
      *out_vk = static_cast<WORD>(wc);
      return true;
    }
    SHORT vk_scan = ::VkKeyScanW(wc);
    if (vk_scan != -1) {
      *out_vk = static_cast<WORD>(vk_scan & 0xFF);
      *out_extra_mod_mask = static_cast<WORD>((vk_scan >> 8) & 0x07);
      return true;
    }
  }
  return false;
}

void HandleInputClick(
    const flutter::EncodableValue* arguments,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const flutter::EncodableMap* args = nullptr;
  if (!GetMapArg(arguments, &args)) {
    result->Error("invalid_args", "Expected argument map.");
    return;
  }
  double x = 0.0;
  double y = 0.0;
  std::string button = "left";
  int count = 1;
  if (!GetDoubleArg(*args, "x", &x) || !GetDoubleArg(*args, "y", &y)) {
    result->Error("invalid_args", "Missing x/y coordinates.");
    return;
  }
  GetStringArg(*args, "button", &button);
  GetIntArg(*args, "count", &count);
  count = std::max(1, count);

  LONG ax = 0;
  LONG ay = 0;
  MapToVirtualAbsolute(x, y, &ax, &ay);

  DWORD down_flag = MOUSEEVENTF_LEFTDOWN;
  DWORD up_flag = MOUSEEVENTF_LEFTUP;
  if (button == "right") {
    down_flag = MOUSEEVENTF_RIGHTDOWN;
    up_flag = MOUSEEVENTF_RIGHTUP;
  } else if (button == "middle") {
    down_flag = MOUSEEVENTF_MIDDLEDOWN;
    up_flag = MOUSEEVENTF_MIDDLEUP;
  }

  std::vector<INPUT> inputs;
  inputs.push_back(MakeMouseInput(
      MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK, ax,
      ay));
  for (int i = 0; i < count; ++i) {
    inputs.push_back(MakeMouseInput(down_flag));
    inputs.push_back(MakeMouseInput(up_flag));
  }

  UINT sent = ::SendInput(static_cast<UINT>(inputs.size()), inputs.data(),
                          sizeof(INPUT));
  if (sent != inputs.size()) {
    result->Error("execution_failed", "SendInput failed for click.");
    return;
  }
  result->Success();
}

void HandleInputType(
    const flutter::EncodableValue* arguments,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const flutter::EncodableMap* args = nullptr;
  std::string text;
  if (!GetMapArg(arguments, &args) || !GetStringArg(*args, "text", &text)) {
    result->Error("invalid_args", "Missing text argument.");
    return;
  }
  if (text.empty()) {
    result->Success();
    return;
  }

  std::wstring wide = Utf8ToWide(text);
  std::vector<INPUT> inputs;
  inputs.reserve(wide.size() * 2);

  for (size_t i = 0; i < wide.size(); ++i) {
    wchar_t wc = wide[i];
    if (wc == L'\r') {
      if (i + 1 < wide.size() && wide[i + 1] == L'\n') continue;
      inputs.push_back(MakeKeyInput(static_cast<WORD>(VK_RETURN), false));
      inputs.push_back(MakeKeyInput(static_cast<WORD>(VK_RETURN), true));
      continue;
    }
    if (wc == L'\n') {
      inputs.push_back(MakeKeyInput(static_cast<WORD>(VK_RETURN), false));
      inputs.push_back(MakeKeyInput(static_cast<WORD>(VK_RETURN), true));
      continue;
    }
    if (wc == L'\t') {
      inputs.push_back(MakeKeyInput(static_cast<WORD>(VK_TAB), false));
      inputs.push_back(MakeKeyInput(static_cast<WORD>(VK_TAB), true));
      continue;
    }

    INPUT down{};
    down.type = INPUT_KEYBOARD;
    down.ki.wVk = 0;
    down.ki.wScan = static_cast<WORD>(wc);
    down.ki.dwFlags = KEYEVENTF_UNICODE;
    inputs.push_back(down);

    INPUT up = down;
    up.ki.dwFlags = KEYEVENTF_UNICODE | KEYEVENTF_KEYUP;
    inputs.push_back(up);
  }

  if (!inputs.empty()) {
    UINT sent = ::SendInput(static_cast<UINT>(inputs.size()), inputs.data(),
                            sizeof(INPUT));
    if (sent != inputs.size()) {
      result->Error("execution_failed", "SendInput failed for text input.");
      return;
    }
  }
  result->Success();
}

void HandleInputKey(
    const flutter::EncodableValue* arguments,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const flutter::EncodableMap* args = nullptr;
  std::string key;
  if (!GetMapArg(arguments, &args) || !GetStringArg(*args, "key", &key)) {
    result->Error("invalid_args", "Missing key argument.");
    return;
  }

  struct WinModifierKey {
    WORD vk;
    bool extended;
  };
  std::vector<WinModifierKey> mod_keys;
  bool ctrl_held = false;
  bool alt_held = false;
  bool shift_held = false;
  if (const auto* mods_val = LookupMapKey(*args, "modifiers")) {
    if (const auto* mods_list = std::get_if<flutter::EncodableList>(mods_val)) {
      for (const auto& item : *mods_list) {
        const auto* mod = std::get_if<std::string>(&item);
        if (!mod) continue;
        if (*mod == "ctrl") {
          mod_keys.push_back(WinModifierKey{static_cast<WORD>(VK_CONTROL), false});
          ctrl_held = true;
        } else if (*mod == "alt") {
          mod_keys.push_back(WinModifierKey{static_cast<WORD>(VK_MENU), false});
          alt_held = true;
        } else if (*mod == "shift") {
          mod_keys.push_back(WinModifierKey{static_cast<WORD>(VK_SHIFT), false});
          shift_held = true;
        } else if (*mod == "meta") {
          mod_keys.push_back(WinModifierKey{static_cast<WORD>(VK_LWIN), true});
        }
      }
    }
  }

  WORD vk = 0;
  bool extended = false;
  WORD extra_mod_mask = 0;
  if (!LookupWinVirtualKey(key, &vk, &extended, &extra_mod_mask)) {
    result->Error("invalid_args", "Unsupported Windows key: " + key);
    return;
  }

  std::vector<WORD> auto_mods;
  if ((extra_mod_mask & 0x01) != 0 && !shift_held) {
    auto_mods.push_back(static_cast<WORD>(VK_SHIFT));
  }
  if ((extra_mod_mask & 0x02) != 0 && !ctrl_held) {
    auto_mods.push_back(static_cast<WORD>(VK_CONTROL));
  }
  if ((extra_mod_mask & 0x04) != 0 && !alt_held) {
    auto_mods.push_back(static_cast<WORD>(VK_MENU));
  }

  std::vector<INPUT> inputs;
  for (const auto& m : mod_keys) {
    inputs.push_back(MakeKeyInput(m.vk, false, m.extended));
  }
  for (WORD am : auto_mods) {
    inputs.push_back(MakeKeyInput(am, false, false));
  }
  inputs.push_back(MakeKeyInput(vk, false, extended));
  inputs.push_back(MakeKeyInput(vk, true, extended));
  for (auto it = auto_mods.rbegin(); it != auto_mods.rend(); ++it) {
    inputs.push_back(MakeKeyInput(*it, true, false));
  }
  for (auto it = mod_keys.rbegin(); it != mod_keys.rend(); ++it) {
    inputs.push_back(MakeKeyInput(it->vk, true, it->extended));
  }

  UINT sent = ::SendInput(static_cast<UINT>(inputs.size()), inputs.data(),
                          sizeof(INPUT));
  if (sent != inputs.size()) {
    result->Error("execution_failed", "SendInput failed for key chord.");
    return;
  }
  result->Success();
}

void HandleInputScroll(
    const flutter::EncodableValue* arguments,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const flutter::EncodableMap* args = nullptr;
  double x = 0.0;
  double y = 0.0;
  double dx = 0.0;
  double dy = 0.0;
  if (!GetMapArg(arguments, &args) || !GetDoubleArg(*args, "x", &x) ||
      !GetDoubleArg(*args, "y", &y) || !GetDoubleArg(*args, "dx", &dx) ||
      !GetDoubleArg(*args, "dy", &dy)) {
    result->Error("invalid_args", "Missing scroll coordinates/deltas.");
    return;
  }

  LONG ax = 0;
  LONG ay = 0;
  MapToVirtualAbsolute(x, y, &ax, &ay);

  auto to_wheel_data = [](double delta) -> DWORD {
    if (delta == 0.0) return 0;
    double ticks =
        std::abs(delta) < 20.0 ? delta : (delta / 40.0);
    LONG amount = static_cast<LONG>(std::llround(ticks * WHEEL_DELTA));
    if (amount == 0) amount = delta > 0 ? WHEEL_DELTA : -WHEEL_DELTA;
    return static_cast<DWORD>(amount);
  };

  std::vector<INPUT> inputs;
  inputs.push_back(MakeMouseInput(
      MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK, ax,
      ay));
  if (dy != 0.0) {
    // Positive dy scrolls down -> negative WHEEL_DELTA in Win32.
    DWORD vdata = to_wheel_data(-dy);
    inputs.push_back(MakeMouseInput(MOUSEEVENTF_WHEEL, 0, 0, vdata));
  }
  if (dx != 0.0) {
    DWORD hdata = to_wheel_data(dx);
    inputs.push_back(MakeMouseInput(MOUSEEVENTF_HWHEEL, 0, 0, hdata));
  }

  UINT sent = ::SendInput(static_cast<UINT>(inputs.size()), inputs.data(),
                          sizeof(INPUT));
  if (sent != inputs.size()) {
    result->Error("execution_failed", "SendInput failed for scroll.");
    return;
  }
  result->Success();
}

void HandleInputDrag(
    const flutter::EncodableValue* arguments,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const flutter::EncodableMap* args = nullptr;
  double x1 = 0.0;
  double y1 = 0.0;
  double x2 = 0.0;
  double y2 = 0.0;
  int duration_ms = 300;
  if (!GetMapArg(arguments, &args) || !GetDoubleArg(*args, "x1", &x1) ||
      !GetDoubleArg(*args, "y1", &y1) || !GetDoubleArg(*args, "x2", &x2) ||
      !GetDoubleArg(*args, "y2", &y2)) {
    result->Error("invalid_args", "Missing drag coordinates.");
    return;
  }
  GetIntArg(*args, "durationMs", &duration_ms);
  duration_ms = std::clamp(duration_ms, 1, 2000);

  LONG ax1 = 0;
  LONG ay1 = 0;
  MapToVirtualAbsolute(x1, y1, &ax1, &ay1);
  INPUT start_seq[2] = {
      MakeMouseInput(
          MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK,
          ax1, ay1),
      MakeMouseInput(MOUSEEVENTF_LEFTDOWN),
  };
  if (::SendInput(2, start_seq, sizeof(INPUT)) != 2) {
    result->Error("execution_failed", "SendInput failed starting drag.");
    return;
  }

  const int steps = 10;
  const DWORD step_ms = static_cast<DWORD>(std::max(1, duration_ms / steps));
  for (int i = 1; i <= steps; ++i) {
    ::Sleep(step_ms);
    const double t = static_cast<double>(i) / steps;
    LONG cx = 0;
    LONG cy = 0;
    MapToVirtualAbsolute(x1 + (x2 - x1) * t, y1 + (y2 - y1) * t, &cx, &cy);
    INPUT move = MakeMouseInput(
        MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK, cx,
        cy);
    if (::SendInput(1, &move, sizeof(INPUT)) != 1) {
      INPUT abort_up = MakeMouseInput(MOUSEEVENTF_LEFTUP);
      ::SendInput(1, &abort_up, sizeof(INPUT));
      result->Error("execution_failed", "SendInput failed during drag.");
      return;
    }
  }

  INPUT up = MakeMouseInput(MOUSEEVENTF_LEFTUP);
  if (::SendInput(1, &up, sizeof(INPUT)) != 1) {
    result->Error("execution_failed", "SendInput failed ending drag.");
    return;
  }
  result->Success();
}

}  // namespace

std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
CreateDesktopDeviceChannel(flutter::BinaryMessenger* messenger) {
  auto channel =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, kDesktopDeviceChannelName,
          &flutter::StandardMethodCodec::GetInstance());

  channel->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
             result) {
        const std::string& method = call.method_name();
        if (method == "checkCapabilities") {
          flutter::EncodableMap resp;
          resp[flutter::EncodableValue("screen")] =
              flutter::EncodableValue(true);
          resp[flutter::EncodableValue("input")] =
              flutter::EncodableValue(true);
          result->Success(flutter::EncodableValue(std::move(resp)));
        } else if (method == "requestCapability") {
          result->Success();
        } else if (method == "captureScreen") {
          HandleCaptureScreen(call.arguments(), std::move(result));
        } else if (method == "inputClick") {
          HandleInputClick(call.arguments(), std::move(result));
        } else if (method == "inputType") {
          HandleInputType(call.arguments(), std::move(result));
        } else if (method == "inputKey") {
          HandleInputKey(call.arguments(), std::move(result));
        } else if (method == "inputScroll") {
          HandleInputScroll(call.arguments(), std::move(result));
        } else if (method == "inputDrag") {
          HandleInputDrag(call.arguments(), std::move(result));
        } else {
          result->NotImplemented();
        }
      });

  return channel;
}
