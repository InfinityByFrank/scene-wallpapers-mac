// Prototipo: dibuja una escena extraída de Wallpaper Engine con sus propios shaders.
// Uso: escena CARPETA_ESCENA CARPETA_ASSETS                      -> fondo de escritorio
//      escena CARPETA_ESCENA CARPETA_ASSETS --png PREFIJO t1 t2… -> imágenes de prueba
import AppKit
import AVFoundation
import CoreText
import JavaScriptCore
import OpenGL.GL3
import ImageIO
import simd

typealias J = [String: Any]
func fail(_ m: String) -> Never { FileHandle.standardError.write((m + "\n").data(using: .utf8)!); exit(1) }
setvbuf(stdout, nil, _IOLBF, 0)

// MARK: Utilidades
func val(_ x: Any?) -> Any? { if let d = x as? J { return d["value"] }; return x }
func floats(_ x: Any?, _ def: [Float]) -> [Float] {
    let v = val(x)
    if let s = v as? String { let f = s.split(separator: " ").compactMap { Float($0) }; return f.isEmpty ? def : f }
    if let n = v as? NSNumber { return [n.floatValue] }
    return def
}
func boolean(_ x: Any?, _ def: Bool) -> Bool { (val(x) as? NSNumber)?.boolValue ?? def }

struct Reader {
    let d: [UInt8]; var p = 0, bad = false
    mutating func u32() -> Int { guard p + 4 <= d.count else { bad = true; return 0 }; defer { p += 4 }
        return Int(d[p]) | Int(d[p+1]) << 8 | Int(d[p+2]) << 16 | Int(d[p+3]) << 24 }
    mutating func u16() -> Int { guard p + 2 <= d.count else { bad = true; return 0 }; defer { p += 2 }; return Int(d[p]) | Int(d[p+1]) << 8 }
    mutating func i32() -> Int { Int(Int32(truncatingIfNeeded: u32())) }
    mutating func f32() -> Float { Float(bitPattern: UInt32(u32())) }
    mutating func str() -> String { var e = p; while e < d.count, d[e] != 0 { e += 1 }; guard e < d.count else { bad = true; return "" }; defer { p = e + 1 }
        return String(decoding: d[p..<e], as: UTF8.self) }
    mutating func bytes(_ n: Int) -> [UInt8] { guard n >= 0, p + n <= d.count else { bad = true; return [] }; defer { p += n }; return Array(d[p..<p+n]) }
}
func lz4(_ s: [UInt8], _ size: Int) -> [UInt8] {
    guard size > 0, size < 1 << 29 else { return [] }
    var o = [UInt8](repeating: 0, count: size), i = 0, k = 0, ok = true
    s.withUnsafeBufferPointer { s in o.withUnsafeMutableBufferPointer { o in
        func ext(_ v: Int) -> Int { var l = v; if v == 15 { while i < s.count { let b = Int(s[i]); i += 1; l += b; if b != 255 { break } } }; return l }
        while i < s.count {
            let t = Int(s[i]); i += 1; let l = ext(t >> 4)
            guard i + l <= s.count, k + l <= size else { ok = false; return }
            for _ in 0..<l { o[k] = s[i]; k += 1; i += 1 }
            if i >= s.count { break }
            guard i + 2 <= s.count else { ok = false; return }
            let off = Int(s[i]) | Int(s[i+1]) << 8; i += 2; let m = ext(t & 15) + 4
            guard off > 0, off <= k, k + m <= size else { ok = false; return }
            for _ in 0..<m { o[k] = o[k - off]; k += 1 }
        }
    } }
    return ok ? o : []
}

struct Tex { var id: GLuint = 0; var res: [Float] = [1, 1, 1, 1]; var anim: Anim?; var video: Video?; var fmt = 0 }   // res = tamaño real y tamaño útil

final class Anim {   // cuadros de una textura animada: imagen y rectángulo en uv
    var ids: [GLuint] = [], frames: [(img: Int, t: Float, x: Float, y: Float, w: Float, h: Float)] = [], total: Float = 0, size: [Float] = [1, 1]
    func index(_ t: Float) -> Int { var a = fmod(t, max(total, 0.001)); for (i, f) in frames.enumerated() { a -= f.t; if a < 0 { return i } }; return frames.count - 1 }
}
var pointer: [Float] = [0.5, 0.5]

final class Scene {
    let dir: String, assets: String
    var W: Float = 3840, H: Float = 2160, k: Float = 1
    var texCache: [String: Tex] = [:], progCache: [String: Program] = [:]
    var vao: GLuint = 0, quad: GLuint = 0
    var layers: [Layer] = [], clear: [Float] = [0, 0, 0]
    var main = Target(), snap = Target(), luz: [Target] = [], brillo: [Float]?
    var warned = Set<String>(), outputs: [Int: Tex] = [:]

    struct Target { var fbo: GLuint = 0; var tex = Tex(); var w = 0, h = 0 }
    final class Program { var id: GLuint = 0; var params: [(uni: String, key: String, def: [Float])] = []
        var texDefaults: [Int: String] = [:]; var loc: [String: GLint] = [:]; var need: [String: Int] = [:] }
    struct Pass { var curvas: [(String, Curva)] = []; var prog: Program; var params: [(String, [Float])]; var tex: [Int: Tex]; var bind: [Int: String]; var target: String? }
    struct Effect { var passes: [Pass]; var fbos: [String: Target] }
    enum Kind { case image, full, compose, particles }
    final class Layer { var name = "", kind = Kind.image, model = matrix_identity_float4x4, blend = 0, additive = false, frame = -1, id = -1
        var size: [Float] = [1,1], alpha: Float = 1, bright: Float = 1, color: [Float] = [1,1,1], tex = Tex()
        var effects: [Effect] = [], a = Target(), b = Target(), src = Target(), puppet: Puppet?, ps: Particles?, texto: Texto?, curva: Curva? }

    // MARK: Archivos
    func data(_ rel: String) -> Data? {
        for r in [dir, assets] { if let d = FileManager.default.contents(atPath: r + "/" + rel) { return d } }
        return nil
    }
    func json(_ rel: String) -> J? {
        guard let d = data(rel) else { warn("falta \(rel)"); return nil }
        return try? JSONSerialization.jsonObject(with: d) as? J
    }
    func warn(_ s: String) { if warned.insert(s).inserted { print("aviso:", s) } }

    // MARK: Texturas
    func texture(_ name: String) -> Tex {
        if let t = texCache[name] { return t }
        var out = Tex()
        if let d = data("materials/\(name).tex") { out = autoreleasepool { decode([UInt8](d), name) } } else { warn("falta la textura \(name)") }
        texCache[name] = out; return out
    }
    func asColor(_ t: Tex) -> Tex {   // RG = luminancia + alfa; R = solo alfa (así lo hace el shader original)
        for i in t.anim?.ids ?? [t.id] where i != 0 && (t.fmt == 8 || t.fmt == 9) { glBindTexture(GLenum(GL_TEXTURE_2D), i)
            glTexParameteriv(GLenum(GL_TEXTURE_2D), GLenum(GL_TEXTURE_SWIZZLE_RGBA), t.fmt == 8 ? [GL_RED, GL_RED, GL_RED, GL_GREEN] : [GL_ONE, GL_ONE, GL_ONE, GL_RED]) }
        return t
    }
    func decode(_ b: [UInt8], _ name: String) -> Tex {
        var r = Reader(d: b)
        guard r.str() == "TEXV0005", r.str() == "TEXI0001" else { warn("textura desconocida \(name)"); return Tex() }
        let fmt = r.u32(), flags = r.u32(), tw = r.u32(), th = r.u32(), iw = r.u32(), ih = r.u32(); _ = r.u32()
        let ver = r.str(), images = r.u32()
        let fif = ver >= "TEXB0003" ? r.i32() : -1
        if ver >= "TEXB0004" { _ = r.u32() }
        guard !r.bad, images > 0, images < 200 else { warn("textura dañada \(name)"); return Tex() }
        var all: [Tex] = []
        for _ in 0..<images {
        let mips = r.u32()
        var t = Tex(); glGenTextures(1, &t.id); glBindTexture(GLenum(GL_TEXTURE_2D), t.id)
        let T = GLenum(GL_TEXTURE_2D); glPixelStorei(GLenum(GL_UNPACK_ALIGNMENT), 1)
        t.res = [Float(tw), Float(th), Float(iw), Float(ih)]
        var levels = 0
        for lv in 0..<min(mips, 20) {
            let w = r.u32(), h = r.u32()
            var comp = 0, raw = 0
            if ver >= "TEXB0002" { comp = r.u32(); raw = r.u32() }
            var px = r.bytes(r.u32())
            if comp == 1 { px = lz4(px, raw) }
                if px.count > 12, px[4...7].elementsEqual("ftyp".utf8) {
                    t.res = [Float(iw), Float(ih), Float(iw), Float(ih)]; t.video = Video(px, t.id); levels = 1
                    if t.video == nil { warn("video ilegible en la textura \(name)"); return Tex() }; continue }
            if fif >= 0 {
                if lv > 0 { continue }
                guard let (img, w2, h2) = png(px) else { warn("imagen ilegible \(name)"); return Tex() }
                t.res = [Float(w2), Float(h2), Float(w2), Float(h2)]
                glTexImage2D(T, 0, GL_RGBA8, GLsizei(w2), GLsizei(h2), 0, GLenum(GL_RGBA), GLenum(GL_UNSIGNED_BYTE), img)
                glGenerateMipmap(T); levels = -1; continue
            }
            guard !r.bad, !px.isEmpty, w > 0, h > 0, w <= 16384, h <= 16384 else { warn("textura dañada \(name)"); return Tex() }
            let W = GLsizei(w), H = GLsizei(h), ub = GLenum(GL_UNSIGNED_BYTE), l = GLint(lv)
            func dxt(_ f: Int32) { glCompressedTexImage2D(T, l, GLenum(f), W, H, 0, GLsizei(px.count), px) }
            switch fmt {
            case 0: guard px.count >= w*h*4 else { warn("textura dañada \(name)"); return Tex() }; glTexImage2D(T, l, GL_RGBA8, W, H, 0, GLenum(GL_RGBA), ub, px)
            case 4: dxt(0x83F3)
            case 6: dxt(0x83F2)
            case 7: dxt(0x83F1)
            case 8: guard px.count >= w*h*2 else { warn("textura dañada \(name)"); return Tex() }; glTexImage2D(T, l, GL_RG8, W, H, 0, GLenum(GL_RG), ub, px)
            case 9: guard px.count >= w*h else { warn("textura dañada \(name)"); return Tex() }; glTexImage2D(T, l, GL_R8, W, H, 0, GLenum(GL_RED), ub, px)
            default: warn("formato \(fmt) no soportado en \(name)"); return Tex()
            }
            levels = lv + 1
        }
        if levels > 0 { glTexParameteri(T, GLenum(GL_TEXTURE_MAX_LEVEL), GLint(levels - 1)) }
        t.fmt = fif >= 0 ? 0 : fmt
        let near = flags & 1 != 0, wrap = flags & 2 != 0 ? GL_CLAMP_TO_EDGE : GL_REPEAT
        glTexParameteri(T, GLenum(GL_TEXTURE_MIN_FILTER), near ? GL_NEAREST : (levels == 1 ? GL_LINEAR : GL_LINEAR_MIPMAP_LINEAR))
        glTexParameteri(T, GLenum(GL_TEXTURE_MAG_FILTER), near ? GL_NEAREST : GL_LINEAR)
        glTexParameteri(T, GLenum(GL_TEXTURE_WRAP_S), wrap); glTexParameteri(T, GLenum(GL_TEXTURE_WRAP_T), wrap)
        all.append(t)
        }
        guard var t = all.first else { return Tex() }
        if flags & 4 != 0, r.p + 9 < b.count {
            let v = r.str(), n = r.u32(), a = Anim(); a.ids = all.map { $0.id }
            if v.hasPrefix("TEXS") { if v >= "TEXS0003" { _ = r.u32(); _ = r.u32() }
                for _ in 0..<min(n, 5000) { let im = r.u32(), d = r.f32()
                    func f() -> Float { v == "TEXS0001" ? Float(r.i32()) : r.f32() }
                    let x = f(), y = f(), w = f(), _ = f(), _ = f(), h = f()
                    if r.bad || im >= all.count || w <= 0 || h <= 0 { break }
                    let z = all[im].res; a.frames.append((im, max(d, 0.001), x/z[0], y/z[1], w/z[0], h/z[1])); a.total += max(d, 0.001)
                    if a.frames.count == 1 { a.size = [w, h] } } }
            if a.frames.isEmpty { warn("animación de textura no soportada \(name)") } else { t.anim = a }
        }
        return t
    }
    func png(_ b: [UInt8]) -> ([UInt8], Int, Int)? {
        guard let s = CGImageSourceCreateWithData(Data(b) as CFData, nil), let i = CGImageSourceCreateImageAtIndex(s, 0, nil),
              let d = i.dataProvider?.data as Data? else { return nil }
        let w = i.width, h = i.height, n = i.bitsPerPixel / 8, src = [UInt8](d), row = i.bytesPerRow
        guard i.bitsPerComponent == 8, n == 3 || n == 4 else { return nil }
        let opaque = n == 3 || [.none, .noneSkipLast].contains(i.alphaInfo)
        var o = [UInt8](repeating: 255, count: w*h*4)
        for y in 0..<h { for x in 0..<w { let a = y*row + x*n, c = (y*w + x)*4
            o[c] = src[a]; o[c+1] = src[a+1]; o[c+2] = src[a+2]; if !opaque { o[c+3] = src[a+3] } } }
        return (o, w, h)
    }

