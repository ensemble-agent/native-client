#include "desktop_device_channel.h"

#include <dlfcn.h>
#include <gdk-pixbuf/gdk-pixbuf.h>
#include <gdk/gdk.h>
#include <gio/gio.h>
#ifdef GDK_WINDOWING_X11
#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <X11/keysym.h>
#include <gdk/gdkx.h>
#endif

#include <algorithm>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

namespace {

constexpr char kDesktopDeviceChannelName[] =
    "dev.ensemble.ensemble_client/desktop_device";

struct MonitorRect {
  int x;
  int y;
  int width;
  int height;
};

#ifdef GDK_WINDOWING_X11

struct XTestApi {
  void* handle = nullptr;
  Bool (*query_extension)(Display*, int*, int*, int*, int*) = nullptr;
  int (*fake_motion_event)(Display*, int, int, int, unsigned long) = nullptr;
  int (*fake_button_event)(Display*, unsigned int, Bool, unsigned long) =
      nullptr;
  int (*fake_key_event)(Display*, unsigned int, Bool, unsigned long) = nullptr;

  bool loaded() const {
    return query_extension != nullptr && fake_motion_event != nullptr &&
           fake_button_event != nullptr && fake_key_event != nullptr;
  }
};

XTestApi& get_xtest_api() {
  static std::once_flag once;
  static XTestApi api;
  std::call_once(once, []() {
    api.handle = dlopen("libXtst.so.6", RTLD_LAZY);
    if (!api.handle) {
      api.handle = dlopen("libXtst.so", RTLD_LAZY);
    }
    if (!api.handle) return;
    api.query_extension = reinterpret_cast<Bool (*)(
        Display*, int*, int*, int*, int*)>(
        dlsym(api.handle, "XTestQueryExtension"));
    api.fake_motion_event =
        reinterpret_cast<int (*)(Display*, int, int, int, unsigned long)>(
            dlsym(api.handle, "XTestFakeMotionEvent"));
    api.fake_button_event = reinterpret_cast<int (*)(
        Display*, unsigned int, Bool, unsigned long)>(
        dlsym(api.handle, "XTestFakeButtonEvent"));
    api.fake_key_event = reinterpret_cast<int (*)(
        Display*, unsigned int, Bool, unsigned long)>(
        dlsym(api.handle, "XTestFakeKeyEvent"));
  });
  return api;
}

struct CancelSignal {
  std::mutex mu;
  std::condition_variable cv;
  bool cancelled = false;

  bool is_cancelled() {
    std::lock_guard<std::mutex> lock(mu);
    return cancelled;
  }

  void cancel() {
    {
      std::lock_guard<std::mutex> lock(mu);
      cancelled = true;
    }
    cv.notify_all();
  }

  template <class Rep, class Period>
  bool wait_for(std::chrono::duration<Rep, Period> dur) {
    std::unique_lock<std::mutex> lock(mu);
    return cv.wait_for(lock, dur, [this]() { return cancelled; });
  }
};

struct ActiveOpsRegistry {
  std::mutex mu;
  std::unordered_map<std::string, std::shared_ptr<CancelSignal>> ops;

  void insert(const std::string& id, const std::shared_ptr<CancelSignal>& sig) {
    if (id.empty() || !sig) return;
    std::lock_guard<std::mutex> lock(mu);
    ops[id] = sig;
  }

  void erase(const std::string& id) {
    if (id.empty()) return;
    std::lock_guard<std::mutex> lock(mu);
    ops.erase(id);
  }

