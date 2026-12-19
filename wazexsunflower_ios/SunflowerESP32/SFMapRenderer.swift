import CoreGraphics
import Foundation
import UIKit

/// Dual-mode renderer for ESP32-S3 ST7789:
/// 1) Map + HUD mode (works in background & screen off) using cached raster tiles + crisp Waze HUD overlay.
/// 2) Waze live screen capture mode (foreground only; auto-falls back to Map + HUD in background).
/// Also renders standby Theme 1..6 previews for the in-app simulator.
final class SFMapRenderer {
  static let shared = SFMapRenderer()

  private let tileCache = NSCache<NSString, UIImage>()
  private let diskCacheDir: URL
  private let fetchLock = NSLock()
  private var inFlightTiles: Set<String> = []
  private let urlSession: URLSession

  private init() {
    tileCache.countLimit = 80
    let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
    diskCacheDir = caches.appendingPathComponent("SunflowerTiles", isDirectory: true)
    try? FileManager.default.createDirectory(at: diskCacheDir, withIntermediateDirectories: true)

    let cfg = URLSessionConfiguration.default
    cfg.timeoutIntervalForRequest = 4.0
    cfg.httpAdditionalHeaders = ["User-Agent": "WazexSunflower-iOS/1.0"]
    urlSession = URLSession(configuration: cfg)
  }

  func renderFrame(
    isNav: Bool,
    halfRes: Bool,
    maxBytes: Int,
    location: SFLocationSnapshot,
    telemetry: SFWazeTelemetrySnapshot,
    hideOverlayBlock: (() -> Void)? = nil,
    showOverlayBlock: (() -> Void)? = nil
  ) -> (jpeg: Data?, preview: UIImage?) {
    let cfg = SFConfig.shared
    let baseW = isNav ? 320 : 144
    let baseH = isNav ? 216 : 224
    let outW = halfRes ? (isNav ? 160 : 72) : baseW
    let outH = halfRes ? (isNav ? 108 : 112) : baseH

    var baseImage: UIImage? = nil
    if cfg.mapMode == .wazeScreenCapture {
      baseImage = captureWazeWindow(
        targetWidth: baseW,
        targetHeight: baseH,
        isNav: isNav,
        hideOverlayBlock: hideOverlayBlock,
        showOverlayBlock: showOverlayBlock
      )
    }

    if baseImage == nil {
      baseImage = renderMapWithHud(
        width: baseW,
        height: baseH,
        isNav: isNav,
        location: location,
        telemetry: telemetry,
        style: cfg.mapStyle,
        zoom: cfg.minimapZoom
      )
    }

    guard let rendered = baseImage else { return (nil, nil) }

    let encodeImg: UIImage
    if outW != baseW || outH != baseH {
      let targetSize = CGSize(width: outW, height: outH)
      let fmt = UIGraphicsImageRendererFormat()
      fmt.scale = 1.0
      fmt.opaque = true
      encodeImg = UIGraphicsImageRenderer(size: targetSize, format: fmt).image { _ in
        rendered.draw(in: CGRect(origin: .zero, size: targetSize))
      }
    } else {
      encodeImg = rendered
    }

    let initialQ: CGFloat = halfRes ? (isNav ? 0.32 : 0.38) : 0.72
    let jpg = compressAdaptive(image: encodeImg, initialQuality: initialQ, maxBytes: maxBytes)
    return (jpg, rendered)
  }

