import SheepCore
import WinSDK

/// A premultiplied BGRA bitmap (one `UInt32` per pixel as `0xAARRGGBB`, row 0 at the top),
/// the layout `UpdateLayeredWindow` expects.
struct Bitmap {
    let width: Int
    let height: Int
    var pixels: [UInt32]

    init(width: Int, height: Int, pixels: [UInt32]? = nil) {
        self.width = width
        self.height = height
        self.pixels = pixels ?? Array(repeating: 0, count: width * height)
    }
}

/// Turns SheepCore pixel canvases into cached, scaled bitmaps (mirrored for left-facing pets).
final class Sprites {
    static let shared = Sprites()

    /// Screen pixels per art pixel: whole pixels so the art stays crisp, at least 2.
    let pixelsPerArtPixel: Int
    /// Sprite size in pixels.
    let width: Int
    let height: Int
    /// Sprite size in SheepCore points.
    var size: (width: Double, height: Double) { (Double(width) / Screen.scale, Double(height) / Screen.scale) }

    private struct Key: Hashable {
        let pose: Pose
        let animal: Animal
        let mirrored: Bool
    }

    private struct CanvasKey: Hashable {
        let pose: Pose
        let animal: Animal
    }

    private var canvases: [CanvasKey: ColorCanvas] = [:]
    private var bitmaps: [Key: Bitmap] = [:]

    private init() {
        pixelsPerArtPixel = max(2, Int((1.5 * Screen.scale).rounded()))
        width = PetArt.width * pixelsPerArtPixel
        height = PetArt.height * pixelsPerArtPixel
    }

    func canvas(for pose: Pose, animal: Animal) -> ColorCanvas {
        let key = CanvasKey(pose: pose, animal: animal)
        if let c = canvases[key] { return c }
        let c = PetArt.render(pose, animal: animal)
        canvases[key] = c
        return c
    }

    func bitmap(for pose: Pose, animal: Animal, facing: Facing) -> Bitmap {
        let key = Key(pose: pose, animal: animal, mirrored: facing == .left)
        if let b = bitmaps[key] { return b }
        let c = canvas(for: pose, animal: animal)
        let b = Self.scaled(width: c.width, height: c.height, factor: pixelsPerArtPixel) { x, y in
            Self.premultiplied(rgba: c[key.mirrored ? c.width - 1 - x : x, y])
        }
        bitmaps[key] = b
        return b
    }

    /// True if the art pixel under a point (in pixels from the sprite's top-left) is not
    /// transparent. Pixels next to the pet count too, so it's easy to grab.
    func isOpaque(pose: Pose, animal: Animal, facing: Facing, atPixelX x: Int, y: Int) -> Bool {
        let c = canvas(for: pose, animal: animal)
        var px = x / pixelsPerArtPixel
        let py = y / pixelsPerArtPixel
        if facing == .left { px = c.width - 1 - px }
        for dy in -1...1 { for dx in -1...1 where c.isSolid(px + dx, py + dy) { return true } }
        return false
    }

    /// The treat biscuit, 2 points per art pixel as on the Mac.
    static func treatBitmap() -> Bitmap {
        let c = PetArt.treatSprite()
        let factor = max(2, Int((2 * Screen.scale).rounded()))
        return scaled(width: c.width, height: c.height, factor: factor) { x, y in
            let color = PetArt.palette[Int(c.pixel(x, y))]
            return premultiplied(r: color.r, g: color.g, b: color.b, a: color.a)
        }
    }

    // MARK: Pixels

    static func premultiplied(rgba v: UInt32) -> UInt32 {
        premultiplied(r: UInt8(v >> 24 & 0xFF), g: UInt8(v >> 16 & 0xFF), b: UInt8(v >> 8 & 0xFF), a: UInt8(v & 0xFF))
    }

    static func premultiplied(r: UInt8, g: UInt8, b: UInt8, a: UInt8) -> UInt32 {
        let a32 = UInt32(a)
        let r32 = UInt32(r) * a32 / 255, g32 = UInt32(g) * a32 / 255, b32 = UInt32(b) * a32 / 255
        return a32 << 24 | r32 << 16 | g32 << 8 | b32
    }

