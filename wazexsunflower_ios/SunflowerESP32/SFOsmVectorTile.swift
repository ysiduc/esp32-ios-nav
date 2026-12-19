import CoreGraphics
import Foundation
import UIKit

@_silgen_name("sf_zlib_decompress")
private func sfZlibDecompress(
  _ src: UnsafePointer<UInt8>,
  _ srcLen: Int32,
  _ outBuf: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>,
  _ outLen: UnsafeMutablePointer<Int32>
) -> Int32

@_silgen_name("sf_free_buffer")
private func sfFreeBuffer(_ buf: UnsafeMutablePointer<UInt8>?)

// MARK: - Vector Tile Geometry Models

struct SFOsmArea {
  let pts: [CGPoint] // normalized [0..1]
  let kind: Int      // 0 = landuse, 1 = park/grass, 2 = water
}

struct SFOsmRoad {
  let pts: [CGPoint] // normalized [0..1]
  let tier: Int      // -1 waterway, 0..5 service..motorway
}

struct SFOsmBuilding {
  let pts: [CGPoint] // normalized [0..1], closed ring
  let cx: CGFloat
  let cy: CGFloat
  let heightMeters: CGFloat
}

struct SFOsmRoadLabel {
  let name: String
  let mid: CGPoint
  let dir: CGPoint
  let tier: Int
}

final class SFOsmVectorTile {
  let z: Int
  let x: Int
  let y: Int
  let areas: [SFOsmArea]
  let roads: [SFOsmRoad]
  let buildings: [SFOsmBuilding]
  let labels: [SFOsmRoadLabel]

  init(
    z: Int, x: Int, y: Int,
    areas: [SFOsmArea],
    roads: [SFOsmRoad],
    buildings: [SFOsmBuilding],
    labels: [SFOsmRoadLabel]
  ) {
    self.z = z
    self.x = x
    self.y = y
    self.areas = areas
    self.roads = roads
    self.buildings = buildings
    self.labels = labels
  }

  static func parsePbf(_ rawData: Data, z: Int, x: Int, y: Int) -> SFOsmVectorTile? {
    guard !rawData.isEmpty else { return nil }
    let bytes: [UInt8]
    if rawData.count >= 2 && (rawData[0] == 0x1F && rawData[1] == 0x8B || rawData[0] == 0x78) {
      guard let inflated = decompress(rawData) else { return nil }
      bytes = inflated
    } else {
      bytes = [UInt8](rawData)
    }

    var areas: [SFOsmArea] = []
    var roads: [SFOsmRoad] = []
    var buildings: [SFOsmBuilding] = []
    var labels: [SFOsmRoadLabel] = []

    var reader = SFProtoReader(bytes: bytes, start: 0, end: bytes.count)
    while !reader.isAtEnd {
      let tag = reader.readVarint()
      let field = tag >> 3
      let wire = tag & 0x7
      if field == 3 && wire == 2 {
        let len = Int(reader.readVarint())
        let end = min(bytes.count, reader.pos + max(0, len))
        parseLayer(bytes: bytes, start: reader.pos, end: end, areas: &areas, roads: &roads, buildings: &buildings, labels: &labels)
        reader.pos = end
      } else {
        reader.skipField(wire)
      }
    }

    roads.sort { $0.tier < $1.tier }
    areas.sort { $0.kind < $1.kind }
    return SFOsmVectorTile(z: z, x: x, y: y, areas: areas, roads: roads, buildings: buildings, labels: labels)
  }

