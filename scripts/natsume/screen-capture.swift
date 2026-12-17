// natsume-screen-capture: capture one display and write it to standard output as sRGB.
// The color picker of the NatsumeAIRI launcher runs this helper. It lives inside the signed app, so that the
// permission for Screen Recording of the app covers it.
//
// Usage: natsume-screen-capture <display id>
//        natsume-screen-capture --convert <srgb|display-p3|adobe-rgb>
//   The second form is a test of the conversion alone. It takes no screen and needs no permission. Standard input has
//   the header and the pixels in the format below, but the pixels are in the named color space, and the output is the
//   same picture in sRGB. `scripts/natsume/screen-capture_spec.sh` uses it.
//   Success: exit 0. Standard output has two 32-bit little-endian integers, the width and the height in pixels,
//   and then width * height * 4 bytes in the order blue, green, red, alpha. The alpha is always 255.
//   Failure: nothing useful on standard output, one line on standard error, and one of these exit codes:
//     2  Screen Recording is not allowed (the system asks the user on the first capture)
//     3  the display or the capture is missing, or the capture has no color space
//     4  the self deadline passed
//     5  macOS before 14, which has no ScreenCaptureKit screenshot (the app never starts the helper there)
//     64 a wrong argument
//   Standard error also has one line `source <name>` on success. It tells the color space of the capture.
//
// The capture comes in the color space of the display, for example Display P3 or a custom profile of the display.
// This helper does not guess that space. It reads the space from the capture and lets Core Graphics convert the
// pixels to sRGB once, with the profile of the capture.

import CoreGraphics
import Foundation
import ScreenCaptureKit

// The deadline runs on a global queue and ends the process with _exit, so that a blocked callback cannot hold it.
DispatchQueue.global().asyncAfter(deadline: .now() + 8) { _exit(4) }
// A closed pipe must make write() fail, and must not kill the process.
signal(SIGPIPE, SIG_IGN)

func fail(_ code: Int32, _ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    _exit(code)
}

func writeAll(_ pointer: UnsafeRawPointer, _ count: Int) {
    var done = 0
    while done < count {
        let written = write(1, pointer + done, count - done)
        if written < 0 {
            if errno == EINTR { continue }
            _exit(3)
        }
        done += written
    }
}

/// Draws the capture into an sRGB bitmap. Core Graphics converts from the color space of the capture.
func emit(_ image: CGImage) -> Never {
    guard let source = image.colorSpace else { fail(3, "the capture has no color space") }
    let name = (source.name as String?) ?? "unnamed"
    guard let srgb = CGColorSpace(name: CGColorSpace.sRGB) else { fail(3, "no sRGB color space") }
    let width = image.width
    let height = image.height
    if width <= 0 || height <= 0 { fail(3, "the capture is empty") }

    let rowBytes = width * 4
    var pixels = [UInt8](repeating: 0, count: rowBytes * height)
    // Blue, green, red, alpha in memory. The alpha is 255 because the copy blend mode ignores any alpha of the capture.
    let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
        guard let context = CGContext(
            data: buffer.baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: rowBytes,
            space: srgb,
            bitmapInfo: info) else { return false }
        context.interpolationQuality = .none
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return true
    }
    if !drawn { fail(3, "cannot make the sRGB bitmap") }
    // The skipped byte is not defined by Core Graphics, so set it.
    var alpha = 3
    while alpha < pixels.count {
        pixels[alpha] = 255
        alpha += 4
    }

    var header = [UInt32(width).littleEndian, UInt32(height).littleEndian]
    header.withUnsafeBytes { writeAll($0.baseAddress!, 8) }
    pixels.withUnsafeBytes { writeAll($0.baseAddress!, pixels.count) }
    FileHandle.standardError.write(Data("source \(name)\n".utf8))
    _exit(0)
}

/// The test mode: reads a picture in a named color space from standard input and gives it to `emit`.
func convertFromStandardInput(_ spaceName: String) -> Never {
    let names: [String: CFString] = [
        "srgb": CGColorSpace.sRGB,
        "display-p3": CGColorSpace.displayP3,
        "adobe-rgb": CGColorSpace.adobeRGB1998,
    ]
    guard let name = names[spaceName], let space = CGColorSpace(name: name) else { fail(64, "unknown color space") }
    let input = FileHandle.standardInput.readDataToEndOfFile()
    guard input.count > 8 else { fail(64, "no picture on standard input") }
    let bytes = [UInt8](input)
    let width = Int(bytes[0]) | Int(bytes[1]) << 8 | Int(bytes[2]) << 16 | Int(bytes[3]) << 24
    let height = Int(bytes[4]) | Int(bytes[5]) << 8 | Int(bytes[6]) << 16 | Int(bytes[7]) << 24
    guard width > 0, height > 0, bytes.count == 8 + width * height * 4 else { fail(64, "wrong size of the picture") }
    guard let provider = CGDataProvider(data: Data(bytes[8...]) as CFData) else { fail(3, "no data provider") }
    let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    guard let image = CGImage(
        width: width,
        height: height,
        bitsPerComponent: 8,
        bitsPerPixel: 32,
        bytesPerRow: width * 4,
        space: space,
        bitmapInfo: CGBitmapInfo(rawValue: info),
        provider: provider,
        decode: nil,
        shouldInterpolate: false,
        intent: .defaultIntent) else { fail(3, "cannot make the picture") }
    emit(image)
}

@available(macOS 14.0, *)
func capture(_ displayID: CGDirectDisplayID) {
    SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, error in
        if let error = error {
            // The code of "the user declined" in the domain of ScreenCaptureKit.
            let code = (error as NSError).code
            fail(code == -3801 ? 2 : 3, "cannot list the displays, code \(code)")
        }
        guard let display = content?.displays.first(where: { $0.displayID == displayID }) else {
            fail(3, "no such display")
        }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let info = SCShareableContent.info(for: filter)
        let configuration = SCStreamConfiguration()
        configuration.width = Int((info.contentRect.width * CGFloat(info.pointPixelScale)).rounded())
        configuration.height = Int((info.contentRect.height * CGFloat(info.pointPixelScale)).rounded())
        configuration.showsCursor = false
        SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) { image, error in
            if let error = error {
                let code = (error as NSError).code
                fail(code == -3801 ? 2 : 3, "the capture failed, code \(code)")
            }
            guard let image = image else { fail(3, "the capture is empty") }
            emit(image)
        }
    }
}

let arguments = CommandLine.arguments
if arguments.count == 3 && arguments[1] == "--convert" { convertFromStandardInput(arguments[2]) }
guard arguments.count == 2, let displayID = UInt32(arguments[1]) else { fail(64, "usage: natsume-screen-capture <display id>") }
guard #available(macOS 14.0, *) else { fail(5, "this needs macOS 14 or later") }
capture(displayID)
dispatchMain()