    /// Nearest-neighbor upscale by a whole factor.
    static func scaled(width: Int, height: Int, factor: Int, pixel: (Int, Int) -> UInt32) -> Bitmap {
        var out = Bitmap(width: width * factor, height: height * factor)
        for y in 0..<height {
            for x in 0..<width {
                let v = pixel(x, y)
                guard v != 0 else { continue }
                for dy in 0..<factor {
                    let row = (y * factor + dy) * out.width + x * factor
                    for dx in 0..<factor { out.pixels[row + dx] = v }
                }
            }
        }
        return out
    }

    // MARK: Icon

    /// The sheep's body, box-filtered down to a square icon (straight alpha, as icons want).
    func iconBitmap(size n: Int) -> Bitmap {
        var pose = Pose()
        pose.shadow = false
        let c = canvas(for: pose, animal: .sheep)
        // The body region of the art, as cropped for the macOS menu bar icon.
        let crop = (x: 10, y: 28, width: 64, height: 50)
        let scale = Double(crop.width) / Double(n)
        let iconHeight = Int((Double(crop.height) / scale).rounded())
        let top = (n - iconHeight) / 2
        var out = Bitmap(width: n, height: n)
        for oy in 0..<iconHeight {
            for ox in 0..<n {
                var sum = (r: 0.0, g: 0.0, b: 0.0, a: 0.0), count = 0.0
                let x0 = Double(ox) * scale, x1 = Double(ox + 1) * scale
                let y0 = Double(oy) * scale, y1 = Double(oy + 1) * scale
                var sy = Int(y0)
                while Double(sy) < y1 {
                    var sx = Int(x0)
                    while Double(sx) < x1 {
                        let v = c[crop.x + sx, crop.y + sy]
                        let a = Double(v & 0xFF) / 255
                        sum.r += Double(v >> 24 & 0xFF) * a
                        sum.g += Double(v >> 16 & 0xFF) * a
                        sum.b += Double(v >> 8 & 0xFF) * a
                        sum.a += a
                        count += 1
                        sx += 1
                    }
                    sy += 1
                }
                guard sum.a > 0 else { continue }
                let alpha = UInt32((sum.a / count * 255).rounded())
                let r = UInt32((sum.r / sum.a).rounded()), g = UInt32((sum.g / sum.a).rounded())
                let b = UInt32((sum.b / sum.a).rounded())
                out.pixels[(top + oy) * n + ox] = alpha << 24 | r << 16 | g << 8 | b
            }
        }
        return out
    }

    /// A Windows icon of the sheep, `size` pixels square.
    func makeIcon(size: Int) -> HICON? {
        let bitmap = iconBitmap(size: size)
        guard let color = makeDIB(bitmap) else { return nil }
        defer { DeleteObject(color) }
        let maskBits = [UInt8](repeating: 0, count: ((size + 15) / 16) * 2 * size)
        let mask = CreateBitmap(Int32(size), Int32(size), 1, 1, maskBits)
        defer { DeleteObject(mask) }
        var info = ICONINFO(fIcon: true, xHotspot: 0, yHotspot: 0, hbmMask: mask, hbmColor: color)
        return CreateIconIndirect(&info)
    }
}

/// A 32-bit top-down DIB section holding a copy of `bitmap`.
func makeDIB(_ bitmap: Bitmap) -> HBITMAP? {
    var bits: UnsafeMutableRawPointer?
    guard let dib = createDIB(width: bitmap.width, height: bitmap.height, bits: &bits), let bits else { return nil }
    bitmap.pixels.withUnsafeBytes { bits.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
    return dib
}

func createDIB(width: Int, height: Int, bits: inout UnsafeMutableRawPointer?) -> HBITMAP? {
    var header = BITMAPINFO()
    header.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
    header.bmiHeader.biWidth = Int32(width)
    header.bmiHeader.biHeight = -Int32(height) // top-down
    header.bmiHeader.biPlanes = 1
    header.bmiHeader.biBitCount = 32
    header.bmiHeader.biCompression = DWORD(BI_RGB)
    return CreateDIBSection(nil, &header, UINT(DIB_RGB_COLORS), &bits, nil, 0)
}