  private static func decompress(_ data: Data) -> [UInt8]? {
    var outPtr: UnsafeMutablePointer<UInt8>? = nil
    var outLen: Int32 = 0
    let status = data.withUnsafeBytes { rawBuf -> Int32 in
      guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return -1 }
      return sfZlibDecompress(base, Int32(data.count), &outPtr, &outLen)
    }
    guard status == 0, let ptr = outPtr, outLen > 0 else {
      if outPtr != nil { sfFreeBuffer(outPtr) }
      return nil
    }
    let arr = Array(UnsafeBufferPointer(start: ptr, count: Int(outLen)))
    sfFreeBuffer(ptr)
    return arr
  }

  private static func parseLayer(
    bytes: [UInt8],
    start: Int,
    end: Int,
    areas: inout [SFOsmArea],
    roads: inout [SFOsmRoad],
    buildings: inout [SFOsmBuilding],
    labels: inout [SFOsmRoadLabel]
  ) {
    var layerName = ""
    var extent: Double = 4096.0
    var keys: [String] = []
    var values: [Any] = []
    var featureRanges: [(Int, Int)] = []

    var r = SFProtoReader(bytes: bytes, start: start, end: end)
    while !r.isAtEnd {
      let tag = r.readVarint()
      let field = tag >> 3
      let wire = tag & 0x7
      switch (field, wire) {
      case (1, 2):
        layerName = r.readString()
      case (2, 2):
        let len = Int(r.readVarint())
        let fend = min(end, r.pos + max(0, len))
        featureRanges.append((r.pos, fend))
        r.pos = fend
      case (3, 2):
        keys.append(r.readString())
      case (4, 2):
        let len = Int(r.readVarint())
        let vend = min(end, r.pos + max(0, len))
        values.append(readValue(bytes: bytes, start: r.pos, end: vend))
        r.pos = vend
      case (5, 0):
        let e = Double(r.readVarint())
        if e > 0 { extent = e }
      default:
        r.skipField(wire)
      }
    }

    let lname = layerName.lowercased()
    let isWater = (lname == "water")
    let isWaterway = (lname == "waterway")
    let isLand = (lname == "landuse" || lname == "landcover" || lname == "park")
    let isRoad = (lname == "transportation")
    let isRoadLabel = (lname == "transportation_name")
    let isBuilding = (lname == "building")
    guard isWater || isWaterway || isLand || isRoad || isRoadLabel || isBuilding else { return }

    let invExt = 1.0 / extent
    for (fStart, fEnd) in featureRanges {
      var fr = SFProtoReader(bytes: bytes, start: fStart, end: fEnd)
      var geomType: UInt64 = 0
      var tagIndices: [Int] = []
      var geomInts: [UInt32] = []

      while !fr.isAtEnd {
        let tag = fr.readVarint()
        let field = tag >> 3
        let wire = tag & 0x7
        switch (field, wire) {
        case (2, 2):
          let len = Int(fr.readVarint())
          let pend = min(fEnd, fr.pos + max(0, len))
          var pr = SFProtoReader(bytes: bytes, start: fr.pos, end: pend)
          while !pr.isAtEnd { tagIndices.append(Int(pr.readVarint())) }
          fr.pos = pend
        case (3, 0):
          geomType = fr.readVarint()
        case (4, 2):
          let len = Int(fr.readVarint())
          let gend = min(fEnd, fr.pos + max(0, len))
          var gr = SFProtoReader(bytes: bytes, start: fr.pos, end: gend)
          while !gr.isAtEnd { geomInts.append(UInt32(truncatingIfNeeded: gr.readVarint())) }
          fr.pos = gend
        default:
          fr.skipField(wire)
        }
      }
      if geomInts.isEmpty { continue }

      var props: [String: Any] = [:]
      var i = 0
      while i + 1 < tagIndices.count {
        let ki = tagIndices[i]
        let vi = tagIndices[i + 1]
        if ki >= 0 && ki < keys.count && vi >= 0 && vi < values.count {
          props[keys[ki]] = values[vi]
        }
        i += 2
      }

      let rings = decodeGeometry(geomInts, invExtent: invExt)
      if rings.isEmpty { continue }

      if isWater && geomType == 3 {
        for ring in rings where ring.count >= 3 {
          areas.append(SFOsmArea(pts: ring, kind: 2))
        }
      } else if isLand && geomType == 3 {
        let cls = (props["class"] as? String ?? "").lowercased()
        let kind: Int
        if cls == "park" || cls == "grass" || cls == "wood" || cls == "forest" || cls == "garden" || cls == "meadow" || cls == "pitch" {
          kind = 1
        } else if cls == "water" {
          kind = 2
        } else {
          kind = 0
        }
        for ring in rings where ring.count >= 3 {
          areas.append(SFOsmArea(pts: ring, kind: kind))
        }
      } else if isWaterway && geomType == 2 {
        for line in rings where line.count >= 2 {
          roads.append(SFOsmRoad(pts: line, tier: -1))
        }
      } else if isRoad && geomType == 2 {
        let cls = (props["class"] as? String ?? "").lowercased()
        let tier = roadTier(cls)
        if tier >= 0 {
          for line in rings where line.count >= 2 {
            roads.append(SFOsmRoad(pts: line, tier: tier))
          }
        }
      } else if isRoadLabel && geomType == 2 {
        if let name = (props["name:vi"] as? String) ?? (props["name"] as? String),
           !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          let cls = (props["class"] as? String ?? "").lowercased()
          let tier = max(0, roadTier(cls))
          if let line = rings.first, line.count >= 2 {
            let midIdx = line.count / 2
            let p0 = line[max(0, midIdx - 1)]
            let p1 = line[min(line.count - 1, midIdx)]
            let dx = p1.x - p0.x
            let dy = p1.y - p0.y
            let len = hypot(dx, dy)
            if len > 0.008 {
              labels.append(SFOsmRoadLabel(
                name: name,
                mid: CGPoint(x: (p0.x + p1.x) * 0.5, y: (p0.y + p1.y) * 0.5),
                dir: CGPoint(x: dx / len, y: dy / len),
                tier: tier
              ))
            }
          }
        }
      } else if isBuilding && geomType == 3 {
        let h = buildingHeight(props)
        if let ring = rings.first, ring.count >= 3 {
          var sx: CGFloat = 0
          var sy: CGFloat = 0
          for p in ring { sx += p.x; sy += p.y }
          let cx = sx / CGFloat(ring.count)
          let cy = sy / CGFloat(ring.count)
          buildings.append(SFOsmBuilding(pts: ring, cx: cx, cy: cy, heightMeters: h))
        }
      }
    }
  }

  private static func roadTier(_ cls: String) -> Int {
    switch cls {
    case "motorway": return 5
    case "trunk": return 4
    case "primary": return 3
    case "secondary": return 2
    case "tertiary": return 1
    case "minor", "residential", "service", "living_street", "unclassified": return 0
    default: return -2
    }
  }

  private static func buildingHeight(_ props: [String: Any]) -> CGFloat {
    if let d = doubleVal(props["render_height"]), d > 1.0 { return CGFloat(min(85.0, d)) }
    if let d = doubleVal(props["height"]), d > 1.0 { return CGFloat(min(85.0, d)) }
    if let lv = doubleVal(props["building:levels"]), lv > 0.5 { return CGFloat(min(85.0, lv * 3.4)) }
    return 11.5
  }

  private static func doubleVal(_ v: Any?) -> Double? {
    if let d = v as? Double { return d }
    if let f = v as? Float { return Double(f) }
    if let i = v as? Int64 { return Double(i) }
    if let s = v as? String { return Double(s) }
    return nil
  }

  private static func readValue(bytes: [UInt8], start: Int, end: Int) -> Any {
    var r = SFProtoReader(bytes: bytes, start: start, end: end)
    while !r.isAtEnd {
      let tag = r.readVarint()
      let field = tag >> 3
      let wire = tag & 0x7
      switch (field, wire) {
      case (1, 2): return r.readString()
      case (2, 5): return r.readFloat32()
      case (3, 1): return r.readFloat64()
      case (4, 0): return Int64(bitPattern: r.readVarint())
      case (5, 0): return Int64(bitPattern: r.readVarint())
      case (6, 0):
        let uv = r.readVarint()
        return Int64(bitPattern: (uv >> 1) ^ (~(uv & 1) &+ 1))
      case (7, 0): return r.readVarint() != 0
      default: r.skipField(wire)
      }
    }
    return ""
  }

  private static func decodeGeometry(_ cmds: [UInt32], invExtent: Double) -> [[CGPoint]] {
    var paths: [[CGPoint]] = []
    var cur: [CGPoint] = []
    var x: Int = 0
    var y: Int = 0
    var idx = 0

    while idx < cmds.count {
      let cmdInt = cmds[idx]
      idx += 1
      let cmdId = cmdInt & 0x7
      let count = Int(cmdInt >> 3)

      if cmdId == 1 || cmdId == 2 { // MoveTo / LineTo
        for _ in 0..<count {
          guard idx + 1 < cmds.count else { break }
          let dx = zigzag(cmds[idx])
          let dy = zigzag(cmds[idx + 1])
          idx += 2
          x += dx
          y += dy
          let pt = CGPoint(x: Double(x) * invExtent, y: Double(y) * invExtent)
          if cmdId == 1 {
            if cur.count >= 2 { paths.append(cur) }
            cur = [pt]
          } else {
            cur.append(pt)
          }
        }
      } else if cmdId == 7 { // ClosePath
        if cur.count >= 2 {
          if let first = cur.first, let last = cur.last, first != last {
            cur.append(first)
          }
          paths.append(cur)
        }
        cur = []
      }
    }
    if cur.count >= 2 { paths.append(cur) }
    return paths
  }

  private static func zigzag(_ v: UInt32) -> Int {
    return Int((v >> 1) ^ (~(v & 1) &+ 1))
  }
}