  func renderStandbyThemePreview(theme: Int, telemetry: SFWazeTelemetrySnapshot) -> UIImage {
    let size = CGSize(width: 320, height: 240)
    let fmt = UIGraphicsImageRendererFormat()
    fmt.scale = 1.0
    fmt.opaque = true
    return UIGraphicsImageRenderer(size: size, format: fmt).image { rendererCtx in
      let ctx = rendererCtx.cgContext
      if theme == 6 {
        let customUrl = SFConfig.customBgURL(target: "wait")
        if let custom = UIImage(contentsOfFile: customUrl.path) {
          drawAspectFill(custom, in: CGRect(origin: .zero, size: size))
        } else {
          UIColor(red: 0.08, green: 0.09, blue: 0.13, alpha: 1.0).setFill()
          ctx.fill(CGRect(origin: .zero, size: size))
        }
        // Bottom 24px Waybar
        UIColor(white: 0.0, alpha: 0.78).setFill()
        ctx.fill(CGRect(x: 0, y: 216, width: 320, height: 24))
        let clockStr = SFBleManager.currentClockHHMM() as NSString
        clockStr.draw(
          at: CGPoint(x: 10, y: 220),
          withAttributes: [
            .font: UIFont.systemFont(ofSize: 13, weight: .bold),
            .foregroundColor: UIColor.white
          ]
        )
        let batStr = "\(SFLocationTracker.shared.currentBatteryPercent())%" as NSString
        batStr.draw(
          at: CGPoint(x: 274, y: 220),
          withAttributes: [
            .font: UIFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: UIColor(red: 0.55, green: 0.92, blue: 0.62, alpha: 1.0)
          ]
        )
      } else if let bg = SFConfig.themeImage(index: min(5, max(1, theme))) {
        drawAspectFill(bg, in: CGRect(origin: .zero, size: size))
      } else {
        UIColor(red: 0.12, green: 0.12, blue: 0.16, alpha: 1.0).setFill()
        ctx.fill(CGRect(origin: .zero, size: size))
      }

      // Clock overlay for themes 1..5
      if theme != 6 {
        let clock = SFBleManager.currentClockHHMM() as NSString
        let attrs: [NSAttributedString.Key: Any] = [
          .font: UIFont.monospacedDigitSystemFont(ofSize: 38, weight: .black),
          .foregroundColor: UIColor.white,
          .strokeColor: UIColor(white: 0.0, alpha: 0.55),
          .strokeWidth: -2.0
        ]
        let sz = clock.size(withAttributes: attrs)
        clock.draw(at: CGPoint(x: (320 - sz.width) / 2, y: 26), withAttributes: attrs)
      }

      let df = DateFormatter()
      df.dateFormat = "dd/MM/yyyy"
      let dateText = df.string(from: Date()) as NSString
      let dAttrs: [NSAttributedString.Key: Any] = [
        .font: UIFont.systemFont(ofSize: 12, weight: .bold),
        .foregroundColor: UIColor(white: 1.0, alpha: 0.92)
      ]
      let dSz = dateText.size(withAttributes: dAttrs)
      dateText.draw(at: CGPoint(x: (320 - dSz.width) / 2, y: theme == 6 ? 221 : 74), withAttributes: dAttrs)

      let badge = "Theme #\(theme) • \(telemetry.speedKmh) km/h" as NSString
      badge.draw(
        at: CGPoint(x: 10, y: 8),
        withAttributes: [
          .font: UIFont.systemFont(ofSize: 10, weight: .semibold),
          .foregroundColor: UIColor(white: 1.0, alpha: 0.85)
        ]
      )
    }
  }

