#include "desktop_device_channel.h"

#include <windows.h>
#include <objbase.h>
#include <wincodec.h>

#include <flutter/standard_method_codec.h>

#include <algorithm>
#include <cctype>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <cstdlib>
#include <deque>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <variant>
#include <vector>

namespace {

constexpr char kDesktopDeviceChannelName[] =
    "dev.ensemble.ensemble_client/desktop_device";
constexpr UINT kWmCompleteTask = WM_APP + 1;
constexpr wchar_t kCallbackWindowClassName[] =
    L"EnsembleDesktopDeviceCallbackWindow";

struct CancelSignal {
  std::mutex mu;
  std::condition_variable cv;
  bool cancelled = false;

  bool IsCancelled() {
    std::lock_guard<std::mutex> lock(mu);
    return cancelled;
  }

  void Cancel() {
    {
      std::lock_guard<std::mutex> lock(mu);
      cancelled = true;
    }
    cv.notify_all();
  }

  bool WaitForMs(DWORD ms) {
    std::unique_lock<std::mutex> lock(mu);
    return cv.wait_for(lock, std::chrono::milliseconds(ms),
                       [this]() { return cancelled; });
  }
};

struct CompletedResult {
  std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result;
  bool is_error = false;
  bool has_value = false;
  std::string error_code;
  std::string error_message;
  flutter::EncodableValue value;

  static CompletedResult Ok(
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> res) {
    CompletedResult out;
    out.result = std::move(res);
    return out;
  }

  static CompletedResult OkValue(
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> res,
      flutter::EncodableValue val) {
    CompletedResult out;
    out.result = std::move(res);
    out.has_value = true;
    out.value = std::move(val);
    return out;
  }

  static CompletedResult Err(
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> res,
      std::string code,
      std::string msg) {
    CompletedResult out;
    out.result = std::move(res);
    out.is_error = true;
    out.error_code = std::move(code);
    out.error_message = std::move(msg);
    return out;
  }
};

enum class TaskOp {
  kCaptureScreen,
  kInputClick,
  kInputType,
  kInputKey,
  kInputScroll,
  kInputDrag,
};

struct QueuedTask {
  TaskOp op = TaskOp::kCaptureScreen;
  std::string op_id;
  std::shared_ptr<CancelSignal> cancel;
  std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result;

  int display = 0;
  int max_width = 1600;
  int max_bytes = 1572864;