private struct SFProtoReader {
  let bytes: [UInt8]
  var pos: Int
  let end: Int

  init(bytes: [UInt8], start: Int, end: Int) {
    self.bytes = bytes
    self.pos = start
    self.end = min(end, bytes.count)
  }

  var isAtEnd: Bool { pos >= end }

  mutating func readVarint() -> UInt64 {
    var result: UInt64 = 0
    var shift: UInt64 = 0
    while pos < end && shift < 64 {
      let b = bytes[pos]
      pos += 1
      result |= UInt64(b & 0x7F) << shift
      if (b & 0x80) == 0 { return result }
      shift += 7
    }
    return result
  }

  mutating func readString() -> String {
    let len = Int(readVarint())
    let sEnd = min(end, pos + max(0, len))
    let slice = bytes[pos..<sEnd]
    pos = sEnd
    return String(bytes: slice, encoding: .utf8) ?? ""
  }

  mutating func readFloat32() -> Float {
    guard pos + 4 <= end else { pos = end; return 0 }
    let b0 = UInt32(bytes[pos])
    let b1 = UInt32(bytes[pos + 1]) << 8
    let b2 = UInt32(bytes[pos + 2]) << 16
    let b3 = UInt32(bytes[pos + 3]) << 24
    pos += 4
    return Float(bitPattern: b0 | b1 | b2 | b3)
  }

