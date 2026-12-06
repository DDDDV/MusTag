import AppKit
import CoreGraphics

// Original code-drawn Apple-style app icon for MusTag; no third-party design assets.
// Usage: swift scripts/generate-app-icon.swift [output-png-path]

let defaultOutputPath = "Sources/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
let outputPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : defaultOutputPath

func makeTagPath(width w: CGFloat, height h: CGFloat, tipLength: CGFloat,
                 leftRadius: CGFloat, shoulderRadius: CGFloat, tipRadius: CGFloat) -> CGPath {
    let halfH = h / 2.0
    let leftX = -w / 2.0
    let tipX = w / 2.0
    let shoulderX = tipX - tipLength

    let path = CGMutablePath()
    path.move(to: CGPoint(x: leftX + leftRadius, y: halfH))
    path.addArc(tangent1End: CGPoint(x: shoulderX, y: halfH),
                tangent2End: CGPoint(x: tipX, y: 0),
                radius: shoulderRadius)
    path.addArc(tangent1End: CGPoint(x: tipX, y: 0),
                tangent2End: CGPoint(x: shoulderX, y: -halfH),
                radius: tipRadius)
    path.addArc(tangent1End: CGPoint(x: shoulderX, y: -halfH),
                tangent2End: CGPoint(x: leftX, y: -halfH),
                radius: shoulderRadius)
    path.addArc(tangent1End: CGPoint(x: leftX, y: -halfH),
                tangent2End: CGPoint(x: leftX, y: halfH),
                radius: leftRadius)
    path.addArc(tangent1End: CGPoint(x: leftX, y: halfH),
                tangent2End: CGPoint(x: shoulderX, y: halfH),
                radius: leftRadius)
    path.closeSubpath()
    return path
}

func makeMusicNotePath(scale s: CGFloat) -> CGPath {
    let leftHeadCenter = CGPoint(x: -74, y: -84)
    let rightHeadCenter = CGPoint(x: 64, y: -56)
    let headRx: CGFloat = 46
    let headRy: CGFloat = 33.5
    let headTilt: CGFloat = 0.36

    func makeNotehead(at center: CGPoint) -> CGPath {
        let ellipse = CGMutablePath()
        ellipse.addEllipse(in: CGRect(x: -headRx, y: -headRy, width: headRx * 2, height: headRy * 2))
        var transform = CGAffineTransform(translationX: center.x, y: center.y).rotated(by: headTilt)
        return ellipse.copy(using: &transform)!
    }

    let leftHead = makeNotehead(at: leftHeadCenter)
    let rightHead = makeNotehead(at: rightHeadCenter)

    let stemW: CGFloat = 28
    let leftStemX = leftHeadCenter.x + headRx - stemW - 2.5
    let rightStemX = rightHeadCenter.x + headRx - stemW - 2.5

    let leftStemBottomY = leftHeadCenter.y + 4
    let rightStemBottomY = rightHeadCenter.y + 4
    let leftStemTopY: CGFloat = 98
    let rightStemTopY: CGFloat = 128
    let beamH: CGFloat = 48

    let slope = (rightStemTopY - leftStemTopY) / ((rightStemX + stemW) - leftStemX)
    let innerRightTopY = leftStemTopY + slope * (rightStemX - leftStemX) - beamH
    let innerLeftTopY = leftStemTopY + slope * ((leftStemX + stemW) - leftStemX) - beamH

    let arch = CGMutablePath()
    let rOuter: CGFloat = 14
    let rInner: CGFloat = 7

    arch.move(to: CGPoint(x: leftStemX, y: leftStemBottomY))
    arch.addArc(tangent1End: CGPoint(x: leftStemX, y: leftStemTopY),
                tangent2End: CGPoint(x: rightStemX + stemW, y: rightStemTopY),
                radius: rOuter)
    arch.addArc(tangent1End: CGPoint(x: rightStemX + stemW, y: rightStemTopY),
                tangent2End: CGPoint(x: rightStemX + stemW, y: rightStemBottomY),
                radius: rOuter)
    arch.addLine(to: CGPoint(x: rightStemX + stemW, y: rightStemBottomY))
    arch.addLine(to: CGPoint(x: rightStemX, y: rightStemBottomY))
    arch.addArc(tangent1End: CGPoint(x: rightStemX, y: innerRightTopY),
                tangent2End: CGPoint(x: leftStemX + stemW, y: innerLeftTopY),
                radius: rInner)
    arch.addArc(tangent1End: CGPoint(x: leftStemX + stemW, y: innerLeftTopY),
                tangent2End: CGPoint(x: leftStemX + stemW, y: leftStemBottomY),
                radius: rInner)
    arch.addLine(to: CGPoint(x: leftStemX + stemW, y: leftStemBottomY))
    arch.closeSubpath()

    let merged = arch.union(leftHead).union(rightHead)
    var scaleTransform = CGAffineTransform(scaleX: s, y: s)
    return merged.copy(using: &scaleTransform) ?? merged
}

