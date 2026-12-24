import SwiftUI
import AppKit
import CoreGraphics
import Security

// SYN 119 — Inicio. No reproduce streams para obtener logos, guía o tendencias.
struct SYNHomeChannel119: Identifiable, Hashable {
    let id: String
    let name: String
    let logo: String
    let fallback: String
}

struct SYNHomeProgram119: Sendable {
    let title: String
    let start: Date
    let end: Date
}

struct SYNHomeTrend119: Decodable, Identifiable, Sendable {
    let id: Int
    let title: String?
    let name: String?
    let original_title: String?
    let original_name: String?
    let poster_path: String?
    let backdrop_path: String?
    let overview: String?
    let release_date: String?
    let first_air_date: String?
    var year121: Int? { Int((release_date ?? first_air_date ?? "").prefix(4)) }
    var displayTitle: String { title ?? name ?? original_title ?? original_name ?? "Sin título" }
    var artwork: URL? {
        guard let path = poster_path ?? backdrop_path, path.hasPrefix("/") else { return nil }
        return URL(string: "https://image.tmdb.org/t/p/w342" + path)
    }
}

private enum SYNHomeTMDBKey119 {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.mrseivane.SYN.TMDB",
        kSecAttrAccount as String: "read-access-token"
    ]
    static func read() -> String {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
    static func save(_ value: String) throws {
        let data = Data(value.utf8)
        let changes = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            var q = query
            q[kSecValueData as String] = data
            status = SecItemAdd(q as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
}

@MainActor final class SYNHomeTrends119: ObservableObject {
    @Published private(set) var movies: [SYNHomeTrend119] = []
    @Published private(set) var series: [SYNHomeTrend119] = []
    @Published private(set) var popularMovies122: [SYNHomeTrend119] = []
    @Published private(set) var popularSeries122: [SYNHomeTrend119] = []
    @Published private(set) var updated: Date?
    @Published private(set) var busy = false
    @Published private(set) var message = ""
    @Published private(set) var revision = 0
    @Published private(set) var configured = false
    private var token = ""

    init() {
        token = SYNHomeTMDBKey119.read()
        configured = !token.isEmpty
    }
    func configure(_ value: String) throws {
        let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        try SYNHomeTMDBKey119.save(cleaned)
        token = cleaned
        configured = true
        updated = nil
        message = ""
        movies = []; series = []; popularMovies122 = []; popularSeries122 = []
        revision += 1
        busy = false
    }
    private struct ResultPage: Decodable, Sendable {
        let results: [SYNHomeTrend119]
        let page: Int?
        let total_pages: Int?
    }
    private nonisolated static func fetchPage122(_ kind: String, token: String, weekly: Bool, page: Int) async throws -> ResultPage {
        let endpoint = weekly ? "trending/\(kind)/week" : "\(kind)/popular"
        var components = URLComponents(string: "https://api.themoviedb.org/3/" + endpoint)!
        components.queryItems = [URLQueryItem(name: "language", value: "es-ES"),
                                 URLQueryItem(name: "page", value: String(page))]
        var request = URLRequest(url: components.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            throw NSError(domain: "SYN TMDB", code: code, userInfo: [NSLocalizedDescriptionKey:
                code == 401 || code == 403 ? "Comprueba tu API Read Access Token de TMDB." : "TMDB no disponible (HTTP \(code))."])
        }
        return try JSONDecoder().decode(ResultPage.self, from: data)
    }
    private nonisolated static func fetch(_ kind: String, token: String, weekly: Bool) async throws -> [SYNHomeTrend119] {
        // Both feeds retain their own real order. Some trending implementations ignore page.
        // Detect repeated pages instead of pretending they are new results.
        var collected: [SYNHomeTrend119] = []
        var seen = Set<Int>()
        let maxPages = weekly ? 10 : 15
        for number in 1...maxPages {
            try Task.checkCancellation()
            let response: ResultPage
            do { response = try await fetchPage122(kind, token: token, weekly: weekly, page: number) }
            catch {
                if Task.isCancelled || collected.isEmpty { throw error }
                break // Preserve the valid prefix if a later page fails.
            }
            if let actual = response.page, actual != number { break }
            let ids = Set(response.results.map(\.id))
            guard !ids.subtracting(seen).isEmpty else { break }
            seen.formUnion(ids)
            collected.append(contentsOf: response.results)
            if let total = response.total_pages, number >= total { break }
            if response.results.isEmpty { break }
        }
        return collected
    }
    func refresh(force: Bool = false) async {
        guard configured, !busy else { return }
        if !force, let updated, Date().timeIntervalSince(updated) < 3600 { return }
        let currentRevision = revision
        let credential = token
        busy = true
        message = ""
        defer { if revision == currentRevision { busy = false } }
        do {
            async let a = Self.fetch("movie", token: credential, weekly: true)
            async let b = Self.fetch("tv", token: credential, weekly: true)
            async let c = Self.fetch("movie", token: credential, weekly: false)
            async let d = Self.fetch("tv", token: credential, weekly: false)
            // An unavailable fallback must not erase the working weekly feed, or vice versa.
            let (m, s, pm, ps) = await (try? a, try? b, try? c, try? d)
            guard !Task.isCancelled, revision == currentRevision else { return }
            if m == nil && s == nil && pm == nil && ps == nil {
                throw NSError(domain: "SYN TMDB", code: 122, userInfo: [NSLocalizedDescriptionKey: "No se pudo consultar TMDB. Comprueba el token y la conexión."])
            }
            if let m { movies = m }
            if let s { series = s }
            if let pm { popularMovies122 = pm }
            if let ps { popularSeries122 = ps }
            if m == nil || s == nil || pm == nil || ps == nil { message = "Alguna lista de TMDB no está disponible" }
            updated = Date()
        } catch {
            guard !Task.isCancelled, revision == currentRevision else { return }
            message = error.localizedDescription
        }
    }
}

// SYN 122.1 — read actual sRGB bytes, not AppKit's device RGB or a pastel palette.
private struct SYNHomeRGB1221: Hashable {
    let r: Int
    let g: Int
    let b: Int
    var bucket: Int { (r / 4) << 12 | (g / 4) << 6 | (b / 4) }
    func distance(_ other: Self) -> Int {
        max(abs(r - other.r), max(abs(g - other.g), abs(b - other.b)))
    }
}

private enum SYNHomeLogoPixels1221 {
    static func background(_ bytes: [UInt8], width w: Int, height h: Int) -> SYNHomeRGB1221? {
        guard w >= 8, h >= 8, bytes.count == w * h * 4 else { return nil }
        func pixel(_ x: Int, _ y: Int) -> SYNHomeRGB1221? {
            let p = (y * w + x) * 4
            guard bytes[p + 3] >= 250 else { return nil }
            // Premultiplied RGBA: recover straight RGB for almost-opaque pixels.
            let a = Int(bytes[p + 3])
            func straight(_ v: UInt8) -> Int { min(255, (Int(v) * 255 + a / 2) / a) }
            return SYNHomeRGB1221(r: straight(bytes[p]), g: straight(bytes[p+1]), b: straight(bytes[p+2]))
        }
        // Ignore transparent margins; inspect the actual opaque artwork rectangle.
        var x0 = w, y0 = h, x1 = -1, y1 = -1
        for y in 0..<h {
            for x in 0..<w where bytes[(y*w+x)*4+3] >= 250 {
                x0 = min(x0,x); x1 = max(x1,x); y0 = min(y0,y); y1 = max(y1,y)
            }
        }
        guard x1-x0 >= 7, y1-y0 >= 7 else { return nil }
        let bw = x1-x0+1, bh = y1-y0+1
        var edges = [[SYNHomeRGB1221]](repeating: [], count: 4)
        var all: [SYNHomeRGB1221] = []
        let n = 32
        for inset in [0, max(1,min(bw,bh)/25), max(1,min(bw,bh)/10)] {
            for i in 0..<n {
                let x = x0+inset+(bw-1-2*inset)*i/(n-1)
                let y = y0+inset+(bh-1-2*inset)*i/(n-1)
                let points = [(x,y0+inset),(x,y1-inset),(x0+inset,y),(x1-inset,y)]
                for (side, point) in points.enumerated() {
                    if let p = pixel(point.0,point.1) { edges[side].append(p) }
                }
            }
        }
        for y in 0..<n {
            for x in 0..<n {
                if let p = pixel(x0+(bw-1)*x/(n-1),y0+(bh-1)*y/(n-1)) { all.append(p) }
            }
        }
        // Transparent, irregular wordmarks must not be mistaken for opaque rectangles.
        guard all.count >= n*n*70/100 else { return nil }
        let border = edges.flatMap { $0 }
        guard border.count >= n*4*3*70/100 else { return nil }
        var histogram: [Int: [SYNHomeRGB1221]] = [:]
        for p in all + border { histogram[p.bucket, default: []].append(p) }
        let candidates = histogram.values.sorted { $0.count > $1.count }.prefix(12).compactMap { group -> SYNHomeRGB1221? in
            var counts: [SYNHomeRGB1221:Int] = [:]
            for p in group { counts[p,default:0] += 1 }
            return counts.max { $0.value < $1.value }?.key
        }
        var winner: SYNHomeRGB1221? = nil
        var score = 0
        for c in candidates {
            let interior = all.filter { $0.distance(c) <= 10 }.count
            let edgeCount = border.filter { $0.distance(c) <= 10 }.count
            let sides = edges.filter { side in side.filter { $0.distance(c) <= 10 }.count >= n*3*55/100 }.count
            guard interior >= n*n*45/100, edgeCount >= n*4*3*55/100, sides >= 3 else { continue }
            let rank = interior + edgeCount*2
            if rank > score { score = rank; winner = c }
        }
        return winner
    }
    static func removeBackground(_ bytes: inout [UInt8], color c: SYNHomeRGB1221) {
        // Exact or almost-exact background pixels are transparent, so the hero
        // and logo cannot render as two differently coloured rectangles.
        for p in stride(from: 0, to: bytes.count, by: 4) {
            let a = Int(bytes[p+3])
            guard a >= 245 else { continue }
            func straight(_ v: UInt8) -> Int { min(255,(Int(v)*255+a/2)/a) }
            let rgb = SYNHomeRGB1221(r: straight(bytes[p]), g: straight(bytes[p+1]), b: straight(bytes[p+2]))
            if rgb.distance(c) <= 10 { bytes[p]=0; bytes[p+1]=0; bytes[p+2]=0; bytes[p+3]=0 }
        }
    }
}

private struct SYNHomeLogoAppearance1221 {
    let image: NSImage
    let tone: Color
    let solid: Bool

    static func make(_ original: NSImage) -> Self {
        // Convert once to standard sRGB. SwiftUI uses the same explicit sRGB
        // values for the panel; no deviceRGB conversion or colour adjustment.
        let fallback = Self(image: original, tone: SYNChannelImageStore.pillColor(original), solid: false)
        var rect = CGRect(origin: .zero, size: original.size)
        guard let source = original.cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return fallback }
        let scale = min(1.0, 1024.0 / Double(max(source.width, source.height)))
        let w = max(1, Int(Double(source.width) * scale))
        let h = max(1, Int(Double(source.height) * scale))
        let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        var bytes = [UInt8](repeating: 0, count: w*h*4)
        let rendered = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: w, height: h,
                bitsPerComponent: 8, bytesPerRow: w*4, space: space, bitmapInfo: info) else { return false }
            context.interpolationQuality = .high
            context.draw(source, in: CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)))
            return true
        }
        guard rendered, let bg = SYNHomeLogoPixels1221.background(bytes, width: w, height: h) else { return fallback }
        SYNHomeLogoPixels1221.removeBackground(&bytes, color: bg)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let cg = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: w*4, space: space, bitmapInfo: CGBitmapInfo(rawValue: info),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return fallback }
        let image = NSImage(cgImage: cg, size: original.size)
        let tone = Color(.sRGB, red: Double(bg.r)/255, green: Double(bg.g)/255, blue: Double(bg.b)/255, opacity: 1)
        return Self(image: image, tone: tone, solid: true)
    }
}