  mutating func readFloat64() -> Double {
    guard pos + 8 <= end else { pos = end; return 0 }
    var bits: UInt64 = 0
    for i in 0..<8 { bits |= UInt64(bytes[pos + i]) << (UInt64(i) * 8) }
    pos += 8
    return Double(bitPattern: bits)
  }

  mutating func skipField(_ wire: UInt64) {
    switch wire {
    case 0: _ = readVarint()
    case 1: pos = min(end, pos + 8)
    case 2:
      let len = Int(readVarint())
      pos = min(end, pos + max(0, len))
    case 5: pos = min(end, pos + 4)
    default: pos = end
    }
  }
}

// MARK: - OpenFreeMap / MapTiler Vector Tile Loader & 2.5D Extruded Renderer

final class SFOsm3DRenderer {
  static let shared = SFOsm3DRenderer()

  private let maptilerKey = "dtGJ2HGvyxQPKNlHznvY"
  private let tileCache = NSCache<NSString, SFOsmVectorTile>()
  private let diskDir: URL
  private let fetchLock = NSLock()
  private var inFlight: Set<String> = []
  private var openFreeMapTemplate: String? = nil
  private var resolvingTemplate = false
  private let session: URLSession

  private init() {
    tileCache.countLimit = 48
    let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
    diskDir = caches.appendingPathComponent("SunflowerOsmMvt", isDirectory: true)
    try? FileManager.default.createDirectory(at: diskDir, withIntermediateDirectories: true)

    let cfg = URLSessionConfiguration.default
    cfg.timeoutIntervalForRequest = 5.0
    cfg.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15"]
    session = URLSession(configuration: cfg)
  }