  private func captureWazeWindow(
    targetWidth: Int,
    targetHeight: Int,
    isNav: Bool,
    hideOverlayBlock: (() -> Void)?,
    showOverlayBlock: (() -> Void)?
  ) -> UIImage? {
    var captured: UIImage? = nil
    let work = {
      guard UIApplication.shared.applicationState == .active else { return }
      guard let scene = UIApplication.shared.connectedScenes
        .compactMap({ $0 as? UIWindowScene })
        .first(where: { $0.activationState == .foregroundActive }),
            let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first else {
        return
      }
      // Do not capture if our settings modal is on top
      if let presented = window.rootViewController?.presentedViewController,
         String(describing: type(of: presented)).contains("SFSettings") {
        return
      }
      hideOverlayBlock?()
      defer { showOverlayBlock?() }

      let bounds = window.bounds
      guard bounds.width > 50, bounds.height > 50 else { return }

      let cropRect: CGRect
      if bounds.width >= bounds.height {
        // Landscape: center 4:3 crop
        let desiredW = bounds.height * (CGFloat(targetWidth) / CGFloat(targetHeight))
        let cw = min(bounds.width, desiredW)
        cropRect = CGRect(x: (bounds.width - cw) / 2.0, y: 0, width: cw, height: bounds.height)
      } else {
        // Portrait: crop upper-mid section containing turn banner + road + puck
        let topFrac: CGFloat = isNav ? 0.11 : 0.16
        let aspect = CGFloat(targetHeight) / CGFloat(targetWidth)
        let ch = min(bounds.height * (1.0 - topFrac - 0.10), bounds.width * aspect)
        cropRect = CGRect(x: 0, y: bounds.height * topFrac, width: bounds.width, height: max(120, ch))
      }

      let fullFmt = UIGraphicsImageRendererFormat()
      fullFmt.scale = 1.0
      fullFmt.opaque = true
      let fullImg = UIGraphicsImageRenderer(size: bounds.size, format: fullFmt).image { _ in
        window.drawHierarchy(in: bounds, afterScreenUpdates: false)
      }
      if let cg = fullImg.cgImage?.cropping(to: cropRect.integral) {
        let cropped = UIImage(cgImage: cg)
        let outSize = CGSize(width: targetWidth, height: targetHeight)
        let outFmt = UIGraphicsImageRendererFormat()
        outFmt.scale = 1.0
        outFmt.opaque = true
        captured = UIGraphicsImageRenderer(size: outSize, format: outFmt).image { _ in
          self.drawAspectFill(cropped, in: CGRect(origin: .zero, size: outSize))
        }
      }
    }

    if Thread.isMainThread {
      work()
    } else {
      DispatchQueue.main.sync(execute: work)
    }
    return captured
  }

  private func renderMapWithHud(
    width: Int,
    height: Int,
    isNav: Bool,
    location: SFLocationSnapshot,
    telemetry: SFWazeTelemetrySnapshot,
    style: SFMapStyle,
    zoom: Int
  ) -> UIImage {
    let isDark = (style == .darkMatter)
    let size = CGSize(width: width, height: height)
    let fmt = UIGraphicsImageRendererFormat()
    fmt.scale = 1.0
    fmt.opaque = true

    return UIGraphicsImageRenderer(size: size, format: fmt).image { rendererCtx in
      let ctx = rendererCtx.cgContext
      // Base map background color
      (isDark ? UIColor(red: 0.06, green: 0.08, blue: 0.12, alpha: 1.0)
              : UIColor(red: 0.94, green: 0.95, blue: 0.92, alpha: 1.0)).setFill()
      ctx.fill(CGRect(origin: .zero, size: size))

      let vx = isNav ? CGFloat(width) * 0.68 : CGFloat(width) * 0.50
      let vy = isNav ? CGFloat(height) * 0.72 : CGFloat(height) * 0.62

      // Draw rotated raster OSM / Carto tiles around current location
      let tileSize: Double = 256.0
      let worldPx = Self.latLonToWorldPixel(lat: location.lat, lon: location.lon, zoom: zoom)
      let centerTileX = Int(floor(worldPx.x / tileSize))
      let centerTileY = Int(floor(worldPx.y / tileSize))
      let maxTile = (1 << zoom) - 1

      ctx.saveGState()
      ctx.translateBy(x: vx, y: vy)
      ctx.rotate(by: CGFloat(-location.headingDeg * .pi / 180.0))

      for dy in -1...1 {
        for dx in -1...1 {
          let tx = centerTileX + dx
          let ty = centerTileY + dy
          guard ty >= 0 && ty <= maxTile else { continue }
          let wrapX = ((tx % (maxTile + 1)) + (maxTile + 1)) % (maxTile + 1)
          let drawX = CGFloat(Double(tx) * tileSize - worldPx.x)
          let drawY = CGFloat(Double(ty) * tileSize - worldPx.y)
          let rect = CGRect(x: drawX, y: drawY, width: CGFloat(tileSize), height: CGFloat(tileSize))
          if let tile = loadOrFetchTile(style: style, z: zoom, x: wrapX, y: ty) {
            tile.draw(in: rect)
          } else {
            // Subtle fallback grid so map never looks blank while offline
            ctx.setStrokeColor((isDark ? UIColor(white: 1.0, alpha: 0.08) : UIColor(white: 0.0, alpha: 0.06)).cgColor)
            ctx.setLineWidth(1.0)
            ctx.stroke(rect)
          }
        }
      }
      ctx.restoreGState()

      // Draw vehicle puck (Google/Waze cobalt arrow)
      drawVehiclePuck(ctx: ctx, vx: vx, vy: vy)

      if isNav {
        drawNavHudOverlay(
          ctx: ctx,
          width: CGFloat(width),
          height: CGFloat(height),
          vx: vx,
          vy: vy,
          telemetry: telemetry,
          location: location
        )
      } else {
        // Standby Màn 2 mini street pill + speed
        let spd = telemetry.lastPacketAt != nil ? telemetry.speedKmh : Int(location.speedKmh.rounded())
        let badgeRect = CGRect(x: 6, y: 6, width: 46, height: 22)
        let path = UIBezierPath(roundedRect: badgeRect, cornerRadius: 8)
        UIColor(red: 0.08, green: 0.09, blue: 0.12, alpha: 0.90).setFill()
        path.fill()
        let spdStr = "\(spd)" as NSString
        let sAttrs: [NSAttributedString.Key: Any] = [
          .font: UIFont.systemFont(ofSize: 12, weight: .black),
          .foregroundColor: UIColor.white
        ]
        let sSz = spdStr.size(withAttributes: sAttrs)
        spdStr.draw(at: CGPoint(x: badgeRect.midX - sSz.width / 2, y: badgeRect.midY - sSz.height / 2), withAttributes: sAttrs)
      }
    }
  }