  double x = 0.0;
  double y = 0.0;
  double x2 = 0.0;
  double y2 = 0.0;
  double dx = 0.0;
  double dy = 0.0;
  std::string button = "left";
  int count = 1;
  int duration_ms = 300;
  std::string text;
  std::vector<std::string> modifiers;
  std::string key;
};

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

CompletedResult RunCaptureScreen(QueuedTask& task) {
  if (task.cancel && task.cancel->IsCancelled()) {
    return CompletedResult::Err(std::move(task.result), "cancelled",
                                "Screen capture was cancelled.");
  }

  const int display = task.display;
  const int max_width = task.max_width;
  const int max_bytes = task.max_bytes;

  const std::vector<MonitorRect> monitors = EnumerateMonitors();
  if (display < 0 || display >= static_cast<int>(monitors.size())) {
    return CompletedResult::Err(std::move(task.result), "invalid_args",
                                "Display index out of range.");
  }

  const MonitorRect target = monitors[static_cast<size_t>(display)];
  if (target.width <= 0 || target.height <= 0) {
    return CompletedResult::Err(std::move(task.result), "execution_failed",
                                "Monitor has zero dimensions.");
  }

  HDC screen_dc = ::GetDC(nullptr);
  if (!screen_dc) {
    return CompletedResult::Err(std::move(task.result), "execution_failed",
                                "GetDC(nullptr) failed.");
  }
  HDC mem_dc = ::CreateCompatibleDC(screen_dc);
  if (!mem_dc) {
    ::ReleaseDC(nullptr, screen_dc);
    return CompletedResult::Err(std::move(task.result), "execution_failed",
                                "CreateCompatibleDC failed.");
  }
  HBITMAP hbm =
      ::CreateCompatibleBitmap(screen_dc, target.width, target.height);
  if (!hbm) {
    ::DeleteDC(mem_dc);
    ::ReleaseDC(nullptr, screen_dc);
    return CompletedResult::Err(std::move(task.result), "execution_failed",
                                "CreateCompatibleBitmap failed.");
  }

  HGDIOBJ old_obj = ::SelectObject(mem_dc, hbm);
  BOOL blt_ok = ::BitBlt(mem_dc, 0, 0, target.width, target.height, screen_dc,
                         target.x, target.y, SRCCOPY | CAPTUREBLT);
  ::SelectObject(mem_dc, old_obj);
  ::DeleteDC(mem_dc);
  ::ReleaseDC(nullptr, screen_dc);

  if (!blt_ok) {
    ::DeleteObject(hbm);
    return CompletedResult::Err(std::move(task.result), "execution_failed",
                                "BitBlt failed.");
  }

  if (task.cancel && task.cancel->IsCancelled()) {
    ::DeleteObject(hbm);
    return CompletedResult::Err(std::move(task.result), "cancelled",
                                "Screen capture was cancelled.");
  }

  ComPtr<IWICImagingFactory> factory;
  HRESULT hr = ::CoCreateInstance(CLSID_WICImagingFactory, nullptr,
                                  CLSCTX_INPROC_SERVER,
                                  IID_PPV_ARGS(factory.GetAddressOf()));
  if (FAILED(hr) || !factory) {
    ::DeleteObject(hbm);
    return CompletedResult::Err(std::move(task.result), "execution_failed",
                                "CoCreateInstance(WICImagingFactory) failed.");
  }

  ComPtr<IWICBitmap> wic_bitmap;
  hr = factory->CreateBitmapFromHBITMAP(
      hbm, nullptr, WICBitmapIgnoreAlpha, wic_bitmap.GetAddressOf());
  ::DeleteObject(hbm);
  if (FAILED(hr) || !wic_bitmap) {
    return CompletedResult::Err(std::move(task.result), "execution_failed",
                                "CreateBitmapFromHBITMAP failed.");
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
    if (task.cancel && task.cancel->IsCancelled()) {
      return CompletedResult::Err(std::move(task.result), "cancelled",
                                  "Screen capture was cancelled.");
    }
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
      if (task.cancel && task.cancel->IsCancelled()) {
        return CompletedResult::Err(std::move(task.result), "cancelled",
                                    "Screen capture was cancelled.");
      }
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
    return CompletedResult::Err(
        std::move(task.result), "execution_failed",
        "Failed to encode screenshot as JPEG within byte limit.");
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
  return CompletedResult::OkValue(std::move(task.result),
                                  flutter::EncodableValue(std::move(resp)));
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

CompletedResult RunInputClick(QueuedTask& task) {
  if (task.cancel && task.cancel->IsCancelled()) {
    return CompletedResult::Err(std::move(task.result), "cancelled",
                                "Click was cancelled.");
  }

  const int count = std::max(1, task.count);
  LONG ax = 0;
  LONG ay = 0;
  MapToVirtualAbsolute(task.x, task.y, &ax, &ay);

  DWORD down_flag = MOUSEEVENTF_LEFTDOWN;
  DWORD up_flag = MOUSEEVENTF_LEFTUP;
  if (task.button == "right") {
    down_flag = MOUSEEVENTF_RIGHTDOWN;
    up_flag = MOUSEEVENTF_RIGHTUP;
  } else if (task.button == "middle") {
    down_flag = MOUSEEVENTF_MIDDLEDOWN;
    up_flag = MOUSEEVENTF_MIDDLEUP;
  }

  INPUT move = MakeMouseInput(
      MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK, ax,
      ay);
  if (::SendInput(1, &move, sizeof(INPUT)) != 1) {
    return CompletedResult::Err(std::move(task.result), "execution_failed",
                                "SendInput failed moving cursor for click.");
  }

  for (int i = 0; i < count; ++i) {
    if (task.cancel && task.cancel->IsCancelled()) {
      return CompletedResult::Err(std::move(task.result), "cancelled",
                                  "Click was cancelled.");
    }
    INPUT pair[2] = {MakeMouseInput(down_flag), MakeMouseInput(up_flag)};
    if (::SendInput(2, pair, sizeof(INPUT)) != 2) {
      return CompletedResult::Err(std::move(task.result), "execution_failed",
                                  "SendInput failed for click.");
    }
  }
  return CompletedResult::Ok(std::move(task.result));
}

CompletedResult RunInputType(QueuedTask& task) {
  if (task.cancel && task.cancel->IsCancelled()) {
    return CompletedResult::Err(std::move(task.result), "cancelled",
                                "Text input was cancelled.");
  }
  if (task.text.empty()) {
    return CompletedResult::Ok(std::move(task.result));
  }

  std::wstring wide = Utf8ToWide(task.text);
  std::vector<INPUT> inputs;
  constexpr size_t kMaxBatchInputs = 64;
  inputs.reserve(kMaxBatchInputs);

  auto flush_batch = [&]() -> bool {
    if (inputs.empty()) return true;
    UINT sent = ::SendInput(static_cast<UINT>(inputs.size()), inputs.data(),
                            sizeof(INPUT));
    bool ok = (sent == inputs.size());
    inputs.clear();
    return ok;
  };

  for (size_t i = 0; i < wide.size(); ++i) {
    if (task.cancel && task.cancel->IsCancelled()) {
      return CompletedResult::Err(std::move(task.result), "cancelled",
                                  "Text input was cancelled.");
    }
    wchar_t wc = wide[i];
    if (wc == L'\r') {
      if (i + 1 < wide.size() && wide[i + 1] == L'\n') continue;
      inputs.push_back(MakeKeyInput(static_cast<WORD>(VK_RETURN), false));
      inputs.push_back(MakeKeyInput(static_cast<WORD>(VK_RETURN), true));
    } else if (wc == L'\n') {
      inputs.push_back(MakeKeyInput(static_cast<WORD>(VK_RETURN), false));
      inputs.push_back(MakeKeyInput(static_cast<WORD>(VK_RETURN), true));
    } else if (wc == L'\t') {
      inputs.push_back(MakeKeyInput(static_cast<WORD>(VK_TAB), false));
      inputs.push_back(MakeKeyInput(static_cast<WORD>(VK_TAB), true));
    } else {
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

    // Flush periodically (without splitting surrogate pairs) so cancellation
    // can stop long text typing mid-stream.
    const bool is_high_surrogate = (wc >= 0xD800 && wc <= 0xDBFF);
    if (!is_high_surrogate && inputs.size() >= kMaxBatchInputs) {
      if (!flush_batch()) {
        return CompletedResult::Err(std::move(task.result), "execution_failed",
                                    "SendInput failed for text input.");
      }
    }
  }

  if (!flush_batch()) {
    return CompletedResult::Err(std::move(task.result), "execution_failed",
                                "SendInput failed for text input.");
  }
  return CompletedResult::Ok(std::move(task.result));
}

CompletedResult RunInputKey(QueuedTask& task) {
  if (task.cancel && task.cancel->IsCancelled()) {
    return CompletedResult::Err(std::move(task.result), "cancelled",
                                "Key input was cancelled.");
  }

  struct WinModifierKey {
    WORD vk;
    bool extended;
  };
  std::vector<WinModifierKey> mod_keys;
  bool ctrl_held = false;
  bool alt_held = false;
  bool shift_held = false;
  for (const std::string& mod : task.modifiers) {
    if (mod == "ctrl") {
      mod_keys.push_back(WinModifierKey{static_cast<WORD>(VK_CONTROL), false});
      ctrl_held = true;
    } else if (mod == "alt") {
      mod_keys.push_back(WinModifierKey{static_cast<WORD>(VK_MENU), false});
      alt_held = true;
    } else if (mod == "shift") {
      mod_keys.push_back(WinModifierKey{static_cast<WORD>(VK_SHIFT), false});
      shift_held = true;
    } else if (mod == "meta") {
      mod_keys.push_back(WinModifierKey{static_cast<WORD>(VK_LWIN), true});
    }
  }

  WORD vk = 0;
  bool extended = false;
  WORD extra_mod_mask = 0;
  if (!LookupWinVirtualKey(task.key, &vk, &extended, &extra_mod_mask)) {
    return CompletedResult::Err(std::move(task.result), "invalid_args",
                                "Unsupported Windows key: " + task.key);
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
    return CompletedResult::Err(std::move(task.result), "execution_failed",
                                "SendInput failed for key chord.");
  }
  return CompletedResult::Ok(std::move(task.result));
}

CompletedResult RunInputScroll(QueuedTask& task) {
  if (task.cancel && task.cancel->IsCancelled()) {
    return CompletedResult::Err(std::move(task.result), "cancelled",
                                "Scroll was cancelled.");
  }

  LONG ax = 0;
  LONG ay = 0;
  MapToVirtualAbsolute(task.x, task.y, &ax, &ay);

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
  if (task.dy != 0.0) {
    // Positive dy scrolls down -> negative WHEEL_DELTA in Win32.
    DWORD vdata = to_wheel_data(-task.dy);
    inputs.push_back(MakeMouseInput(MOUSEEVENTF_WHEEL, 0, 0, vdata));
  }
  if (task.dx != 0.0) {
    DWORD hdata = to_wheel_data(task.dx);
    inputs.push_back(MakeMouseInput(MOUSEEVENTF_HWHEEL, 0, 0, hdata));
  }

  UINT sent = ::SendInput(static_cast<UINT>(inputs.size()), inputs.data(),
                          sizeof(INPUT));
  if (sent != inputs.size()) {
    return CompletedResult::Err(std::move(task.result), "execution_failed",
                                "SendInput failed for scroll.");
  }
  return CompletedResult::Ok(std::move(task.result));
}

CompletedResult RunInputDrag(QueuedTask& task) {
  if (task.cancel && task.cancel->IsCancelled()) {
    return CompletedResult::Err(std::move(task.result), "cancelled",
                                "Drag was cancelled.");
  }

  const int duration_ms = std::clamp(task.duration_ms, 1, 2000);
  LONG ax1 = 0;
  LONG ay1 = 0;
  MapToVirtualAbsolute(task.x, task.y, &ax1, &ay1);
  INPUT start_seq[2] = {
      MakeMouseInput(
          MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK,
          ax1, ay1),
      MakeMouseInput(MOUSEEVENTF_LEFTDOWN),
  };
  if (::SendInput(2, start_seq, sizeof(INPUT)) != 2) {
    return CompletedResult::Err(std::move(task.result), "execution_failed",
                                "SendInput failed starting drag.");
  }

  const int steps = 10;
  const DWORD step_ms = static_cast<DWORD>(std::max(1, duration_ms / steps));
  for (int i = 1; i <= steps; ++i) {
    bool aborted = false;
    if (task.cancel) {
      aborted = task.cancel->WaitForMs(step_ms);
    } else {
      ::Sleep(step_ms);
    }
    if (aborted) {
      INPUT abort_up = MakeMouseInput(MOUSEEVENTF_LEFTUP);
      ::SendInput(1, &abort_up, sizeof(INPUT));
      return CompletedResult::Err(std::move(task.result), "cancelled",
                                  "Drag was cancelled.");
    }

    const double t = static_cast<double>(i) / steps;
    LONG cx = 0;
    LONG cy = 0;
    MapToVirtualAbsolute(task.x + (task.x2 - task.x) * t,
                         task.y + (task.y2 - task.y) * t, &cx, &cy);
    INPUT move = MakeMouseInput(
        MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK, cx,
        cy);
    if (::SendInput(1, &move, sizeof(INPUT)) != 1) {
      INPUT abort_up = MakeMouseInput(MOUSEEVENTF_LEFTUP);
      ::SendInput(1, &abort_up, sizeof(INPUT));
      return CompletedResult::Err(std::move(task.result), "execution_failed",
                                  "SendInput failed during drag.");
    }
  }

  INPUT up = MakeMouseInput(MOUSEEVENTF_LEFTUP);
  if (::SendInput(1, &up, sizeof(INPUT)) != 1) {
    return CompletedResult::Err(std::move(task.result), "execution_failed",
                                "SendInput failed ending drag.");
  }
  return CompletedResult::Ok(std::move(task.result));
}

class DesktopChannelDispatcher {
 public:
  DesktopChannelDispatcher() = default;
  ~DesktopChannelDispatcher() { Shutdown(); }

  DesktopChannelDispatcher(const DesktopChannelDispatcher&) = delete;
  DesktopChannelDispatcher& operator=(const DesktopChannelDispatcher&) = delete;

  bool Init() {
    HINSTANCE hinst = ::GetModuleHandleW(nullptr);
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = CallbackWndProc;
    wc.hInstance = hinst;
    wc.lpszClassName = kCallbackWindowClassName;
    ::RegisterClassExW(&wc);

    callback_hwnd_ = ::CreateWindowExW(
        0, kCallbackWindowClassName, L"", 0, 0, 0, 0, 0, HWND_MESSAGE, nullptr,
        hinst, nullptr);
    if (!callback_hwnd_) {
      return false;
    }
    ::SetWindowLongPtrW(callback_hwnd_, GWLP_USERDATA,
                        reinterpret_cast<LONG_PTR>(this));

    worker_thread_ = std::thread([this]() { WorkerLoop(); });
    return true;
  }

  void Shutdown() {
    {
      std::lock_guard<std::mutex> lock(queue_mutex_);
      if (shutting_down_) return;
      shutting_down_ = true;
    }
    {
      std::lock_guard<std::mutex> lock(ops_mutex_);
      for (auto& entry : active_ops_) {
        if (entry.second) entry.second->Cancel();
      }
      active_ops_.clear();
    }
    queue_cv_.notify_all();
    if (worker_thread_.joinable()) {
      worker_thread_.join();
    }
    {
      std::lock_guard<std::mutex> lock(callback_mutex_);
      completed_results_.clear();
    }
    if (callback_hwnd_) {
      ::SetWindowLongPtrW(callback_hwnd_, GWLP_USERDATA, 0);
      ::DestroyWindow(callback_hwnd_);
      callback_hwnd_ = nullptr;
    }
  }

  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
    const std::string& method = call.method_name();
    if (method == "checkCapabilities") {
      flutter::EncodableMap resp;
      resp[flutter::EncodableValue("screen")] = flutter::EncodableValue(true);
      resp[flutter::EncodableValue("input")] = flutter::EncodableValue(true);
      result->Success(flutter::EncodableValue(std::move(resp)));
      return;
    }
    if (method == "requestCapability") {
      result->Success();
      return;
    }
    if (method == "cancelOperation") {
      const flutter::EncodableMap* args = nullptr;
      std::string op_id;
      if (GetMapArg(call.arguments(), &args) &&
          GetStringArg(*args, "opId", &op_id)) {
        CancelOp(op_id);
      }
      result->Success();
      return;
    }

    QueuedTask task;
    task.result = std::move(result);
    const flutter::EncodableMap* args = nullptr;
    GetMapArg(call.arguments(), &args);
    if (args) {
      GetStringArg(*args, "opId", &task.op_id);
    }

    if (method == "captureScreen") {
      task.op = TaskOp::kCaptureScreen;
      if (args) {
        GetIntArg(*args, "display", &task.display);
        GetIntArg(*args, "maxWidth", &task.max_width);
        GetIntArg(*args, "maxBytes", &task.max_bytes);
      }
    } else if (method == "inputClick") {
      if (!args || !GetDoubleArg(*args, "x", &task.x) ||
          !GetDoubleArg(*args, "y", &task.y)) {
        task.result->Error("invalid_args", "Missing x/y coordinates.");
        return;
      }
      task.op = TaskOp::kInputClick;
      GetStringArg(*args, "button", &task.button);
      GetIntArg(*args, "count", &task.count);
    } else if (method == "inputType") {
      if (!args || !GetStringArg(*args, "text", &task.text)) {
        task.result->Error("invalid_args", "Missing text argument.");
        return;
      }
      task.op = TaskOp::kInputType;
    } else if (method == "inputKey") {
      if (!args || !GetStringArg(*args, "key", &task.key)) {
        task.result->Error("invalid_args", "Missing key argument.");
        return;
      }
      task.op = TaskOp::kInputKey;
      if (const auto* mods_val = LookupMapKey(*args, "modifiers")) {
        if (const auto* mods_list =
                std::get_if<flutter::EncodableList>(mods_val)) {
          for (const auto& item : *mods_list) {
            if (const auto* mod = std::get_if<std::string>(&item)) {
              task.modifiers.push_back(*mod);
            }
          }
        }
      }
    } else if (method == "inputScroll") {
      if (!args || !GetDoubleArg(*args, "x", &task.x) ||
          !GetDoubleArg(*args, "y", &task.y) ||
          !GetDoubleArg(*args, "dx", &task.dx) ||
          !GetDoubleArg(*args, "dy", &task.dy)) {
        task.result->Error("invalid_args", "Missing scroll coordinates/deltas.");
        return;
      }
      task.op = TaskOp::kInputScroll;
    } else if (method == "inputDrag") {
      if (!args || !GetDoubleArg(*args, "x1", &task.x) ||
          !GetDoubleArg(*args, "y1", &task.y) ||
          !GetDoubleArg(*args, "x2", &task.x2) ||
          !GetDoubleArg(*args, "y2", &task.y2)) {
        task.result->Error("invalid_args", "Missing drag coordinates.");
        return;
      }
      task.op = TaskOp::kInputDrag;
      GetIntArg(*args, "durationMs", &task.duration_ms);
    } else {
      task.result->NotImplemented();
      return;
    }

    task.cancel = std::make_shared<CancelSignal>();
    if (!task.op_id.empty()) {
      std::lock_guard<std::mutex> lock(ops_mutex_);
      active_ops_[task.op_id] = task.cancel;
    }

    {
      std::lock_guard<std::mutex> lock(queue_mutex_);
      if (shutting_down_) {
        task.result->Error("cancelled", "Desktop channel is shutting down.");
        return;
      }
      task_queue_.push_back(std::move(task));
    }
    queue_cv_.notify_one();
  }

 private:
  void CancelOp(const std::string& op_id) {
    if (op_id.empty()) return;
    std::shared_ptr<CancelSignal> sig;
    {
      std::lock_guard<std::mutex> lock(ops_mutex_);
      auto it = active_ops_.find(op_id);
      if (it != active_ops_.end()) {
        sig = it->second;
      }
    }
    if (sig) {
      sig->Cancel();
    }
  }

  void EraseOp(const std::string& op_id) {
    if (op_id.empty()) return;
    std::lock_guard<std::mutex> lock(ops_mutex_);
    active_ops_.erase(op_id);
  }

  void WorkerLoop() {
    const HRESULT com_hr = ::CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    for (;;) {
      QueuedTask task;
      {
        std::unique_lock<std::mutex> lock(queue_mutex_);
        queue_cv_.wait(lock, [this]() {
          return shutting_down_ || !task_queue_.empty();
        });
        if (shutting_down_ && task_queue_.empty()) {
          break;
        }
        task = std::move(task_queue_.front());
        task_queue_.pop_front();
      }

      const std::string op_id = task.op_id;
      CompletedResult completed;
      switch (task.op) {
        case TaskOp::kCaptureScreen:
          completed = RunCaptureScreen(task);
          break;
        case TaskOp::kInputClick:
          completed = RunInputClick(task);
          break;
        case TaskOp::kInputType:
          completed = RunInputType(task);
          break;
        case TaskOp::kInputKey:
          completed = RunInputKey(task);
          break;
        case TaskOp::kInputScroll:
          completed = RunInputScroll(task);
          break;
        case TaskOp::kInputDrag:
          completed = RunInputDrag(task);
          break;
      }
      EraseOp(op_id);

      {
        std::lock_guard<std::mutex> lock(callback_mutex_);
        completed_results_.push_back(std::move(completed));
      }
      if (callback_hwnd_) {
        ::PostMessageW(callback_hwnd_, kWmCompleteTask, 0, 0);
      }
    }
    if (SUCCEEDED(com_hr)) {
      ::CoUninitialize();
    }
  }

  void DrainCompletedOnPlatformThread() {
    std::deque<CompletedResult> local;
    {
      std::lock_guard<std::mutex> lock(callback_mutex_);
      local.swap(completed_results_);
    }
    for (auto& item : local) {
      if (!item.result) continue;
      if (item.is_error) {
        item.result->Error(item.error_code, item.error_message);
      } else if (item.has_value) {
        item.result->Success(std::move(item.value));
      } else {
        item.result->Success();
      }
    }
  }

  static LRESULT CALLBACK CallbackWndProc(HWND hwnd,
                                          UINT message,
                                          WPARAM wparam,
                                          LPARAM lparam) {
    if (message == kWmCompleteTask) {
      auto* self = reinterpret_cast<DesktopChannelDispatcher*>(
          ::GetWindowLongPtrW(hwnd, GWLP_USERDATA));
      if (self) {
        self->DrainCompletedOnPlatformThread();
      }
      return 0;
    }
    return ::DefWindowProcW(hwnd, message, wparam, lparam);
  }

  HWND callback_hwnd_ = nullptr;
  std::thread worker_thread_;

  std::mutex queue_mutex_;
  std::condition_variable queue_cv_;
  std::deque<QueuedTask> task_queue_;
  bool shutting_down_ = false;

  std::mutex ops_mutex_;
  std::unordered_map<std::string, std::shared_ptr<CancelSignal>> active_ops_;

  std::mutex callback_mutex_;
  std::deque<CompletedResult> completed_results_;
};

}  // namespace

std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
CreateDesktopDeviceChannel(flutter::BinaryMessenger* messenger) {
  auto channel =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, kDesktopDeviceChannelName,
          &flutter::StandardMethodCodec::GetInstance());

  auto dispatcher = std::make_shared<DesktopChannelDispatcher>();
  if (!dispatcher->Init()) {
    channel->SetMethodCallHandler(
        [](const flutter::MethodCall<flutter::EncodableValue>& /*call*/,
           std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
               result) {
          result->Error("execution_failed",
                        "Failed to initialize Windows desktop worker.");
        });
    return channel;
  }

  channel->SetMethodCallHandler(
      [dispatcher](
          const flutter::MethodCall<flutter::EncodableValue>& call,
          std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
              result) { dispatcher->HandleMethodCall(call, std::move(result)); });

  return channel;
}