  func render(
    in ctx: CGContext,
    width: Int,
    height: Int,
    isNav: Bool,
    isDark: Bool,
    location: SFLocationSnapshot,
    zoom: Int
  ) {
    let pal = isDark ? SFOsmPalette.dark : SFOsmPalette.light
    pal.ground.setFill()
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

    let worldZ = 14
    let scaleRatio = pow(2.0, Double(zoom - worldZ))
    let tileSizePx = 256.0 * scaleRatio
    let userWorld = Self.latLonToWorld(lat: location.lat, lon: location.lon, zoom: zoom)
    let userTileX = Int(floor(userWorld.x / tileSizePx))
    let userTileY = Int(floor(userWorld.y / tileSizePx))
    let maxIdx = (1 << worldZ) - 1

    var visibleTiles: [(tile: SFOsmVectorTile, ox: Double, oy: Double)] = []
    for dy in -1...1 {
      for dx in -1...1 {
        let tx = userTileX + dx
        let ty = userTileY + dy
        guard ty >= 0 && ty <= maxIdx else { continue }
        let wrapX = ((tx % (maxIdx + 1)) + (maxIdx + 1)) % (maxIdx + 1)
        let ox = Double(tx) * tileSizePx - userWorld.x
        let oy = Double(ty) * tileSizePx - userWorld.y
        if let tile = loadOrFetchTile(z: worldZ, x: wrapX, y: ty) {
          visibleTiles.append((tile, ox, oy))
        }
      }
    }

    if visibleTiles.isEmpty {
      drawLoadingGrid(in: ctx, width: width, height: height, isDark: isDark)
      return
    }

    let anchorX = isNav ? Double(width) * 0.68 : Double(width) * 0.50
    let anchorY = isNav ? Double(height) * 0.72 : Double(height) * 0.60
    let hRad = location.headingDeg * .pi / 180.0
    let cosH = cos(hRad)
    let sinH = sin(hRad)
    let persp = isNav
    let tiltRad = 32.0 * .pi / 180.0
    let sinT = sin(tiltRad)
    let cosT = cos(tiltRad)
    let focal = 410.0

    func project(_ wx: Double, _ wy: Double, elevation: Double = 0.0) -> (pt: CGPoint, scale: Double, depth: Double)? {
      let rx = wx * cosH + wy * sinH
      let ry = -wx * sinH + wy * cosH
      if !persp {
        return (CGPoint(x: anchorX + rx, y: anchorY + ry - elevation * 0.45), 1.0, ry)
      }
      // Forward is -ry in screen space
      let camY = ry * cosT - elevation * sinT
      let camZ = focal - (ry * sinT + elevation * cosT)
      if camZ < 65.0 { return nil }
      let s = focal / camZ
      let sx = anchorX + rx * s
      let sy = anchorY + camY * s
      return (CGPoint(x: sx, y: sy), s, -ry)
    }

    // 1. Landuse -> Parks -> Water
    for targetKind in 0...2 {
      let fill = targetKind == 0 ? pal.landuse : (targetKind == 1 ? pal.park : pal.water)
      fill.setFill()
      for tv in visibleTiles {
        for area in tv.tile.areas where area.kind == targetKind {
          let path = CGMutablePath()
          var started = false
          for p in area.pts {
            let wx = tv.ox + Double(p.x) * tileSizePx
            let wy = tv.oy + Double(p.y) * tileSizePx
            guard let pr = project(wx, wy) else { continue }
            if !started { path.move(to: pr.pt); started = true }
            else { path.addLine(to: pr.pt) }
          }
          if started {
            path.closeSubpath()
            ctx.addPath(path)
            ctx.fillPath()
          }
        }
      }
    }

    // 2. Waterway lines
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    for tv in visibleTiles {
      for road in tv.tile.roads where road.tier == -1 {
        let path = CGMutablePath()
        var started = false
        for p in road.pts {
          guard let pr = project(tv.ox + Double(p.x) * tileSizePx, tv.oy + Double(p.y) * tileSizePx) else { continue }
          if !started { path.move(to: pr.pt); started = true } else { path.addLine(to: pr.pt) }
        }
        if started {
          ctx.addPath(path)
          ctx.setStrokeColor(pal.water.cgColor)
          ctx.setLineWidth(4.0)
          ctx.strokePath()
        }
      }
    }

    // 3. Roads (casing + fill by tier)
    let zoomScale = min(1.4, max(0.55, pow(2.0, Double(zoom - 17))))
    for tier in 0...5 {
      let baseW = roadWidth(tier: tier, scale: zoomScale)
      let casingCol = pal.roadCasing(tier: tier)
      let fillCol = pal.roadFill(tier: tier)
      for tv in visibleTiles {
        for road in tv.tile.roads where road.tier == tier {
          let path = CGMutablePath()
          var started = false
          for p in road.pts {
            guard let pr = project(tv.ox + Double(p.x) * tileSizePx, tv.oy + Double(p.y) * tileSizePx) else { continue }
            if !started { path.move(to: pr.pt); started = true } else { path.addLine(to: pr.pt) }
          }
          if started {
            ctx.addPath(path)
            ctx.setStrokeColor(casingCol.cgColor)
            ctx.setLineWidth(baseW + 1.8)
            ctx.strokePath()

            ctx.addPath(path)
            ctx.setStrokeColor(fillCol.cgColor)
            ctx.setLineWidth(baseW)
            ctx.strokePath()
          }
        }
      }
    }

    // 4. 3D Extruded Buildings (sorted far -> near)
    struct DrawBuilding {
      let base: [CGPoint]
      let roof: [CGPoint]
      let depth: Double
    }
    var drawBlds: [DrawBuilding] = []
    let hScale = min(0.85, max(0.28, 0.56 * zoomScale))
    for tv in visibleTiles {
      for bld in tv.tile.buildings {
        guard let cProj = project(tv.ox + Double(bld.cx) * tileSizePx, tv.oy + Double(bld.cy) * tileSizePx) else { continue }
        if cProj.pt.x < -80 || cProj.pt.x > Double(width) + 80 || cProj.pt.y < -80 || cProj.pt.y > Double(height) + 80 {
          continue
        }
        let elev = Double(bld.heightMeters) * hScale
        var basePts: [CGPoint] = []
        var roofPts: [CGPoint] = []
        var valid = true
        for p in bld.pts {
          let wx = tv.ox + Double(p.x) * tileSizePx
          let wy = tv.oy + Double(p.y) * tileSizePx
          guard let bp = project(wx, wy, elevation: 0),
                let rp = project(wx, wy, elevation: elev) else {
            valid = false
            break
          }
          basePts.append(bp.pt)
          roofPts.append(rp.pt)
        }
        if valid && basePts.count >= 3 && roofPts.count == basePts.count {
          drawBlds.append(DrawBuilding(base: basePts, roof: roofPts, depth: cProj.depth))
        }
      }
    }
    drawBlds.sort { $0.depth > $1.depth }

    for b in drawBlds {
      // Side walls
      for i in 0..<(b.base.count - 1) {
        let b0 = b.base[i], b1 = b.base[i + 1]
        let r0 = b.roof[i], r1 = b.roof[i + 1]
        let edgeDx = b1.x - b0.x
        let sideColor = edgeDx >= 0 ? pal.wallLight : pal.wallDark
        sideColor.setFill()
        let wall = CGMutablePath()
        wall.move(to: b0); wall.addLine(to: b1); wall.addLine(to: r1); wall.addLine(to: r0); wall.closeSubpath()
        ctx.addPath(wall)
        ctx.fillPath()
      }
      // Roof
      let roofPath = CGMutablePath()
      roofPath.move(to: b.roof[0])
      for i in 1..<b.roof.count { roofPath.addLine(to: b.roof[i]) }
      roofPath.closeSubpath()
      pal.roof.setFill()
      ctx.addPath(roofPath)
      ctx.fillPath()
      pal.roofEdge.setStroke()
      ctx.addPath(roofPath)
      ctx.setLineWidth(0.7)
      ctx.strokePath()
    }

    // 5. Road labels (top few non-overlapping)
    if isNav {
      var drawnRects: [CGRect] = []
      let textColor = isDark ? UIColor(white: 0.94, alpha: 1.0) : UIColor(red: 0.14, green: 0.18, blue: 0.25, alpha: 1.0)
      let haloColor = isDark ? UIColor(red: 0.06, green: 0.08, blue: 0.13, alpha: 0.92) : UIColor(white: 1.0, alpha: 0.9)
      for tv in visibleTiles {
        for lbl in tv.tile.labels where lbl.tier >= 1 {
          if drawnRects.count >= 6 { break }
          guard let pr = project(tv.ox + Double(lbl.mid.x) * tileSizePx, tv.oy + Double(lbl.mid.y) * tileSizePx) else { continue }
          if pr.pt.x < 18 || pr.pt.x > Double(width) - 18 || pr.pt.y < 60 || pr.pt.y > Double(height) - 24 { continue }
          let rect = CGRect(x: pr.pt.x - 36, y: pr.pt.y - 8, width: 72, height: 16)
          if drawnRects.contains(where: { $0.intersects(rect) }) { continue }
          drawnRects.append(rect)

          let rdx = Double(lbl.dir.x) * cosH + Double(lbl.dir.y) * sinH
          let rdy = -Double(lbl.dir.x) * sinH + Double(lbl.dir.y) * cosH
          var angle = atan2(rdy, rdx)
          if angle > .pi / 2 { angle -= .pi }
          if angle < -.pi / 2 { angle += .pi }

          let font = UIFont.systemFont(ofSize: lbl.tier >= 3 ? 9.5 : 8.5, weight: .bold)
          let ns = lbl.name as NSString
          let sz = ns.size(withAttributes: [.font: font])
          let drawR = CGRect(x: -sz.width / 2, y: -sz.height / 2, width: sz.width, height: sz.height)

          ctx.saveGState()
          ctx.translateBy(x: pr.pt.x, y: pr.pt.y)
          ctx.rotate(by: CGFloat(angle))
          ns.draw(in: drawR, withAttributes: [.font: font, .foregroundColor: haloColor, .strokeColor: haloColor, .strokeWidth: 3.0])
          ns.draw(in: drawR, withAttributes: [.font: font, .foregroundColor: textColor])
          ctx.restoreGState()
        }
      }
    }
  }