// El mismo cargador de imágenes de la lista de canales: incluye logo personalizado y fallback.
private struct SYNHomeChannelTile119: View {
    let channel: SYNHomeChannel119?
    let index: Int
    let loading: Bool
    let programmes: [SYNHomeProgram119]
    let height: CGFloat
    let onPlay: (String) -> Void
    let onTV: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @StateObject private var store = SYNChannelImageStore()
    @State private var artwork1221: SYNHomeLogoAppearance1221?
    private var tone: Color { artwork1221?.tone ?? fallbackTone }
    private var sourceKey: String { (channel?.logo ?? "") + "\u{0}" + (channel?.fallback ?? "") }
    private var fallbackTone: Color {
        guard let channel else {
            return Color(nsColor: .controlBackgroundColor).opacity(1.0 - Double(index) * 0.06)
        }
        let hash = channel.name.utf8.reduce(UInt64(0)) { ($0 &* 31) &+ UInt64($1) }
        return Color(hue: Double(hash % 360) / 360, saturation: 0.32, brightness: 0.89)
    }
    private var ink: Color {
        guard channel != nil else { return .primary }
        guard let rgb = NSColor(tone).usingColorSpace(.sRGB) else { return .black }
        func linear(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let luminance = 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
        return luminance > 0.179 ? .black : .white
    }
    private var primary: Bool { index == 0 }
    private var buttonSize: CGFloat { primary ? 52 : 42 }

    @ViewBuilder private var playControl: some View {
        let glyph = Image(systemName: channel == nil ? "arrow.right" : "play.fill")
            .font(.system(size: primary ? 21 : 16, weight: .semibold))
            .foregroundStyle(ink)
            .frame(width: buttonSize, height: buttonSize)
        if #available(macOS 26, *), !reduceTransparency {
            glyph.glassEffect(.regular.interactive(), in: .circle)
        } else {
            glyph.background(ink.opacity(0.13), in: Circle())
        }
    }

