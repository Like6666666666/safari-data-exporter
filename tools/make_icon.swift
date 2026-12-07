//
//  make_icon.swift —— 把生成的方形图标裁成 macOS 圆角透明图标
//  用法：swiftc -O make_icon.swift -o make_icon && ./make_icon in.png out.png
//

import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import AppKit

guard CommandLine.arguments.count >= 3 else {
    print("用法: make_icon <输入.png> <输出.png>")
    exit(1)
}

let inputPath = CommandLine.arguments[1]
let outputPath = CommandLine.arguments[2]
let outputSize = 1024

guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: inputPath) as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
    print("无法读取图片")
    exit(2)
}

let width = image.width
let height = image.height

// 取出像素，找白色背景的边界框
let bytesPerPixel = 4
let bytesPerRow = width * bytesPerPixel
var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
guard let sampleContext = CGContext(
    data: &pixels,
    width: width,
    height: height,
    bitsPerComponent: 8,
    bytesPerRow: bytesPerRow,
    space: CGColorSpaceCreateDeviceRGB(),
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    print("无法创建采样上下文")
    exit(3)
}
sampleContext.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

func isBackground(_ x: Int, _ y: Int) -> Bool {
    let offset = y * bytesPerRow + x * bytesPerPixel
    let r = Int(pixels[offset])
    let g = Int(pixels[offset + 1])
    let b = Int(pixels[offset + 2])
    let maxC = max(r, g, b)
    let minC = min(r, g, b)
    // 接近纯白且低饱和 → 视为背景
    return maxC > 243 && (maxC - minC) < 14
}

var minX = width, maxX = 0, minY = height, maxY = 0
for y in 0..<height {
    for x in 0..<width where !isBackground(x, y) {
        if x < minX { minX = x }
        if x > maxX { maxX = x }
        if y < minY { minY = y }
        if y > maxY { maxY = y }
    }
}

guard maxX > minX, maxY > minY else {
    print("没有检测到主体内容")
    exit(4)
}

let boxWidth = maxX - minX + 1
let boxHeight = maxY - minY + 1

// 估计圆角半径：从上边缘往下扫，找到最左侧像素到达 minX 的行
var radiusEstimate = Int(Double(boxWidth) * 0.22)
let scanLimit = min(height, minY + boxHeight / 2)
for y in minY..<scanLimit {
    var firstX = width
    for x in minX..<maxX where !isBackground(x, y) {
        firstX = x
        break
    }
    if firstX <= minX + 1 {
        radiusEstimate = y - minY
        break
    }
}
radiusEstimate = max(20, min(radiusEstimate, boxWidth / 2))

print("主体区域: \(boxWidth)x\(boxHeight) @ (\(minX),\(minY))，估计圆角 \(radiusEstimate)px")

// 输出：1024 透明画布 + 圆角裁剪
let scale = CGFloat(outputSize) / CGFloat(boxWidth)
let radiusOut = CGFloat(radiusEstimate) * scale

guard let context = CGContext(
    data: nil,
    width: outputSize,
    height: outputSize,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: CGColorSpaceCreateDeviceRGB(),
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    print("无法创建输出上下文")
    exit(5)
}

context.clear(CGRect(x: 0, y: 0, width: outputSize, height: outputSize))
context.interpolationQuality = .high

// 翻转到「左上角为原点」的坐标系，方便直接使用像素坐标
context.translateBy(x: 0, y: CGFloat(outputSize))
context.scaleBy(x: 1, y: -1)

let clipPath = CGPath(
    roundedRect: CGRect(x: 0, y: 0, width: CGFloat(outputSize), height: CGFloat(outputSize)),
    cornerWidth: radiusOut,
    cornerHeight: radiusOut,
    transform: nil
)
context.addPath(clipPath)
context.clip()

let drawRect = CGRect(
    x: -CGFloat(minX) * scale,
    y: -CGFloat(minY) * scale,
    width: CGFloat(width) * scale,
    height: CGFloat(height) * scale
)
context.draw(image, in: drawRect)

guard let outputImage = context.makeImage(),
      let destination = CGImageDestinationCreateWithURL(
        URL(fileURLWithPath: outputPath) as CFURL,
        UTType.png.identifier as CFString,
        1,
        nil
      ) else {
    print("无法写出图片")
    exit(6)
}

CGImageDestinationAddImage(destination, outputImage, nil)
guard CGImageDestinationFinalize(destination) else {
    print("PNG 写入失败")
    exit(7)
}

print("已生成：\(outputPath)")