  private func drawVehiclePuck(ctx: CGContext, vx: CGFloat, vy: CGFloat) {
    ctx.saveGState()
    UIColor(red: 0.102, green: 0.451, blue: 0.910, alpha: 0.24).setFill()
    ctx.fillEllipse(in: CGRect(x: vx - 14.5, y: vy - 14.5, width: 29, height: 29))
    UIColor.white.setFill()
    ctx.fillEllipse(in: CGRect(x: vx - 10, y: vy - 10, width: 20, height: 20))
    let arrow = UIBezierPath()
    arrow.move(to: CGPoint(x: vx, y: vy - 5.8))
    arrow.addLine(to: CGPoint(x: vx + 4.8, y: vy + 4.8))
    arrow.addLine(to: CGPoint(x: vx, y: vy + 1.8))
    arrow.addLine(to: CGPoint(x: vx - 4.8, y: vy + 4.8))
    arrow.close()
    UIColor(red: 0.102, green: 0.451, blue: 0.910, alpha: 1.0).setFill()
    arrow.fill()
    ctx.restoreGState()
  }

  private func drawNavHudOverlay(
    ctx: CGContext,
    width: CGFloat,
    height: CGFloat,
    vx: CGFloat,
    vy: CGFloat,
    telemetry: SFWazeTelemetrySnapshot,
    location: SFLocationSnapshot
  ) {
    let curRoad = telemetry.currentStreet.isEmpty ? "Đang dẫn đường" : telemetry.currentStreet
    let nextStreet = telemetry.nextStreet.isEmpty ? "Đi thẳng" : telemetry.nextStreet
    let distStr = telemetry.turnDistMeters >= 1000
      ? String(format: "%.1f km", Double(telemetry.turnDistMeters) / 1000.0)
      : "\(telemetry.turnDistMeters) m"
    let speedVal = telemetry.lastPacketAt != nil ? telemetry.speedKmh : Int(location.speedKmh.rounded())
    let speedLimit = telemetry.speedLimitKmh > 0 ? telemetry.speedLimitKmh : 50
    let isOverSpeed = telemetry.isOverSpeed || (speedVal > speedLimit + 2)
    let etaText = telemetry.etaMinutes > 0 ? "\(telemetry.etaMinutes) phút" : "Đang đi"
    let distKm = String(format: "%.1f km", Double(telemetry.remainingMeters) / 1000.0)
    let arrStr = telemetry.etaClock.isEmpty ? SFBleManager.currentClockHHMM() : telemetry.etaClock
    let subText = "\(arrStr) • \(distKm)"

    // 1. Current street pill (bottom-right)
    let roadPara = NSMutableParagraphStyle()
    roadPara.alignment = .center
    roadPara.lineBreakMode = .byTruncatingTail
    let roadAttrs: [NSAttributedString.Key: Any] = [
      .font: UIFont.systemFont(ofSize: 10.5, weight: .heavy),
      .foregroundColor: UIColor.white,
      .paragraphStyle: roadPara
    ]
    let roadNs = curRoad as NSString
    let roadBox = roadNs.boundingRect(
      with: CGSize(width: 136, height: 28),
      options: [.usesLineFragmentOrigin, .usesFontLeading],
      attributes: roadAttrs,
      context: nil
    )
    let pillW = min(max(ceil(roadBox.width) + 18, 78), 152)
    let pillH = min(max(ceil(roadBox.height) + 8, 22), 32)
    let pillLeft = min(max(vx - pillW / 2, 150), width - pillW - 4)
    let pillTop = min(max(vy + 14, 168), height - pillH - 3)
    let pillPath = UIBezierPath(roundedRect: CGRect(x: pillLeft, y: pillTop, width: pillW, height: pillH), cornerRadius: 11)
    UIColor(red: 0.114, green: 0.388, blue: 1.0, alpha: 1.0).setFill()
    pillPath.fill()
    UIColor(red: 0.376, green: 0.647, blue: 0.980, alpha: 1.0).setStroke()
    pillPath.lineWidth = 1.2
    pillPath.stroke()
    roadNs.draw(in: CGRect(x: pillLeft + 6, y: pillTop + (pillH - ceil(roadBox.height)) / 2, width: pillW - 12, height: ceil(roadBox.height) + 2), withAttributes: roadAttrs)

    // 2. Top-left maneuver card + coral-red badge
    let cardRect = CGRect(x: 4, y: 6, width: 138, height: 50)
    let cardPath = UIBezierPath(roundedRect: cardRect, cornerRadius: 10)
    UIColor(red: 0.035, green: 0.039, blue: 0.059, alpha: 0.96).setFill()
    cardPath.fill()
    UIColor(red: 0.18, green: 0.19, blue: 0.22, alpha: 1.0).setStroke()
    cardPath.lineWidth = 1.0
    cardPath.stroke()

    let coralRect = CGRect(x: 0, y: 2, width: 84, height: 24)
    let coralPath = UIBezierPath(roundedRect: coralRect, cornerRadius: 11)
    UIColor(red: 0.941, green: 0.384, blue: 0.380, alpha: 1.0).setFill()
    coralPath.fill()
    drawTurnArrow(ctx: ctx, cx: 15, cy: 14, turnCode: telemetry.espTurnCode)
    let distNs = distStr as NSString
    let distAttrs: [NSAttributedString.Key: Any] = [
      .font: UIFont.systemFont(ofSize: 12, weight: .heavy),
      .foregroundColor: UIColor.white
    ]
    let dSz = distNs.size(withAttributes: distAttrs)
    distNs.draw(at: CGPoint(x: 27, y: 2 + (24 - dSz.height) / 2), withAttributes: distAttrs)

    let streetPara = NSMutableParagraphStyle()
    streetPara.lineBreakMode = .byTruncatingTail
    (nextStreet as NSString).draw(
      in: CGRect(x: 10, y: 29, width: 124, height: 20),
      withAttributes: [
        .font: UIFont.systemFont(ofSize: 11.5, weight: .bold),
        .foregroundColor: UIColor.white,
        .paragraphStyle: streetPara
      ]
    )

    // 3. Speed box + red limit sign
    let flashRed = isOverSpeed && ((Int(Date().timeIntervalSince1970 * 1000) / 400) % 2 == 0)
    let speedRect = CGRect(x: 4, y: 118, width: 54, height: 40)
    let speedPath = UIBezierPath(roundedRect: speedRect, cornerRadius: 12)
    (isOverSpeed ? (flashRed ? UIColor(red: 0.86, green: 0.15, blue: 0.15, alpha: 0.97)
                             : UIColor(red: 0.60, green: 0.11, blue: 0.11, alpha: 0.97))
                 : UIColor(red: 0.094, green: 0.098, blue: 0.118, alpha: 0.95)).setFill()
    speedPath.fill()
    (isOverSpeed ? UIColor(red: 0.99, green: 0.65, blue: 0.65, alpha: 1.0)
                 : UIColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 0.90)).setStroke()
    speedPath.lineWidth = isOverSpeed ? 2.0 : 1.4
    speedPath.stroke()