    private func programProgress(_ item: SYNHomeProgram119, now: Date) -> Double {
        min(1, max(0, now.timeIntervalSince(item.start) / max(1, item.end.timeIntervalSince(item.start))))
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let current = programmes.first { $0.start <= context.date && context.date < $0.end }
            VStack(alignment: .leading, spacing: 8) {
                Text(primary ? "VOLVER AL DIRECTO" : "RECIENTE")
                    .font(.system(size: 11, weight: .bold)).tracking(1.6)
                    .opacity(0.80)
                Spacer(minLength: 0)
                if let image = artwork1221?.image, channel != nil {
                    Image(nsImage: image)
                        .resizable().interpolation(.high).scaledToFit()
                        .frame(maxWidth: primary ? 290 : 220, maxHeight: height * 0.43, alignment: .leading)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: channel == nil ? "tv" : "play.tv")
                        .font(.system(size: primary ? 66 : 48, weight: .light))
                        .opacity(0.72)
                }
                Spacer(minLength: 0)
                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        if primary, let current, !current.title.isEmpty {
                            Text(current.title)
                                .font(.system(size: 25, weight: .bold)).lineLimit(1)
                                .minimumScaleFactor(0.75)
                            Text((channel?.name ?? "") + " · En directo")
                                .font(.system(size: 14, weight: .medium)).lineLimit(1)
                        } else {
                            Text(channel?.name ?? (loading ? "Cargando…" : "Sin historial"))
                                .font(.system(size: primary ? 23 : 18, weight: .bold)).lineLimit(1)
                            if let current, !current.title.isEmpty {
                                Text(current.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                            } else if channel != nil {
                                Text("En directo").font(.system(size: 13, weight: .medium))
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        if let channel { onPlay(channel.id) } else { onTV() }
                    } label: { playControl }
                    .buttonStyle(.plain)
                    .help(channel.map { "Reproducir " + $0.name } ?? "Abrir TV")
                }
                if let current {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(ink.opacity(0.18))
                            Capsule().fill(ink.opacity(0.80))
                                .frame(width: geo.size.width * CGFloat(programProgress(current, now: context.date)))
                        }
                    }.frame(height: 3)
                } else {
                    Color.clear.frame(height: 3)
                }
            }
            .padding(.horizontal, primary ? 25 : 19)
            .padding(.vertical, 17)
            .foregroundStyle(ink)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .background(channel == nil ? fallbackTone : tone)
        .clipped()
        .onAppear {
            store.load(channel?.logo ?? "", fallback: channel?.fallback ?? "")
        }
        .onChange(of: sourceKey) { _, _ in
            artwork1221 = nil
            store.load(channel?.logo ?? "", fallback: channel?.fallback ?? "")
        }
        .onReceive(store.$image) { image in
            artwork1221 = image.map { SYNHomeLogoAppearance1221.make($0) }
        }
    }
}

// SYN_HOME_GUIDE_125 — same six channels, fixed labels, one shared horizontal timeline.
enum SYNEPGPastel126 {
    static var tones: [Color] { [.blue, .purple, .teal, .orange, .pink, .indigo, .green, .cyan, .mint, .yellow] }
    static func fill(_ index: Int, current: Bool) -> Color {
        let palette = tones
        return palette[index % palette.count].opacity(current ? 0.40 : 0.23)
    }
}

