import AppKit
import ImageIO

func samples(_ path: String) -> [UInt8] {
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil), image.width >= 640, image.height >= 400 else { exit(11) }
    var pixels = [UInt8](repeating: 0, count: 160 * 100)
    pixels.withUnsafeMutableBytes { bytes in
        let ctx = CGContext(data: bytes.baseAddress, width: 160, height: 100, bitsPerComponent: 8,
                            bytesPerRow: 160, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: 160, height: 100))
    }
    guard Set(pixels).count > 20 else { exit(12) }
    return pixels
}

let arguments = CommandLine.arguments
if arguments[1] == "files" {
    let board = NSPasteboard(name: NSPasteboard.Name(arguments[2]))
    let imageBoard = NSPasteboard(name: NSPasteboard.Name(arguments[2] + "-image"))
    defer { board.releaseGlobally(); imageBoard.releaseGlobally() }
    guard let pasted = NSImage(pasteboard: imageBoard), pasted.size.width > 0 else { exit(14) }
    guard let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
          urls.count == 2, urls.enumerated().allSatisfy({ index, url in
              url.lastPathComponent == "\(index + 1) - Reader benchmark long synthetic title.pdf" &&
              url.deletingLastPathComponent().standardizedFileURL == URL(fileURLWithPath: arguments[3], isDirectory: true).standardizedFileURL &&
              CGPDFDocument(url as CFURL)?.numberOfPages == 1
          }) else { exit(13) }
} else {
    let a = samples(arguments[1]), b = samples(arguments[2])
    let differences = zip(a, b).map { abs(Int($0) - Int($1)) }
    print(Double(differences.reduce(0, +)) / Double(a.count), differences.filter { $0 > 40 }.count)
}
