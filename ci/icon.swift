// Keep the original shield's aspect ratio and use transparent padding.
import Foundation
import CoreGraphics
import ImageIO

let url = URL(fileURLWithPath: CommandLine.arguments[1])
let output = URL(fileURLWithPath: CommandLine.arguments[2])
let size = 1024
guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
      let canvas = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
      let destination = CGImageDestinationCreateWithURL(output as CFURL, "public.png" as CFString, 1, nil)
else { fatalError("Cannot create the app icon") }

let side = CGFloat(size)
let scale = min(1.0, side / CGFloat(max(image.width, image.height)))
let width = CGFloat(image.width) * scale
let height = CGFloat(image.height) * scale
canvas.clear(CGRect(x: 0, y: 0, width: side, height: side))
canvas.draw(image, in: CGRect(x: (side - width) / 2, y: (side - height) / 2,
                             width: width, height: height))
guard let padded = canvas.makeImage() else { fatalError("Cannot render the app icon") }
CGImageDestinationAddImage(destination, padded, nil)
guard CGImageDestinationFinalize(destination) else { fatalError("Cannot save the app icon") }