private struct SYNHomeGuide119: View {
    let channels: [SYNHomeChannel119]
    let guide: [String: [SYNHomeProgram119]]
    let loading: Bool
    let onPlay: (String) -> Void
    let onGuide: () -> Void
    let onSchedule: (String, SYNHomeProgram119) -> Void
    private let span: TimeInterval = 26 * 3600
    private let labelWidth: CGFloat = 210
    private let rowHeight: CGFloat = 44
    private let slotWidth: CGFloat = 140
    private var timelineWidth: CGFloat { slotWidth * 52 }
    @State private var anchor = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970 / 1800) * 1800 - 7200)
    @State private var shift = 0
    @State private var focusRevision = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("Ahora en televisión").font(.system(size: 24, weight: .bold))
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                if !channels.isEmpty {
                    Button { shift -= 60; focusRevision += 1 } label: { Image(systemName: "chevron.left") }
                        .help("Una hora antes")
                    Button("Ahora") {
                        anchor = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970 / 1800) * 1800 - 7200)
                        shift = 0; focusRevision += 1
                    }.help("Centrar la hora actual")
                    Button { shift += 60; focusRevision += 1 } label: { Image(systemName: "chevron.right") }
                        .help("Una hora después")
                }
                Button(action: onGuide) { Label("Guía completa", systemImage: "arrow.up.right").font(.system(size: 13, weight: .medium)) }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
            }.controlSize(.small)
            if channels.isEmpty {
                VStack(spacing: 5) {
                    Image(systemName: "calendar").font(.title2)
                    Text(loading ? "Cargando canales…" : "Tus últimos seis canales aparecerán aquí").font(.caption)
                }.foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 90, alignment: .center)
            } else {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("CANAL").font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary).frame(height: 22, alignment: .leading)
                            ForEach(channels) { channel in
                                Button { onPlay(channel.id) } label: {
                                    HStack(spacing: 8) {
                                        SYNChannelArtworkPill(name: channel.name, source: channel.logo, fallbackSource: channel.fallback)
                                            .frame(width: 106, height: 43)
                                        Text(channel.name).font(.system(size: 12, weight: .semibold)).lineLimit(2)
                                        Spacer(minLength: 0)
                                    }.frame(width: labelWidth, height: rowHeight, alignment: .leading)
                                }.buttonStyle(.plain).help("Reproducir " + channel.name)
                            }
                        }.frame(width: labelWidth, alignment: .leading)
                        ScrollView(.horizontal) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 0) {
                                    ForEach(0..<52) { slot in
                                        Text(anchor.addingTimeInterval(Double(slot) * 1800), format: .dateTime.hour().minute())
                                            .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                                            .frame(width: slotWidth, height: 22, alignment: .leading)
                                    }
                                }
                                ForEach(channels) { channel in
                                    timeline(channel: channel, start: anchor, now: context.date)
                                        .frame(width: timelineWidth, height: rowHeight)
                                }
                            }.frame(width: timelineWidth, alignment: .leading)
                            .background(SYNMouseDragScrollBridge(
                                focusX: CGFloat(context.date.addingTimeInterval(Double(shift) * 60).timeIntervalSince(anchor) / span) * timelineWidth,
                                revision: focusRevision))
                        }.scrollIndicators(.visible)
                            .onAppear { focusRevision += 1 }
                    }
                }
                Text("Desplaza la programación · clic derecho sobre un programa para grabarlo")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
    private func timeline(channel: SYNHomeChannel119, start: Date, now: Date) -> some View {
        let end = start.addingTimeInterval(span)
        let entries = (guide[channel.id] ?? []).filter { $0.end > start && $0.start < end }
        return ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.045))
            if entries.isEmpty {
                Text(loading ? "Consultando EPG…" : "Sin programación disponible")
                    .font(.system(size: 12)).foregroundStyle(.secondary).padding(.leading, 9)
            }
            ForEach(Array(entries.enumerated()), id: \.offset) { index, item in
                let x = CGFloat(max(0, item.start.timeIntervalSince(start)) / span) * timelineWidth
                let w = CGFloat(min(span, item.end.timeIntervalSince(start)) / span) * timelineWidth - x
                if w > 2 {
                    Text(item.title.isEmpty ? "Sin título" : item.title)
                        .font(.system(size: 12, weight: .semibold)).lineLimit(2)
                        .padding(.horizontal, 7)
                        .frame(width: max(1, w - 2), height: rowHeight, alignment: .leading)
                        .background(SYNEPGPastel126.fill(index, current: item.start <= now && now < item.end), in: RoundedRectangle(cornerRadius: 4))
                        .clipped()
                        .contentShape(Rectangle())
                        .contextMenu {
                            Button { onSchedule(channel.id, item) } label: { Label("Programar grabación…", systemImage: "record.circle") }
                                .disabled(item.end <= Date() || item.end <= item.start)
                        }
                        .offset(x: x)
                        .help(item.title + " · " + item.start.formatted(date: .omitted, time: .shortened) + "–" + item.end.formatted(date: .omitted, time: .shortened))
                }
            }
            let nowX = CGFloat(now.timeIntervalSince(start) / span) * timelineWidth
            if nowX >= 0 && nowX <= timelineWidth {
                Rectangle().fill(Color.red).frame(width: 1.5).offset(x: nowX).allowsHitTesting(false)
            }
        }.clipped()
    }
}

