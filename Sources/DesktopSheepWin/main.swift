import WinSDK

// Crisp pixels on high-DPI displays: work in physical pixels on every monitor.
SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT(bitPattern: -4)) // PER_MONITOR_AWARE_V2
Screen.refresh()

// One flock at a time (a `--count` run is a throwaway session and may run alongside).
let instanceMutex = CreateMutexW(nil, false, "Local\\DesktopSheep.SingleInstance".wide)
if App.countArgument() == nil && GetLastError() == DWORD(ERROR_ALREADY_EXISTS) {
    _ = messageBox("Desktop Sheep is already running. Look for the sheep in the notification area of the taskbar.",
                   title: "Desktop Sheep", flags: MB_OK | MB_ICONINFORMATION)
    ExitProcess(0)
}

let app = App()
App.shared = app
app.start()

var msg = MSG()
while GetMessageW(&msg, nil, 0, 0) {
    // Tab / arrow-key navigation in the settings window.
    if let settings = app.settingsWindowIfCreated.hwnd, IsDialogMessageW(settings, &msg) { continue }
    TranslateMessage(&msg)
    DispatchMessageW(&msg)
}
_ = instanceMutex
