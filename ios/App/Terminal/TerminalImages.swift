import Accelerate
import CoreGraphics
import Foundation
import GhosttyVt
import ImageIO

/// VTImage is one piece of a kitty graphics image as drawn: `source` of `image`, in its pixels, fills `rect`, in cells
/// from the viewport's top left.
struct VTImage: Equatable, Sendable {
    enum Layer: Int, Sendable { case belowBackground, belowText, aboveText }

    /// generation names the image's pixels: new pixels get a new one, and none is used twice.
    let generation: UInt64
    let image: CGImage
    var source: CGRect
    var rect: CGRect
    let layer: Layer
    let z: Int
    let id: UInt32

    /// absorb takes in `below` when it is the next strip of the same picture; the library cuts one into cell rows.
    mutating func absorb(_ below: VTImage) -> Bool {
        guard generation == below.generation, layer == below.layer, z == below.z, rect.minX == below.rect.minX, rect.width == below.rect.width,
              source.minX == below.source.minX, source.width == below.source.width, abs(rect.maxY - below.rect.minY) < 0.01,
              // a strip's source is cut to whole pixels, so two strips can be one apart
              abs(source.maxY - below.source.minY) <= 1 else { return false }
        source.size.height = below.source.maxY - source.minY
        rect.size.height = below.rect.maxY - rect.minY
        return true
    }

    /// fillSource gives a source that rounded to no pixels, as a tiny image's strip can, the nearest one.
    mutating func fillSource() {
        if source.width < 1 { (source.origin.x, source.size.width) = (min(source.minX, CGFloat(image.width - 1)), 1) }
        if source.height < 1 { (source.origin.y, source.size.height) = (min(source.minY, CGFloat(image.height - 1)), 1) }
    }
}

/// TerminalImages reads the images a render state places and keeps their decoded pixels while they are on screen.
final class TerminalImages {
    /// placeholder is the character a program prints where its image goes; the cell draws nothing itself.
    static let placeholder: UInt32 = 0x10EEEE
    fileprivate static let storageLimit: UInt64 = 64 << 20

    private var iterator: GhosttyRenderStateImageIterator?
    private var decoded: [UInt64: CGImage] = [:]