private struct SYNHomePoster119: View {
    let item: SYNHomeTrend119
    let rank: Int
    let isSeries: Bool
    let posterWidth: CGFloat
    let globalRank: Int
    let onOpen: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    private var posterHeight: CGFloat { posterWidth * 1.5 }
    private var overlap: CGFloat { posterWidth * 0.22 }
    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 7) {
                ZStack(alignment: .bottomLeading) {
                    AsyncImage(url: item.artwork) { phase in
                        if let image = phase.image { image.resizable().scaledToFill() }
                        else {
                            ZStack {
                                LinearGradient(colors: [.indigo.opacity(0.65), .black], startPoint: .topLeading, endPoint: .bottomTrailing)
                                Image(systemName: isSeries ? "tv" : "film").foregroundStyle(.white.opacity(0.75)).font(.largeTitle)
                            }
                        }
                    }
                    .frame(width: posterWidth, height: posterHeight).clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(hovering ? 0.35 : 0.08), lineWidth: 1) }
                    .padding(.leading, overlap)
                    Text(String(rank))
                        .font(.system(size: posterWidth * (rank == 10 ? 0.51 : 0.73), weight: .black, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.92), radius: 2, x: 0, y: 1)
                        .shadow(color: .black.opacity(0.60), radius: 5, x: 0, y: 2)
                        .padding(.bottom, 1)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.displayTitle).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                        .frame(height: 34, alignment: .topLeading)
                    Text("#\(globalRank) TMDB · Disponible").font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary).lineLimit(1)
                }.frame(width: posterWidth, alignment: .leading).padding(.leading, overlap)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(rank). \(item.displayTitle)")
        .help(item.overview.flatMap { $0.isEmpty ? nil : $0 } ?? "\(rank). \(item.displayTitle) · \(isSeries ? "Ver episodios" : "Reproducir")")
        .contextMenu {
            Button("Ver ficha en TMDB") {
                if let url = URL(string: "https://www.themoviedb.org/\(isSeries ? "tv" : "movie")/\(item.id)?language=es-ES") { NSWorkspace.shared.open(url) }
            }
        }
        .onHover { value in
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { hovering = value }
        }
    }
}