func tagPathWithHole(_ tag: CGPath, holeCenter: CGPoint, holeRadius: CGFloat) -> CGPath {
    let hole = CGPath(
        ellipseIn: CGRect(x: holeCenter.x - holeRadius, y: holeCenter.y - holeRadius,
                          width: holeRadius * 2, height: holeRadius * 2),
        transform: nil
    )
    return tag.subtracting(hole)
}

func fanBackPath(_ path: CGPath, around pivot: CGPoint, angle: CGFloat,
                 scaleX: CGFloat, scaleY: CGFloat, shift: CGPoint) -> CGPath {
    var transform = CGAffineTransform(translationX: pivot.x + shift.x, y: pivot.y + shift.y)
        .rotated(by: angle)
        .scaledBy(x: scaleX, y: scaleY)
        .translatedBy(x: -pivot.x, y: -pivot.y)
    return path.copy(using: &transform)!
}

func drawDirectionalRim(in ctx: CGContext, colorSpace: CGColorSpace, path: CGPath,
                        lineWidth: CGFloat, topAlpha: CGFloat, bottomAlpha: CGFloat, bounds: CGRect) {
    ctx.saveGState()
    let stroked = path.copy(strokingWithWidth: lineWidth, lineCap: .round, lineJoin: .round, miterLimit: 4)
    ctx.addPath(stroked)
    ctx.clip()
    let rimGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            CGColor(red: 1, green: 1, blue: 1, alpha: topAlpha),
            CGColor(red: 1, green: 1, blue: 1, alpha: (topAlpha + bottomAlpha) * 0.42),
            CGColor(red: 1, green: 1, blue: 1, alpha: bottomAlpha)
        ] as CFArray,
        locations: [0.0, 0.52, 1.0]
    )!
    ctx.drawLinearGradient(
        rimGrad,
        start: CGPoint(x: bounds.minX, y: bounds.maxY),
        end: CGPoint(x: bounds.maxX, y: bounds.minY),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
    ctx.restoreGState()
}

let size = 1024
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
guard let ctx = CGContext(
    data: nil,
    width: size,
    height: size,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
) else {
    fatalError("Failed to create graphics context")
}

ctx.setAllowsAntialiasing(true)
ctx.setShouldAntialias(true)

// 1. Vibrant Apple System Indigo vertical gradient backdrop
let bgGrad = CGGradient(
    colorsSpace: colorSpace,
    colors: [
        CGColor(red: 0.430, green: 0.445, blue: 1.000, alpha: 1.0),
        CGColor(red: 0.315, green: 0.292, blue: 0.905, alpha: 1.0),
        CGColor(red: 0.190, green: 0.160, blue: 0.735, alpha: 1.0)
    ] as CFArray,
    locations: [0.0, 0.50, 1.0]
)!
ctx.drawLinearGradient(bgGrad, start: CGPoint(x: 512, y: 1024), end: CGPoint(x: 512, y: 0), options: [])

let topGlow = CGGradient(
    colorsSpace: colorSpace,
    colors: [
        CGColor(red: 0.70, green: 0.76, blue: 1.0, alpha: 0.20),
        CGColor(red: 0.70, green: 0.76, blue: 1.0, alpha: 0.0)
    ] as CFArray,
    locations: [0.0, 1.0]
)!
ctx.drawRadialGradient(
    topGlow,
    startCenter: CGPoint(x: 512, y: 1024), startRadius: 0,
    endCenter: CGPoint(x: 512, y: 920), endRadius: 720,
    options: [.drawsAfterEndLocation]
)

let tagW: CGFloat = 716
let tagH: CGFloat = 456
let holeLocal = CGPoint(x: tagW / 2.0 - 118, y: 0)
let holeRadius: CGFloat = 34
let noteLocal = CGPoint(x: -66, y: -4)
let anchor = CGPoint(x: 516, y: 468)

let rawTag = makeTagPath(width: tagW, height: tagH, tipLength: 188,
                         leftRadius: 88, shoulderRadius: 78, tipRadius: 62)