  private func drawLoadingGrid(in ctx: CGContext, width: Int, height: Int, isDark: Bool) {
    let lineCol = isDark ? UIColor(white: 1.0, alpha: 0.08) : UIColor(white: 0.0, alpha: 0.07)
    lineCol.setStroke()
    ctx.setLineWidth(1.0)
    var x = 0
    while x < width {
      ctx.move(to: CGPoint(x: x, y: 0))
      ctx.addLine(to: CGPoint(x: x, y: height))
      x += 24
    }
    var y = 0
    while y < height {
      ctx.move(to: CGPoint(x: 0, y: y))
      ctx.addLine(to: CGPoint(x: width, y: y))
      y += 24
    }
    ctx.strokePath()
  }

  private func roadWidth(tier: Int, scale: Double) -> CGFloat {
    let base: Double
    switch tier {
    case 5: base = 7.6
    case 4: base = 6.6
    case 3: base = 5.6
    case 2: base = 4.6
    case 1: base = 3.8
    default: base = 2.4
    }
    return CGFloat(max(1.4, base * scale))
  }

  private func loadOrFetchTile(z: Int, x: Int, y: Int) -> SFOsmVectorTile? {
    let key = "\(z)_\(x)_\(y)"
    if let mem = tileCache.object(forKey: key as NSString) {
      return mem
    }
    let fileURL = diskDir.appendingPathComponent("\(key).pbf")
    if let raw = try? Data(contentsOf: fileURL), let parsed = SFOsmVectorTile.parsePbf(raw, z: z, x: x, y: y) {
      tileCache.setObject(parsed, forKey: key as NSString)
      return parsed
    }

    fetchLock.lock()
    if inFlight.contains(key) {
      fetchLock.unlock()
      return nil
    }
    inFlight.insert(key)
    let tmpl = openFreeMapTemplate
    fetchLock.unlock()

    if let t = tmpl {
      let urlStr = t.replacingOccurrences(of: "{z}", with: "\(z)")
        .replacingOccurrences(of: "{x}", with: "\(x)")
        .replacingOccurrences(of: "{y}", with: "\(y)")
      downloadTile(key: key, urlStr: urlStr, z: z, x: x, y: y, fileURL: fileURL)
    } else {
      resolveOpenFreeMapAndFetch(key: key, z: z, x: x, y: y, fileURL: fileURL)
    }
    return nil
  }