// SYN121 — matching strictly within the active provider's catalogue.
struct SYNHomeMatchKey121 {
    let title: String
    let year: Int?
    // Only strip known provider markers at the edges, not arbitrary title words.
    private static let marker = #"(?:ES|ESP|ESPAÑA|SPANISH|SPAIN|CASTELLANO|LAT|LATINO|LATAM|EN|ENG|ENGLISH|VOS|VOSE|MULTI|DUAL|VOD|4K|UHD|FHD|HD|SD|1080P|720P|2160P|HDR10\+?|HDR|DOLBY\s*VISION|DV|HEVC|H\.?26[45]|X26[45]|WEB[ .-]?DL|WEBRIP|BLU[ .-]?RAY|BRRIP|REMUX)"#
    private static let leading = try! NSRegularExpression(pattern: #"(?i)^\s*(?:(?:[\[\(\|]\s*"# + marker + #"\s*[\]\)\|])|(?:"# + marker + #"\s*[-:|–—]))\s*[-:|–—]*\s*"#)
    private static let trailing = try! NSRegularExpression(pattern: #"(?i)(?:\s*[\[\(\|]\s*"# + marker + #"\s*[\]\)\|]|\s*[-:|–—]\s*"# + marker + #"|\s+(?:4K|UHD|FHD|HD|SD|1080P|720P|2160P|HDR10\+?|HDR|HEVC|WEB[ .-]?DL|WEBRIP|BLU[ .-]?RAY|REMUX))\s*$"#)
    private static let yearPattern = try! NSRegularExpression(pattern: #"(?:\s*[\(\[]((?:19|20)\d{2})[\)\]]|\s+[-–—|]\s*((?:19|20)\d{2})|\s+((?:19|20)\d{2}))\s*$"#)
    private static func strip(_ expression: NSRegularExpression, _ value: String) -> String {
        expression.stringByReplacingMatches(in: value, range: NSRange(value.startIndex..., in: value), withTemplate: "")
    }
    init(_ raw: String, year: Int? = nil, provider: Bool = false) {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var found: Int? = nil
        if provider {
            for _ in 0..<12 {
                let before = name
                name = Self.strip(Self.leading, name)
                name = Self.strip(Self.trailing, name)
                if let result = Self.yearPattern.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
                   let all = Range(result.range, in: name) {
                    let candidate = (1...3).compactMap { i -> Int? in
                        guard let r = Range(result.range(at: i), in: name) else { return nil }
                        return Int(name[r])
                    }.first
                    // Bare years like 2049 or a known different year may be part of the title.
                    let maxYear = Calendar.current.component(.year, from: Date()) + 3
                    let bare = result.range(at: 3).location != NSNotFound
                    if let candidate, candidate <= maxYear, !bare || year == nil || year == candidate,
                       !name[..<all.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        found = found ?? candidate
                        name.removeSubrange(all)
                    }
                }
                name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if name == before { break }
            }
        }
        self.year = year ?? found
        // Apostrophes do not create word boundaries in titles such as L'Opéra.
        self.title = name.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "es_ES"))
            .replacingOccurrences(of: "’", with: "").replacingOccurrences(of: "'", with: "")
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }
    static func editionPriority(_ raw: String) -> Int {
        let words = Set(raw.uppercased().components(separatedBy: CharacterSet.alphanumerics.inverted))
        var score = 0
        if !words.isDisjoint(with: ["ES", "ESP", "CASTELLANO", "ESPAÑA", "SPANISH"]) { score += 100 }
        if !words.isDisjoint(with: ["4K", "UHD", "2160P"]) { score += 30 }
        else if !words.isDisjoint(with: ["FHD", "1080P"]) { score += 20 }
        else if !words.isDisjoint(with: ["HD", "720P"]) { score += 10 }
        return score
    }
}
struct SYNHomeCatalogIndex121<Item> {
    struct Entry {
        let value: Item
        let streamID: String
        let key: SYNHomeMatchKey121
        let tmdb: Int?
        let priority: Int
    }
    private var ids: [Int: [Entry]] = [:]
    private var titles: [String: [Entry]] = [:]
    let count: Int
    private(set) var identifiedCount = 0
    init(_ values: [Item], metadata: (Item) -> (String, String, Int?, Int?)) {
        count = values.count
        for value in values {
            let (streamID, name, year, tmdb) = metadata(value)
            let key = SYNHomeMatchKey121(name, year: year, provider: true)
            let entry = Entry(value: value, streamID: streamID, key: key, tmdb: tmdb, priority: SYNHomeMatchKey121.editionPriority(name))
            if let tmdb, tmdb > 0 { ids[tmdb, default: []].append(entry); identifiedCount += 1 }
            if !key.title.isEmpty { titles[key.title, default: []].append(entry) }
            let rawKey = SYNHomeMatchKey121(name, year: year)
            if rawKey.title != key.title, !rawKey.title.isEmpty {
                let rawEntry = Entry(value: value, streamID: streamID, key: rawKey, tmdb: tmdb, priority: entry.priority)
                titles[rawKey.title, default: []].append(rawEntry)
            }
        }
    }
    private func preferred(_ entries: [Entry]) -> Item? {
        entries.sorted { a, b in
            if a.priority != b.priority { return a.priority > b.priority }
            return a.streamID < b.streamID
        }.first?.value
    }
    func match(_ trend: SYNHomeTrend119) -> Item? {
        if let exact = ids[trend.id], !exact.isEmpty { return preferred(exact) }
        let names = Set([trend.title, trend.name, trend.original_title, trend.original_name].compactMap { $0 }.map { SYNHomeMatchKey121($0).title }.filter { !$0.isEmpty })
        var unique: [String: Entry] = [:]
        var conflicting = false
        for name in names {
            for entry in titles[name] ?? [] {
                if let tmdb = entry.tmdb, tmdb > 0, tmdb != trend.id { conflicting = true; continue }
                if let y = entry.key.year, let t = trend.year121, y != t { conflicting = true; continue }
                unique[entry.streamID] = entry
            }
        }
        let candidates = Array(unique.values)
        if let year = trend.year121 {
            let dated = candidates.filter { $0.key.year == year }
            // Multiple language/resolution variants of the same title and year are not ambiguity.
            if !dated.isEmpty { return preferred(dated) }
        }
        guard !conflicting else { return nil }
        if candidates.count == 1 { return candidates.first?.value }
        // With no matching year, allow editions of the same normalized name only when no dates disagree.
        let knownYears = Set(candidates.compactMap { $0.key.year })
        let namesFound = Set(candidates.map { $0.key.title })
        guard knownYears.count <= 1, namesFound.count == 1 else { return nil }
        return preferred(candidates)
    }
}
private struct SYNHomeAvailable121: Identifiable {
    let trend: SYNHomeTrend119
    let globalRank: Int
    let onOpen: () -> Void
    var id: Int { trend.id }
}
private struct SYNHomeCatalog121 {
    let scope: String
    var movies: SYNHomeCatalogIndex121<MovieStream>?
    var series: SYNHomeCatalogIndex121<SeriesStream>?
    var error: String = ""
}

private struct SYNHomeRanking119: View {
    @ObservedObject var trends: SYNHomeTrends119
    let posterWidth: CGFloat
    let scope: String
    let client: XtreamClient?
    let onMovie: (MovieStream) -> Void
    let onSeries: (SeriesStream) -> Void
    @State private var catalog = SYNHomeCatalog121(scope: "")
    @State private var catalogBusy = false
    @State private var reload = 0
    @State private var showToken = false
    @State private var draft = ""
    @State private var tokenError = ""
    private func ranked122<Item>(_ feed: [SYNHomeTrend119], index: SYNHomeCatalogIndex121<Item>?, open: @escaping (Item) -> Void) -> [SYNHomeAvailable121] {
        guard catalog.scope == scope, let index else { return [] }
        var seen = Set<Int>()
        var result: [SYNHomeAvailable121] = []
        for (offset, trend) in feed.enumerated() {
            guard seen.insert(trend.id).inserted, let item = index.match(trend) else { continue }
            result.append(SYNHomeAvailable121(trend: trend, globalRank: offset + 1, onOpen: { open(item) }))
            if result.count == 10 { break }
        }
        return result
    }
    private func selectFeed122<Item>(_ weekly: [SYNHomeTrend119], _ popular: [SYNHomeTrend119], index: SYNHomeCatalogIndex121<Item>?, open: @escaping (Item) -> Void) -> (items: [SYNHomeAvailable121], weekly: Bool) {
        let recent = ranked122(weekly, index: index, open: open)
        if recent.count == 10 { return (recent, true) }
        let general = ranked122(popular, index: index, open: open)
        return general.count > recent.count ? (general, false) : (recent, true)
    }
    private var movieFeed122: (items: [SYNHomeAvailable121], weekly: Bool) {
        selectFeed122(trends.movies, trends.popularMovies122, index: catalog.movies, open: onMovie)
    }
    private var seriesFeed122: (items: [SYNHomeAvailable121], weekly: Bool) {
        selectFeed122(trends.series, trends.popularSeries122, index: catalog.series, open: onSeries)
    }
    private func diagnostic122<Item>(_ index: SYNHomeCatalogIndex121<Item>?, weekly: Int, popular: Int) -> String {
        guard catalog.scope == scope, let index else { return "Catálogo pendiente" }
        return "\(index.count.formatted()) títulos en servidor · \(index.identifiedCount.formatted()) con ID TMDB · \(weekly) tendencias / \(popular) populares"
    }
    @MainActor private func loadCatalog121() async {
        guard let client, !scope.isEmpty, trends.configured else { return }
        let active = scope
        catalogBusy = true
        defer { if !Task.isCancelled { catalogBusy = false } }
        // Failure of one catalogue must not hide valid results from the other.
        async let films = try? client.movies()
        async let shows = try? client.series()
        let (m, s) = await (films, shows)
        guard !Task.isCancelled else { return }
        var next = SYNHomeCatalog121(scope: active)
        if let m { next.movies = SYNHomeCatalogIndex121(m) { ($0.id, $0.name, $0.homeYear121, $0.homeTMDB121) } }
        if let s { next.series = SYNHomeCatalogIndex121(s) { ($0.id, $0.name, $0.homeYear121, $0.homeTMDB121) } }
        if m == nil || s == nil { next.error = "No se pudo consultar todo el catálogo. Vuelve a actualizar." }
        catalog = next
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Lo más popular").font(.system(size: 24, weight: .bold))
                Text("TMDB · Solo en tu servidor").font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
                if trends.busy || catalogBusy { ProgressView().controlSize(.small) }
                Button { reload += 1; Task { await trends.refresh(force: true) } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.plain).disabled(!trends.configured || trends.busy || catalogBusy).help("Actualizar tendencias y catálogo")
                Button { draft = ""; tokenError = ""; showToken = true } label: { Image(systemName: "gearshape") }
                    .buttonStyle(.plain).help("Configurar TMDB")
            }
            if !trends.configured {
                VStack(spacing: 6) {
                    Text("Activa los rankings reales de películas y series").font(.subheadline)
                    Button("Conectar TMDB") { draft = ""; tokenError = ""; showToken = true }
                        .buttonStyle(.borderedProminent)
                    Text("Se necesita un API Read Access Token gratuito para uso no comercial.")
                        .font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, minHeight: 120)
            } else if client == nil {
                Text("Elige un perfil Xtream para comprobar qué películas y series están disponibles.")
                    .font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 100)
            } else if trends.movies.isEmpty && trends.series.isEmpty && trends.popularMovies122.isEmpty && trends.popularSeries122.isEmpty {
                Text(trends.busy ? "Consultando tendencias…" : (trends.message.isEmpty ? "Esperando datos de TMDB…" : trends.message))
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 100)
            } else {
                let movieFeed = movieFeed122
                let seriesFeed = seriesFeed122
                HStack(alignment: .top, spacing: 24) {
                    VStack(alignment: .leading, spacing: 6) {
                        SYNHomeRail121(title: movieFeed.weekly ? "Las películas del momento" : "Películas populares", items: movieFeed.items, isSeries: false, posterWidth: posterWidth,
                            emptyText: catalogBusy || trends.busy || catalog.scope != scope ? "Buscando coincidencias…" : (catalog.movies == nil ? "Catálogo no disponible" : "Sin coincidencias en las listas consultadas"))
                        Text((movieFeed.weekly ? "Tendencias semanales" : "Popularidad general") + " · TMDB")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        Text(diagnostic122(catalog.movies, weekly: trends.movies.count, popular: trends.popularMovies122.count))
                            .font(.system(size: 10)).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 6) {
                        SYNHomeRail121(title: seriesFeed.weekly ? "Series en tendencia" : "Series populares", items: seriesFeed.items, isSeries: true, posterWidth: posterWidth,
                            emptyText: catalogBusy || trends.busy || catalog.scope != scope ? "Buscando coincidencias…" : (catalog.series == nil ? "Catálogo no disponible" : "Sin coincidencias en las listas consultadas"))
                        Text((seriesFeed.weekly ? "Tendencias semanales" : "Popularidad general") + " · TMDB")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        Text(diagnostic122(catalog.series, weekly: trends.series.count, popular: trends.popularSeries122.count))
                            .font(.system(size: 10)).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                if catalog.scope == scope && !catalog.error.isEmpty { Text(catalog.error).font(.caption).foregroundStyle(.secondary) }
                if !trends.message.isEmpty { Text(trends.message + " · Se conservan los últimos datos.").font(.caption).foregroundStyle(.secondary) }
            }
            HStack {
                Link("Datos e imágenes: TMDB", destination: URL(string: "https://www.themoviedb.org/")!)
                if let updated = trends.updated { Text("· Actualizado " + updated.formatted(date: .abbreviated, time: .shortened)) }
                Spacer()
            }.font(.system(size: 10)).foregroundStyle(.secondary)
            Text("This product uses the TMDB API but is not endorsed or certified by TMDB.")
                .font(.system(size: 10)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 22).padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .task(id: scope + "|" + String(trends.revision) + "|" + String(reload) + "|" + String(client != nil)) {
            catalogBusy = false
            if catalog.scope != scope { catalog = SYNHomeCatalog121(scope: scope) }
            guard client != nil, trends.configured else { return }
            while !Task.isCancelled {
                await loadCatalog121()
                try? await Task.sleep(for: .seconds(900))
            }
        }
        .sheet(isPresented: $showToken) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Conectar TMDB").font(.title2.weight(.semibold))
                Text("Copia el API Read Access Token de tu cuenta (no la contraseña). Se guarda únicamente en el llavero de macOS.")
                    .fixedSize(horizontal: false, vertical: true)
                Link("Abrir ajustes de API de TMDB", destination: URL(string: "https://www.themoviedb.org/settings/api")!)
                SecureField("API Read Access Token", text: $draft).textFieldStyle(.roundedBorder)
                if !tokenError.isEmpty { Text(tokenError).foregroundStyle(.red).font(.caption) }
                HStack {
                    Spacer()
                    Button("Cancelar") { draft = ""; showToken = false }.keyboardShortcut(.cancelAction)
                    Button("Guardar") {
                        do { try trends.configure(draft); draft = ""; showToken = false }
                        catch { tokenError = "No se pudo guardar en el llavero: " + error.localizedDescription }
                    }.buttonStyle(.borderedProminent).disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }.padding(24).frame(width: 460)
        }
    }
}