let frontTag = tagPathWithHole(rawTag, holeCenter: holeLocal, holeRadius: holeRadius)
let backRaw = fanBackPath(rawTag, around: holeLocal, angle: -0.255,
                          scaleX: 0.905, scaleY: 0.96, shift: CGPoint(x: -4, y: 12))
let backTag = tagPathWithHole(backRaw, holeCenter: holeLocal, holeRadius: holeRadius)
let musicNote = makeMusicNotePath(scale: 1.09)

ctx.saveGState()
ctx.translateBy(x: anchor.x, y: anchor.y)

// 2. Back frosted translucent glass tag fanned upward around the shared eyelet
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 40,
              color: CGColor(red: 0.08, green: 0.06, blue: 0.38, alpha: 0.26))
ctx.addPath(backTag)
ctx.setFillColor(CGColor(red: 0.88, green: 0.91, blue: 1.0, alpha: 0.30))
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(backTag)
ctx.clip()
let backGlass = CGGradient(
    colorsSpace: colorSpace,
    colors: [
        CGColor(red: 1.00, green: 1.00, blue: 1.00, alpha: 0.44),
        CGColor(red: 0.84, green: 0.88, blue: 1.00, alpha: 0.14)
    ] as CFArray,
    locations: [0.0, 1.0]
)!
ctx.drawLinearGradient(
    backGlass,
    start: CGPoint(x: -220, y: 360),
    end: CGPoint(x: 120, y: -140),
    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
)
ctx.restoreGState()

drawDirectionalRim(in: ctx, colorSpace: colorSpace, path: backRaw,
                   lineWidth: 4.0, topAlpha: 0.72, bottomAlpha: 0.14,
                   bounds: backRaw.boundingBoxOfPath)

// 3. Front luminous pure-white tag
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -26), blur: 54,
              color: CGColor(red: 0.07, green: 0.05, blue: 0.36, alpha: 0.36))
ctx.addPath(frontTag)
ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(frontTag)
ctx.clip()
let whiteTagGrad = CGGradient(
    colorsSpace: colorSpace,
    colors: [
        CGColor(red: 1.000, green: 1.000, blue: 1.000, alpha: 1.0),
        CGColor(red: 0.976, green: 0.980, blue: 1.000, alpha: 1.0),
        CGColor(red: 0.922, green: 0.932, blue: 0.992, alpha: 1.0)
    ] as CFArray,
    locations: [0.0, 0.56, 1.0]
)!
ctx.drawLinearGradient(
    whiteTagGrad,
    start: CGPoint(x: 0, y: tagH / 2),
    end: CGPoint(x: 0, y: -tagH / 2),
    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
)
ctx.restoreGState()

drawDirectionalRim(in: ctx, colorSpace: colorSpace, path: rawTag,
                   lineWidth: 3.5, topAlpha: 0.95, bottomAlpha: 0.25,
                   bounds: rawTag.boundingBoxOfPath)

ctx.saveGState()
let holeRect = CGRect(x: holeLocal.x - holeRadius, y: holeLocal.y - holeRadius,
                      width: holeRadius * 2, height: holeRadius * 2)
ctx.addEllipse(in: holeRect)
ctx.setStrokeColor(CGColor(red: 0.20, green: 0.17, blue: 0.70, alpha: 0.20))
ctx.setLineWidth(2.5)
ctx.strokePath()
ctx.restoreGState()

// 4. Crisp indigo beamed eighth-note centered on front tag
ctx.saveGState()
ctx.translateBy(x: noteLocal.x, y: noteLocal.y)
ctx.addPath(musicNote)
ctx.clip()
let noteGrad = CGGradient(
    colorsSpace: colorSpace,
    colors: [
        CGColor(red: 0.425, green: 0.420, blue: 0.990, alpha: 1.0),
        CGColor(red: 0.295, green: 0.265, blue: 0.880, alpha: 1.0),
        CGColor(red: 0.205, green: 0.175, blue: 0.750, alpha: 1.0)
    ] as CFArray,
    locations: [0.0, 0.52, 1.0]
)!
ctx.drawLinearGradient(
    noteGrad,
    start: CGPoint(x: 0, y: 155),
    end: CGPoint(x: 0, y: -155),
    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
)
ctx.restoreGState()

ctx.restoreGState()

let cgImage = ctx.makeImage()!
let bitmap = NSBitmapImageRep(cgImage: cgImage)
let outputURL = URL(fileURLWithPath: outputPath)
try bitmap.representation(using: .png, properties: [:])!.write(to: outputURL)