    let spdNs = "\(speedVal)" as NSString
    let spdAttrs: [NSAttributedString.Key: Any] = [
      .font: UIFont.systemFont(ofSize: 16.5, weight: .black),
      .foregroundColor: UIColor.white
    ]
    let spSz = spdNs.size(withAttributes: spdAttrs)
    spdNs.draw(at: CGPoint(x: 4 + (54 - spSz.width) / 2, y: 121), withAttributes: spdAttrs)
    let unitNs = "km/h" as NSString
    let uAttrs: [NSAttributedString.Key: Any] = [
      .font: UIFont.systemFont(ofSize: 9, weight: .bold),
      .foregroundColor: UIColor(white: 0.85, alpha: 1.0)
    ]
    let uSz = unitNs.size(withAttributes: uAttrs)
    unitNs.draw(at: CGPoint(x: 4 + (54 - uSz.width) / 2, y: 142), withAttributes: uAttrs)

    // Red-ring speed limit sign
    let limCx: CGFloat = 79
    let limCy: CGFloat = 138
    UIColor.white.setFill()
    ctx.fillEllipse(in: CGRect(x: limCx - 16.5, y: limCy - 16.5, width: 33, height: 33))
    let limRing = UIBezierPath(ovalIn: CGRect(x: limCx - 14.5, y: limCy - 14.5, width: 29, height: 29))
    UIColor(red: 0.94, green: 0.27, blue: 0.27, alpha: 1.0).setStroke()
    limRing.lineWidth = 3.8
    limRing.stroke()
    let limNs = "\(speedLimit)" as NSString
    let lAttrs: [NSAttributedString.Key: Any] = [
      .font: UIFont.systemFont(ofSize: speedLimit >= 100 ? 10.5 : 12.5, weight: .black),
      .foregroundColor: UIColor(red: 0.07, green: 0.09, blue: 0.15, alpha: 1.0)
    ]
    let lSz = limNs.size(withAttributes: lAttrs)
    limNs.draw(at: CGPoint(x: limCx - lSz.width / 2, y: limCy - lSz.height / 2), withAttributes: lAttrs)