    /// init has `terminal` take images from its stream only: a program on the host names the host's files, never the phone's.
    init(_ terminal: GhosttyTerminal?) {
        PngDecoder.install
        ghostty_render_state_image_iterator_new(nil, &iterator)
        var limit = Self.storageLimit
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_STORAGE_LIMIT, &limit)
        var allowed = false
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_MEDIUM_FILE, &allowed)
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_MEDIUM_SHARED_MEM, &allowed)
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_MEDIUM_TEMP_FILE, nil)
    }

    deinit { ghostty_render_state_image_iterator_free(iterator) }

    /// hasPlacement also counts images scrolled out of view, but not data uploaded without a placement.
    func hasPlacement(in terminal: GhosttyTerminal?) -> Bool {
        var graphics: GhosttyKittyGraphics?
        var placements: GhosttyKittyGraphicsPlacementIterator?
        guard ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_KITTY_GRAPHICS, &graphics) == GHOSTTY_SUCCESS,
              ghostty_kitty_graphics_placement_iterator_new(nil, &placements) == GHOSTTY_SUCCESS else { return false }
        defer { ghostty_kitty_graphics_placement_iterator_free(placements) }
        guard ghostty_kitty_graphics_get(graphics, GHOSTTY_KITTY_GRAPHICS_DATA_PLACEMENT_ITERATOR, &placements) == GHOSTTY_SUCCESS else { return false }
        while ghostty_kitty_graphics_placement_next(placements) {
            var virtual = false
            ghostty_kitty_graphics_placement_get(placements, GHOSTTY_KITTY_GRAPHICS_PLACEMENT_DATA_IS_VIRTUAL, &virtual)
            if !virtual { return true }
        }
        return false
    }

    /// placed lists the images in `state`, in drawing order. `cell` is the cell size `terminal` was given.
    func placed(in state: GhosttyRenderState?, of terminal: GhosttyTerminal?, cell: (width: Int, height: Int)) -> [VTImage] {
        guard ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_IMAGE_ITERATOR, &iterator) == GHOSTTY_SUCCESS else { return [] }
        var images: [VTImage] = []
        var shown: [UInt64: CGImage] = [:]
        while ghostty_render_state_image_iterator_next(iterator) {
            var kind = GHOSTTY_IMAGE_PROTOCOL_KITTY
            var generation: UInt64 = 0
            var layer = GHOSTTY_RENDER_STATE_IMAGE_LAYER_BELOW_TEXT
            ghostty_render_state_image_get(iterator, GHOSTTY_RENDER_STATE_IMAGE_DATA_PROTOCOL, &kind)
            ghostty_render_state_image_get(iterator, GHOSTTY_RENDER_STATE_IMAGE_DATA_IMAGE_GENERATION, &generation)
            ghostty_render_state_image_get(iterator, GHOSTTY_RENDER_STATE_IMAGE_DATA_LAYER, &layer)
            let id = size(GHOSTTY_RENDER_STATE_IMAGE_DATA_IMAGE_ID)
            guard kind == GHOSTTY_IMAGE_PROTOCOL_KITTY,
                  let image = shown[generation] ?? decoded[generation] ?? Self.read(id, from: terminal) else { continue }
            shown[generation] = image
            let source = CGRect(x: Int(size(GHOSTTY_RENDER_STATE_IMAGE_DATA_SOURCE_X)), y: Int(size(GHOSTTY_RENDER_STATE_IMAGE_DATA_SOURCE_Y)),
                                width: Int(size(GHOSTTY_RENDER_STATE_IMAGE_DATA_SOURCE_WIDTH)),
                                height: Int(size(GHOSTTY_RENDER_STATE_IMAGE_DATA_SOURCE_HEIGHT)))
            let (wide, tall) = (CGFloat(cell.width), CGFloat(cell.height))
            let rect = CGRect(x: CGFloat(position(GHOSTTY_RENDER_STATE_IMAGE_DATA_VIEWPORT_COL))
                                  + CGFloat(size(GHOSTTY_RENDER_STATE_IMAGE_DATA_CELL_OFFSET_X)) / wide,
                              y: CGFloat(position(GHOSTTY_RENDER_STATE_IMAGE_DATA_VIEWPORT_ROW))
                                  + CGFloat(size(GHOSTTY_RENDER_STATE_IMAGE_DATA_CELL_OFFSET_Y)) / tall,
                              width: CGFloat(size(GHOSTTY_RENDER_STATE_IMAGE_DATA_PIXEL_WIDTH)) / wide,
                              height: CGFloat(size(GHOSTTY_RENDER_STATE_IMAGE_DATA_PIXEL_HEIGHT)) / tall)
            guard !rect.isEmpty else { continue }
            let piece = VTImage(generation: generation, image: image, source: source, rect: rect, layer: Self.layer(layer),
                                z: Int(position(GHOSTTY_RENDER_STATE_IMAGE_DATA_Z)), id: id)
            Self.add(piece, to: &images)
        }
        decoded = shown
        // only once strips are joined, since a pixel added to each would shift the joined picture
        for index in images.indices { images[index].fillSource() }
        return images.sorted { ($0.layer.rawValue, $0.z, $0.id) < ($1.layer.rawValue, $1.z, $1.id) }
    }

    private static func add(_ piece: VTImage, to images: inout [VTImage]) {
        for index in images.indices where images[index].absorb(piece) { return }
        images.append(piece)
    }

    private func size(_ data: GhosttyRenderStateImageData) -> UInt32 {
        var value: UInt32 = 0
        ghostty_render_state_image_get(iterator, data, &value)
        return value
    }

    private func position(_ data: GhosttyRenderStateImageData) -> Int32 {
        var value: Int32 = 0
        ghostty_render_state_image_get(iterator, data, &value)
        return value
    }

    private static func layer(_ layer: GhosttyRenderStateImageLayer) -> VTImage.Layer {
        switch layer {
        case GHOSTTY_RENDER_STATE_IMAGE_LAYER_BELOW_BACKGROUND: .belowBackground
        case GHOSTTY_RENDER_STATE_IMAGE_LAYER_ABOVE_TEXT: .aboveText
        default: .belowText
        }
    }

    private static func read(_ id: UInt32, from terminal: GhosttyTerminal?) -> CGImage? {
        var graphics: GhosttyKittyGraphics?
        guard ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_KITTY_GRAPHICS, &graphics) == GHOSTTY_SUCCESS,
              let stored = ghostty_kitty_graphics_image(graphics, id) else { return nil }
        var (width, height, length): (UInt32, UInt32, Int) = (0, 0, 0)
        var format = GHOSTTY_KITTY_IMAGE_FORMAT_RGBA
        var bytes: UnsafePointer<UInt8>?
        ghostty_kitty_graphics_image_get(stored, GHOSTTY_KITTY_IMAGE_DATA_WIDTH, &width)
        ghostty_kitty_graphics_image_get(stored, GHOSTTY_KITTY_IMAGE_DATA_HEIGHT, &height)
        ghostty_kitty_graphics_image_get(stored, GHOSTTY_KITTY_IMAGE_DATA_FORMAT, &format)
        ghostty_kitty_graphics_image_get(stored, GHOSTTY_KITTY_IMAGE_DATA_DATA_LEN, &length)
        guard ghostty_kitty_graphics_image_get(stored, GHOSTTY_KITTY_IMAGE_DATA_DATA_PTR, &bytes) == GHOSTTY_SUCCESS, let bytes else { return nil }
        let (channels, alpha): (Int, CGImageAlphaInfo) = switch format {
        case GHOSTTY_KITTY_IMAGE_FORMAT_RGB: (3, .none)
        case GHOSTTY_KITTY_IMAGE_FORMAT_GRAY_ALPHA: (2, .last)
        case GHOSTTY_KITTY_IMAGE_FORMAT_GRAY: (1, .none)
        default: (4, .last)
        }
        // the pixels are borrowed until the terminal changes, so the image takes a copy
        guard length == Int(width) * Int(height) * channels, let space = channels < 3 ? CGColorSpace(name: CGColorSpace.genericGrayGamma2_2) : PngDecoder.space,
              let provider = CGDataProvider(data: Data(bytes: bytes, count: length) as CFData) else { return nil }
        return CGImage(width: Int(width), height: Int(height), bitsPerComponent: 8, bitsPerPixel: 8 * channels, bytesPerRow: Int(width) * channels,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue), provider: provider, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// PngDecoder gives libghostty-vt, which has none of its own, the system's PNG decoder.