// Independent numerical jump controls and arrows for each rail.
private struct SYNHomeRail121: View {
    let title: String
    let items: [SYNHomeAvailable121]
    let isSeries: Bool
    let posterWidth: CGFloat
    let emptyText: String
    @State private var position = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Text(title).font(.system(size: 17, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 0)
                Text("\(items.count)/10").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
            }
            if items.isEmpty {
                Text(emptyText).font(.subheadline).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                ScrollViewReader { proxy in
                    HStack(spacing: 5) {
                        Button { jump(max(0, position - 1), proxy) } label: { Image(systemName: "chevron.left").frame(width: 20, height: 24) }
                            .buttonStyle(.plain).disabled(position <= 0).help("Anterior")
                        ForEach(items.indices, id: \.self) { i in
                            Button { jump(i, proxy) } label: {
                                Text(String(i + 1)).font(.system(size: 12, weight: position == i ? .bold : .medium))
                                    .monospacedDigit().frame(minWidth: 18, minHeight: 24)
                                    .background(position == i ? Color.accentColor.opacity(0.20) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                            }.buttonStyle(.plain).help(items[i].trend.displayTitle)
                        }
                        Button { jump(min(items.count - 1, position + 1), proxy) } label: { Image(systemName: "chevron.right").frame(width: 20, height: 24) }
                            .buttonStyle(.plain).disabled(position >= items.count - 1).help("Siguiente")
                        Spacer(minLength: 0)
                    }
                    ScrollView(.horizontal, showsIndicators: true) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                SYNHomePoster119(item: item.trend, rank: index + 1, isSeries: isSeries, posterWidth: posterWidth,
                                    globalRank: item.globalRank, onOpen: item.onOpen)
                                    .id(item.id)
                            }
                            // Ensure the last poster can scroll all the way into view.
                        }.padding(.bottom, 4)
                    }
                    .onChange(of: items.map(\.id)) { _, _ in
                        position = 0
                        if let first = items.first { proxy.scrollTo(first.id, anchor: .leading) }
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func jump(_ index: Int, _ proxy: ScrollViewProxy) {
        guard items.indices.contains(index) else { return }
        position = index
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { proxy.scrollTo(items[index].id, anchor: .leading) }
    }
}

struct SYNHome119: View {
    let scope: String
    let channels: [SYNHomeChannel119]
    let localGuide: [String: [SYNHomeProgram119]]
    let isM3U: Bool
    let client: XtreamClient?
    let convertEPG: (EPGEntry) -> SYNHomeProgram119?
    @ObservedObject var trends: SYNHomeTrends119
    let loadingChannels: Bool
    let onPlay: (String) -> Void
    let onTV: () -> Void
    let onGuide: () -> Void
    let onSchedule: (String, SYNHomeProgram119) -> Void
    let onMovie: (MovieStream) -> Void
    let onSeries: (SeriesStream) -> Void
    @State private var remoteGuide: [String: [SYNHomeProgram119]] = [:]
    @State private var guideScope = ""
    @State private var guideLoading = false
    private var taskID: String { scope + "|" + channels.map(\.id).joined(separator: "|") }