    // MARK: Shaders
    static let header = """
    #version 330 core
    #define GLSL 1
    #define mul(x, y) ((y) * (x))
    #define frac fract
    float we_max(float a, float b) { return max(a, b); }
    vec2 we_max(vec2 a, vec2 b) { return max(a, b); } vec2 we_max(vec2 a, float b) { return max(a, b); } vec2 we_max(float a, vec2 b) { return max(b, a); }
    vec3 we_max(vec3 a, vec3 b) { return max(a, b); } vec3 we_max(vec3 a, float b) { return max(a, b); } vec3 we_max(float a, vec3 b) { return max(b, a); }
    vec4 we_max(vec4 a, vec4 b) { return max(a, b); } vec4 we_max(vec4 a, float b) { return max(a, b); } vec4 we_max(float a, vec4 b) { return max(b, a); }
    float we_min(float a, float b) { return min(a, b); }
    vec2 we_min(vec2 a, vec2 b) { return min(a, b); } vec2 we_min(vec2 a, float b) { return min(a, b); } vec2 we_min(float a, vec2 b) { return min(b, a); }
    vec3 we_min(vec3 a, vec3 b) { return min(a, b); } vec3 we_min(vec3 a, float b) { return min(a, b); } vec3 we_min(float a, vec3 b) { return min(b, a); }
    vec4 we_min(vec4 a, vec4 b) { return min(a, b); } vec4 we_min(vec4 a, float b) { return min(a, b); } vec4 we_min(float a, vec4 b) { return min(b, a); }
    float we_pow(float a, float b) { return pow(a, b); }
    vec2 we_pow(vec2 a, vec2 b) { return pow(a, b); } vec2 we_pow(vec2 a, float b) { return pow(a, vec2(b)); }
    vec3 we_pow(vec3 a, vec3 b) { return pow(a, b); } vec3 we_pow(vec3 a, float b) { return pow(a, vec3(b)); }
    vec4 we_pow(vec4 a, vec4 b) { return pow(a, b); } vec4 we_pow(vec4 a, float b) { return pow(a, vec4(b)); }
    #define max we_max
    #define min we_min
    #define pow we_pow
    #define log10(x) (log(x) / 2.302585093)
    #define lerp mix
    #define saturate(x) clamp(x, 0.0, 1.0)
    #define CAST2(x) vec2(x)
    #define CAST3(x) vec3(x)
    #define CAST4(x) vec4(x)
    #define CAST3X3(x) mat3(x)
    #define texSample2D we_tex
    vec4 we_tex(sampler2D s, vec2 u) { return texture(s, u); } vec4 we_tex(sampler2D s, vec3 u) { return texture(s, u.xy); } vec4 we_tex(sampler2D s, vec4 u) { return texture(s, u.xy); }
    #define texSample2DLod textureLod
    #define ddx dFdx
    #define ddy(x) dFdy(-(x))
    #define atan2 atan
    #define fmod(x, y) ((x) - (y) * trunc((x) / (y)))

    """
    func source(_ rel: String, _ seen: inout Set<String>) -> String {
        guard seen.insert(rel).inserted else { return "" }
        guard let d = data("shaders/" + rel) else { warn("falta el shader \(rel)"); return "" }
        return String(decoding: d.filter { $0 != 0 }, as: UTF8.self).replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\u{FEFF}", with: "").components(separatedBy: "\n").map { l in
            if l.trimmingCharacters(in: .whitespaces).hasPrefix("#include") {
                let q = l.components(separatedBy: "\""); return q.count > 1 ? source(q[1], &seen) : "" }
            return l
        }.joined(separator: "\n")
    }
    func balance(_ s: String) -> String {   // quita los #endif sobrantes, que el compilador original ignora
        var d = 0
        return s.components(separatedBy: "\n").filter { l in
            let t = l.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "\t", with: "")
            if t.hasPrefix("#if") { d += 1 } else if t.hasPrefix("#endif") { if d == 0 { return false }; d -= 1 }
            return true
        }.joined(separator: "\n") + String(repeating: "\n#endif", count: d)
    }
    func matches(_ re: String, _ s: String) -> [[String]] {
        let r = try! NSRegularExpression(pattern: re, options: [.anchorsMatchLines]), n = s as NSString
        return r.matches(in: s, range: NSRange(location: 0, length: n.length)).map { m in
            (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : n.substring(with: m.range(at: $0)) } }
    }
    func parse(_ s: String) -> J { (try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? J) ?? [:] }
    func program(_ name: String, combos: J, bound: Set<Int>) -> Program? {
        let key = name + combos.map { "\($0)=\($1)" }.sorted().joined(separator: ",") + "|\(bound.sorted())"
        if let p = progCache[key] { return p }
        var s1 = Set<String>(), s2 = Set<String>()
        var vs = source(name + ".vert", &s1), fs = source(name + ".frag", &s2); 
        let malo = #"(?m)^(\s*#\s*(?:if|elif))\s+[^\n]*[A-Za-z_]\w*\.[A-Za-z][^\n]*$"#   // un #if no puede leer variables del shader
        vs = vs.replacingOccurrences(of: malo, with: "$1 0", options: .regularExpression); fs = fs.replacingOccurrences(of: malo, with: "$1 0", options: .regularExpression)
        // el original permite escribir sobre las entradas del shader; aquí se usa una copia
        func copia(_ m: [String]) -> String { "\(m[0])\n\(m[1]) \(m[2])_c = \(m[2]);\n#define \(m[2]) \(m[2])_c" }
        func escritas(_ q: String, _ s: String) -> [[String]] { matches("^\\s*\(q)\\s+(\\w+)\\s+(\\w+)\\s*;.*$", s).filter { m in
            s.range(of: "\\b\(m[2])(\\.\\w+)?\\s*[-+*/]?=[^=]", options: .regularExpression) != nil } }
        for m in escritas("attribute", vs) { vs = vs.replacingOccurrences(of: m[0], with: copia(m)) }
        let all = vs + "\n" + fs
        let p = Program(); var defs: [String: String] = [:]
        for m in matches(#"^\s*//\s*\[COMBO\]\s*(\{.*\})"#, all) {
            let j = parse(m[1]); if let c = j["combo"] as? String { defs[c] = "\(j["default"] ?? 0)" } }
        var seen: [String: Int] = [:]
        for m in matches(#"^\s*uniform\s+(\w+)\s+(\w+)\s*;\s*//\s*(\{.*\})"#, all) {
            let j = parse(m[3])
            if m[1] == "sampler2D", let n = Int(m[2].dropFirst("g_Texture".count)) {
                if let d = j["default"] as? String, !d.isEmpty { p.texDefaults[n] = d }
                if let c = j["combo"] as? String { defs[c] = bound.contains(n) ? "1" : "0" }
            } else if let mat = j["material"] as? String {
                let e = (uni: m[2], key: mat, def: floats(j["default"], [0]))
                if let i = seen[m[2]] { p.params[i] = e } else { seen[m[2]] = p.params.count; p.params.append(e) }  // manda el .frag
            }
        }
        for (c, v) in combos { defs[c.uppercased()] = "\(v)" }
        let macros = Set(matches(#"^\s*#\s*define\s+(\w+)"#, all).map { $0[1] })
        for m in matches(#"^\s*#\s*(?:if|elif)\s+(.*)$"#, all).map({ [$0[0], $0[1].components(separatedBy: "//")[0]] }) {
            for w in matches(#"[A-Za-z_]\w*"#, m[1]) where w[0] != "defined" && defs[w[0]] == nil && !macros.contains(w[0]) { defs[w[0]] = "0" } }
        vs = balance(vs); fs = balance(fs)
        // si un varying cambia de tamaño entre etapas, manda el del .vert
        var vary: [String: Int] = [:]
        for m in matches(#"^\s*varying\s+vec([234])\s+(\w+)\s*;"#, vs) { vary[m[2]] = Int(m[1])! }
        for m in matches(#"^\s*varying\s+vec([234])\s+(\w+)\s*;"#, fs) { let n = Int(m[1])!
            if let v = vary[m[2]], v != n { let x = m[2] + "_v"
                let e = n < v ? "\(x).\("xyzw".prefix(n))" : "vec\(n)(\(x)\(String(repeating: ", 0.0", count: n - v)))"
                fs = fs.replacingOccurrences(of: m[0], with: "\nvarying vec\(v) \(x);\n#define \(m[2]) \(e)\n"); vs = "#define \(m[2]) \(x)\n" + vs } }
        // los samplers van al principio: algunos #include los usan antes de declararlos
        let re = #"(?m)^\s*uniform\s+sampler2D\s+g_Texture\d+\s*;.*$"#
        vs = vs.replacingOccurrences(of: re, with: "", options: .regularExpression); fs = fs.replacingOccurrences(of: re, with: "", options: .regularExpression)
        let samplers = (0..<8).map { "uniform sampler2D g_Texture\($0);\n" }.joined()
        for m in matches(#"^\s*varying\s+(\w+)\s+(\w+)\s*;.*$"#, fs) where matches("\\b\(m[2])\\b", vs).isEmpty {   // nadie la escribe: vale cero
            fs = fs.replacingOccurrences(of: m[0], with: "\n\(m[1]) \(m[2]) = \(m[1])(0);") }
        for m in escritas("varying", fs) where !m[2].hasSuffix("_v") { fs = fs.replacingOccurrences(of: m[0], with: copia(m)) }
        var failed = false
        let head = Self.header + defs.sorted { $0.key < $1.key }.map { "#define \($0) \($1)\n" }.joined() + samplers
        func sh(_ t: Int32, _ s: String) -> GLuint {
            let id = glCreateShader(GLenum(t)); var src = s, first = ""
            for n in 0..<60 {
                src.withCString { c in var q: UnsafePointer<GLchar>? = c; glShaderSource(id, 1, &q, nil) }
                glCompileShader(id); var ok: GLint = 0; glGetShaderiv(id, GLenum(GL_COMPILE_STATUS), &ok); if ok != 0 { return id }
                var b = [GLchar](repeating: 0, count: 3000); glGetShaderInfoLog(id, 3000, nil, &b)
                let errs = String(cString: b).split(separator: "\n").map(String.init).filter { $0.hasPrefix("ERROR") }
                if n == 0 { first = errs.first ?? String(cString: b); src = Arreglo.sinComentarios(src).replacingOccurrences(of: "\nout vec4 we_out;", with: "\nout vec4 we_out;\n" + Arreglo.lib)
                    if t == GL_VERTEX_SHADER { src = src.replacingOccurrences(of: "#define attribute in\n", with: "#define attribute in\n" + Arreglo.lib) }; continue }   // se recompila para tener las líneas nuevas
                if getenv("WE_DEPURA") != nil { let ls = src.components(separatedBy: "\n"); for e in errs.prefix(2) { let q = e.split(separator: ":"); let k = q.count > 2 ? Int(q[2]) ?? 0 : 0; print("  depura", name, e, k > 0 && k <= ls.count ? "\n      > " + ls[k-1] : "") } }
                guard let e = errs.first(where: { !$0.contains("undeclared") }) ?? errs.first, case let q = e.split(separator: ":"), q.count > 2, let l = Int(q[2]), let r = Arreglo.linea(src, l) else { break }
                src = r
            }
            failed = true; warn("efecto omitido \(name): \(first)"); return id
        }
        p.id = glCreateProgram()
        glAttachShader(p.id, sh(GL_VERTEX_SHADER, head + "#define attribute in\n#define varying out\n" + vs))
        glAttachShader(p.id, sh(GL_FRAGMENT_SHADER, head + "#define varying in\nout vec4 we_out;\n#define gl_FragColor we_out\n" + fs))
        glBindAttribLocation(p.id, 0, "a_Position"); glBindAttribLocation(p.id, 1, "a_TexCoord")
        if failed { return nil }
        glLinkProgram(p.id); var ok: GLint = 0; glGetProgramiv(p.id, GLenum(GL_LINK_STATUS), &ok)
        if ok == 0 { var b = [GLchar](repeating: 0, count: 3000); glGetProgramInfoLog(p.id, 3000, nil, &b); warn("efecto omitido \(name): \(String(cString: b).split(separator: "\n").first { $0.hasPrefix("ERROR") } ?? "no enlaza")"); return nil }
        progCache[key] = p; return p
    }
    func loc(_ p: Program, _ n: String) -> GLint {
        if let l = p.loc[n] { return l }; let l = glGetUniformLocation(p.id, n); p.loc[n] = l; return l }
    func set(_ p: Program, _ n: String, _ v: [Float]) {
        let l = loc(p, n); if l < 0 { return }
        let need: Int
        if let c = p.need[n] { need = c } else {
            var size: GLint = 0, type: GLenum = 0, idx: GLuint = 0
            n.withCString { c in var q: UnsafePointer<GLchar>? = c; glGetUniformIndices(p.id, 1, &q, &idx) }
            glGetActiveUniform(p.id, idx, 0, nil, &size, &type, nil)
            need = [GL_FLOAT: 1, GL_FLOAT_VEC2: 2, GL_FLOAT_VEC3: 3, GL_FLOAT_VEC4: 4][Int32(type)] ?? v.count; p.need[n] = need
        }
        var x = v; while x.count < need { x.append(x.last ?? 0) }
        switch need { case 1: glUniform1f(l, x[0]); case 2: glUniform2f(l, x[0], x[1])
        case 3: glUniform3f(l, x[0], x[1], x[2]); default: glUniform4f(l, x[0], x[1], x[2], x[3]) }
    }
    func setMatrix(_ p: Program, _ n: String, _ m: simd_float4x4) {
        let l = loc(p, n); if l < 0 { return }; var c = m
        withUnsafePointer(to: &c) { $0.withMemoryRebound(to: Float.self, capacity: 16) { glUniformMatrix4fv(l, 1, 0, $0) } } }

    // MARK: Destinos (la fila 0 siempre es la parte de arriba)
    func target(_ w: Float, _ h: Float, _ s: Float) -> Target {
        var t = Target(); t.w = max(1, Int(w * k / s)); t.h = max(1, Int(h * k / s)); t.tex.res = [w/s, h/s, w/s, h/s]
        glGenTextures(1, &t.tex.id); let T = GLenum(GL_TEXTURE_2D); glBindTexture(T, t.tex.id)
        glTexImage2D(T, 0, GL_RGBA8, GLsizei(t.w), GLsizei(t.h), 0, GLenum(GL_RGBA), GLenum(GL_UNSIGNED_BYTE), nil)
        for (a, v) in [(GL_TEXTURE_MIN_FILTER, GL_LINEAR), (GL_TEXTURE_MAG_FILTER, GL_LINEAR), (GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE), (GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE)] {
            glTexParameteri(T, GLenum(a), v) }
        glGenFramebuffers(1, &t.fbo); glBindFramebuffer(GLenum(GL_FRAMEBUFFER), t.fbo)
        glFramebufferTexture2D(GLenum(GL_FRAMEBUFFER), GLenum(GL_COLOR_ATTACHMENT0), T, t.tex.id, 0)
        return t
    }
    func use(_ t: Target) { glBindFramebuffer(GLenum(GL_FRAMEBUFFER), t.fbo); glViewport(0, 0, GLsizei(t.w), GLsizei(t.h)) }
    func bindTex(_ p: Program, _ i: Int, _ t: Tex) {
        glActiveTexture(GLenum(GL_TEXTURE0 + Int32(i))); glBindTexture(GLenum(GL_TEXTURE_2D), t.id)
        let l = loc(p, "g_Texture\(i)"); if l >= 0 { glUniform1i(l, GLint(i)) }; set(p, "g_Texture\(i)Resolution", t.res) }
    func attrs(_ b: GLuint) {
        glBindBuffer(GLenum(GL_ARRAY_BUFFER), b); glEnableVertexAttribArray(0); glEnableVertexAttribArray(1)
        glVertexAttribPointer(0, 3, GLenum(GL_FLOAT), 0, 20, nil)
        glVertexAttribPointer(1, 2, GLenum(GL_FLOAT), 0, 20, UnsafeRawPointer(bitPattern: 12)) }
    func drawQuad() { attrs(quad); glDrawArrays(GLenum(GL_TRIANGLE_STRIP), 0, 4) }
    let I = matrix_identity_float4x4

    // MARK: Carga
    lazy var simple: Program = raw("""
        #version 330 core
        layout(location=0) in vec3 a_Position; layout(location=1) in vec2 a_TexCoord;
        uniform mat4 m; uniform vec2 uvs; uniform vec2 off; out vec2 uv; void main(){ gl_Position = m * vec4(a_Position,1.0); uv = a_TexCoord*uvs+off; }
        """, """
        #version 330 core
        in vec2 uv; uniform sampler2D g_Texture0; uniform vec4 tint; out vec4 o; void main(){ o = texture(g_Texture0, uv) * tint; }
        """)
    func raw(_ v: String, _ f: String, optional: Bool = false) -> Program {
        let p = Program(); p.id = glCreateProgram()
        for (t, s) in [(GL_VERTEX_SHADER, v), (GL_FRAGMENT_SHADER, f)] { let id = glCreateShader(GLenum(t))
            s.withCString { c in var q: UnsafePointer<GLchar>? = c; glShaderSource(id, 1, &q, nil) }; glCompileShader(id); glAttachShader(p.id, id) }
        glLinkProgram(p.id); var ok: GLint = 0; glGetProgramiv(p.id, GLenum(GL_LINK_STATUS), &ok); if ok == 0 { if optional { p.id = 0 } else { fail("shader interno") } }
        return p }

    init(dir: String, assets: String, pixelWidth: Int) {
        self.dir = dir; self.assets = assets
        guard let s = json("scene.json"), let objs = (s["objects"] as? [J])?.map({ Texto.silencio($0) as? J ?? $0 }) else { fail("no hay scene.json en \(dir)") }
        let g = s["general"] as? J ?? [:]
        if let o = g["orthogonalprojection"] as? J { W = floats(o["width"], [W])[0]; H = floats(o["height"], [H])[0] }
        if boolean(g["bloom"], false) { brillo = [floats(g["bloomstrength"], [2])[0], floats(g["bloomthreshold"], [0.65])[0]] }
        clear = floats(g["clearcolor"], [0, 0, 0]); k = min(1, Float(pixelWidth) / W)
        glGenVertexArrays(1, &vao); glBindVertexArray(vao)
        glGenBuffers(1, &quad)
        let q: [Float] = [-1,-1,0,0,0, 1,-1,0,1,0, -1,1,0,0,1, 1,1,0,1,1]
        glBindBuffer(GLenum(GL_ARRAY_BUFFER), quad); glBufferData(GLenum(GL_ARRAY_BUFFER), 80, q, GLenum(GL_STATIC_DRAW))
        main = target(W, H, 1); snap = target(W, H, 1)
        var byId: [Int: J] = [:]; for o in objs { if let i = o["id"] as? Int { byId[i] = o } }
        func model(_ o: J, _ depth: Int = 0) -> simd_float4x4 {
            let po = (o["parent"] as? Int).flatMap { byId[$0] }
            let g = floats(o["origin"], po == nil ? [W/2, H/2, 0] : [0,0,0]), z = floats(o["scale"], [1,1,1]), a = floats(o["angles"], [0,0,0]), tilt = a.count > 2 ? a : [0, 0, a[0]]
            let x = z[0], y = z.count > 1 ? z[1] : z[0], q = simd_quatf(angle: tilt[2], axis: [0,0,1]) * simd_quatf(angle: tilt[1], axis: [0,1,0]) * simd_quatf(angle: tilt[0], axis: [1,0,0])
            var m = simd_float4x4(q) * simd_float4x4(diagonal: [x, y, 1, 1]); m.columns.3 = [g[0], g.count > 1 ? g[1] : 0, 0, 1]
            return po != nil && depth < 20 ? model(po!, depth + 1) * m : m
        }
        func shown(_ o: J, _ depth: Int = 0) -> Bool {
            boolean(o["visible"], true) && (depth > 20 || ((o["parent"] as? Int).flatMap { byId[$0] }.map { shown($0, depth + 1) } ?? true)) }
        for o in objs {
            let name = o["name"] as? String ?? "?"
            guard shown(o) else { print("oculta:", name); continue }
            let l = Layer(); l.name = name; l.id = o["id"] as? Int ?? -1
            l.model = model(o); l.blend = Int(floats(o["colorBlendMode"], [0])[0])
            l.alpha = floats(o["alpha"], [1])[0]; l.bright = floats(o["brightness"], [1])[0]; l.color = floats(o["color"], [1,1,1]); l.curva = Curva(o["alpha"])
            if let p = o["particle"] as? String, let j = json(p) {
                let ps = Particles(j, o["instanceoverride"] as? J ?? [:], self); l.kind = .particles; l.ps = ps; l.tex = ps.tex
                if let e = ps.unsupported { warn("partículas omitidas «\(name)»: \(e)"); continue }
                layers.append(l); print("partículas:", name); continue
            }
            var model: J = [:], im = ""
            if o["text"] != nil { let x = Texto(o, self); l.texto = x; l.tex = x.tex; l.size = x.size
                if let e = x.error { warn("el script del texto «\(name)» falló: \(e)") }
                if x.musica { print("nota: el texto «\(name)» muestra datos de la música, que no se leen") }
                var m = I; m.columns.3.x = x.halign == "left" ? x.size[0]/2 - x.pad : x.halign == "right" ? x.pad - x.size[0]/2 : 0
                m.columns.3.y = x.valign == "top" ? x.pad - x.size[1]/2 : x.valign == "bottom" ? x.size[1]/2 - x.pad : 0; l.model = l.model * m }
            else if let i = o["image"] as? String, let j = json(i) { model = j; im = i } else {
                if o["sound"] != nil { print("sonido omitido:", name) } else if o["light"] != nil { print("tipo no soportado: luz «\(name)»") }
                continue }
            if l.texto != nil {} else
            if boolean(model["fullscreen"], false) || im.hasSuffix("fullscreenlayer.json") || im.hasSuffix("projectlayer.json") { l.kind = .full; l.size = [W, H] }
            else if im.contains("models/util/composelayer") { l.kind = .compose; l.size = floats(o["size"], [W, H]) }
            else if im.contains("models/util/solidlayer") { l.tex = texture("util/white"); l.size = floats(o["size"], [W, H]) }
            else {
                guard let m = json(model["material"] as? String ?? ""), let t = ((m["passes"] as? [J])?.first?["textures"] as? [Any])?.first as? String else { warn("material no soportado en «\(name)»"); continue }
                l.tex = asColor(texture(t)); if l.tex.id == 0 { continue }
                l.additive = (m["passes"] as? [J])?.first?["blending"] as? String == "additive"
                l.size = floats(o["size"], l.tex.anim?.size ?? [l.tex.res[2], l.tex.res[3]])
                if let p = model["puppet"] as? String, let d = data(p) {
                    l.puppet = Puppet([UInt8](d), o["animationlayers"] as? [J] ?? []); if l.puppet == nil { warn("personaje ilegible en «\(name)»") } }
            }
            if l.size.count < 2 || l.size[0] < 1 || l.size[1] < 1 || max(l.size[0], l.size[1]) > 16384 { warn("tamaño no válido en «\(name)»"); continue }
            if let al = o["alignment"] as? String, al != "center" { var m = I
                m.columns.3.x = al.contains("left") ? l.size[0]/2 : al.contains("right") ? -l.size[0]/2 : 0
                m.columns.3.y = al.contains("top") ? -l.size[1]/2 : al.contains("bottom") ? l.size[1]/2 : 0; l.model = l.model * m }
            for e in o["effects"] as? [J] ?? [] where boolean(e["visible"], true) {
                guard let f = e["file"] as? String, let ej = json(f) else { continue }
                var eff = Effect(passes: [], fbos: [:]), broken = false
                for b in ej["fbos"] as? [J] ?? [] { eff.fbos[b["name"] as? String ?? ""] = target(l.size[0], l.size[1], floats(b["scale"], [1])[0]) }
                let over = e["passes"] as? [J] ?? []
                for (i, pj) in (ej["passes"] as? [J] ?? []).enumerated() {
                    guard let mp = (json(pj["material"] as? String ?? "")?["passes"] as? [J])?.first else { warn("pasada no soportada en \(f)"); continue }
                    let ov = i < over.count ? over[i] : [:]
                    var names: [Int: String] = [:]
                    for src in [mp, ov] { for (n, t) in (src["textures"] as? [Any] ?? []).enumerated() { if let t = t as? String { names[n] = t } } }
                    var combos = mp["combos"] as? J ?? [:]; combos.merge(ov["combos"] as? J ?? [:]) { $1 }
                    var params = mp["constantshadervalues"] as? J ?? [:]; params.merge(ov["constantshadervalues"] as? J ?? [:]) { $1 }
                    guard let pr = program(mp["shader"] as? String ?? "", combos: combos, bound: Set(names.keys)) else { broken = true; break }
                    for (n, d) in pr.texDefaults where names[n] == nil && !d.hasPrefix("_") { names[n] = d }
                    var bind: [Int: String] = [:]
                    for b in pj["bind"] as? [J] ?? [] { bind[Int(floats(b["index"], [0])[0])] = b["name"] as? String }
                    if bind.isEmpty { bind[0] = "previous" }
                    for (n, t) in names where t.hasPrefix("_rt_imageLayerComposite_") && bind[n] == nil { bind[n] = t }
                    eff.passes.append(Pass(curvas: pr.params.compactMap { p in Curva(params[p.key]).map { (p.uni, $0) } }, prog: pr, params: pr.params.map { ($0.uni, floats(params[$0.key], $0.def)) }, tex: names.filter { bind[$0.key] == nil }.mapValues { texture($0) }, bind: bind, target: pj["target"] as? String))
                }
                if !broken { l.effects.append(eff) }
            }
            bake(l)
            print("capa:", name, l.size, "efectos:", l.effects.count, l.puppet != nil ? "con animación" : ""); layers.append(l)
        }
        let keep = Set(layers.filter { $0.tex.anim != nil || $0.tex.video != nil || $0.texto != nil }.map { $0.tex.id } + layers.flatMap { $0.ps?.textures ?? [] } + layers.flatMap { $0.effects.flatMap { $0.passes.flatMap { $0.tex.values.map { $0.id } } } })
        for var i in Set(texCache.values.map { $0.id }) where i != 0 && !keep.contains(i) { glDeleteTextures(1, &i) }
        texCache = [:]
        glFinish(); while glGetError() != 0 {}
    }

    // MARK: Dibujo
    func bake(_ l: Layer) {
        glBindVertexArray(vao); glDisable(GLenum(GL_BLEND))
        func finals(_ e: [Effect]) -> Int { e.reduce(0) { $0 + $1.passes.filter { $0.target == nil }.count } }
        if l.kind == .image {
            let n = l.tex.anim != nil || l.tex.video != nil || l.texto != nil ? 0 : l.effects.firstIndex { $0.passes.contains { !$0.curvas.isEmpty || loc($0.prog, "g_Time") >= 0 || loc($0.prog, "g_PointerPosition") >= 0 || $0.bind.values.contains { $0.hasPrefix("_rt_imageLayer") } } } ?? l.effects.count
            var x = target(l.size[0], l.size[1], 1)
            _ = l.texto?.refresh(); _ = l.tex.video?.advance(0); base(l, x, 0)
            if n > 0 {
                var y = target(l.size[0], l.size[1], 1)
                for e in l.effects[..<n] { run(e, l, 0, &x, &y); for var f in e.fbos.values { free(&f) } }
                free(&y); l.effects.removeFirst(n)
            }
            l.src = x
        }
        if l.kind == .compose { l.src = target(l.size[0], l.size[1], 1) }
        let n = finals(l.effects)
        if n > 0 { l.a = target(l.size[0], l.size[1], 1) }
        if n > 1 { l.b = target(l.size[0], l.size[1], 1) }
    }
    func base(_ l: Layer, _ x: Target, _ t: Float) {
        let c = l.color.map { $0 * l.bright } + [1]
        if let a = l.tex.anim { let i = a.index(t); if i == l.frame { return }; l.frame = i
            let f = a.frames[i]; use(x); blit(Tex(id: a.ids[f.img]), I, uv: [f.w, f.h], tint: c, off: [f.x, f.y]) }
        else { use(x); blit(l.tex, I, uv: [l.tex.res[2]/l.tex.res[0], l.tex.res[3]/l.tex.res[1]], tint: c) }
    }
    func output(_ n: String) -> Tex? {
        guard n.hasPrefix("_rt_imageLayerComposite_"), let i = Int(n.split(separator: "_")[2]) else { return nil }
        return outputs[i]
    }
    func free(_ t: inout Target) { glDeleteFramebuffers(1, &t.fbo); glDeleteTextures(1, &t.tex.id); t = Target() }
    func run(_ e: Effect, _ l: Layer, _ t: Float, _ cur: inout Target, _ other: inout Target) {
        for p in e.passes {
            use(p.target.flatMap { e.fbos[$0] } ?? other); glUseProgram(p.prog.id)
            setMatrix(p.prog, "g_ModelViewProjectionMatrix", I); setMatrix(p.prog, "g_EffectModelViewProjectionMatrix", world(l))
            set(p.prog, "g_Time", [t]); set(p.prog, "g_Frametime", [1/30]); set(p.prog, "g_PointerPosition", pointer); set(p.prog, "g_PointerPositionLast", pointer)
            set(p.prog, "g_Screen", [W, H, W/H]); set(p.prog, "g_TexelSize", [1/W, 1/H]); set(p.prog, "g_TexelSizeHalf", [0.5/W, 0.5/H]); set(p.prog, "g_ParallaxPosition", [0.5, 0.5])
            for n in ["g_ModelMatrix", "g_ViewProjectionMatrix", "g_ModelViewProjectionMatrixInverse", "g_EffectTextureProjectionMatrix", "g_EffectTextureProjectionMatrixInverse"] { setMatrix(p.prog, n, I) }
            for (n, v) in p.params { set(p.prog, n, v) }; for (n, c) in p.curvas { set(p.prog, n, [c.at(t)]) }
            for (i, x) in p.tex { bindTex(p.prog, i, x) }
            for (i, n) in p.bind { bindTex(p.prog, i, n == "previous" ? cur.tex : (e.fbos[n]?.tex ?? output(n) ?? cur.tex)) }
            drawQuad()
            if p.target == nil { swap(&cur, &other) }
        }
    }
    func world(_ l: Layer) -> simd_float4x4 {
        let p = simd_float4x4(columns: ([2/W,0,0,0], [0,-2/H,0,0], [0,0,0,0], [-1,1,0,1]))   // y invertida: fila 0 arriba
        return p * l.model
    }
    func blit(_ t: Tex, _ m: simd_float4x4, uv: [Float] = [1,1], tint: [Float] = [1,1,1,1], off: [Float] = [0,0]) {
        glUseProgram(simple.id); bindTex(simple, 0, t); setMatrix(simple, "m", m); set(simple, "uvs", uv); set(simple, "off", off); set(simple, "tint", tint)
        drawQuad() }

    func render(_ t: Float) {
        glBindVertexArray(vao); glDisable(GLenum(GL_DEPTH_TEST)); glDisable(GLenum(GL_CULL_FACE)); glDisable(GLenum(GL_BLEND))
        use(main); glClearColor(clear[0], clear[1], clear[2], 1); glClear(GLbitfield(GL_COLOR_BUFFER_BIT))
        let one = GLenum(GL_ONE), sa = GLenum(GL_SRC_ALPHA), ia = GLenum(GL_ONE_MINUS_SRC_ALPHA)
        for l in layers {
            if let c = l.curva { l.alpha = c.at(t) }
            if l.kind == .particles, let ps = l.ps {
                let q = l.model.inverse * SIMD4(pointer[0]*W, (1-pointer[1])*H, 0, 1); ps.mouse = [q.x, q.y, 0]
                ps.advance(to: t); use(main); glEnable(GLenum(GL_BLEND)); ps.draw(self, world(l)); glDisable(GLenum(GL_BLEND)); continue
            }
            let flip = simd_float4x4(diagonal: [l.size[0]/2, -l.size[1]/2, 1, 1])
            if l.kind == .image, l.tex.anim != nil || l.texto?.refresh() == true || l.tex.video?.advance(t) == true { glDisable(GLenum(GL_BLEND)); base(l, l.src, t) }
            if l.kind == .compose { var w = world(l) * flip; w.columns.2.z = 1; use(l.src); glClearColor(0, 0, 0, 0); glClear(GLbitfield(GL_COLOR_BUFFER_BIT)); blit(main.tex, w.inverse) }
            // cur empieza en la imagen fija; después alterna entre a y b sin tocarla
            var cur = l.kind == .full ? main : l.src, spare = l.a, next = l.b
            for e in l.effects {
                let before = cur.fbo; run(e, l, t, &cur, &spare)
                if cur.fbo != before, spare.fbo == before, before == l.src.fbo || before == main.fbo { swap(&spare, &next) }
            }
            outputs[l.id] = cur.tex
            if l.kind == .full { if cur.fbo != main.fbo { use(main); blit(cur.tex, I) }; continue }
            if l.blend != 0, l.puppet == nil, let p = blendProgram(l.blend) {
                use(snap); blit(main.tex, I); use(main); glUseProgram(p.id)
                bindTex(p, 0, cur.tex); bindTex(p, 1, snap.tex); setMatrix(p, "m", world(l) * flip); set(p, "a", [l.alpha]); set(p, "px", [Float(main.w), Float(main.h)]); drawQuad(); continue
            }
            use(main)
            glEnable(GLenum(GL_BLEND)); glBlendFuncSeparate(sa, l.additive ? one : ia, one, ia)
            if let pu = l.puppet {
                pu.draw(self, cur.tex, world(l), l.alpha, t)
            } else {
                blit(cur.tex, world(l) * flip, tint: [1,1,1,l.alpha])
            }
            glDisable(GLenum(GL_BLEND))
        }
        if brillo != nil { resplandor() }
    }
    // resplandor, con los mismos pesos que los shaders originales
    lazy var luzProg = raw("#version 330 core\nlayout(location=0) in vec3 p; layout(location=1) in vec2 t; out vec2 uv; void main(){ gl_Position = vec4(p,1.0); uv = t; }", """
        #version 330 core
        in vec2 uv; uniform sampler2D g_Texture0; uniform vec2 d; uniform vec4 b; out vec4 o;
        const float w[7] = float[7](0.171834, 0.156756, 0.119007, 0.075189, 0.039533, 0.017298, 0.006299);
        void main(){ vec3 c = vec3(0.0);
            if (b.w > 0.5) { for (int i = 0; i < 4; ++i) c += texture(g_Texture0, uv + d * vec2(i % 2 == 0 ? -1.0 : 1.0, i < 2 ? -1.0 : 1.0)).rgb; c *= 0.25;
                c *= clamp(max(max(c.r, c.g), c.b) - b.y, 0.0, 1.0); c = max(vec3(0.0), 2.0 * c - dot(vec3(0.2989, 0.5870, 0.1140), c)) * b.x; }
            else for (int i = -6; i <= 6; ++i) c += texture(g_Texture0, uv + d * float(i)).rgb * w[abs(i)];
            o = vec4(c, 1.0); }
        """)
    func resplandor() {
        if luz.isEmpty { luz = [target(W, H, 4), target(W, H, 8), target(W, H, 8)] }
        glUseProgram(luzProg.id); let p = luzProg
        for (i, (dst, src, d, b)) in [(luz[0], main, [1/W, 1/H], [brillo![0], brillo![1], 0, 1]), (luz[1], luz[0], [0, 8/H], [0, 0, 0, 0]), (luz[2], luz[1], [8/W, 0], [0, 0, 0, 0])].enumerated() as EnumeratedSequence<[(Target, Target, [Float], [Float])]> {
            _ = i; use(dst); bindTex(p, 0, src.tex); set(p, "d", d); set(p, "b", b); drawQuad() }
        use(main); glEnable(GLenum(GL_BLEND)); glBlendFuncSeparate(GLenum(GL_ONE), GLenum(GL_ONE), GLenum(GL_ZERO), GLenum(GL_ONE)); blit(luz[2].tex, I); glDisable(GLenum(GL_BLEND))
    }
    func blendProgram(_ mode: Int) -> Program? {   // modos de mezcla tipo Photoshop, con las fórmulas del propio programa
        let key = "mezcla\(mode)"; if let p = progCache[key] { return p.id == 0 ? nil : p }
        var seen = Set<String>(); let lib = source("common_blending.h", &seen)
        let p = raw("#version 330 core\nlayout(location=0) in vec3 p; layout(location=1) in vec2 t; uniform mat4 m; out vec2 uv; void main(){ gl_Position = m*vec4(p,1.0); uv = t; }",
            Self.header + "#define BLENDMODE \(mode)\n" + lib + "\nin vec2 uv; uniform sampler2D g_Texture0; uniform sampler2D g_Texture1; uniform float a; uniform vec2 px; out vec4 o;\nvoid main(){ vec4 c = texture(g_Texture0, uv); vec3 b = texture(g_Texture1, gl_FragCoord.xy/px).rgb; o = vec4(ApplyBlending(BLENDMODE, b, c.rgb, c.a*a), 1.0); }", optional: true)
        if p.id == 0 { warn("modo de mezcla \(mode) no soportado") }
        progCache[key] = p; return p.id == 0 ? nil : p
    }
    func present(_ w: Int, _ h: Int) {   // llena la pantalla y recorta lo que sobre
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), 0); glViewport(0, 0, GLsizei(w), GLsizei(h))
        let r = (W/H) / (Float(w)/Float(h))
        blit(main.tex, simd_float4x4(diagonal: [max(1, r), -max(1, 1/r), 1, 1]))
    }
    func save(_ path: String) {
        use(main); let w = main.w, h = main.h; var px = [UInt8](repeating: 0, count: w*h*4)
        glPixelStorei(GLenum(GL_PACK_ALIGNMENT), 1)
        glReadPixels(0, 0, GLsizei(w), GLsizei(h), GLenum(GL_RGBA), GLenum(GL_UNSIGNED_BYTE), &px)
        let im = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w*4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(d, im, nil); if !CGImageDestinationFinalize(d) { fail("no se pudo guardar \(path)") }
    }
}

// MARK: Personaje con huesos
final class Puppet {
    struct Capa { var tr: [[Float]], fps: Float, len: Int, rate: Float, blend: Float, suma: Bool, espejo: Bool }
    var pos: [SIMD3<Float>] = [], bi: [SIMD4<Int32>] = [], bw: [SIMD4<Float>] = [], uv: [SIMD2<Float>] = [], idx: [UInt16] = []
    var parent: [Int] = [], inv: [simd_float4x4] = [], rest: [simd_float4x4] = [], capas: [Capa] = []
    init?(_ b: [UInt8], _ layers: [J]) {
        var r = Reader(d: b); func mark(_ s: String) { let m = Array(s.utf8); while r.p + 9 < b.count, !(b[r.p] == m[0] && b[r.p+1] == m[1] && b[r.p+2] == m[2] && b[r.p+3] == m[3]) { r.p += 1 } }
        guard r.str().hasPrefix("MDLV") else { return nil }
        r.p = 21; _ = r.str(); let e = r.p; var wide = false; r.p = e + 4
        for p in e..<min(e + 80, b.count - 4) where b[p+1] == 0 && b[p+2] == 0x80 && b[p+3] == 1 && (b[p] == 9 || b[p] == 15) { wide = b[p] == 15; r.p = p + 4; break }
        let bytes = r.u32(), stride = wide ? 80 : 52; guard bytes > 0, bytes % stride == 0, r.p + bytes < b.count else { return nil }
        for _ in 0..<bytes/stride { pos.append([r.f32(), r.f32(), r.f32()]); if wide { r.p += 28 }   // normal y tangente
            bi.append([Int32(truncatingIfNeeded: r.u32()), Int32(truncatingIfNeeded: r.u32()), Int32(truncatingIfNeeded: r.u32()), Int32(truncatingIfNeeded: r.u32())])
            bw.append([r.f32(), r.f32(), r.f32(), r.f32()]); uv.append([r.f32(), r.f32()]) }
        let ni = r.u32() / 2; guard ni > 0, r.p + ni*2 <= b.count else { return nil }
        for _ in 0..<ni { idx.append(UInt16(r.u16())) }; if idx.contains(where: { Int($0) >= pos.count }) { return nil }
        mark("MDLS"); guard r.str().hasPrefix("MDLS") else { return }
        let end = r.u32(), bones = r.u16(); _ = r.u16(); var w: [simd_float4x4] = []
        for _ in 0..<bones { _ = r.str(); _ = r.u32(); let p = r.i32(), sz = r.u32(), at = r.p
            var c: [SIMD4<Float>] = []; for _ in 0..<4 { c.append([r.f32(), r.f32(), r.f32(), r.f32()]) }
            r.p = at + sz; _ = r.str(); let m = simd_float4x4(columns: (c[0], c[1], c[2], c[3]))
            parent.append(p); rest.append(m); w.append(p >= 0 && p < w.count ? w[p] * m : m) }
        inv = w.map { $0.inverse }; r.p = max(9, end); mark("MDLA")
        guard r.p + 9 < b.count else { return }
        _ = r.str(); _ = r.u32(); let na = r.u32(); var all: [Int: Capa] = [:]
        func header(_ p: Int) -> Bool { var q = Reader(d: b, p: p); _ = q.u32(); guard q.u32() == 0 else { return false }; _ = q.str(); return ["loop", "mirror", "single"].contains(q.str()) && !q.bad }
        for _ in 0..<min(na, 200) {
            guard let q = (r.p..<min(r.p + 400, b.count)).first(where: header) else { print("aviso: falta una animación del personaje"); break }   // entre animaciones hay relleno variable
            r.p = q; let ident = r.i32(); _ = r.i32(); _ = r.str(); let mode = r.str(), f = r.f32(), ln = r.i32(); _ = r.i32(); let nb = r.u32()
            var tr: [[Float]] = []; for _ in 0..<min(nb, 1000) { _ = r.i32(); let c = r.u32() / 4; var a: [Float] = []; a.reserveCapacity(min(c, 100000)); for _ in 0..<c where !r.bad { a.append(r.f32()) }; tr.append(a) }
            if tr.count == parent.count, ln > 0 { all[ident] = Capa(tr: tr, fps: f, len: ln, rate: 1, blend: 1, suma: false, espejo: mode == "mirror") }
        }
        for l in layers where boolean(l["visible"], true) { guard var c = all[Int(floats(l["animation"], [-1])[0])] else { continue }
            c.rate = floats(l["rate"], [1])[0]; c.blend = floats(l["blend"], [1])[0]; c.suma = boolean(l["additive"], false); capas.append(c) }
    }
    var vb: GLuint = 0, ib: GLuint = 0, va: GLuint = 0, count = 0, prog: Scene.Program?
    static let maxBones = 128
    func upload(_ s: Scene) {
        if parent.count > Self.maxBones { print("aviso: demasiados huesos, el personaje queda fijo"); capas = [] }
        var v = [Float](); v.reserveCapacity(pos.count * 13)
        for i in 0..<pos.count { v += [pos[i].x, pos[i].y, 0, uv[i].x, uv[i].y]
            for j in 0..<4 { v.append(Float(min(max(bi[i][j], 0), Int32(Self.maxBones - 1)))) }
            for j in 0..<4 { v.append(bw[i][j]) } }
        glGenVertexArrays(1, &va); glBindVertexArray(va); glGenBuffers(1, &vb); glGenBuffers(1, &ib)
        glBindBuffer(GLenum(GL_ARRAY_BUFFER), vb); glBufferData(GLenum(GL_ARRAY_BUFFER), v.count*4, v, GLenum(GL_STATIC_DRAW))
        for (i, n, o) in [(0, 3, 0), (1, 2, 12), (2, 4, 20), (3, 4, 36)] { glEnableVertexAttribArray(GLuint(i))
            glVertexAttribPointer(GLuint(i), GLint(n), GLenum(GL_FLOAT), 0, 52, UnsafeRawPointer(bitPattern: o)) }
        glBindBuffer(GLenum(GL_ELEMENT_ARRAY_BUFFER), ib); glBufferData(GLenum(GL_ELEMENT_ARRAY_BUFFER), idx.count*2, idx, GLenum(GL_STATIC_DRAW))
        count = idx.count; pos = []; uv = []; bi = []; bw = []; idx = []
        prog = s.raw("""
            #version 330 core
            layout(location=0) in vec3 p; layout(location=1) in vec2 t; layout(location=2) in vec4 bi; layout(location=3) in vec4 bw;
            uniform mat4 m; uniform mat4 bones[128]; out vec2 uv;
            void main(){ vec4 v = vec4(p, 1.0), s = vec4(0.0); for (int i = 0; i < 4; ++i) s += bones[int(bi[i])] * v * bw[i];
                float w = dot(bw, vec4(1.0)); s = w > 0.0 ? s / w : v; gl_Position = m * vec4(s.xy, 0.0, 1.0); uv = t; }
            """, """
            #version 330 core
            in vec2 uv; uniform sampler2D g_Texture0; uniform vec4 tint; out vec4 o; void main(){ o = texture(g_Texture0, uv) * tint; }
            """)
        glBindVertexArray(s.vao)
    }
    func skin(_ t: Float) -> [simd_float4x4] {
        var out = [simd_float4x4](repeating: matrix_identity_float4x4, count: Self.maxBones)
        if capas.isEmpty || parent.count > Self.maxBones { return out }
        func pose(_ q: UnsafeBufferPointer<Float>, _ i: Int, _ a: Float) -> simd_float4x4 {
            func v(_ k: Int) -> Float { q[i+k] * (1-a) + q[i+9+k] * a }
            let r = simd_quatf(angle: v(5), axis: [0,0,1]) * simd_quatf(angle: v(4), axis: [0,1,0]) * simd_quatf(angle: v(3), axis: [1,0,0])
            var m = simd_float4x4(r) * simd_float4x4(diagonal: [v(6), v(7), v(8), 1]); m.columns.3 = [v(0), v(1), v(2), 1]; return m }
        let when = capas.map { c -> (Int, Float) in let L = Float(c.len); var f = fmod(t * c.fps * c.rate, c.espejo ? 2*L : L); if f > L { f = 2*L - f }; let i = min(Int(f), c.len - 1); return (i*9, f - Float(i)) }
        var w: [simd_float4x4] = []; w.reserveCapacity(parent.count)
        for (b, p) in parent.enumerated() {
            var m = rest[b]
            for (c, (i, a)) in zip(capas, when) where c.tr[b].count >= i + 18 { c.tr[b].withUnsafeBufferPointer { q in
                let x = pose(q, i, a); m = c.suma ? m + c.blend * (x - pose(q, 0, 0)) : c.blend >= 1 ? x : (1 - c.blend) * m + c.blend * x } }
            w.append(p >= 0 && p < w.count ? w[p] * m : m); out[b] = w[b] * inv[b] }
        return out
    }
    func draw(_ s: Scene, _ tex: Tex, _ m: simd_float4x4, _ alpha: Float, _ t: Float) {
        if prog == nil { upload(s) }
        guard let p = prog else { return }
        glUseProgram(p.id); s.bindTex(p, 0, tex); s.setMatrix(p, "m", m); s.set(p, "tint", [1, 1, 1, alpha])
        skin(t).withUnsafeBytes { glUniformMatrix4fv(s.loc(p, "bones"), GLsizei(Self.maxBones), 0, $0.bindMemory(to: Float.self).baseAddress) }
        glBindVertexArray(va); glDrawElements(GLenum(GL_TRIANGLES), GLsizei(count), GLenum(GL_UNSIGNED_SHORT), nil); glBindVertexArray(s.vao)
    }
}

// MARK: Partículas (turbulencia aproximada)
final class Particles {
    struct P { var pos = SIMD3<Float>(), vel = SIMD3<Float>(), color = SIMD3<Float>(1,1,1), size: Float = 20, rot: Float = 0, av: Float = 0, age: Float = 0, life: Float = 1, a: Float = 1, seed: Float = 0, id = 0, host = 0 }
    struct Em { var j: J, acc: Float, inst: Float, rate: Float }
    struct Host { var pos: SIMD3<Float>, acc: [Float], alive: Bool }
    var live: [P] = [], now: Float, ems: [Em] = [], ini: [String: J] = [:], ops: [String: J] = [:], attract: [J] = [], maxc = 0, randomFrame = false, seq: Float = 1
    var alpha: Float, tint: [Float]?, kSize: Float, kSpeed: Float, kLife: Float, kRate: Float, unsupported: String?
    var seed: UInt64 = 88172645463325252, vbo: GLuint = 0, vao: GLuint = 0, prog: Scene.Program?, count = 0
    var rope = false, trail: (len: Float, max: Float, min: Float)?, cps: [Int: J] = [:], mouse = SIMD3<Float>()
    // sistemas secundarios: van con el principal (static) o detrás de cada una de sus partículas (eventfollow)
    var children: [Particles] = [], follow = false, prob: Float = 1, off = SIMD3<Float>(), scale = SIMD3<Float>(1,1,1), hosts: [Int: Host] = [:], tex = Tex(), additive = false
    func rnd() -> Float { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; return Float(seed % 1_000_000) / 1_000_000 }
    init(_ j: J, _ o: J, _ s: Scene, _ depth: Int = 0) {
        func k(_ n: String) -> Float { floats(o[n], [1])[0] }
        alpha = k("alpha"); kSize = k("size"); kSpeed = k("speed"); kLife = k("lifetime"); kRate = k("rate"); now = -min(60, floats(j["starttime"], [0])[0])
        tint = o["colorn"] == nil ? nil : floats(o["colorn"], [1,1,1])
        for i in j["initializer"] as? [J] ?? [] { ini[i["name"] as? String ?? ""] = i }
        for q in j["operator"] as? [J] ?? [] { let n = q["name"] as? String ?? ""; if n == "controlpointattract" { attract.append(q) } else { ops[n] = q } }
        for c in j["controlpoint"] as? [J] ?? [] { cps[Int(floats(c["id"], [0])[0])] = c }
        maxc = Int(min(10000, max(0, floats(j["maxcount"], [16])[0] * k("count"))))
        randomFrame = j["animationmode"] as? String == "randomframe"; seq = max(0.001, floats(j["sequencemultiplier"], [1])[0])
        for e in j["emitter"] as? [J] ?? [] { let i = floats(e["instantaneous"], [0])[0]; ems.append(Em(j: e, acc: i, inst: i, rate: floats(e["rate"], [5])[0] * kRate)) }
        let rd = (j["renderer"] as? [J])?.first; let q = rd?["name"] as? String ?? "sprite"
        rope = q.hasPrefix("rope")
        if q == "spritetrail" { trail = (floats(rd?["length"], [0.05])[0], floats(rd?["maxlength"], [10])[0], floats(rd?["minlength"], [0])[0]) }
        if ems.isEmpty { unsupported = "sin emisor" }
        if let m = s.json(j["material"] as? String ?? ""), let mp = (m["passes"] as? [J])?.first, let t = (mp["textures"] as? [Any])?.first as? String { tex = s.asColor(s.texture(t)); additive = mp["blending"] as? String == "additive" }
        if tex.id == 0, unsupported == nil { unsupported = "sin textura" }
        if depth < 3 { for c in j["children"] as? [J] ?? [] {
            guard let n = c["name"] as? String, let cj = s.json(n) else { continue }
            let p = Particles(cj, o, s, depth + 1); if p.unsupported != nil { continue }
            let ty = c["type"] as? String ?? "static"; if ty == "eventspawn" || ty == "eventdeath" { s.warn("partículas secundarias por evento no soportadas") ; continue }
            p.follow = ty == "eventfollow"; p.prob = floats(c["probability"], [1])[0]; p.seed = p.seed &+ UInt64(children.count + 1) &* 7919
            let a = three(c["origin"] ?? "0 0 0", 0), z = three(c["scale"], 1); p.off = [a[0], a[1], 0]; p.scale = [z[0], z[1], 1]; children.append(p) } }
    }
    var textures: [GLuint] { (tex.anim?.ids ?? [tex.id]) + children.flatMap { $0.textures } }
    func three(_ x: Any?, _ d: Float) -> [Float] { let a = floats(x, [d]); return a.count >= 3 ? a : [a[0], a.count > 1 ? a[1] : a[0], a[0]] }
    func f1(_ n: String, _ d: Float) -> Float { guard let i = ini[n] else { return d }; let a = floats(i["min"], [0])[0], b = floats(i["max"], [1])[0]; return a + (b-a)*rnd() }
    func v3(_ n: String, zOnly: Bool = false) -> SIMD3<Float> {
        guard let i = ini[n] else { return [0,0,0] }
        func g(_ k: String) -> [Float] { let a = floats(i[k], [0]); return a.count >= 3 ? a : zOnly ? [0, 0, a[0]] : three(i[k], 0) }
        let a = g("min"), b = g("max"); return [a[0]+(b[0]-a[0])*rnd(), a[1]+(b[1]-a[1])*rnd(), a[2]+(b[2]-a[2])*rnd()] }
    func point(_ i: Int) -> SIMD3<Float> { guard let c = cps[i] else { return [0,0,0] }   // marca 1: sigue al cursor
        let o = three(c["offset"] ?? "0 0 0", 0), v = SIMD3(o[0], o[1], 0); return Int(floats(c["flags"], [0])[0]) & 1 != 0 ? mouse + v : v }
    func spawn(_ e: J, host: Int = 0) {
        var p = P(); let d = three(e["directions"], 1), o = three(e["origin"] ?? "0 0 0", 0), c = point(Int(floats(e["controlpoint"], [0])[0]))
        if e["name"] as? String == "boxrandom" { let m = three(e["distancemax"], 256)
            p.pos = c + [o[0] + (rnd()*2-1)*m[0], o[1] + (rnd()*2-1)*m[1], 0] }
        else { let r0 = floats(e["distancemin"], [0])[0], r1 = floats(e["distancemax"], [256])[0], an = rnd()*2 * .pi
            let h = rnd()*2-1, q = (1 - h*h).squareRoot(), ds = r0 + (r1-r0)*cbrt(rnd()), u: SIMD3<Float> = [cos(an)*q*d[0], sin(an)*q*d[1], 0]   // uniforme en la esfera
            let s0 = floats(e["speedmin"], [0])[0], s1 = floats(e["speedmax"], [0])[0]
            p.pos = c + [o[0], o[1], 0] + u*ds; p.vel = u * (s0 + (s1-s0)*rnd()) }
        p.vel = (p.vel + v3("velocityrandom")) * kSpeed
        if let t = ini["turbulentvelocityrandom"] { let a = floats(t["speedmin"], [100])[0], b = floats(t["speedmax"], [250])[0], v = a+(b-a)*rnd(), an = (rnd()-0.5) * floats(t["scale"], [1])[0] * .pi
            let f = three(t["forward"] ?? "0 1 0", 0); p.vel += SIMD3(f[0]*cos(an)-f[1]*sin(an), f[0]*sin(an)+f[1]*cos(an), 0) * v * kSpeed }
        if let t = tint, t.count >= 3 { p.color = [t[0], t[1], t[2]] } else if let i = ini["colorrandom"] { let a = three(i["min"], 255), b = three(i["max"], 255), r = rnd()
            p.color = SIMD3(a[0]+(b[0]-a[0])*r, a[1]+(b[1]-a[1])*r, a[2]+(b[2]-a[2])*r) / 255 }
        p.size = f1("sizerandom", 20) * kSize; p.life = max(0.05, f1("lifetimerandom", 1) * kLife); p.a = f1("alpharandom", 1); p.seed = rnd()
        count += 1; p.id = count; p.host = host
        p.rot = v3("rotationrandom", zOnly: true).z; p.av = v3("angularvelocityrandom", zOnly: true).z; live.append(p)
    }
    func advance(to t: Float) { while now < t { step(1/30) } }
    func step(_ dt: Float) {
        let mv = ops["movement"], g = three(mv?["gravity"] ?? "0 0 0", 0), drag = floats(mv?["drag"], [0])[0], tb = ops["turbulence"], ts = floats(tb?["speedmax"], [100])[0], tm = three(tb?["mask"] ?? "1 1 0", 1)
        let at = attract.map { a -> (SIMD3<Float>, Float, Float) in (point(Int(floats(a["controlpoint"], [0])[0])), floats(a["scale"], [512])[0], floats(a["threshold"], [512])[0]) }
        now += dt
        for i in live.indices { live[i].age += dt; let q = live[i].seed * 40
            live[i].vel += SIMD3(g[0], g[1], 0) * dt * kSpeed; live[i].vel *= max(0, 1 - drag*dt)
            if tb != nil { live[i].vel += SIMD3(sin(now*0.9 + q) * tm[0], cos(now*0.7 + q*1.7) * tm[1], 0) * ts * 0.3 * dt }
            for (c, z, lim) in at { let d = c - live[i].pos, n = simd_length(d); if n > 1, n < lim { live[i].vel += d/n * z * dt } }
            if mv != nil { live[i].pos += live[i].vel * dt }
            live[i].rot += live[i].av * dt }
        live.removeAll { $0.age >= $0.life }
        if follow {
            var n: [Int: Int] = [:]; for p in live { n[p.host, default: 0] += 1 }
            for (h, x) in hosts { var x = x; if !x.alive { if n[h] == nil { hosts[h] = nil }; continue }
                for i in ems.indices { x.acc[i] += ems[i].rate * dt; while x.acc[i] >= 1 { x.acc[i] -= 1; if n[h, default: 0] < maxc { n[h, default: 0] += 1; spawn(ems[i].j, host: h) } } }
                hosts[h] = x }
        } else {
            for i in ems.indices { ems[i].acc += ems[i].rate * dt
                while ems[i].acc >= 1 { ems[i].acc -= 1; if live.count < maxc { spawn(ems[i].j) } } } }
        for c in children { c.mouse = mouse
            if c.follow {
                for h in c.hosts.keys { c.hosts[h]!.alive = false }
                for p in live { if c.hosts[p.id] != nil { c.hosts[p.id]!.pos = p.pos; c.hosts[p.id]!.alive = true }
                    else if p.age < dt*0.5 || c.now <= -59, c.rnd() < c.prob { c.hosts[p.id] = Host(pos: p.pos, acc: c.ems.map { $0.inst }, alive: true) } } }
            c.step(dt) }
    }
    func draw(_ s: Scene, _ m: simd_float4x4) {
        glBlendFuncSeparate(GLenum(GL_SRC_ALPHA), GLenum(additive ? GL_ONE : GL_ONE_MINUS_SRC_ALPHA), GLenum(GL_ZERO), GLenum(GL_ONE))
        own(s, m); for c in children { c.draw(s, m) } }
    func own(_ s: Scene, _ m: simd_float4x4) {
        if prog == nil {
            prog = s.raw("#version 330 core\nlayout(location=0) in vec2 p; layout(location=1) in vec2 t; layout(location=2) in vec4 c; uniform mat4 m; out vec2 uv; out vec4 k; void main(){ gl_Position = m*vec4(p,0.0,1.0); uv = t; k = c; }",
                "#version 330 core\nin vec2 uv; in vec4 k; uniform sampler2D g_Texture0; out vec4 o; void main(){ o = texture(g_Texture0, uv) * k; }")
            glGenVertexArrays(1, &vao); glBindVertexArray(vao); glGenBuffers(1, &vbo); glBindBuffer(GLenum(GL_ARRAY_BUFFER), vbo)
            for (i, n, o) in [(0, 2, 0), (1, 2, 8), (2, 4, 16)] { glEnableVertexAttribArray(GLuint(i)); glVertexAttribPointer(GLuint(i), GLint(n), GLenum(GL_FLOAT), 0, 32, UnsafeRawPointer(bitPattern: o)) }
        }
        guard let pr = prog, !live.isEmpty else { return }
        let fade = ops["alphafade"].map { (floats($0["fadeintime"], [0.5])[0], floats($0["fadeouttime"], [0.5])[0]) }
        let sc = ops["sizechange"].map { (floats($0["starttime"], [0])[0], floats($0["endtime"], [1])[0], floats($0["startvalue"], [1])[0], floats($0["endvalue"], [0])[0]) }
        func osc(_ n: String, _ lo: Float, _ hi: Float) -> (f0: Float, f1: Float, a: Float, b: Float)? { ops[n].map { o in
            (floats(o["frequencymin"], [0])[0], floats(o["frequencymax"], [5])[0], floats(o["scalemin"], [lo])[0], floats(o["scalemax"], [hi])[0]) } }
        func wave(_ o: (f0: Float, f1: Float, a: Float, b: Float), _ q: P) -> Float { o.a + (o.b-o.a) * (sin(q.age * (o.f0 + (o.f1-o.f0)*q.seed) + q.seed*20) * 0.5 + 0.5) }
        let oa = osc("oscillatealpha", 0, 1), os = osc("oscillatesize", 0.8, 1.2), op = osc("oscillateposition", 0, 10)
        let an = tex.anim, ratio = an.map { $0.size[1]/$0.size[0] } ?? tex.res[3]/tex.res[2]
        var v = [Float](); v.reserveCapacity(live.count * 48); var prev: (SIMD3<Float>, SIMD3<Float>, Float, SIMD4<Float>)?
        for (n, q) in live.enumerated() { let x = q.age/q.life; var a = q.a * alpha, z = q.size/2 * scale.x
            if let f = fade { a *= min(1, x/max(f.0, 1e-4)); if x > f.1 { a *= max(0, 1-(x-f.1)/max(1e-4, 1-f.1)) } }
            if let c = sc { let u = min(1, max(0, (x-c.0)/max(1e-4, c.1-c.0))); z *= c.2 + (c.3-c.2)*u }
            if let o = oa { a *= wave(o, q) }; if let o = os { z *= wave(o, q) }
            let sw = op.map { wave($0, q) } ?? 0, pos = q.pos*scale + off + (follow ? hosts[q.host]?.pos ?? [0,0,0] : [0,0,0]) + SIMD3(sw, sw, 0)
            if rope {   // cinta que une las partículas de la más vieja a la más nueva
                let u = Float(n) / Float(max(1, live.count - 1)), col = SIMD4(q.color, a)
                if let b = prev { let d = pos - b.0, len = simd_length(d); if len < 0.5 { continue }
                    let side = SIMD3(-d.y, d.x, 0)/len*z, s0 = b.1 == [0,0,0] ? side : b.1
                    for (c, w, uu, k) in [(b.0+s0, Float(0), b.2, b.3), (b.0-s0, 1, b.2, b.3), (pos+side, 0, u, col), (b.0-s0, 1, b.2, b.3), (pos-side, 1, u, col), (pos+side, 0, u, col)] { v += [c.x, c.y, w, uu, k.x, k.y, k.z, k.w] }
                    prev = (pos, side, u, col) } else { prev = (pos, [0,0,0], u, col) }
                continue }
            var u0: Float = 0, v0: Float = 0, uw: Float = 1, vh: Float = 1
            if let k = an { let y = x*seq, f = k.frames[min(k.frames.count-1, Int((randomFrame ? q.seed : y - floor(y)) * Float(k.frames.count)))]; u0 = f.x; v0 = f.y; uw = f.w; vh = f.h }
            var c = cos(q.rot), n = sin(q.rot), h = z*ratio
            if let t = trail { let l = simd_length(q.vel); if l > 1e-3 { c = q.vel.y/l; n = -q.vel.x/l; h *= max(t.min, min(l*t.len, t.max)) } }   // se estira hacia donde va
            for (cx, cy) in [(-1,1),(1,1),(-1,-1),(1,1),(1,-1),(-1,-1)] as [(Float, Float)] {
                v += [pos.x + c*z*cx - n*h*cy, pos.y + n*z*cx + c*h*cy, u0 + (cx+1)/2*uw, v0 + (1-cy)/2*vh, q.color.x, q.color.y, q.color.z, a] } }
        if v.isEmpty { return }
        glUseProgram(pr.id); s.bindTex(pr, 0, tex); s.setMatrix(pr, "m", m); glBindVertexArray(vao); glBindBuffer(GLenum(GL_ARRAY_BUFFER), vbo)
        glBufferData(GLenum(GL_ARRAY_BUFFER), v.count*4, v, GLenum(GL_STREAM_DRAW)); glDrawArrays(GLenum(GL_TRIANGLES), 0, GLsizei(v.count/8)); glBindVertexArray(s.vao)
    }
}

// MARK: Reparación de shaders
// El compilador original (HLSL) convierte tipos solo; el de macOS no. Cuando una línea falla, se reescribe
// con funciones que hacen esa misma conversión: "vec2 a = b * c" -> "vec2 a = we_as(vec2(0), we_mul(b, c))".
struct Arreglo {
    static let tipos = ["float", "int", "uint", "bool", "vec2", "vec3", "vec4"]
    static let lib: String = {
        var o = ""; func n(_ t: String) -> Int { t.hasPrefix("vec") ? Int(t.dropFirst(3))! : 1 }
        for d in tipos { for x in tipos {
            let e: String
            if n(d) == 1 { e = "\(d)(\(n(x) == 1 ? "x" : "x.x"))" } else if n(x) == 1 { e = "\(d)(float(x))" }
            else { e = n(x) >= n(d) ? "x.\("xyzw".prefix(n(d)))" : "\(d)(x\(String(repeating: ", 0.0", count: n(d) - n(x))))" }
            o += "\(d) we_as(\(d) t, \(x) x) { return \(e); }\n" } }
        for (f, op) in [("we_add", "+"), ("we_sub", "-"), ("we_mul", "*"), ("we_div", "/"), ("we_mod", "%")] {
            for a in tipos { for b in tipos {
                let ints = ["int", "uint"], isInt = ints.contains(a) && ints.contains(b)
                let m = n(a) == 1 ? n(b) : n(b) == 1 ? n(a) : min(n(a), n(b))
                let r = isInt ? (a == "int" && b == "int" ? "int" : "uint") : m == 1 ? "float" : "vec\(m)"
                func c(_ t: String, _ v: String) -> String { isInt ? "\(r)(\(v))" : n(t) == 1 ? (m == 1 ? "float(\(v))" : "vec\(m)(float(\(v)))") : "\(v).\("xyzw".prefix(m))" }
                let x = c(a, "a"), y = c(b, "b")
                o += "\(r) \(f)(\(a) a, \(b) b) { return \(op == "%" && !isInt ? "\(x) - \(y) * trunc(\(x) / \(y))" : "\(x) \(op) \(y)"); }\n" } } }
        for k in 2...4 { o += "vec\(k) we_mul(mat\(k) a, vec\(k) b) { return a * b; } vec\(k) we_mul(vec\(k) a, mat\(k) b) { return a * b; } mat\(k) we_mul(mat\(k) a, mat\(k) b) { return a * b; }\n" }
        return o
    }()
    var t: [String] = [], p = 0, ok = true
    static let re = try! NSRegularExpression(pattern: #"[A-Za-z_]\w*|(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?[fFuU]?|<<=|>>=|<<|>>|<=|>=|==|!=|&&|\|\||\+\+|--|[-+*/%&|^]=|\S"#)
    static func tokens(_ s: String) -> [String] { let n = s as NSString
        return re.matches(in: s, range: NSRange(location: 0, length: n.length)).map { n.substring(with: $0.range) } }
    static let prec = ["||": 1, "^^": 2, "&&": 3, "|": 4, "^": 5, "&": 6, "==": 7, "!=": 7, "<": 8, ">": 8, "<=": 8, ">=": 8, "<<": 9, ">>": 9, "+": 10, "-": 10, "*": 11, "/": 11, "%": 11]
    static let fn = ["+": "we_add", "-": "we_sub", "*": "we_mul", "/": "we_div", "%": "we_mod"]
    var cur: String { p < t.count ? t[p] : "" }
    mutating func eat(_ s: String) { if cur == s { p += 1 } else { ok = false } }
    mutating func expr() -> String {
        let c = bin(1); guard cur == "?" else { return c }
        p += 1; let a = expr(); eat(":"); return "(\(c) ? \(a) : \(expr()))" }
    mutating func bin(_ m: Int) -> String {
        var l = unary()
        while ok, let q = Self.prec[cur], q >= m { let o = cur; p += 1; let r = bin(q + 1); l = Self.fn[o].map { "\($0)(\(l), \(r))" } ?? "(\(l) \(o) \(r))" }
        return l }
    mutating func unary() -> String {
        if ["-", "+", "!", "~", "++", "--"].contains(cur) { let o = cur; p += 1; return "(\(o)\(unary()))" }
        var s = ""
        if cur == "(" { p += 1; s = "(\(expr()))"; eat(")") }
        else if let f = cur.first, f.isLetter || f.isNumber || f == "_" || f == "." { s = cur; p += 1 } else { ok = false; return "" }
        while ok { switch cur {
            case "(": p += 1; var a: [String] = []; while ok, cur != ")", p < t.count { a.append(expr()); if cur == "," { p += 1 } }; eat(")"); s += "(\(a.joined(separator: ", ")))"
            case "[": p += 1; s += "[\(expr())]"; eat("]")
            case ".": p += 1; s += ".\(cur)"; p += 1
            case "++", "--": s += cur; p += 1
            default: return s } }
        return s }
    /// Reescribe una sentencia completa (sin el punto y coma). nil si no sabe cómo.
    static func sentencia(_ s: String) -> String? {
        var a = Arreglo(); a.t = tokens(s)
        guard !a.t.isEmpty else { return nil }
        var pre = ""
        if a.cur == "return" { a.p += 1; let e = a.expr(); return a.ok && a.p == a.t.count ? "return \(e)" : nil }
        if a.cur == "const" { a.p += 1 }
        if tipos.contains(a.cur), a.p + 1 < a.t.count, a.t[a.p+1] != "(" {
            let ty = a.cur; a.p += 1; var d: [String] = []
            while a.ok, a.p < a.t.count { let n = a.cur; a.p += 1
                if a.cur == "=" { a.p += 1; d.append("\(n) = we_as(\(ty)(0), \(a.expr()))") } else { d.append(n) }
                if a.p < a.t.count { a.eat(",") } }
            return a.ok ? "\(ty) " + d.joined(separator: ", ") : nil
        }
        let l = a.unary(), o = a.cur; a.p += 1; pre = l
        guard a.ok, o.hasSuffix("="), o.count <= 2, !["==", "!=", "<=", ">="].contains(o) else { return nil }
        let e = a.expr(); guard a.ok, a.p == a.t.count else { return nil }
        let v = o == "=" ? e : fn[String(o.prefix(1))].map { "\($0)(\(pre), \(e))" }
        return v.map { "\(pre) = we_as(\(pre), \($0))" }
    }
    static func sinComentarios(_ s: String) -> String {
        s.replacingOccurrences(of: #"//[^\n]*"#, with: "", options: .regularExpression) }
    /// Cambia la sentencia que contiene la línea n (contando desde 1).
    static func linea(_ src: String, _ n: Int) -> String? {
        let ls = src.components(separatedBy: "\n"); guard n > 0, n <= ls.count else { return nil }
        let u = Array(src.utf16), start = ls[..<(n-1)].reduce(0) { $0 + $1.utf16.count + 1 }, end = start + ls[n-1].utf16.count
        let stop = Set(";{}".utf16), nl = UInt16(10), po = UInt16(40), pc = UInt16(41)
        var i = start
        while i > 0, !stop.contains(u[i-1]) { if u[i-1] == nl, u[i] == 35 { break }; i -= 1 }   // la sentencia puede empezar antes
        while i < end {
            var j = i, d = 0; while j < u.count, !(stop.contains(u[j]) && d <= 0) { if u[j] == po { d += 1 }; if u[j] == pc { d -= 1 }; if d < 0 { break }; j += 1 
                if d > 0, j < u.count, u[j] == 59 { break } }
            if j > start {
                var s = String(decoding: u[i..<j], as: UTF16.self), skip = ""
                while let r = s.range(of: #"^\s*(#[^\n]*\n|else\b|for\s*\()"#, options: .regularExpression) { skip += s[r]; s = String(s[r.upperBound...]) }
                if !s.contains("#"), !s.contains("we_as("), let x = sentencia(s) {
                    return String(decoding: u[..<i], as: UTF16.self) + skip + x + String(repeating: "\n", count: s.components(separatedBy: "\n").count - 1) + String(decoding: u[j...], as: UTF16.self) }
            }
            i = j + 1
        }
        return nil
    }
}

// MARK: Valores animados por fotogramas clave
final class Curva {
    var k: [(f: Float, v: Float)] = [], fps: Float = 30, len: Float = 1, modo = "loop"
    init?(_ x: Any?) {   // si además tiene script, depende de un evento (música) y se queda en su valor fijo
        guard let d = x as? J, d["script"] == nil, let a = d["animation"] as? J, let c = a["c0"] as? [J], !c.isEmpty, a["c1"] == nil else { return nil }
        k = c.map { (floats($0["frame"], [0])[0], floats($0["value"], [0])[0]) }; let o = a["options"] as? J ?? [:]
        fps = floats(o["fps"], [30])[0]; len = max(1, floats(o["length"], [1])[0]); modo = o["mode"] as? String ?? "loop"
    }
    func at(_ t: Float) -> Float {
        var f = t * fps; if modo == "single" { f = min(f, len) } else if modo == "mirror" { f = fmod(f, 2*len); if f > len { f = 2*len - f } } else { f = fmod(f, len) }
        guard let i = k.firstIndex(where: { $0.f > f }) else { return k.last!.v }
        if i == 0 { return k[0].v }
        let a = k[i-1], b = k[i], x = (f - a.f) / max(1e-4, b.f - a.f); return a.v + (b.v - a.v) * x*x*(3 - 2*x) }
}

// MARK: Texturas que son un video
final class Video {
    let asset: AVURLAsset, dur: Float; var rd: AVAssetReader?, out: AVAssetReaderTrackOutput?, next: CMSampleBuffer?, base: Float = 0, id: GLuint
    init?(_ mp4: [UInt8], _ id: GLuint) {
        var h: UInt64 = 5381; for c in mp4 { h = h &* 33 ^ UInt64(c) }   // según el contenido, para no repetir copias
        let u = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fondo-animado-\(h)-\(mp4.count).mp4")
        if (try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? Int) != mp4.count { guard (try? Data(mp4).write(to: u, options: .atomic)) != nil else { return nil } }
        self.id = id; asset = AVURLAsset(url: u); dur = Float(asset.duration.seconds); guard dur > 0, abrir() else { return nil } }
    func abrir() -> Bool {
        rd?.cancelReading()
        guard let t = asset.tracks(withMediaType: .video).first, let r = try? AVAssetReader(asset: asset) else { return false }
        let o = AVAssetReaderTrackOutput(track: t, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]); o.alwaysCopiesSampleData = false
        r.add(o); guard r.startReading() else { return false }; rd = r; out = o; next = o.copyNextSampleBuffer(); return next != nil }
    func advance(_ t: Float) -> Bool {   // true si cambió la imagen
        if t - base >= dur { base = t - fmod(t - base, dur); if !abrir() { return false } }
        var show: CMSampleBuffer?
        while let n = next, Float(CMSampleBufferGetPresentationTimeStamp(n).seconds) <= t - base + 0.001 { show = n; next = out?.copyNextSampleBuffer() }
        guard let s = show, let b = CMSampleBufferGetImageBuffer(s) else { return false }
        CVPixelBufferLockBaseAddress(b, .readOnly); defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        glBindTexture(GLenum(GL_TEXTURE_2D), id); glPixelStorei(GLenum(GL_UNPACK_ALIGNMENT), 4); glPixelStorei(GLenum(GL_UNPACK_ROW_LENGTH), GLint(CVPixelBufferGetBytesPerRow(b)/4))
        glTexImage2D(GLenum(GL_TEXTURE_2D), 0, GL_RGB8, GLsizei(CVPixelBufferGetWidth(b)), GLsizei(CVPixelBufferGetHeight(b)), 0, GLenum(GL_BGRA), GLenum(GL_UNSIGNED_INT_8_8_8_8_REV), CVPixelBufferGetBaseAddress(b))
        glPixelStorei(GLenum(GL_UNPACK_ROW_LENGTH), 0); return true }
}

// MARK: Textos (relojes y fechas ejecutan su propio script)
final class Texto {
    let js: JSContext?, fijo: String, alto: Float, halign: String, valign: String, pad: Float; var font: CTFont
    var size: [Float] = [1, 1], ultimo: String?, segundo = -1, tex = Tex(), musica = false, k: Float, error: String?
    static let base = """
        var shared = {}, input = {cursorWorldPosition:{x:0,y:0,z:0}}, console = {log:function(){}};
        function Vec2(x,y){this.x=x||0;this.y=y===undefined?this.x:y} function Vec3(x,y,z){this.x=x||0;this.y=y===undefined?this.x:y;this.z=z===undefined?this.x:z}
        Vec2.prototype.copy=function(){return new Vec2(this.x,this.y)}; Vec3.prototype.copy=function(){return new Vec3(this.x,this.y,this.z)};
        [Vec2,Vec3].forEach(function(V){ [['add',function(a,b){return a+b}],['subtract',function(a,b){return a-b}],['multiply',function(a,b){return a*b}],['divide',function(a,b){return a/b}]].forEach(function(m){
            V.prototype[m[0]] = function(o){ var r = this.copy(); for (var k in r) if (r.hasOwnProperty(k)) r[k] = m[1](this[k], typeof o === 'number' ? o : o[k]); return r } }) });
        var engine = {runtime:0, frametime:1/30, timeOfDay:0, AUDIO_RESOLUTION_16:16, AUDIO_RESOLUTION_32:32, AUDIO_RESOLUTION_64:64, userProperties:{}, isDesktopDevice:function(){return true},
            registerAudioBuffers:function(n){var z=function(){var a=[];for(var i=0;i<n;i++)a.push(0);return a};return {left:z(),right:z(),average:z()}}, setTimeout:function(){}, setInterval:function(){}};
        var thisLayer = {}, thisObject = thisLayer, thisScene = {getLayer:function(){return thisLayer}};
        function createScriptProperties(){ var v = {}; var b = {finish:function(){ for (var k in __props) v[k] = __props[k]; return v }};
            ['Checkbox','Slider','Text','Combo','Color','File','Directory'].forEach(function(n){ b['add'+n] = function(o){ v[o.name] = o.value !== undefined ? o.value : (o.options && o.options.length ? o.options[0].value : undefined); return b } }); return b }
        """
    init(_ o: J, _ s: Scene) {
        k = s.k; let t = o["text"], src = (t as? J)?["script"] as? String
        fijo = (val(t) as? String) ?? ""; halign = o["horizontalalign"] as? String ?? "center"; valign = o["verticalalign"] as? String ?? "center"
        alto = max(1, floats(o["pointsize"], [32])[0] * 300 / 72); pad = max(0, floats(o["padding"], [0])[0])
        let f = o["font"] as? String ?? "systemfont_arial"; var g: CTFont?
        if f.hasPrefix("systemfont_") { g = CTFontCreateWithName(f.dropFirst(11).replacingOccurrences(of: "_", with: " ").capitalized as CFString, CGFloat(alto*k), nil) }
        else if let d = s.data(f), let x = CTFontManagerCreateFontDescriptorFromData(d as CFData) { g = CTFontCreateWithFontDescriptor(x, CGFloat(alto*k), nil) }
        else { s.warn("falta la letra \(f)") }
        font = g ?? CTFontCreateWithName("Arial" as CFString, CGFloat(alto*k), nil)
        if let src = src, let c = JSContext() {
            var fallo: String?; c.exceptionHandler = { _, e in fallo = e?.toString() }
            var props: J = [:]; for (n, v) in (t as? J)?["scriptproperties"] as? J ?? [:] { props[n] = val(v) }
            c.setObject(props, forKeyedSubscript: "__props" as NSString); c.evaluateScript(Self.base)
            musica = src.contains("mediaPropertiesChanged")
            c.evaluateScript(Self.limpio(src))
            if fallo == nil { c.objectForKeyedSubscript("init").flatMap { $0.isUndefined ? nil : $0 }?.call(withArguments: [fijo]) }
            js = c; error = fallo
        } else { js = nil }
        // el lienzo queda fijo con un margen, porque el texto cambia de ancho
        let now = actual(), m = medir(lineas(now.isEmpty ? fijo : now)); size = [m.w/k * 1.25 + 2*pad, m.h/k + 2*pad]
        tex.res = [size[0], size[1], size[0], size[1]]; glGenTextures(1, &tex.id)
    }
    static func limpio(_ s: String) -> String { s.replacingOccurrences(of: #"(?m)^\s*import\s.*$"#, with: "", options: .regularExpression).replacingOccurrences(of: #"\bexport\s+(default\s+)?(?=(let|var|const|function|class|async)\b)"#, with: "", options: .regularExpression) }
    /// Los valores que reaccionan a la música se calculan una vez, como si hubiera silencio.
    static func silencio(_ x: Any, _ key: String = "") -> Any {
        if let a = x as? [Any] { return a.map { silencio($0, key) } }
        guard var d = x as? J else { return x }
        if let src = d["script"] as? String, src.contains("registerAudioBuffers"), key != "visible", key != "text", let v = d["value"], let c = JSContext() {
            var ok = true; c.exceptionHandler = { _, _ in ok = false }
            var p: J = [:]; for (n, q) in d["scriptproperties"] as? J ?? [:] { p[n] = val(q) }
            c.setObject(p, forKeyedSubscript: "__props" as NSString); c.evaluateScript(base); c.evaluateScript(limpio(src))
            let f = floats(v, [0]); c.evaluateScript("var __v = \(v is String ? "new Vec\(f.count > 2 ? 3 : 2)(\(f.map { "\($0)" }.joined(separator: ",")))" : "\(f[0])"); if (typeof init === 'function') { var __i = init(__v); if (__i !== undefined) __v = __i }; var __r = update(__v)")
            if ok, let r = c.evaluateScript("typeof __r === 'number' ? '' + __r : [__r.x, __r.y, __r.z].filter(function(a){return a !== undefined}).join(' ')")?.toString(), ok, !r.isEmpty, !r.contains("NaN") {
                if v is String { d["value"] = r } else if let n = Float(r) { d["value"] = NSNumber(value: n) } }
            d["script"] = nil; return d
        }
        for (k, v) in d { d[k] = silencio(v, k) }
        return d }
    func actual() -> String {
        guard let c = js, let u = c.objectForKeyedSubscript("update"), !u.isUndefined else { return fijo }
        var fallo: String?; c.exceptionHandler = { _, e in fallo = e?.toString() }
        guard let r = u.call(withArguments: [ultimo ?? fijo]), fallo == nil else { error = fallo; return fijo }
        return r.isUndefined || r.isNull ? (ultimo ?? fijo) : r.toString() }
    func lineas(_ s: String) -> [CTLine] { s.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n").map {
        CTLineCreateWithAttributedString(NSAttributedString(string: $0, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)])) } }
    func medir(_ l: [CTLine]) -> (w: Float, h: Float, linea: Float) {
        let h = Float(CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font))
        return (max(1, l.map { Float(CTLineGetTypographicBounds($0, nil, nil, nil)) }.max() ?? 1), h * Float(max(1, l.count)), h) }
    func refresh() -> Bool {   // true si cambió
        let s = Int(Date().timeIntervalSince1970); if s == segundo { return false }; segundo = s
        let n = actual(); if n == ultimo { return false }; ultimo = n
        let w = max(1, Int(size[0]*k)), h = max(1, Int(size[1]*k)), row = (w + 3) & ~3
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: row, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
        let l = lineas(n), m = medir(l), p = pad*k, dw = Float(w) - 2*p, z = min(1, dw/m.w, (Float(h) - 2*p + 1)/m.h)
        c.setAllowsFontSmoothing(false); c.translateBy(x: CGFloat(p), y: CGFloat(Float(h)/2)); c.scaleBy(x: CGFloat(z), y: CGFloat(z))
        for (i, x) in l.enumerated() { let a = Float(CTLineGetTypographicBounds(x, nil, nil, nil)), free = dw/z - a
            c.textPosition = CGPoint(x: CGFloat(halign == "left" ? 0 : halign == "right" ? free : free/2), y: CGFloat(m.h/2 - m.linea*Float(i)) - CTFontGetAscent(font)); CTLineDraw(x, c) }
        glBindTexture(GLenum(GL_TEXTURE_2D), tex.id); let T = GLenum(GL_TEXTURE_2D); glPixelStorei(GLenum(GL_UNPACK_ALIGNMENT), 4)
        glTexImage2D(T, 0, GL_R8, GLsizei(w), GLsizei(h), 0, GLenum(GL_RED), GLenum(GL_UNSIGNED_BYTE), c.data)
        for (a, v) in [(GL_TEXTURE_MIN_FILTER, GL_LINEAR), (GL_TEXTURE_MAG_FILTER, GL_LINEAR), (GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE), (GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE)] { glTexParameteri(T, GLenum(a), v) }
        glTexParameteriv(T, GLenum(GL_TEXTURE_SWIZZLE_RGBA), [GL_ONE, GL_ONE, GL_ONE, GL_RED]); return true }
}

// MARK: Programa
// Sin esto, macOS conserva cientos de MB ya liberados tras cargar las texturas. Solo se lee al arrancar.
if getenv("MallocLargeCache") == nil, let exe = Bundle.main.executablePath {
    setenv("MallocLargeCache", "0", 1); execv(exe, CommandLine.unsafeArgv)
}
var args = CommandLine.arguments
func option(_ n: String, _ d: Float) -> Float {
    guard let i = args.firstIndex(of: n), i + 1 < args.count, let v = Float(args[i+1]) else { return d }
    args.removeSubrange(i...i+1); return v }
let fps = min(60, max(5, option("--fps", 30))), escala = min(1, max(0.25, option("--escala", 1)))
guard args.count >= 3 else { fail("Uso: escena CARPETA_ESCENA CARPETA_ASSETS [--png PREFIJO t1 t2 …]") }
let attrs: [NSOpenGLPixelFormatAttribute] = [UInt32(NSOpenGLPFAOpenGLProfile), UInt32(NSOpenGLProfileVersion4_1Core), UInt32(NSOpenGLPFAAccelerated), UInt32(NSOpenGLPFADoubleBuffer), UInt32(NSOpenGLPFAColorSize), 24, 0]
guard let pf = NSOpenGLPixelFormat(attributes: attrs), let ctx = NSOpenGLContext(format: pf, share: nil) else { fail("sin OpenGL") }
ctx.makeCurrentContext()

if args.count > 4, args[3] == "--png" {
    let s = Scene(dir: args[1], assets: args[2], pixelWidth: 1920)
    for t in args.dropFirst(5) { let a = Date(); s.render(Float(t)!); glFinish(); print("t=\(t): \(Int(Date().timeIntervalSince(a)*1000)) ms, error GL \(glGetError())"); s.save("\(args[4])\(t).png") }
    exit(0)
}
if args.count > 3, args[3] == "--medir" {
    let s = Scene(dir: args[1], assets: args[2], pixelWidth: Int(2560 * escala)); for i in 0..<30 { s.render(Float(i)/30) }; glFinish()
    let n = 300, c0 = clock(), a = Date(); for i in 0..<n { s.render(1 + Float(i)/30); glFinish() }
    print(String(format: "por cuadro: %.2f ms en total, %.2f ms de CPU", Date().timeIntervalSince(a)*1000/Double(n), Double(clock()-c0)/Double(CLOCKS_PER_SEC)*1000/Double(n))); exit(0)
}
MainActor.assumeIsolated {
    let app = NSApplication.shared; app.setActivationPolicy(.accessory)
    guard let screen = NSScreen.main else { fail("sin pantalla") }
    let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
    w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow))); w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
    w.ignoresMouseEvents = true; w.backgroundColor = .black; w.hasShadow = false
    let v = NSView(frame: NSRect(origin: .zero, size: screen.frame.size)); v.wantsBestResolutionOpenGLSurface = true
    w.contentView = v; w.setFrame(screen.frame, display: true); w.orderFront(nil); ctx.view = v; ctx.update()
    var one: GLint = 1; ctx.setValues(&one, for: .swapInterval)
    let px = v.convertToBacking(v.bounds).size
    let s = Scene(dir: args[1], assets: args[2], pixelWidth: Int(Float(px.width) * escala))
    print("ventana \(w.windowNumber) \(px)")
    var t: Float = 0, n = 0
    Timer.scheduledTimer(withTimeInterval: Double(1/fps), repeats: true) { _ in MainActor.assumeIsolated {
        guard w.occlusionState.contains(.visible) else { return }   // en pausa si está tapado
        let m = NSEvent.mouseLocation, f = screen.frame; pointer = [Float((m.x-f.minX)/f.width), Float(1-(m.y-f.minY)/f.height)]
        ctx.makeCurrentContext(); t += 1/fps; n += 1
        s.render(t); s.present(Int(px.width), Int(px.height)); ctx.flushBuffer()
        if n == 150 { print("150 cuadros dibujados") }
    } }
    app.run()
}
