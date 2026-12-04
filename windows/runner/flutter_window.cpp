#include "flutter_window.h"

#include <flutter/method_result_functions.h>
#include <flutter/standard_method_codec.h>
#include <shellapi.h>
#include <shlobj.h>
#include <windowsx.h>

#include <atomic>
#include <cstring>
#include <new>
#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"

namespace {
constexpr UINT kTrayMessage = WM_APP + 1;
constexpr UINT kTrayExit = WM_APP + 2;
constexpr UINT kTrayIcon = 1;
constexpr UINT kOpen = 1;
constexpr UINT kExit = 2;

std::wstring Utf8ToWide(const std::string& value) {
  if (value.empty()) return {};
  const int size = MultiByteToWideChar(CP_UTF8, 0, value.data(),
                                       static_cast<int>(value.size()), nullptr, 0);
  if (size <= 0) return {};
  std::wstring result(size, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, value.data(),
                      static_cast<int>(value.size()), result.data(), size);
  return result;
}

bool IsOverThisProcess() {
  POINT point{};
  if (!GetCursorPos(&point)) return false;
  const HWND target = WindowFromPoint(point);
  DWORD process = 0;
  if (target) GetWindowThreadProcessId(target, &process);
  return process == GetCurrentProcessId();
}

class DragDataObject final : public IDataObject {
 public:
  DragDataObject(std::wstring value, bool file)
      : value_(std::move(value)), file_(file) {}

  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, void** object) override {
    if (!object) return E_POINTER;
    *object = nullptr;
    if (iid == IID_IUnknown || iid == IID_IDataObject) {
      *object = static_cast<IDataObject*>(this);
      AddRef();
      return S_OK;
    }
    return E_NOINTERFACE;
  }

  ULONG STDMETHODCALLTYPE AddRef() override { return ++references_; }
  ULONG STDMETHODCALLTYPE Release() override {
    const ULONG count = --references_;
    if (count == 0) delete this;
    return count;
  }