    var body: some View {
        GeometryReader { geo in
            let heroHeight = min(320, max(205, geo.size.height * 0.26))
            let posterWidth = min(180, max(126, min(geo.size.width * 0.105, (geo.size.height - heroHeight - 410) / 1.5)))
            let currentGuide = isM3U ? localGuide : (guideScope == taskID ? remoteGuide : [:])
            ScrollView(.vertical, showsIndicators: true) {
                VStack(spacing: 0) {
                    // CONTINUUM — tres paneles pegados a ambos bordes, sin separación ni radios.
                    HStack(spacing: 0) {
                        ForEach(0..<3) { index in
                            let channel = channels.indices.contains(index) ? channels[index] : nil
                            SYNHomeChannelTile119(channel: channel, index: index, loading: loadingChannels,
                                programmes: channel.flatMap { currentGuide[$0.id] } ?? [], height: heroHeight,
                                onPlay: onPlay, onTV: onTV)
                                .frame(width: geo.size.width * (index == 0 ? 0.50 : 0.25))
                                .id(scope + ":" + (channel?.id ?? "empty-\(index)"))
                        }
                    }.frame(width: geo.size.width, height: heroHeight)
                    SYNHomeGuide119(channels: channels, guide: currentGuide,
                        loading: loadingChannels || guideLoading, onPlay: onPlay, onGuide: onGuide, onSchedule: onSchedule)
                        .id(scope)
                    Divider().opacity(0.45)
                    SYNHomeRanking119(trends: trends, posterWidth: posterWidth, scope: scope,
                        client: client, onMovie: onMovie, onSeries: onSeries)
                        .id(scope)
                }.frame(width: geo.size.width, alignment: .topLeading)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: taskID) {
            remoteGuide = [:]
            guideScope = taskID
            guideLoading = false
            guard !isM3U, let client, !channels.isEmpty else { return }
            let ids = channels.map(\.id)
            let requestScope = taskID
            while !Task.isCancelled {
                guideLoading = true
                var received: [String: [EPGEntry]] = [:]
                await withTaskGroup(of: (String, [EPGEntry]).self) { group in
                    for id in ids {
                        group.addTask {
                            let full = (try? await client.epgFull(streamID: id)) ?? []
                            let entries = full.count > 2 ? full : ((try? await client.epg(streamID: id, limit: 32)) ?? full)
                            return (id, entries)
                        }
                    }
                    for await (id, entries) in group { received[id] = entries }
                }
                guard !Task.isCancelled, guideScope == requestScope else { return }
                remoteGuide = received.mapValues { $0.compactMap(convertEPG) }
                guideLoading = false
                try? await Task.sleep(for: .seconds(300))
            }
        }
        .task(id: trends.revision) {
            while !Task.isCancelled {
                await trends.refresh()
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }
}