  private func resolveOpenFreeMapAndFetch(key: String, z: Int, x: Int, y: Int, fileURL: URL) {
    fetchLock.lock()
    let shouldResolve = !resolvingTemplate
    if shouldResolve { resolvingTemplate = true }
    fetchLock.unlock()

    guard let metaURL = URL(string: "https://tiles.openfreemap.org/planet") else {
      fetchMapTilerFallback(key: key, z: z, x: x, y: y, fileURL: fileURL)
      return
    }
    session.dataTask(with: metaURL) { [weak self] data, resp, _ in
      guard let self = self else { return }
      var resolved: String? = nil
      if let http = resp as? HTTPURLResponse, http.statusCode == 200,
         let d = data,
         let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
         let tiles = obj["tiles"] as? [String], let first = tiles.first {
        resolved = first
      }
      self.fetchLock.lock()
      if let r = resolved { self.openFreeMapTemplate = r }
      self.resolvingTemplate = false
      self.fetchLock.unlock()

      if let r = resolved {
        let urlStr = r.replacingOccurrences(of: "{z}", with: "\(z)")
          .replacingOccurrences(of: "{x}", with: "\(x)")
          .replacingOccurrences(of: "{y}", with: "\(y)")
        self.downloadTile(key: key, urlStr: urlStr, z: z, x: x, y: y, fileURL: fileURL)
      } else {
        self.fetchMapTilerFallback(key: key, z: z, x: x, y: y, fileURL: fileURL)
      }
    }.resume()
  }

  private func downloadTile(key: String, urlStr: String, z: Int, x: Int, y: Int, fileURL: URL) {
    guard let url = URL(string: urlStr) else {
      fetchMapTilerFallback(key: key, z: z, x: x, y: y, fileURL: fileURL)
      return
    }
    session.dataTask(with: url) { [weak self] data, resp, _ in
      guard let self = self else { return }
      if let http = resp as? HTTPURLResponse, http.statusCode == 200,
         let d = data, !d.isEmpty,
         let tile = SFOsmVectorTile.parsePbf(d, z: z, x: x, y: y) {
        self.tileCache.setObject(tile, forKey: key as NSString)
        try? d.write(to: fileURL)
        self.fetchLock.lock()
        self.inFlight.remove(key)
        self.fetchLock.unlock()
        return
      }
      self.fetchMapTilerFallback(key: key, z: z, x: x, y: y, fileURL: fileURL)
    }.resume()
  }