  HRESULT STDMETHODCALLTYPE GetData(FORMATETC* format, STGMEDIUM* medium) override {
    if (!medium) return E_POINTER;
    const bool supported_format = format &&
        (file_ ? format->cfFormat == CF_HDROP
               : format->cfFormat == CF_UNICODETEXT ||
                     format->cfFormat == CF_TEXT || format->cfFormat == CF_LOCALE);
    if (!supported_format ||
        (format->tymed & TYMED_HGLOBAL) == 0 ||
        format->dwAspect != DVASPECT_CONTENT || format->lindex != -1) {
      return DV_E_FORMATETC;
    }

    std::string ansi;
    const void* payload = value_.c_str();
    size_t payload_size = (value_.size() + 1) * sizeof(wchar_t);
    if (!file_ && format->cfFormat == CF_TEXT) {
      const int size = WideCharToMultiByte(CP_ACP, 0, value_.c_str(), -1,
                                           nullptr, 0, nullptr, nullptr);
      if (size <= 0) return E_FAIL;
      ansi.resize(size);
      WideCharToMultiByte(CP_ACP, 0, value_.c_str(), -1, ansi.data(), size,
                          nullptr, nullptr);
      payload = ansi.data();
      payload_size = ansi.size();
    } else if (!file_ && format->cfFormat == CF_LOCALE) {
      static const LCID locale = GetUserDefaultLCID();
      payload = &locale;
      payload_size = sizeof(locale);
    }

    const size_t header = file_ ? sizeof(DROPFILES) : 0;
    const size_t extraNull = file_ ? sizeof(wchar_t) : 0;
    HGLOBAL data = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT,
                               header + payload_size + extraNull);
    if (!data) return E_OUTOFMEMORY;
    auto* memory = static_cast<unsigned char*>(GlobalLock(data));
    if (!memory) {
      GlobalFree(data);
      return E_OUTOFMEMORY;
    }
    if (file_) {
      DROPFILES drop{};
      drop.pFiles = sizeof(DROPFILES);
      drop.fWide = TRUE;
      std::memcpy(memory, &drop, sizeof(drop));
    }
    std::memcpy(memory + header, payload, payload_size);
    GlobalUnlock(data);
    medium->tymed = TYMED_HGLOBAL;
    medium->hGlobal = data;
    medium->pUnkForRelease = nullptr;
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE GetDataHere(FORMATETC*, STGMEDIUM*) override {
    return E_NOTIMPL;
  }
  HRESULT STDMETHODCALLTYPE QueryGetData(FORMATETC* format) override {
    if (IsOverThisProcess()) return DV_E_FORMATETC;
    const bool supported_format = format &&
        (file_ ? format->cfFormat == CF_HDROP
               : format->cfFormat == CF_UNICODETEXT ||
                     format->cfFormat == CF_TEXT || format->cfFormat == CF_LOCALE);
    return supported_format &&
                   (format->tymed & TYMED_HGLOBAL) != 0 &&
                   format->dwAspect == DVASPECT_CONTENT && format->lindex == -1
               ? S_OK
               : DV_E_FORMATETC;
  }
  HRESULT STDMETHODCALLTYPE GetCanonicalFormatEtc(FORMATETC*, FORMATETC* output) override {
    if (!output) return E_POINTER;
    output->ptd = nullptr;
    return DATA_S_SAMEFORMATETC;
  }
  HRESULT STDMETHODCALLTYPE SetData(FORMATETC*, STGMEDIUM*, BOOL) override {
    return E_NOTIMPL;
  }
  HRESULT STDMETHODCALLTYPE EnumFormatEtc(DWORD direction,
                                            IEnumFORMATETC** formats) override {
    if (!formats) return E_POINTER;
    if (direction != DATADIR_GET) return E_NOTIMPL;
    if (file_) {
      FORMATETC format{CF_HDROP, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
      return SHCreateStdEnumFmtEtc(1, &format, formats);
    }
    FORMATETC supported[] = {
        {CF_UNICODETEXT, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL},
        {CF_TEXT, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL},
        {CF_LOCALE, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL},
    };
    return SHCreateStdEnumFmtEtc(3, supported, formats);
  }
  HRESULT STDMETHODCALLTYPE DAdvise(FORMATETC*, DWORD, IAdviseSink*, DWORD*) override {
    return OLE_E_ADVISENOTSUPPORTED;
  }
  HRESULT STDMETHODCALLTYPE DUnadvise(DWORD) override {
    return OLE_E_ADVISENOTSUPPORTED;
  }
  HRESULT STDMETHODCALLTYPE EnumDAdvise(IEnumSTATDATA** advises) override {
    if (advises) *advises = nullptr;
    return OLE_E_ADVISENOTSUPPORTED;
  }

 private:
  std::atomic<ULONG> references_{1};
  std::wstring value_;
  bool file_;
};

class DragSource final : public IDropSource {
 public:
  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, void** object) override {
    if (!object) return E_POINTER;
    *object = nullptr;
    if (iid == IID_IUnknown || iid == IID_IDropSource) {
      *object = static_cast<IDropSource*>(this);
      AddRef();
      return S_OK;
    }
    return E_NOINTERFACE;
  }
  ULONG STDMETHODCALLTYPE AddRef() override { return ++references_; }
  ULONG STDMETHODCALLTYPE Release() override {
    const ULONG count = --references_;
    if (count == 0) delete this;
    return count;
  }
  HRESULT STDMETHODCALLTYPE QueryContinueDrag(BOOL escape, DWORD key_state) override {
    if (escape) return DRAGDROP_S_CANCEL;
    if ((key_state & MK_LBUTTON) != 0) return S_OK;
    POINT point{};
    if (GetCursorPos(&point)) {
      const HWND target = WindowFromPoint(point);
      DWORD process = 0;
      if (target) GetWindowThreadProcessId(target, &process);
      if (process == GetCurrentProcessId()) return DRAGDROP_S_CANCEL;
    }
    return DRAGDROP_S_DROP;
  }
  HRESULT STDMETHODCALLTYPE GiveFeedback(DWORD) override {
    return DRAGDROP_S_USEDEFAULTCURSORS;
  }

