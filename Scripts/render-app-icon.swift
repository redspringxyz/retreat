#!/usr/bin/swift

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

private let canvasSize = 1024

private func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(
        red: CGFloat((hex >> 16) & 0xff) / 255,
        green: CGFloat((hex >> 8) & 0xff) / 255,
        blue: CGFloat(hex & 0xff) / 255,
        alpha: alpha
    )
}

private func gradient(
    colors: [CGColor],
    locations: [CGFloat]
) -> CGGradient {
    CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: colors as CFArray,
        locations: locations
    )!
}

private func stonePath(in bounds: CGRect) -> CGPath {
    let left = CGPoint(x: bounds.minX, y: bounds.midY)
    let top = CGPoint(x: bounds.midX, y: bounds.minY)
    let right = CGPoint(x: bounds.maxX, y: bounds.midY)
    let bottom = CGPoint(x: bounds.midX, y: bounds.maxY)

    let path = CGMutablePath()
    path.move(to: left)
    path.addCurve(
        to: top,
        control1: CGPoint(x: bounds.minX + bounds.width * 0.02, y: bounds.minY + bounds.height * 0.18),
        control2: CGPoint(x: bounds.minX + bounds.width * 0.29, y: bounds.minY)
    )
    path.addCurve(
        to: right,
        control1: CGPoint(x: bounds.maxX - bounds.width * 0.27, y: bounds.minY),
        control2: CGPoint(x: bounds.maxX - bounds.width * 0.01, y: bounds.minY + bounds.height * 0.20)
    )
    path.addCurve(
        to: bottom,
        control1: CGPoint(x: bounds.maxX + bounds.width * 0.01, y: bounds.maxY - bounds.height * 0.16),
        control2: CGPoint(x: bounds.maxX - bounds.width * 0.25, y: bounds.maxY)
    )
    path.addCurve(
        to: left,
        control1: CGPoint(x: bounds.minX + bounds.width * 0.27, y: bounds.maxY),
        control2: CGPoint(x: bounds.minX - bounds.width * 0.01, y: bounds.maxY - bounds.height * 0.18)
    )
    path.closeSubpath()
    return path
}

private func drawStone(
    _ context: CGContext,
    path: CGPath,
    bounds: CGRect,
    angleDegrees: CGFloat = 0,
    centre: CGPoint,
    topColor: UInt32 = 0xfff9e9
) {
    context.saveGState()
    context.translateBy(x: centre.x, y: centre.y)
    context.rotate(by: angleDegrees * .pi / 180)
    context.translateBy(x: -centre.x, y: -centre.y)

    context.saveGState()
    context.translateBy(x: 0, y: 16)
    context.addPath(path)
    context.setFillColor(color(0x071b15, alpha: 0.48))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(path)
    context.clip()
    context.drawLinearGradient(
        gradient(
            colors: [color(topColor), color(0xf3e8c8), color(0xd8c99e)],
            locations: [0, 0.70, 1]
        ),
        start: CGPoint(x: bounds.minX + bounds.width * 0.2, y: bounds.minY),
        end: CGPoint(x: bounds.midX, y: bounds.maxY),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
    context.restoreGState()

    let highlight = CGMutablePath()
    highlight.move(to: CGPoint(x: bounds.minX + bounds.width * 0.10, y: bounds.midY - bounds.height * 0.18))
    highlight.addCurve(
        to: CGPoint(x: bounds.maxX - bounds.width * 0.10, y: bounds.midY - bounds.height * 0.18),
        control1: CGPoint(x: bounds.minX + bounds.width * 0.25, y: bounds.minY + bounds.height * 0.10),
        control2: CGPoint(x: bounds.maxX - bounds.width * 0.25, y: bounds.minY + bounds.height * 0.10)
    )
    context.addPath(highlight)
    context.setStrokeColor(color(0xffffff, alpha: 0.29))
    context.setLineWidth(max(5, bounds.height * 0.055))
    context.setLineCap(.round)
    context.strokePath()

    context.restoreGState()
}

private func render(to outputURL: URL) throws {
    guard
        let context = CGContext(
            data: nil,
            width: canvasSize,
            height: canvasSize,
            bitsPerComponent: 8,
            bytesPerRow: canvasSize * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    else {
        throw CocoaError(.fileWriteUnknown)
    }

    // Use the SVG's top-left coordinate system.
    context.translateBy(x: 0, y: CGFloat(canvasSize))
    context.scaleBy(x: 1, y: -1)
    context.setAllowsAntialiasing(true)
    context.setShouldAntialias(true)

    let fieldRect = CGRect(x: 38, y: 38, width: 948, height: 948)
    let field = CGPath(
        roundedRect: fieldRect,
        cornerWidth: 212,
        cornerHeight: 212,
        transform: nil
    )
    context.saveGState()
    context.addPath(field)
    context.clip()
    context.drawLinearGradient(
        gradient(
            colors: [color(0x244d3c), color(0x173a2e), color(0x0d281f)],
            locations: [0, 0.55, 1]
        ),
        start: CGPoint(x: 80, y: 80),
        end: CGPoint(x: 930, y: 930),
        options: []
    )
    context.restoreGState()

    let inner = CGPath(
        roundedRect: CGRect(x: 49, y: 49, width: 926, height: 926),
        cornerWidth: 202,
        cornerHeight: 202,
        transform: nil
    )
    context.addPath(inner)
    context.setStrokeColor(color(0x71907c, alpha: 0.18))
    context.setLineWidth(4)
    context.strokePath()

    let bottomBounds = CGRect(x: 279, y: 592, width: 466, height: 205)
    let middleBounds = CGRect(x: 334, y: 482, width: 356, height: 165)
    let topBounds = CGRect(x: 412, y: 340, width: 218, height: 137)
    let bottom = stonePath(in: bottomBounds)
    let middle = stonePath(in: middleBounds)
    let top = stonePath(in: topBounds)

    drawStone(
        context,
        path: bottom,
        bounds: bottomBounds,
        centre: CGPoint(x: 512, y: 695)
    )
    drawStone(
        context,
        path: middle,
        bounds: middleBounds,
        angleDegrees: 3.5,
        centre: CGPoint(x: 512, y: 565)
    )
    drawStone(
        context,
        path: top,
        bounds: topBounds,
        angleDegrees: -10,
        centre: CGPoint(x: 521, y: 410),
        topColor: 0xfffbef
    )

    guard let image = context.makeImage() else {
        throw CocoaError(.fileWriteUnknown)
    }
    guard
        let destination = CGImageDestinationCreateWithURL(
            outputURL as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        )
    else {
        throw CocoaError(.fileWriteUnknown)
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw CocoaError(.fileWriteUnknown)
    }
}

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("Usage: render-app-icon.swift <output.png>\n".utf8))
    exit(64)
}

do {
    try render(to: URL(fileURLWithPath: CommandLine.arguments[1]))
} catch {
    FileHandle.standardError.write(Data("Could not render app icon: \(error)\n".utf8))
    exit(1)
}