  private func fetchMapTilerFallback(key: String, z: Int, x: Int, y: Int, fileURL: URL) {
    let urlStr = "https://api.maptiler.com/tiles/v3/\(z)/\(x)/\(y).pbf?key=\(maptilerKey)"
    guard let url = URL(string: urlStr) else {
      fetchLock.lock(); inFlight.remove(key); fetchLock.unlock()
      return
    }
    session.dataTask(with: url) { [weak self] data, resp, _ in
      guard let self = self else { return }
      defer {
        self.fetchLock.lock()
        self.inFlight.remove(key)
        self.fetchLock.unlock()
      }
      guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
            let d = data, !d.isEmpty,
            let tile = SFOsmVectorTile.parsePbf(d, z: z, x: x, y: y) else {
        return
      }
      self.tileCache.setObject(tile, forKey: key as NSString)
      try? d.write(to: fileURL)
    }.resume()
  }

  private static func latLonToWorld(lat: Double, lon: Double, zoom: Int) -> (x: Double, y: Double) {
    let clamped = min(85.05112878, max(-85.05112878, lat))
    let scale = 256.0 * pow(2.0, Double(zoom))
    let x = (lon + 180.0) / 360.0 * scale
    let sinLat = sin(clamped * .pi / 180.0)
    let y = (0.5 - log((1.0 + sinLat) / (1.0 - sinLat)) / (4.0 * .pi)) * scale
    return (x, y)
  }
}

private struct SFOsmPalette {
  let ground: UIColor
  let landuse: UIColor
  let park: UIColor
  let water: UIColor
  let roof: UIColor
  let roofEdge: UIColor
  let wallLight: UIColor
  let wallDark: UIColor
  let isDark: Bool

  func roadFill(tier: Int) -> UIColor {
    if isDark {
      switch tier {
      case 5: return UIColor(red: 0.96, green: 0.62, blue: 0.22, alpha: 1.0)
      case 4: return UIColor(red: 0.92, green: 0.72, blue: 0.30, alpha: 1.0)
      case 3, 2: return UIColor(red: 0.27, green: 0.35, blue: 0.48, alpha: 1.0)
      default: return UIColor(red: 0.18, green: 0.23, blue: 0.32, alpha: 1.0)
      }
    }
    switch tier {
    case 5: return UIColor(red: 1.0, green: 0.74, blue: 0.36, alpha: 1.0)
    case 4: return UIColor(red: 1.0, green: 0.87, blue: 0.47, alpha: 1.0)
    case 3, 2: return UIColor(white: 1.0, alpha: 1.0)
    default: return UIColor(red: 0.98, green: 0.99, blue: 1.0, alpha: 1.0)
    }
  }

  func roadCasing(tier: Int) -> UIColor {
    if isDark {
      return UIColor(red: 0.05, green: 0.07, blue: 0.11, alpha: 1.0)
    }
    return tier >= 3 ? UIColor(red: 0.78, green: 0.82, blue: 0.88, alpha: 1.0)
                     : UIColor(red: 0.83, green: 0.86, blue: 0.90, alpha: 1.0)
  }

  static let light = SFOsmPalette(
    ground: UIColor(red: 0.93, green: 0.94, blue: 0.95, alpha: 1.0),
    landuse: UIColor(red: 0.90, green: 0.91, blue: 0.93, alpha: 1.0),
    park: UIColor(red: 0.77, green: 0.91, blue: 0.76, alpha: 1.0),
    water: UIColor(red: 0.62, green: 0.82, blue: 0.98, alpha: 1.0),
    roof: UIColor(red: 0.84, green: 0.86, blue: 0.90, alpha: 1.0),
    roofEdge: UIColor(red: 0.70, green: 0.74, blue: 0.80, alpha: 1.0),
    wallLight: UIColor(red: 0.72, green: 0.75, blue: 0.81, alpha: 1.0),
    wallDark: UIColor(red: 0.60, green: 0.64, blue: 0.71, alpha: 1.0),
    isDark: false
  )

  static let dark = SFOsmPalette(
    ground: UIColor(red: 0.06, green: 0.08, blue: 0.12, alpha: 1.0),
    landuse: UIColor(red: 0.08, green: 0.11, blue: 0.16, alpha: 1.0),
    park: UIColor(red: 0.09, green: 0.21, blue: 0.16, alpha: 1.0),
    water: UIColor(red: 0.07, green: 0.19, blue: 0.34, alpha: 1.0),
    roof: UIColor(red: 0.20, green: 0.26, blue: 0.36, alpha: 1.0),
    roofEdge: UIColor(red: 0.30, green: 0.37, blue: 0.49, alpha: 1.0),
    wallLight: UIColor(red: 0.14, green: 0.19, blue: 0.28, alpha: 1.0),
    wallDark: UIColor(red: 0.09, green: 0.13, blue: 0.20, alpha: 1.0),
    isDark: true
  )
}