 private:
  std::atomic<ULONG> references_{1};
};

HRESULT RunFileDrag(const std::wstring& value, bool file, DWORD* effect) {
  auto* data = new (std::nothrow) DragDataObject(value, file);
  auto* source = new (std::nothrow) DragSource();
  if (!data || !source) {
    if (data) data->Release();
    if (source) source->Release();
    return E_OUTOFMEMORY;
  }
  const HRESULT result = DoDragDrop(data, source, DROPEFFECT_COPY, effect);
  data->Release();
  source->Release();
  return result;
}

HRESULT RevealFile(const std::wstring& path) {
  PIDLIST_ABSOLUTE item = nullptr;
  HRESULT result = SHParseDisplayName(path.c_str(), nullptr, &item, 0, nullptr);
  if (SUCCEEDED(result)) {
    result = SHOpenFolderAndSelectItems(item, 0, nullptr, 0);
  }
  CoTaskMemFree(item);
  return result;
}

NOTIFYICONDATAW TrayIcon(HWND window) {
  NOTIFYICONDATAW icon{};
  icon.cbSize = sizeof(icon);
  icon.hWnd = window;
  icon.uID = kTrayIcon;
  return icon;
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
  tray_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "app.solune.bridge/tray",
      &flutter::StandardMethodCodec::GetInstance());
  drag_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "app.solune.bridge/drag",
      &flutter::StandardMethodCodec::GetInstance());
  drag_channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) {
        const bool is_file = call.method_name() == "file";
        const bool is_text = call.method_name() == "text";
        const auto* value = std::get_if<std::string>(call.arguments());
        if ((!is_file && !is_text) || !value) {
          result->Error("invalid_drag_data", "Unsupported drag request.");
          return;
        }
        const std::wstring wide = Utf8ToWide(*value);
        if (wide.empty()) {
          result->Error("invalid_drag_data", "The dragged content is empty.");
          return;
        }
        const int primary_button = GetSystemMetrics(SM_SWAPBUTTON)
                                       ? VK_RBUTTON : VK_LBUTTON;
        if ((GetAsyncKeyState(primary_button) & 0x8000) == 0) {
          result->Success(flutter::EncodableValue(false));
          return;
        }
        const HRESULT ole_result = OleInitialize(nullptr);
        if (FAILED(ole_result)) {
          result->Error("drag_failed", "Windows could not start file dragging.");
          return;
        }
        DWORD effect = DROPEFFECT_NONE;
        const HRESULT drag_result = RunFileDrag(wide, is_file, &effect);
        OleUninitialize();
        // OLE handles the release in its drag loop. Reset Flutter's button state.
        if (flutter_controller_) {
          const HWND view = flutter_controller_->view()->GetNativeWindow();
          POINT point{};
          GetCursorPos(&point);
          ScreenToClient(view, &point);
          SendMessageW(view, WM_LBUTTONUP, 0, MAKELPARAM(point.x, point.y));
        }
        if (FAILED(drag_result)) {
          result->Error("drag_failed", "Windows could not complete the drag.");
          return;
        }
        result->Success(flutter::EncodableValue(effect != DROPEFFECT_NONE));
      });
  files_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "app.solune.bridge/files",
      &flutter::StandardMethodCodec::GetInstance());
  files_channel_->SetMethodCallHandler([](const auto& call, auto result) {
    if (call.method_name() != "reveal") {
      result->NotImplemented();
      return;
    }
    const auto* path = std::get_if<std::string>(call.arguments());
    if (!path || path->empty() || FAILED(RevealFile(Utf8ToWide(*path)))) {
      result->Error("reveal_failed", "Windows could not select the file.");
      return;
    }
    result->Success();
  });
  taskbar_created_ = RegisterWindowMessageW(L"TaskbarCreated");
  AddTrayIcon(GetHandle());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (tray_registered_) {
    auto icon = TrayIcon(GetHandle());
    Shell_NotifyIconW(NIM_DELETE, &icon);
    tray_registered_ = false;
  }
  tray_channel_.reset();
  drag_channel_.reset();
  files_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