  void cancel(const std::string& id) {
    if (id.empty()) return;
    std::shared_ptr<CancelSignal> sig;
    {
      std::lock_guard<std::mutex> lock(mu);
      auto it = ops.find(id);
      if (it != ops.end()) {
        sig = it->second;
      }
    }
    if (sig) {
      sig->cancel();
    }
  }
};

ActiveOpsRegistry& get_active_ops() {
  static ActiveOpsRegistry registry;
  return registry;
}

int mask_shift(unsigned long mask) {
  if (mask == 0) return 0;
  int shift = 0;
  while ((mask & 1UL) == 0) {
    mask >>= 1;
    shift++;
  }
  return shift;
}

int mask_bits(unsigned long shifted_mask) {
  int bits = 0;
  while (shifted_mask & 1UL) {
    shifted_mask >>= 1;
    bits++;
  }
  return bits;
}

uint8_t extract_channel(unsigned long pixel, unsigned long mask) {
  if (mask == 0) return 0;
  int shift = mask_shift(mask);
  unsigned long raw = (pixel & mask) >> shift;
  int bits = mask_bits(mask >> shift);
  if (bits <= 0) return 0;
  if (bits == 8) return static_cast<uint8_t>(raw & 0xFF);
  if (bits > 8) return static_cast<uint8_t>((raw >> (bits - 8)) & 0xFF);
  return static_cast<uint8_t>((raw * 255UL) / ((1UL << bits) - 1UL));
}

#endif  // GDK_WINDOWING_X11

bool encode_pixbuf_to_jpeg(GdkPixbuf* source,
                           int max_width,
                           int max_bytes,
                           CancelSignal* cancel,
                           std::vector<uint8_t>* out_bytes,
                           int* out_width,
                           int* out_height,
                           bool* out_cancelled,
                           std::string* out_error) {
  if (out_cancelled) *out_cancelled = false;
  if (!source) {
    *out_error = "Null GdkPixbuf.";
    return false;
  }
  if (cancel && cancel->is_cancelled()) {
    if (out_cancelled) *out_cancelled = true;
    *out_error = "Operation was cancelled.";
    return false;
  }

  int orig_w = gdk_pixbuf_get_width(source);
  int orig_h = gdk_pixbuf_get_height(source);
  if (orig_w <= 0 || orig_h <= 0) {
    *out_error = "Captured image has zero dimensions.";
    return false;
  }

  int base_w = orig_w;
  int base_h = orig_h;
  if (max_width > 0 && orig_w > max_width) {
    base_w = max_width;
    base_h = std::max(
        1, static_cast<int>(std::llround(static_cast<double>(orig_h) *
                                        base_w / orig_w)));
  }

  double scale_factor = 1.0;
  const int qualities[] = {85, 70, 55, 40, 25};
  for (int scale_attempt = 0; scale_attempt < 4; ++scale_attempt) {
    if (cancel && cancel->is_cancelled()) {
      if (out_cancelled) *out_cancelled = true;
      *out_error = "Operation was cancelled.";
      return false;
    }
    int target_w = std::max(1, static_cast<int>(std::llround(base_w * scale_factor)));
    int target_h = std::max(1, static_cast<int>(std::llround(base_h * scale_factor)));

    GdkPixbuf* working = nullptr;
    if (target_w == orig_w && target_h == orig_h) {
      working = GDK_PIXBUF(g_object_ref(source));
    } else {
      working = gdk_pixbuf_scale_simple(
          source, target_w, target_h, GDK_INTERP_BILINEAR);
    }
    if (!working) {
      *out_error = "Failed to scale GdkPixbuf.";
      return false;
    }

    for (int q : qualities) {
      if (cancel && cancel->is_cancelled()) {
        g_object_unref(working);
        if (out_cancelled) *out_cancelled = true;
        *out_error = "Operation was cancelled.";
        return false;
      }
      gchar* buf = nullptr;
      gsize len = 0;
      GError* err = nullptr;
      std::string q_str = std::to_string(q);
      gboolean ok = gdk_pixbuf_save_to_buffer(
          working, &buf, &len, "jpeg", &err, "quality", q_str.c_str(), nullptr);
      if (!ok) {
        std::string msg = err ? err->message : "gdk_pixbuf_save_to_buffer failed";
        if (err) g_error_free(err);
        g_free(buf);
        g_object_unref(working);
        *out_error = msg;
        return false;
      }

      if (max_bytes <= 0 || static_cast<int64_t>(len) <= max_bytes) {
        out_bytes->assign(reinterpret_cast<const uint8_t*>(buf),
                          reinterpret_cast<const uint8_t*>(buf) + len);
        *out_width = gdk_pixbuf_get_width(working);
        *out_height = gdk_pixbuf_get_height(working);
        g_free(buf);
        g_object_unref(working);
        return true;
      }
      g_free(buf);
    }

    g_object_unref(working);
    scale_factor *= 0.75;
    if (base_w * scale_factor < 16.0 || base_h * scale_factor < 16.0) {
      break;
    }
  }

  *out_error = "Unable to compress JPEG within byte budget.";
  return false;
}

#ifdef GDK_WINDOWING_X11

KeySym lookup_named_keysym(const std::string& key) {
  if (key == "enter") return XK_Return;
  if (key == "tab") return XK_Tab;
  if (key == "esc") return XK_Escape;
  if (key == "backspace") return XK_BackSpace;
  if (key == "delete") return XK_Delete;
  if (key == "up") return XK_Up;
  if (key == "down") return XK_Down;
  if (key == "left") return XK_Left;
  if (key == "right") return XK_Right;
  if (key == "home") return XK_Home;
  if (key == "end") return XK_End;
  if (key == "pageup") return XK_Page_Up;
  if (key == "pagedown") return XK_Page_Down;
  if (key == "space") return XK_space;
  if (key == "+") return XK_plus;
  if (key == "-") return XK_minus;
  if (key == "f1") return XK_F1;
  if (key == "f2") return XK_F2;
  if (key == "f3") return XK_F3;
  if (key == "f4") return XK_F4;
  if (key == "f5") return XK_F5;
  if (key == "f6") return XK_F6;
  if (key == "f7") return XK_F7;
  if (key == "f8") return XK_F8;
  if (key == "f9") return XK_F9;
  if (key == "f10") return XK_F10;
  if (key == "f11") return XK_F11;
  if (key == "f12") return XK_F12;

  if (key.size() == 1) {
    unsigned char ch = static_cast<unsigned char>(key[0]);
    if (ch >= 0x20 && ch <= 0x7E) {
      return static_cast<KeySym>(ch);
    }
  }

  if (g_utf8_validate(key.c_str(), -1, nullptr) &&
      g_utf8_strlen(key.c_str(), -1) == 1) {
    gunichar cp = g_utf8_get_char(key.c_str());
    if (cp >= 0x20 && cp <= 0x7E) return static_cast<KeySym>(cp);
    return static_cast<KeySym>(0x01000000UL | cp);
  }
  return NoSymbol;
}

KeySym lookup_modifier_keysym(const std::string& mod) {
  if (mod == "ctrl") return XK_Control_L;
  if (mod == "alt") return XK_Alt_L;
  if (mod == "shift") return XK_Shift_L;
  if (mod == "meta") return XK_Super_L;
  return NoSymbol;
}

void send_keysym(Display* dpy,
                 XTestApi& xtest,
                 KeySym sym,
                 bool allow_shift_lookup,
                 bool shift_already_held,
                 CancelSignal* cancel) {
  if (sym == NoSymbol) return;
  KeyCode kc = XKeysymToKeycode(dpy, sym);
  bool need_shift = false;
  KeyCode remapped_kc = 0;
  KeySym* saved_syms = nullptr;
  int saved_syms_per_kc = 0;

  if (kc != 0 && allow_shift_lookup && !shift_already_held) {
    int syms_per_kc = 0;
    KeySym* syms = XGetKeyboardMapping(dpy, kc, 1, &syms_per_kc);
    if (syms) {
      if (syms_per_kc >= 2 && syms[0] != sym && syms[1] == sym) {
        need_shift = true;
      }
      XFree(syms);
    }
  } else if (kc == 0) {
    // Temporarily bind an unused keycode to emit Unicode / unmapped keysyms.
    int min_kc = 0;
    int max_kc = 0;
    XDisplayKeycodes(dpy, &min_kc, &max_kc);
    int count = max_kc - min_kc + 1;
    KeySym* map = XGetKeyboardMapping(dpy, min_kc, count, &saved_syms_per_kc);
    if (map && saved_syms_per_kc > 0) {
      for (int i = count - 1; i >= 0; --i) {
        bool all_empty = true;
        for (int j = 0; j < saved_syms_per_kc; ++j) {
          if (map[i * saved_syms_per_kc + j] != NoSymbol) {
            all_empty = false;
            break;
          }
        }
        if (all_empty) {
          remapped_kc = static_cast<KeyCode>(min_kc + i);
          saved_syms = map;
          break;
        }
      }
      if (remapped_kc == 0) {
        XFree(map);
      }
    } else if (map) {
      XFree(map);
    }

    if (remapped_kc != 0) {
      KeySym temp_sym = sym;
      XChangeKeyboardMapping(dpy, remapped_kc, 1, &temp_sym, 1);
      XSync(dpy, False);
      kc = remapped_kc;
    }
  }

  if (kc != 0) {
    KeyCode shift_kc = need_shift ? XKeysymToKeycode(dpy, XK_Shift_L) : 0;
    if (shift_kc != 0) {
      xtest.fake_key_event(dpy, shift_kc, True, CurrentTime);
    }
    xtest.fake_key_event(dpy, kc, True, CurrentTime);
    xtest.fake_key_event(dpy, kc, False, CurrentTime);
    if (shift_kc != 0) {
      xtest.fake_key_event(dpy, shift_kc, False, CurrentTime);
    }
    XSync(dpy, False);
  }

  if (remapped_kc != 0 && saved_syms != nullptr) {
    // Allow X11 clients to process MappingNotify + KeyPress/KeyRelease before restoring.
    if (cancel) {
      cancel->wait_for(std::chrono::milliseconds(50));
    } else {
      g_usleep(50000);
    }
    KeySym none = NoSymbol;
    XChangeKeyboardMapping(dpy, remapped_kc, 1, &none, 1);
    XSync(dpy, False);
    XFree(saved_syms);
  }
}

#endif  // GDK_WINDOWING_X11

std::vector<MonitorRect> collect_x11_monitors_on_main_thread() {
  std::vector<MonitorRect> monitors;
#ifdef GDK_WINDOWING_X11
  GdkDisplay* display = gdk_display_get_default();
  if (!display || !GDK_IS_X11_DISPLAY(display)) {
    return monitors;
  }
  int n = gdk_display_get_n_monitors(display);
  int primary_index = -1;
  for (int i = 0; i < n; ++i) {
    GdkMonitor* m = gdk_display_get_monitor(display, i);
    if (!m) continue;
    GdkRectangle rect{};
    gdk_monitor_get_geometry(m, &rect);
    int sf = std::max(1, gdk_monitor_get_scale_factor(m));
    MonitorRect mr{
        rect.x * sf,
        rect.y * sf,
        rect.width * sf,
        rect.height * sf,
    };
    if (gdk_monitor_is_primary(m) && primary_index < 0) {
      primary_index = static_cast<int>(monitors.size());
      monitors.insert(monitors.begin(), mr);
    } else {
      monitors.push_back(mr);
    }
  }
#endif
  return monitors;
}

bool get_string_arg(FlValue* map, const char* key, std::string* out) {
  if (!map || fl_value_get_type(map) != FL_VALUE_TYPE_MAP) return false;
  FlValue* val = fl_value_lookup_string(map, key);
  if (!val || fl_value_get_type(val) != FL_VALUE_TYPE_STRING) return false;
  *out = fl_value_get_string(val);
  return true;
}

bool get_double_arg(FlValue* map, const char* key, double* out) {
  if (!map || fl_value_get_type(map) != FL_VALUE_TYPE_MAP) return false;
  FlValue* val = fl_value_lookup_string(map, key);
  if (!val) return false;
  if (fl_value_get_type(val) == FL_VALUE_TYPE_FLOAT) {
    *out = fl_value_get_float(val);
    return true;
  }
  if (fl_value_get_type(val) == FL_VALUE_TYPE_INT) {
    *out = static_cast<double>(fl_value_get_int(val));
    return true;
  }
  return false;
}

bool get_int_arg(FlValue* map, const char* key, int* out) {
  if (!map || fl_value_get_type(map) != FL_VALUE_TYPE_MAP) return false;
  FlValue* val = fl_value_lookup_string(map, key);
  if (!val) return false;
  if (fl_value_get_type(val) == FL_VALUE_TYPE_INT) {
    *out = static_cast<int>(fl_value_get_int(val));
    return true;
  }
  if (fl_value_get_type(val) == FL_VALUE_TYPE_FLOAT) {
    *out = static_cast<int>(std::llround(fl_value_get_float(val)));
    return true;
  }
  return false;
}

enum class TaskOp {
  kCaptureScreen,
  kReencodeJpeg,
  kInputClick,
  kInputType,
  kInputKey,
  kInputScroll,
  kInputDrag,
};

struct DesktopTaskData {
  TaskOp op;
  FlMethodCall* method_call = nullptr;
  std::string op_id;
  std::shared_ptr<CancelSignal> cancel;
#ifdef GDK_WINDOWING_X11
  XImage* ximg = nullptr;
  int target_width = 0;
  int target_height = 0;
#endif

