import SheepCore
import WinSDK

/// A borderless, transparent, always-on-top window drawn with per-pixel alpha
/// (`UpdateLayeredWindow`). It never takes focus and is hidden from the taskbar and Alt+Tab.
final class LayeredWindow {
    static let className = "DesktopSheep.Layered"

    let hwnd: HWND
    let width: Int
    let height: Int
    private let dc: HDC
    private let dib: HBITMAP
    private let oldBitmap: HGDIOBJ?
    private let bits: UnsafeMutablePointer<UInt32>
    private var clickThrough: Bool

    static func registerClass() {
        var wc = WNDCLASSEXW()
        wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        wc.lpfnWndProc = layeredWindowProc
        wc.hInstance = hInstance
        wc.hCursor = LoadCursorW(nil, intResource(32649)) // IDC_HAND
        let name = className.wide
        name.withUnsafeBufferPointer { wc.lpszClassName = $0.baseAddress; RegisterClassExW(&wc) }
    }

    init?(width: Int, height: Int, clickThrough: Bool) {
        self.width = width
        self.height = height
        self.clickThrough = clickThrough
        var exStyle = DWORD(WS_EX_LAYERED) | DWORD(WS_EX_TOOLWINDOW) | DWORD(WS_EX_TOPMOST) | DWORD(WS_EX_NOACTIVATE)
        if clickThrough { exStyle |= DWORD(WS_EX_TRANSPARENT) }
        guard let hwnd = CreateWindowExW(exStyle, Self.className.wide, nil, DWORD(WS_POPUP),
                                         0, 0, Int32(width), Int32(height), nil, nil, hInstance, nil),
              let dc = CreateCompatibleDC(nil) else { return nil }
        var raw: UnsafeMutableRawPointer?
        guard let dib = createDIB(width: width, height: height, bits: &raw), let raw else {
            DestroyWindow(hwnd)
            DeleteDC(dc)
            return nil
        }
        self.hwnd = hwnd
        self.dc = dc
        self.dib = dib
        self.bits = raw.bindMemory(to: UInt32.self, capacity: width * height)
        oldBitmap = SelectObject(dc, dib)
    }

    /// Copies `bitmap` in, clearing columns before `hideBefore` / from `hideFrom` (pixels).
    func draw(_ bitmap: Bitmap, hideBefore: Int = 0, hideFrom: Int? = nil) {
        let w = min(width, bitmap.width), h = min(height, bitmap.height)
        let end = min(hideFrom ?? width, width)
        bitmap.pixels.withUnsafeBufferPointer { src in
            for y in 0..<h {
                for x in 0..<w {
                    bits[y * width + x] = (x < hideBefore || x >= end) ? 0 : src[y * bitmap.width + x]
                }
            }
        }
    }

    /// Shows the current bitmap at `origin` (top-left, screen pixels).
    func present(at origin: POINT) {
        var dst = origin
        var size = SIZE(cx: Int32(width), cy: Int32(height))
        var src = POINT(x: 0, y: 0)
        var blend = BLENDFUNCTION(BlendOp: BYTE(AC_SRC_OVER), BlendFlags: 0, SourceConstantAlpha: 255,
                                  AlphaFormat: BYTE(AC_SRC_ALPHA))
        UpdateLayeredWindow(hwnd, nil, &dst, &size, dc, &src, 0, &blend, DWORD(ULW_ALPHA))
    }

    func show() { ShowWindow(hwnd, SW_SHOWNOACTIVATE) }

    /// Puts the window back above other always-on-top windows (the taskbar likes to rise).
    func raise() {
        SetWindowPos(hwnd, HWND(bitPattern: -1) /* HWND_TOPMOST */, 0, 0, 0, 0, UINT(SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE))
    }

    /// When true, mouse clicks fall through to whatever is behind.
    func setClickThrough(_ value: Bool) {
        guard value != clickThrough else { return }
        clickThrough = value
        var style = GetWindowLongPtrW(hwnd, GWL_EXSTYLE)
        if value { style |= LONG_PTR(WS_EX_TRANSPARENT) } else { style &= ~LONG_PTR(WS_EX_TRANSPARENT) }
        SetWindowLongPtrW(hwnd, GWL_EXSTYLE, style)
    }

    func close() {
        DestroyWindow(hwnd)
        SelectObject(dc, oldBitmap)
        DeleteObject(dib)
        DeleteDC(dc)
    }
}

/// Mouse input for pet windows, routed to their controllers.
private func layeredWindowProc(_ hwnd: HWND?, _ msg: UINT, _ wParam: WPARAM, _ lParam: LPARAM) -> LRESULT {
    guard let hwnd, let controller = App.shared?.controller(for: hwnd) else {
        return DefWindowProcW(hwnd, msg, wParam, lParam)
    }
    switch Int32(msg) {
    case WM_MOUSEACTIVATE:
        return LRESULT(MA_NOACTIVATE)
    case WM_LBUTTONDOWN:
        SetCapture(hwnd)
        controller.mouseDown()
        return 0
    case WM_MOUSEMOVE:
        if GetCapture() == hwnd { controller.mouseDragged() }
        return 0
    case WM_LBUTTONUP:
        if GetCapture() == hwnd { ReleaseCapture() }
        return 0
    case WM_CAPTURECHANGED:
        controller.mouseUp()
        return 0
    case WM_RBUTTONUP:
        controller.showAnimalMenu()
        return 0
    default:
        return DefWindowProcW(hwnd, msg, wParam, lParam)
    }
}