    // 4. Camera / Hazard badge (< 400m)
    if !telemetry.hazardType.isEmpty && telemetry.hazardDistMeters >= 0 && telemetry.hazardDistMeters < 400 {
      let isCam = (telemetry.hazardType == "speed_camera")
      let camRect = CGRect(x: 100, y: 121, width: 56, height: 34)
      let camPath = UIBezierPath(roundedRect: camRect, cornerRadius: 10)
      (isCam ? UIColor(red: 0.725, green: 0.11, blue: 0.11, alpha: 0.96)
             : UIColor(red: 0.85, green: 0.47, blue: 0.02, alpha: 0.96)).setFill()
      camPath.fill()
      UIColor(white: 1.0, alpha: 0.85).setStroke()
      camPath.lineWidth = 1.2
      camPath.stroke()
      let titleNs = (isCam ? "CAM" : "!") as NSString
      let tAttrs: [NSAttributedString.Key: Any] = [
        .font: UIFont.systemFont(ofSize: 9.5, weight: .black),
        .foregroundColor: UIColor.white
      ]
      let tSz = titleNs.size(withAttributes: tAttrs)
      titleNs.draw(at: CGPoint(x: camRect.midX - tSz.width / 2, y: 125), withAttributes: tAttrs)
      let hdNs = "\(telemetry.hazardDistMeters)m" as NSString
      let hdAttrs: [NSAttributedString.Key: Any] = [
        .font: UIFont.systemFont(ofSize: 10.5, weight: .black),
        .foregroundColor: UIColor.white
      ]
      let hdSz = hdNs.size(withAttributes: hdAttrs)
      hdNs.draw(at: CGPoint(x: camRect.midX - hdSz.width / 2, y: 138), withAttributes: hdAttrs)
    }