  int display = 0;
  int max_width = 1600;
  int max_bytes = 1572864;

  std::vector<uint8_t> input_bytes;

  double x = 0;
  double y = 0;
  double x2 = 0;
  double y2 = 0;
  double dx = 0;
  double dy = 0;
  std::string button = "left";
  int count = 1;
  int duration_ms = 300;
  std::string text;
  std::vector<std::string> modifiers;
  std::string key;

  // Results
  bool ok = false;
  std::string error_code = "execution_failed";
  std::string error_message;
  std::vector<uint8_t> jpeg_bytes;
  int out_width = 0;
  int out_height = 0;
  double native_width = 0;
  double native_height = 0;
  double origin_x = 0;
  double origin_y = 0;
  int resolved_display = 0;
  int display_count = 1;
};

void desktop_task_data_free(gpointer raw) {
  auto* data = static_cast<DesktopTaskData*>(raw);
  if (!data->op_id.empty()) {
    get_active_ops().erase(data->op_id);
  }
#ifdef GDK_WINDOWING_X11
  if (data->ximg) {
    XDestroyImage(data->ximg);
    data->ximg = nullptr;
  }
#endif
  if (data->method_call) {
    g_object_unref(data->method_call);
  }
  delete data;
}

void run_capture_screen_task(DesktopTaskData* data) {
#ifdef GDK_WINDOWING_X11
  XImage* ximg = data->ximg;
  if (!ximg) {
    data->error_code = "execution_failed";
    data->error_message = "Missing captured XImage.";
    return;
  }

  if (data->cancel && data->cancel->is_cancelled()) {
    XDestroyImage(ximg);
    data->ximg = nullptr;
    data->error_code = "cancelled";
    data->error_message = "Screen capture was cancelled.";
    return;
  }

  GdkPixbuf* pixbuf = gdk_pixbuf_new(
      GDK_COLORSPACE_RGB, FALSE, 8, data->target_width, data->target_height);
  if (!pixbuf) {
    XDestroyImage(ximg);
    data->ximg = nullptr;
    data->error_code = "execution_failed";
    data->error_message = "Failed to allocate GdkPixbuf.";
    return;
  }

  guchar* pixels = gdk_pixbuf_get_pixels(pixbuf);
  int rowstride = gdk_pixbuf_get_rowstride(pixbuf);
  unsigned long r_mask = ximg->red_mask;
  unsigned long g_mask = ximg->green_mask;
  unsigned long b_mask = ximg->blue_mask;
  if (r_mask == 0 && g_mask == 0 && b_mask == 0) {
    r_mask = 0x00FF0000UL;
    g_mask = 0x0000FF00UL;
    b_mask = 0x000000FFUL;
  }

  for (int row = 0; row < data->target_height; ++row) {
    if (data->cancel && data->cancel->is_cancelled()) {
      g_object_unref(pixbuf);
      XDestroyImage(ximg);
      data->ximg = nullptr;
      data->error_code = "cancelled";
      data->error_message = "Screen capture was cancelled.";
      return;
    }
    guchar* dst = pixels + row * rowstride;
    for (int col = 0; col < data->target_width; ++col) {
      unsigned long px = XGetPixel(ximg, col, row);
      dst[col * 3 + 0] = extract_channel(px, r_mask);
      dst[col * 3 + 1] = extract_channel(px, g_mask);
      dst[col * 3 + 2] = extract_channel(px, b_mask);
    }
  }

  XDestroyImage(ximg);
  data->ximg = nullptr;

  std::string err;
  bool cancelled = false;
  data->ok = encode_pixbuf_to_jpeg(pixbuf,
                                   data->max_width,
                                   data->max_bytes,
                                   data->cancel.get(),
                                   &data->jpeg_bytes,
                                   &data->out_width,
                                   &data->out_height,
                                   &cancelled,
                                   &err);
  g_object_unref(pixbuf);
  if (!data->ok) {
    data->error_code = cancelled ? "cancelled" : "execution_failed";
    data->error_message = err;
  }
#else
  data->error_code = "not_supported";
  data->error_message = "X11 support was not compiled in.";
#endif
}

void run_reencode_jpeg_task(DesktopTaskData* data) {
  if (data->cancel && data->cancel->is_cancelled()) {
    data->error_code = "cancelled";
    data->error_message = "JPEG re-encode was cancelled.";
    return;
  }
  if (data->input_bytes.empty()) {
    data->error_code = "invalid_args";
    data->error_message = "Empty JPEG buffer.";
    return;
  }
  GInputStream* stream = g_memory_input_stream_new_from_data(
      data->input_bytes.data(),
      static_cast<gssize>(data->input_bytes.size()),
      nullptr);
  GError* err = nullptr;
  GdkPixbuf* pixbuf = gdk_pixbuf_new_from_stream(stream, nullptr, &err);
  g_object_unref(stream);
  if (!pixbuf) {
    data->error_code = "execution_failed";
    data->error_message =
        err ? err->message : "Failed to decode JPEG for re-encoding.";
    if (err) g_error_free(err);
    return;
  }

  std::string enc_err;
  bool cancelled = false;
  data->ok = encode_pixbuf_to_jpeg(pixbuf,
                                   data->max_width,
                                   data->max_bytes,
                                   data->cancel.get(),
                                   &data->jpeg_bytes,
                                   &data->out_width,
                                   &data->out_height,
                                   &cancelled,
                                   &enc_err);
  g_object_unref(pixbuf);
  if (!data->ok) {
    data->error_code = cancelled ? "cancelled" : "execution_failed";
    data->error_message = enc_err;
  }
}

void run_xtest_input_task(DesktopTaskData* data) {
#ifdef GDK_WINDOWING_X11
  if (data->cancel && data->cancel->is_cancelled()) {
    data->error_code = "cancelled";
    data->error_message = "Input operation was cancelled.";
    return;
  }

  XTestApi& xtest = get_xtest_api();
  if (!xtest.loaded()) {
    data->error_code = "xtest_missing";
    data->error_message = "libXtst.so.6 is not available.";
    return;
  }

  Display* dpy = XOpenDisplay(nullptr);
  if (!dpy) {
    data->error_code = "execution_failed";
    data->error_message = "XOpenDisplay failed for XTest input.";
    return;
  }

  int ev_base = 0, err_base = 0, major = 0, minor = 0;
  if (!xtest.query_extension(dpy, &ev_base, &err_base, &major, &minor)) {
    XCloseDisplay(dpy);
    data->error_code = "xtest_missing";
    data->error_message = "X server does not expose XTEST extension.";
    return;
  }

  switch (data->op) {
    case TaskOp::kInputClick: {
      xtest.fake_motion_event(dpy,
                              -1,
                              static_cast<int>(std::llround(data->x)),
                              static_cast<int>(std::llround(data->y)),
                              CurrentTime);
      unsigned int btn = 1;
      if (data->button == "middle") btn = 2;
      if (data->button == "right") btn = 3;
      for (int i = 0; i < data->count; ++i) {
        if (data->cancel && data->cancel->is_cancelled()) {
          XFlush(dpy);
          XCloseDisplay(dpy);
          data->error_code = "cancelled";
          data->error_message = "Click was cancelled.";
          return;
        }
        xtest.fake_button_event(dpy, btn, True, CurrentTime);
        xtest.fake_button_event(dpy, btn, False, CurrentTime);
      }
      XFlush(dpy);
      data->ok = true;
      break;
    }
    case TaskOp::kInputScroll: {
      xtest.fake_motion_event(dpy,
                              -1,
                              static_cast<int>(std::llround(data->x)),
                              static_cast<int>(std::llround(data->y)),
                              CurrentTime);
      auto to_steps = [](double delta) -> int {
        if (delta == 0.0) return 0;
        if (std::abs(delta) < 20.0) {
          return delta > 0 ? static_cast<int>(std::ceil(delta))
                           : static_cast<int>(std::floor(delta));
        }
        int s = static_cast<int>(std::llround(delta / 40.0));
        return s == 0 ? (delta > 0 ? 1 : -1) : s;
      };
      int v_steps = to_steps(data->dy);
      if (v_steps != 0) {
        unsigned int btn = v_steps > 0 ? 5 : 4;
        for (int i = 0; i < std::abs(v_steps); ++i) {
          xtest.fake_button_event(dpy, btn, True, CurrentTime);
          xtest.fake_button_event(dpy, btn, False, CurrentTime);
        }
      }
      int h_steps = to_steps(data->dx);
      if (h_steps != 0) {
        unsigned int btn = h_steps > 0 ? 7 : 6;
        for (int i = 0; i < std::abs(h_steps); ++i) {
          xtest.fake_button_event(dpy, btn, True, CurrentTime);
          xtest.fake_button_event(dpy, btn, False, CurrentTime);
        }
      }
      XFlush(dpy);
      data->ok = true;
      break;
    }
    case TaskOp::kInputDrag: {
      xtest.fake_motion_event(dpy,
                              -1,
                              static_cast<int>(std::llround(data->x)),
                              static_cast<int>(std::llround(data->y)),
                              CurrentTime);
      xtest.fake_button_event(dpy, 1, True, CurrentTime);
      XFlush(dpy);
      const int duration_ms = std::max(1, std::min(2000, data->duration_ms));
      const int steps = 12;
      int sleep_us = std::max(1000, (duration_ms * 1000) / steps);
      for (int i = 1; i <= steps; ++i) {
        bool aborted = false;
        if (data->cancel) {
          aborted = data->cancel->wait_for(std::chrono::microseconds(sleep_us));
        } else {
          g_usleep(static_cast<gulong>(sleep_us));
        }
        if (aborted) {
          xtest.fake_button_event(dpy, 1, False, CurrentTime);
          XFlush(dpy);
          XCloseDisplay(dpy);
          data->error_code = "cancelled";
          data->error_message = "Drag was cancelled.";
          return;
        }
        double t = static_cast<double>(i) / steps;
        int cx = static_cast<int>(
            std::llround(data->x + (data->x2 - data->x) * t));
        int cy = static_cast<int>(
            std::llround(data->y + (data->y2 - data->y) * t));
        xtest.fake_motion_event(dpy, -1, cx, cy, CurrentTime);
        XFlush(dpy);
      }
      xtest.fake_button_event(dpy, 1, False, CurrentTime);
      XFlush(dpy);
      data->ok = true;
      break;
    }
    case TaskOp::kInputType: {
      const char* p = data->text.c_str();
      while (*p != '\0') {
        if (data->cancel && data->cancel->is_cancelled()) {
          XFlush(dpy);
          XCloseDisplay(dpy);
          data->error_code = "cancelled";
          data->error_message = "Text input was cancelled.";
          return;
        }
        gunichar cp = g_utf8_get_char(p);
        p = g_utf8_next_char(p);
        if (cp == '\r') continue;
        KeySym sym = NoSymbol;
        if (cp == '\n') {
          sym = XK_Return;
        } else if (cp == '\t') {
          sym = XK_Tab;
        } else if (cp >= 0x20 && cp <= 0x7E) {
          sym = static_cast<KeySym>(cp);
        } else {
          sym = static_cast<KeySym>(0x01000000UL | cp);
        }
        send_keysym(dpy, xtest, sym, true, false, data->cancel.get());
      }
      XFlush(dpy);
      data->ok = true;
      break;
    }
    case TaskOp::kInputKey: {
      std::vector<KeyCode> held_mods;
      bool shift_held = false;
      for (const std::string& mod : data->modifiers) {
        if (mod == "shift") shift_held = true;
        KeySym msym = lookup_modifier_keysym(mod);
        if (msym != NoSymbol) {
          KeyCode mkc = XKeysymToKeycode(dpy, msym);
          if (mkc != 0) {
            xtest.fake_key_event(dpy, mkc, True, CurrentTime);
            held_mods.push_back(mkc);
          }
        }
      }
      KeySym ksym = lookup_named_keysym(data->key);
      if (ksym == NoSymbol) {
        for (auto it = held_mods.rbegin(); it != held_mods.rend(); ++it) {
          xtest.fake_key_event(dpy, *it, False, CurrentTime);
        }
        XFlush(dpy);
        XCloseDisplay(dpy);
        data->error_code = "invalid_args";
        data->error_message = "Unsupported X11 key: " + data->key;
        return;
      }
      send_keysym(dpy, xtest, ksym, true, shift_held, data->cancel.get());
      for (auto it = held_mods.rbegin(); it != held_mods.rend(); ++it) {
        xtest.fake_key_event(dpy, *it, False, CurrentTime);
      }
      XFlush(dpy);
      data->ok = true;
      break;
    }
    default:
      break;
  }

  XCloseDisplay(dpy);
#else
  data->error_code = "not_supported";
  data->error_message = "X11 support was not compiled in.";
#endif
}

void worker_thread_func(GTask* task,
                        gpointer source_object,
                        gpointer task_data,
                        GCancellable* cancellable) {
  (void)source_object;
  (void)cancellable;
  auto* data = static_cast<DesktopTaskData*>(task_data);
  switch (data->op) {
    case TaskOp::kCaptureScreen:
      run_capture_screen_task(data);
      break;
    case TaskOp::kReencodeJpeg:
      run_reencode_jpeg_task(data);
      break;
    case TaskOp::kInputClick:
    case TaskOp::kInputType:
    case TaskOp::kInputKey:
    case TaskOp::kInputScroll:
    case TaskOp::kInputDrag:
      run_xtest_input_task(data);
      break;
  }
  g_task_return_boolean(task, TRUE);
}

void on_task_completed(GObject* source, GAsyncResult* res, gpointer user_data) {
  (void)source;
  (void)user_data;
  GTask* task = G_TASK(res);
  auto* data = static_cast<DesktopTaskData*>(g_task_get_task_data(task));

  g_autoptr(FlMethodResponse) response = nullptr;
  if (!data->ok) {
    response = FL_METHOD_RESPONSE(fl_method_error_response_new(
        data->error_code.c_str(), data->error_message.c_str(), nullptr));
  } else if (data->op == TaskOp::kCaptureScreen ||
             data->op == TaskOp::kReencodeJpeg) {
    g_autoptr(FlValue) map = fl_value_new_map();
    fl_value_set_string_take(
        map,
        "bytes",
        fl_value_new_uint8_list(data->jpeg_bytes.data(),
                                data->jpeg_bytes.size()));
    fl_value_set_string_take(map, "width", fl_value_new_int(data->out_width));
    fl_value_set_string_take(map, "height", fl_value_new_int(data->out_height));
    if (data->op == TaskOp::kCaptureScreen) {
      fl_value_set_string_take(
          map, "nativeWidth", fl_value_new_float(data->native_width));
      fl_value_set_string_take(
          map, "nativeHeight", fl_value_new_float(data->native_height));
      fl_value_set_string_take(
          map, "originX", fl_value_new_float(data->origin_x));
      fl_value_set_string_take(
          map, "originY", fl_value_new_float(data->origin_y));
      fl_value_set_string_take(
          map, "display", fl_value_new_int(data->resolved_display));
      fl_value_set_string_take(
          map, "displayCount", fl_value_new_int(data->display_count));
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(map));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  }

  fl_method_call_respond(data->method_call, response, nullptr);
  g_object_unref(task);
}

FlMethodResponse* handle_check_capabilities() {
  g_autoptr(FlValue) result = fl_value_new_map();
  const char* xdg = g_getenv("XDG_SESSION_TYPE");
  const char* wayland = g_getenv("WAYLAND_DISPLAY");
  const char* display_env = g_getenv("DISPLAY");

  std::string session = "unknown";
  if (xdg && g_ascii_strcasecmp(xdg, "wayland") == 0) {
    session = "wayland";
  } else if (xdg && g_ascii_strcasecmp(xdg, "x11") == 0) {
    session = "x11";
  } else if (wayland && wayland[0] != '\0') {
    session = "wayland";
  } else if (display_env && display_env[0] != '\0') {
    session = "x11";
  }

  bool has_display = false;
  bool has_x11 = false;
  bool has_xtest = false;
  std::string error;

#ifdef GDK_WINDOWING_X11
  if (session == "x11") {
    Display* dpy = XOpenDisplay(nullptr);
    if (dpy) {
      has_display = true;
      has_x11 = true;
      XTestApi& xtest = get_xtest_api();
      if (xtest.loaded()) {
        int ev = 0, err = 0, maj = 0, min = 0;
        has_xtest = xtest.query_extension(dpy, &ev, &err, &maj, &min) == True;
      }
      XCloseDisplay(dpy);
    } else {
      error = "Unable to connect to X11 display.";
    }
  }
#endif

  fl_value_set_string_take(
      result, "sessionType", fl_value_new_string(session.c_str()));
  fl_value_set_string_take(result, "hasDisplay", fl_value_new_bool(has_display));
  fl_value_set_string_take(result, "hasX11", fl_value_new_bool(has_x11));
  fl_value_set_string_take(result, "hasXTest", fl_value_new_bool(has_xtest));
  if (!error.empty()) {
    fl_value_set_string_take(result, "error", fl_value_new_string(error.c_str()));
  }
  return FL_METHOD_RESPONSE(fl_method_success_response_new(result));
}

void desktop_device_method_call_cb(FlMethodChannel* channel,
                                   FlMethodCall* method_call,
                                   gpointer user_data) {
  (void)channel;
  (void)user_data;
  const gchar* method = fl_method_call_get_name(method_call);
  FlValue* args = fl_method_call_get_args(method_call);

  if (std::strcmp(method, "checkCapabilities") == 0) {
    g_autoptr(FlMethodResponse) response = handle_check_capabilities();
    fl_method_call_respond(method_call, response, nullptr);
    return;
  }

  if (std::strcmp(method, "requestCapability") == 0) {
    g_autoptr(FlMethodResponse) response =
        FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
    fl_method_call_respond(method_call, response, nullptr);
    return;
  }

  if (std::strcmp(method, "cancelOperation") == 0) {
    std::string op_id;
    get_string_arg(args, "opId", &op_id);
    get_active_ops().cancel(op_id);
    g_autoptr(FlMethodResponse) response =
        FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
    fl_method_call_respond(method_call, response, nullptr);
    return;
  }

  auto* data = new DesktopTaskData();
  data->method_call = FL_METHOD_CALL(g_object_ref(method_call));
  get_string_arg(args, "opId", &data->op_id);
  data->cancel = std::make_shared<CancelSignal>();
  if (!data->op_id.empty()) {
    get_active_ops().insert(data->op_id, data->cancel);
  }

  if (std::strcmp(method, "captureScreen") == 0) {
    data->op = TaskOp::kCaptureScreen;
    get_int_arg(args, "display", &data->display);
    get_int_arg(args, "maxWidth", &data->max_width);
    get_int_arg(args, "maxBytes", &data->max_bytes);
#ifdef GDK_WINDOWING_X11
    GdkDisplay* gdk_dpy = gdk_display_get_default();
    if (!gdk_dpy || !GDK_IS_X11_DISPLAY(gdk_dpy)) {
      desktop_task_data_free(data);
      g_autoptr(FlMethodResponse) response =
          FL_METHOD_RESPONSE(fl_method_error_response_new(
              "execution_failed",
              "No X11 display available; cannot capture X11 screen.",
              nullptr));
      fl_method_call_respond(method_call, response, nullptr);
      return;
    }

    Display* xdpy = gdk_x11_display_get_xdisplay(gdk_dpy);
    std::vector<MonitorRect> monitors = collect_x11_monitors_on_main_thread();
    if (monitors.empty()) {
      int scr = DefaultScreen(xdpy);
      monitors.push_back(
          MonitorRect{0, 0, DisplayWidth(xdpy, scr), DisplayHeight(xdpy, scr)});
    }
    if (data->display < 0 ||
        data->display >= static_cast<int>(monitors.size())) {
      desktop_task_data_free(data);
      g_autoptr(FlMethodResponse) response =
          FL_METHOD_RESPONSE(fl_method_error_response_new(
              "invalid_args", "Display index out of range.", nullptr));
      fl_method_call_respond(method_call, response, nullptr);
      return;
    }

    const MonitorRect target = monitors[data->display];
    if (target.width <= 0 || target.height <= 0) {
      desktop_task_data_free(data);
      g_autoptr(FlMethodResponse) response =
          FL_METHOD_RESPONSE(fl_method_error_response_new(
              "execution_failed", "Monitor has zero dimensions.", nullptr));
      fl_method_call_respond(method_call, response, nullptr);
      return;
    }

    // Perform XGetImage on the GTK main thread inside GDK's error trap so we
    // never swap process-global XSetErrorHandler from a worker thread.
    gdk_x11_display_error_trap_push(gdk_dpy);
    XImage* ximg = XGetImage(xdpy,
                             DefaultRootWindow(xdpy),
                             target.x,
                             target.y,
                             static_cast<unsigned int>(target.width),
                             static_cast<unsigned int>(target.height),
                             AllPlanes,
                             ZPixmap);
    gint x_err = gdk_x11_display_error_trap_pop(gdk_dpy);
    if (x_err != 0 || !ximg) {
      if (ximg) XDestroyImage(ximg);
      desktop_task_data_free(data);
      g_autoptr(FlMethodResponse) response =
          FL_METHOD_RESPONSE(fl_method_error_response_new(
              "execution_failed",
              "XGetImage failed capturing X11 root window.",
              nullptr));
      fl_method_call_respond(method_call, response, nullptr);
      return;
    }

    data->ximg = ximg;
    data->target_width = target.width;
    data->target_height = target.height;
    data->display_count = static_cast<int>(monitors.size());
    data->resolved_display = data->display;
    data->origin_x = static_cast<double>(target.x);
    data->origin_y = static_cast<double>(target.y);
    data->native_width = static_cast<double>(target.width);
    data->native_height = static_cast<double>(target.height);
#endif
  } else if (std::strcmp(method, "reencodeJpeg") == 0) {
    data->op = TaskOp::kReencodeJpeg;
    get_int_arg(args, "maxWidth", &data->max_width);
    get_int_arg(args, "maxBytes", &data->max_bytes);
    if (args && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
      FlValue* bytes_val = fl_value_lookup_string(args, "bytes");
      if (bytes_val &&
          fl_value_get_type(bytes_val) == FL_VALUE_TYPE_UINT8_LIST) {
        size_t len = fl_value_get_length(bytes_val);
        const uint8_t* ptr = fl_value_get_uint8_list(bytes_val);
        data->input_bytes.assign(ptr, ptr + len);
      }
    }
  } else if (std::strcmp(method, "inputClick") == 0) {
    data->op = TaskOp::kInputClick;
    get_double_arg(args, "x", &data->x);
    get_double_arg(args, "y", &data->y);
    get_string_arg(args, "button", &data->button);
    get_int_arg(args, "count", &data->count);
  } else if (std::strcmp(method, "inputType") == 0) {
    data->op = TaskOp::kInputType;
    get_string_arg(args, "text", &data->text);
  } else if (std::strcmp(method, "inputKey") == 0) {
    data->op = TaskOp::kInputKey;
    get_string_arg(args, "key", &data->key);
    if (args && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
      FlValue* mods = fl_value_lookup_string(args, "modifiers");
      if (mods && fl_value_get_type(mods) == FL_VALUE_TYPE_LIST) {
        size_t n = fl_value_get_length(mods);
        for (size_t i = 0; i < n; ++i) {
          FlValue* item = fl_value_get_list_value(mods, i);
          if (item && fl_value_get_type(item) == FL_VALUE_TYPE_STRING) {
            data->modifiers.emplace_back(fl_value_get_string(item));
          }
        }
      }
    }
  } else if (std::strcmp(method, "inputScroll") == 0) {
    data->op = TaskOp::kInputScroll;
    get_double_arg(args, "x", &data->x);
    get_double_arg(args, "y", &data->y);
    get_double_arg(args, "dx", &data->dx);
    get_double_arg(args, "dy", &data->dy);
  } else if (std::strcmp(method, "inputDrag") == 0) {
    data->op = TaskOp::kInputDrag;
    get_double_arg(args, "x1", &data->x);
    get_double_arg(args, "y1", &data->y);
    get_double_arg(args, "x2", &data->x2);
    get_double_arg(args, "y2", &data->y2);
    get_int_arg(args, "durationMs", &data->duration_ms);
  } else {
    desktop_task_data_free(data);
    g_autoptr(FlMethodResponse) response =
        FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
    fl_method_call_respond(method_call, response, nullptr);
    return;
  }

  GTask* task = g_task_new(nullptr, nullptr, on_task_completed, nullptr);
  g_task_set_task_data(task, data, desktop_task_data_free);
  g_task_run_in_thread(task, worker_thread_func);
}

}  // namespace

FlMethodChannel* desktop_device_channel_new(FlBinaryMessenger* messenger) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  FlMethodChannel* channel = fl_method_channel_new(
      messenger, kDesktopDeviceChannelName, FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      channel, desktop_device_method_call_cb, nullptr, nullptr);
  return channel;
}