/// One pet: its simulation state plus a tiny transparent always-on-top window.
final class PetController {
    var sheep: Pet
    let window: LayeredWindow
    private var dragOffset = (x: 0.0, y: 0.0)
    private var lastDragTime = 0.0
    private var dragging = false
    private var shown: (bitmap: Bitmap.ID, hideBefore: Int, hideFrom: Int?)?
    private var shownOrigin: POINT?

    init?(sheep: Pet) {
        guard let window = LayeredWindow(width: Sprites.shared.width, height: Sprites.shared.height, clickThrough: true)
        else { return nil }
        self.sheep = sheep
        self.window = window
        render()
        window.show()
    }

    var pose: Pose { sheep.pose }

    /// Where the sprite's top-left goes, in screen pixels.
    private var origin: POINT {
        let size = Sprites.shared.size
        let o = sheep.spriteOrigin(width: size.width, height: size.height)
        return Screen.windowOrigin(x: o.x, y: o.y, heightPixels: window.height)
    }

    func render() {
        let origin = self.origin
        let id = Bitmap.ID(pose: pose, animal: sheep.animal, facing: sheep.facing)
        // While peeking, hide the part of the pet that is "behind" the window edge.
        var hideBefore = 0, hideFrom: Int?
        if let edge = sheep.peekEdge {
            let cut = min(max(Int((edge * Screen.scale).rounded()) - Int(origin.x), 0), window.width)
            if sheep.peekHidesRight { hideFrom = cut } else { hideBefore = cut }
        }
        let changed = shown.map { $0.bitmap != id || $0.hideBefore != hideBefore || $0.hideFrom != hideFrom } ?? true
        if changed {
            window.draw(Sprites.shared.bitmap(for: pose, animal: sheep.animal, facing: sheep.facing),
                        hideBefore: hideBefore, hideFrom: hideFrom)
            shown = (id, hideBefore, hideFrom)
        }
        if changed || shownOrigin.map({ $0.x != origin.x || $0.y != origin.y }) ?? true {
            window.present(at: origin)
            shownOrigin = origin
        }
    }

    /// Lets clicks fall through to whatever is behind, except on the pet itself.
    func updateClickThrough() {
        guard sheep.behavior != .dragged else {
            window.setClickThrough(false)
            return
        }
        var cursor = POINT()
        GetCursorPos(&cursor)
        let origin = shownOrigin ?? self.origin
        let lx = Int(cursor.x - origin.x), ly = Int(cursor.y - origin.y)
        let inside = lx >= 0 && ly >= 0 && lx < window.width && ly < window.height
        let hidden = shown.map { lx < $0.hideBefore || lx >= ($0.hideFrom ?? Int.max) } ?? false
        let hit = inside && !hidden
            && Sprites.shared.isOpaque(pose: pose, animal: sheep.animal, facing: sheep.facing, atPixelX: lx, y: ly)
        window.setClickThrough(!hit)
    }

    func close() { window.close() }

    // MARK: Dragging

    func mouseDown() {
        let mouse = Screen.mouse()
        dragOffset = (sheep.x - mouse.x, sheep.y - mouse.y)
        lastDragTime = Clock.now()
        dragging = true
        sheep.beginDrag()
        render()
    }

    func mouseDragged() {
        guard dragging else { return }
        let mouse = Screen.mouse()
        let now = Clock.now()
        let dt = max(now - lastDragTime, 1.0 / 240)
        lastDragTime = now
        sheep.drag(toX: mouse.x + dragOffset.x, y: mouse.y + dragOffset.y, dt: dt)
        render()
    }

    func mouseUp() {
        guard dragging else { return }
        dragging = false
        // Holding still before letting go drops the pet instead of throwing it.
        if Clock.now() - lastDragTime > 0.08 {
            sheep.vx = 0
            sheep.vy = 0
        }
        sheep.endDrag()
    }

    /// Right-click a pet to turn it into another animal.
    func showAnimalMenu() {
        let menu = CreatePopupMenu()
        AppendMenuW(menu, UINT(MF_STRING | MF_GRAYED), 0, "This pet is a…".wide)
        for (i, animal) in Animal.allCases.enumerated() {
            let flags = UINT(MF_STRING) | (animal == sheep.animal ? UINT(MF_CHECKED) : 0)
            AppendMenuW(menu, flags, UINT_PTR(i + 1), animal.title.wide)
        }
        let choice = App.shared?.trackPopupMenu(menu) ?? 0
        DestroyMenu(menu)
        if choice > 0 && Int(choice) <= Animal.allCases.count {
            sheep.animal = Animal.allCases[Int(choice) - 1]
            render()
        }
    }
}

extension Bitmap {
    /// Identifies which sprite is on screen, to skip redundant redraws.
    struct ID: Equatable {
        let pose: Pose
        let animal: Animal
        let facing: Facing
    }
}

/// A small click-through window showing one treat.
final class TreatWindow {
    let id: Int
    private let window: LayeredWindow?
    private static let bitmap = Sprites.treatBitmap()

    init(id: Int) {
        self.id = id
        window = LayeredWindow(width: Self.bitmap.width, height: Self.bitmap.height, clickThrough: true)
        window?.draw(Self.bitmap)
    }

    func move(to treat: Treat) {
        guard let window else { return }
        let left = treat.x - Double(window.width) / Screen.scale / 2
        window.present(at: Screen.windowOrigin(x: left, y: treat.y, heightPixels: window.height))
        window.show()
    }

    func raise() { window?.raise() }

    func close() { window?.close() }
}