    // 5. Trip summary card (bottom-left)
    let sumRect = CGRect(x: 4, y: 166, width: 124, height: 42)
    let sumPath = UIBezierPath(roundedRect: sumRect, cornerRadius: 12)
    UIColor(red: 0.118, green: 0.125, blue: 0.145, alpha: 0.96).setFill()
    sumPath.fill()
    UIColor(red: 0.25, green: 0.25, blue: 0.28, alpha: 1.0).setStroke()
    sumPath.lineWidth = 1.0
    sumPath.stroke()
    (etaText as NSString).draw(
      in: CGRect(x: 12, y: 170, width: 108, height: 18),
      withAttributes: [
        .font: UIFont.systemFont(ofSize: 13, weight: .heavy),
        .foregroundColor: UIColor.white
      ]
    )
    (subText as NSString).draw(
      in: CGRect(x: 12, y: 188, width: 108, height: 16),
      withAttributes: [
        .font: UIFont.systemFont(ofSize: 10.5, weight: .semibold),
        .foregroundColor: UIColor(white: 0.9, alpha: 1.0)
      ]
    )
  }

  private func drawTurnArrow(ctx: CGContext, cx: CGFloat, cy: CGFloat, turnCode: Int) {
    ctx.saveGState()
    ctx.setStrokeColor(UIColor.white.cgColor)
    ctx.setFillColor(UIColor.white.cgColor)
    ctx.setLineWidth(2.0)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    if turnCode == 5 || turnCode == 6 || turnCode == 7 {
      ctx.move(to: CGPoint(x: cx + 3.5, y: cy + 4.5))
      ctx.addLine(to: CGPoint(x: cx + 3.5, y: cy - 1.5))
      ctx.addLine(to: CGPoint(x: cx - 3.0, y: cy - 1.5))
      ctx.strokePath()
      ctx.move(to: CGPoint(x: cx - 5.5, y: cy - 1.5))
      ctx.addLine(to: CGPoint(x: cx - 1.5, y: cy - 5.0))
      ctx.addLine(to: CGPoint(x: cx - 1.5, y: cy + 2.0))
      ctx.closePath(); ctx.fillPath()
    } else if turnCode == 1 || turnCode == 2 || turnCode == 3 {
      ctx.move(to: CGPoint(x: cx - 3.5, y: cy + 4.5))
      ctx.addLine(to: CGPoint(x: cx - 3.5, y: cy - 1.5))
      ctx.addLine(to: CGPoint(x: cx + 3.0, y: cy - 1.5))
      ctx.strokePath()
      ctx.move(to: CGPoint(x: cx + 5.5, y: cy - 1.5))
      ctx.addLine(to: CGPoint(x: cx + 1.5, y: cy - 5.0))
      ctx.addLine(to: CGPoint(x: cx + 1.5, y: cy + 2.0))
      ctx.closePath(); ctx.fillPath()
    } else if turnCode == 4 {
      ctx.move(to: CGPoint(x: cx + 3.5, y: cy + 4.5))
      ctx.addLine(to: CGPoint(x: cx + 3.5, y: cy - 2.0))
      ctx.addArc(center: CGPoint(x: cx, y: cy - 2.0), radius: 3.5, startAngle: 0, endAngle: .pi, clockwise: true)
      ctx.addLine(to: CGPoint(x: cx - 3.5, y: cy + 2.0))
      ctx.strokePath()
      ctx.move(to: CGPoint(x: cx - 3.5, y: cy + 5.0))
      ctx.addLine(to: CGPoint(x: cx - 6.5, y: cy + 1.5))
      ctx.addLine(to: CGPoint(x: cx - 0.5, y: cy + 1.5))
      ctx.closePath(); ctx.fillPath()
    } else {
      ctx.move(to: CGPoint(x: cx, y: cy + 5.0))
      ctx.addLine(to: CGPoint(x: cx, y: cy - 2.5))
      ctx.strokePath()
      ctx.move(to: CGPoint(x: cx, y: cy - 5.5))
      ctx.addLine(to: CGPoint(x: cx - 3.8, y: cy - 1.0))
      ctx.addLine(to: CGPoint(x: cx + 3.8, y: cy - 1.0))
      ctx.closePath(); ctx.fillPath()
    }
    ctx.restoreGState()
  }

  private func compressAdaptive(image: UIImage, initialQuality: CGFloat, maxBytes: Int) -> Data? {
    guard var data = image.jpegData(compressionQuality: initialQuality) else { return nil }
    if data.count <= maxBytes { return data }
    let ladder: [CGFloat] = maxBytes <= 4000
      ? [0.26, 0.22, 0.18, 0.14, 0.10, 0.08]
      : (maxBytes <= 10500 ? [0.52, 0.44, 0.36, 0.28, 0.22, 0.18, 0.14, 0.10]
                           : [0.66, 0.58, 0.50, 0.42, 0.34, 0.26, 0.20])
    for q in ladder {
      if initialQuality <= q { continue }
      if let cand = image.jpegData(compressionQuality: q) {
        data = cand
        if cand.count <= maxBytes { break }
      }
    }
    return data
  }

  private func drawAspectFill(_ image: UIImage, in rect: CGRect) {
    let imgSize = image.size
    guard imgSize.width > 0, imgSize.height > 0 else { return }
    let scale = max(rect.width / imgSize.width, rect.height / imgSize.height)
    let w = imgSize.width * scale
    let h = imgSize.height * scale
    let x = rect.midX - w / 2.0
    let y = rect.midY - h / 2.0
    image.draw(in: CGRect(x: x, y: y, width: w, height: h))
  }

  private func loadOrFetchTile(style: SFMapStyle, z: Int, x: Int, y: Int) -> UIImage? {
    let key = "\(style.rawValue)_\(z)_\(x)_\(y)"
    if let mem = tileCache.object(forKey: key as NSString) {
      return mem
    }
    let fileURL = diskCacheDir.appendingPathComponent("\(key).png")
    if let data = try? Data(contentsOf: fileURL), let img = UIImage(data: data) {
      tileCache.setObject(img, forKey: key as NSString)
      return img
    }
    fetchLock.lock()
    if inFlightTiles.contains(key) {
      fetchLock.unlock()
      return nil
    }
    inFlightTiles.insert(key)
    fetchLock.unlock()

    guard let url = style.tileURL(z: z, x: x, y: y) else {
      fetchLock.lock(); inFlightTiles.remove(key); fetchLock.unlock()
      return nil
    }
    urlSession.dataTask(with: url) { [weak self] data, resp, _ in
      guard let self = self else { return }
      defer {
        self.fetchLock.lock()
        self.inFlightTiles.remove(key)
        self.fetchLock.unlock()
      }
      guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
            let d = data, let img = UIImage(data: d) else {
        return
      }
      self.tileCache.setObject(img, forKey: key as NSString)
      try? d.write(to: fileURL)
    }.resume()
    return nil
  }

  private static func latLonToWorldPixel(lat: Double, lon: Double, zoom: Int) -> (x: Double, y: Double) {
    let clampedLat = min(85.05112878, max(-85.05112878, lat))
    let scale = 256.0 * pow(2.0, Double(zoom))
    let x = (lon + 180.0) / 360.0 * scale
    let sinLat = sin(clampedLat * .pi / 180.0)
    let y = (0.5 - log((1.0 + sinLat) / (1.0 - sinLat)) / (4.0 * .pi)) * scale
    return (x, y)
  }
}