enum PngDecoder {
    static let space = CGColorSpace(name: CGColorSpace.sRGB)

    static let install: Void = {
        let decode: GhosttySysDecodePngFn = { _, allocator, data, count, out in
            guard let data, let out, let image = PngDecoder.image(Data(bytes: data, count: count)) else { return false }
            let row = image.width * 4
            guard let pixels = ghostty_alloc(allocator, row * image.height) else { return false }
            // vImage, since a CGContext holds only premultiplied alpha and the library stores it straight
            guard let format = vImage_CGImageFormat(bitsPerComponent: 8, bitsPerPixel: 32, colorSpace: PngDecoder.space ?? CGColorSpaceCreateDeviceRGB(),
                                                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)),
                  PngDecoder.fill(pixels, row: row, with: image, format: format) else {
                ghostty_free(allocator, pixels, row * image.height)
                return false
            }
            out.pointee = GhosttySysImage(width: UInt32(image.width), height: UInt32(image.height), data: pixels, data_len: row * image.height)
            return true
        }
        ghostty_sys_set(GHOSTTY_SYS_OPT_DECODE_PNG, unsafeBitCast(decode, to: UnsafeRawPointer.self))
    }()

    private static func image(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceTypeIdentifierHint: "public.png"] as CFDictionary),
              CGImageSourceGetType(source) as String? == "public.png",
              let header = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = header[kCGImagePropertyPixelWidth] as? Int, let height = header[kCGImagePropertyPixelHeight] as? Int,
              // the library checks its limit only after the decode, which can take several hundred MB
              width > 0, height > 0, width <= Int(TerminalImages.storageLimit) / 4 / height else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func fill(_ pixels: UnsafeMutablePointer<UInt8>, row: Int, with image: CGImage, format: vImage_CGImageFormat) -> Bool {
        var format = format
        var buffer = vImage_Buffer(data: pixels, height: vImagePixelCount(image.height), width: vImagePixelCount(image.width), rowBytes: row)
        return vImageBuffer_InitWithCGImage(&buffer, &format, nil, image, vImage_Flags(kvImageNoAllocate)) == kvImageNoError
    }
}