bool FlutterWindow::AddTrayIcon(HWND window) {
  if (tray_registered_) return true;
  auto icon = TrayIcon(window);
  icon.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP | NIF_SHOWTIP;
  icon.uCallbackMessage = kTrayMessage;
  icon.hIcon = LoadIconW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
  wcscpy_s(icon.szTip, L"Solune Bridge");
  tray_registered_ = Shell_NotifyIconW(NIM_ADD, &icon) != FALSE;
  if (tray_registered_) {
    icon.uVersion = NOTIFYICON_VERSION_4;
    Shell_NotifyIconW(NIM_SETVERSION, &icon);
  }
  return tray_registered_;
}

void FlutterWindow::OpenFromTray(HWND window) {
  ShowWindow(window, IsIconic(window) ? SW_RESTORE : SW_SHOW);
  SetForegroundWindow(window);
  tray_channel_->InvokeMethod("visibility", std::make_unique<flutter::EncodableValue>(true));
}

void FlutterWindow::ShowTrayMenu(HWND window, POINT anchor) {
  const auto menu = CreatePopupMenu();
  if (!menu) return;
  AppendMenuW(menu, MF_STRING, kOpen, L"\u041E\u0442\u043A\u0440\u044B\u0442\u044C");
  AppendMenuW(menu, MF_STRING, kExit, L"\u0412\u044B\u0439\u0442\u0438");
  SetForegroundWindow(window);
  const auto command = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON,
                                     anchor.x, anchor.y, 0, window, nullptr);
  DestroyMenu(menu);
  PostMessageW(window, WM_NULL, 0, 0);
  if (command == kOpen) OpenFromTray(window);
  if (command == kExit) {
    tray_channel_->InvokeMethod(
        "exitRequested", nullptr,
        std::make_unique<flutter::MethodResultFunctions<>>(
            [window](const flutter::EncodableValue* result) {
              if (result && std::holds_alternative<bool>(*result) && std::get<bool>(*result)) {
                PostMessageW(window, kTrayExit, 0, 0);
              }
            }, nullptr, [window] { PostMessageW(window, kTrayExit, 0, 0); }));
  }
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (tray_channel_) {
    if (taskbar_created_ != 0 && message == taskbar_created_) {
      tray_registered_ = false;
      if (!AddTrayIcon(hwnd) && !IsWindowVisible(hwnd)) OpenFromTray(hwnd);
      return 0;
    }
    if (message == kTrayExit) {
      Destroy();
      return 0;
    }
    if (message == WM_CLOSE && AddTrayIcon(hwnd)) {
      ShowWindow(hwnd, SW_HIDE);
      tray_channel_->InvokeMethod("visibility", std::make_unique<flutter::EncodableValue>(false));
      return 0;
    }
    if (message == WM_DESTROY && tray_registered_) {
      auto icon = TrayIcon(hwnd);
      Shell_NotifyIconW(NIM_DELETE, &icon);
      tray_registered_ = false;
    }
    if (message == kTrayMessage) {
      switch (LOWORD(lparam)) {
        case WM_LBUTTONUP:
        case NIN_SELECT:
        case NIN_KEYSELECT:
          OpenFromTray(hwnd);
          break;
        case WM_CONTEXTMENU:
          ShowTrayMenu(hwnd, {GET_X_LPARAM(wparam), GET_Y_LPARAM(wparam)});
          break;
        case WM_RBUTTONUP: {
          POINT point{};
          if (GetCursorPos(&point)) ShowTrayMenu(hwnd, point);
          break;
        }
      }
      return 0;
    }
  }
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
