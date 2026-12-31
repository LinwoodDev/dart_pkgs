import CoreText
import Foundation

// Core Text shapes ligatures and creates a separate run for each fallback face.
// Report points in the same baseline-relative, y-down space as Flutter.
func systemTextOutline(_ arguments: Any?) -> [Double]? {
  guard let args = arguments as? [String: Any],
        let text = args["text"] as? String,
        let family = args["family"] as? String,
        let weight = args["weight"] as? Int else { return nil }
  let pointSize: CGFloat = 1024
  let base: CTFont? = family.isEmpty
    ? CTFontCreateUIFontForLanguage(.system, pointSize, nil)
    : CTFontCreateWithName(family as CFString, pointSize, nil)
  guard var font = base else { return nil }
  if weight >= 600,
     let bold = CTFontCreateCopyWithSymbolicTraits(font, pointSize, nil, .boldTrait, .boldTrait) {
    font = bold
  }
  let string = NSAttributedString(string: text, attributes: [
    NSAttributedString.Key(kCTFontAttributeName as String): font
  ])
  let line = CTLineCreateWithAttributedString(string)
  var output: [Double] = []
  for run in CTLineGetGlyphRuns(line) as! [CTRun] {
    let attributes = CTRunGetAttributes(run) as NSDictionary
    guard let value = attributes[kCTFontAttributeName] else { return nil }
    let face = value as! CTFont
    let count = CTRunGetGlyphCount(run)
    var glyphs = [CGGlyph](repeating: 0, count: count)
    var positions = [CGPoint](repeating: .zero, count: count)
    CTRunGetGlyphs(run, CFRangeMake(0, 0), &glyphs)
    CTRunGetPositions(run, CFRangeMake(0, 0), &positions)
    for i in glyphs.indices {
      guard let path = CTFontCreatePathForGlyph(face, glyphs[i], nil) else { continue }
      let origin = positions[i]
      path.applyWithBlock { pointer in
        let e = pointer.pointee
        func add(_ verb: Double, _ points: Int) {
          output.append(verb)
          for j in 0..<points {
            output.append(Double(e.points[j].x + origin.x))
            output.append(-Double(e.points[j].y + origin.y))
          }
        }
        switch e.type {
        case .moveToPoint: add(0, 1)
        case .addLineToPoint: add(1, 1)
        case .addCurveToPoint: add(2, 3)
        case .closeSubpath: add(3, 0)
        case .addQuadCurveToPoint: add(4, 2)
        @unknown default: break
        }
      }
    }
  }
  return output
}
