import Foundation
import Combine

@MainActor final class SYNState: ObservableObject {
    enum Section: String, CaseIterable, Identifiable {
        case home = "Inicio", tv = "TV", favorites = "Favoritos", movies = "Cine", series = "Series", epg = "Guía", dvr = "DVR"
        var id: String { rawValue }
        var symbol: String {
            switch self { case .home: "house.fill"; case .tv: "tv"; case .favorites: "heart.fill"; case .movies: "film"; case .series: "rectangle.stack"; case .epg: "calendar"; case .dvr: "record.circle" }
        }
    }
    @Published var section: Section = .home {
        didSet {
            // TV y Favoritos comparten el catálogo Xtream.
            // No borrar ni descargar canales al alternar.
            let tvSections: Set<Section> = [.home, .tv, .favorites]

            if tvSections.contains(oldValue),
               tvSections.contains(section),
               !channels.isEmpty {
                chosenCategory = ""
                return
            }

            loadCurrentSection()
        }
    }
    @Published var selectedProfile: XtreamProfile?
    @Published var categories: [XtreamCategory] = []
    @Published var chosenCategory: String = ""
    @Published var channels: [LiveStream] = []
    @Published var movies: [MovieStream] = []
    @Published var shows: [SeriesStream] = []
    @Published var episodes: [SeriesEpisode] = []
    @Published var chosenShow: SeriesStream?
    @Published var epg: [EPGEntry] = []
    @Published var playingURL: URL?
    @Published var playingTitle = "Selecciona un canal"
    // SYN_GUIDE_1142: referencia al canal real en reproduccion.
    @Published private(set) var playingLiveID1142: String? = nil
    @Published var query = ""
    @Published var status = "Añade una fuente para comenzar"
    @Published var busy = false
    @Published var error: String?
    @Published var favorites: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "syn.native.favorites.v1") ?? [])
    // SYN_FAVORITOS_114: orden propio y persistente; las claves incluyen el perfil.
    @Published private(set) var favoriteOrder114: [String] = UserDefaults.standard.stringArray(
        forKey: "syn.native.favorites.order.v114") ?? []
    // SYN 119: historial de canales por fuente; nunca guarda URL ni credenciales.
    @Published private(set) var recentChannels119: [String: [String]] =
        UserDefaults.standard.dictionary(forKey: "syn.native.recentChannels119") as? [String: [String]] ?? [:]

    func rememberChannel119(_ id: String, scope: String) {
        guard !scope.isEmpty, !id.isEmpty else { return }
        var ordered = recentChannels119[scope] ?? []
        ordered.removeAll { $0 == id }
        ordered.insert(id, at: 0)
        recentChannels119[scope] = Array(ordered.prefix(20))
        UserDefaults.standard.set(recentChannels119, forKey: "syn.native.recentChannels119")
    }

    private var generation = 0

    var client: XtreamClient? {
        guard let selectedProfile, let password = CredentialVault.password(id: selectedProfile.id) else { return nil }
        return XtreamClient(profile: selectedProfile, password: password)
    }
    func select(_ profile: XtreamProfile, destination: Section = .home) {
        selectedProfile = profile
        playingURL = nil
        playingLiveID1142 = nil
        categories = []; channels = []; movies = []; shows = []; episodes = []; epg = []
        section = destination
    }
    func clearProfile125() {
        generation += 1
        selectedProfile = nil
        playingURL = nil
        playingLiveID1142 = nil
        playingTitle = "Selecciona un canal"
        categories = []; channels = []; movies = []; shows = []; episodes = []; epg = []
        chosenShow = nil; chosenCategory = ""; query = ""; error = nil; busy = false
        status = "Añade una fuente para comenzar"
        section = .home
    }
    func loadCurrentSection() {
        generation += 1
        let token = generation
        categories = []; chosenCategory = ""
        channels = []; movies = []; shows = []; episodes = []
        guard let client else { busy = false; return }
        guard section != .dvr else { busy = false; return }
        busy = true
        error = nil
        status = "Cargando \(section.rawValue)…"
        Task {
            do {
                switch section {
                case .home, .tv, .favorites, .epg:
                    async let cats = client.liveCategories()
                    async let entries = client.liveStreams()
                    let (a, b) = try await (cats, entries)
                    guard token == generation else { return }
                    categories = a; channels = b
                    status = "\(b.count) canales Xtream"
                case .movies:
                    async let cats = client.movieCategories()
                    async let entries = client.movies()
                    let (a, b) = try await (cats, entries)
                    guard token == generation else { return }
                    categories = a; movies = b; status = "\(b.count) películas"
                case .series:
                    async let cats = client.seriesCategories()
                    async let entries = client.series()
                    let (a, b) = try await (cats, entries)
                    guard token == generation else { return }
                    categories = a; shows = b; status = "\(b.count) series"
                case .dvr: break
                }
            } catch {
                guard token == generation else { return }
                self.error = error.localizedDescription
                status = "Error al consultar Xtream"
            }
            if token == generation { busy = false }
        }
    }
    func filtered(_ category: FlexibleID?) -> Bool {
        chosenCategory.isEmpty || category?.value == chosenCategory
    }
    var visibleChannels: [LiveStream] {
        channels.filter { filtered($0.categoryID) && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)) }
    }
    var visibleMovies: [MovieStream] {
        movies.filter { filtered($0.categoryID) && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)) }
    }
    var visibleShows: [SeriesStream] {
        shows.filter { filtered($0.categoryID) && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)) }
    }
    func tune(_ ch: LiveStream) {
        guard let client else { return }
        do {
            playingURL = try client.liveURL(ch)
            playingLiveID1142 = ch.id
            if let profile = selectedProfile {
                rememberChannel119(ch.id, scope: "xtream:" + profile.id.uuidString)
            }
            playingTitle = ch.name
            epg = []
            status = "Reproduciendo · VLC · \(ch.name)"
            let expectedURL123 = playingURL
            Task {
                if let entries = try? await client.epg(streamID: ch.id), !Task.isCancelled, playingURL == expectedURL123, playingTitle == ch.name { epg = entries }
            }
        } catch { self.error = error.localizedDescription }
    }
    func tune(_ film: MovieStream) {
        guard let client else { return }
        do { playingURL = try client.movieURL(film); playingLiveID1142 = nil; playingTitle = film.name; epg = [] }
        catch { self.error = error.localizedDescription }
    }
    func loadEpisodes(_ show: SeriesStream) {
        chosenShow = show; episodes = []
        guard let client else { return }
        Task {
            do {
                let result = try await client.episodes(seriesID: show.id)
                if chosenShow?.id == show.id { episodes = result }
            } catch { self.error = error.localizedDescription }
        }
    }
    func tune(_ episode: SeriesEpisode) {
        guard let client else { return }
        do {
            playingURL = try client.episodeURL(episode)
            playingLiveID1142 = nil
            playingTitle = episode.title ?? "Episodio \(episode.episodeNum?.value ?? "0")"
            epg = []
        } catch { self.error = error.localizedDescription }
    }
    func favoriteKey(_ id: String) -> String {
        "\(selectedProfile?.id.uuidString ?? "no-profile"):\(id)"
    }
    func isFavorite(_ ch: LiveStream) -> Bool { favorites.contains(favoriteKey(ch.id)) }

    // SYN_FAVORITOS_114: respeta el orden anterior del proveedor hasta que el
    // usuario ordene. No mezcla canales que pertenezcan a otros perfiles.
    func orderedFavorites114(_ list: [LiveStream]) -> [LiveStream] {
        var ranks: [String: Int] = [:]
        for (index, key) in favoriteOrder114.enumerated() where ranks[key] == nil {
            ranks[key] = index
        }
        return list.enumerated().sorted { left, right in
            let first = ranks[favoriteKey(left.element.id)] ?? Int.max
            let second = ranks[favoriteKey(right.element.id)] ?? Int.max
            return first == second ? left.offset < right.offset : first < second
        }.map(\.element)
    }

    // SYN_FAVORITOS_114: se arrastra el asa y se suelta sobre la fila destino.
    // Se persiste inmediatamente, y solo se reordenan favoritos del perfil activo.
    func moveFavorite114(_ source: String, to destination: String) {
        guard source != destination, favorites.contains(source), favorites.contains(destination) else { return }
        var visible = orderedFavorites114(channels.filter { favorites.contains(favoriteKey($0.id)) })
            .map { favoriteKey($0.id) }
        guard let from = visible.firstIndex(of: source),
              let to = visible.firstIndex(of: destination) else { return }
        let item = visible.remove(at: from)
        visible.insert(item, at: to)
        let replaced = Set(visible)
        favoriteOrder114.removeAll { replaced.contains($0) }
        favoriteOrder114.append(contentsOf: visible)
        UserDefaults.standard.set(favoriteOrder114, forKey: "syn.native.favorites.order.v114")
    }

    func removeFavorite123(_ key: String) {
        favorites.remove(key)
        favoriteOrder114.removeAll { $0 == key }
        UserDefaults.standard.set(Array(favorites), forKey: "syn.native.favorites.v1")
        UserDefaults.standard.set(favoriteOrder114, forKey: "syn.native.favorites.order.v114")
    }
    func toggleFavorite(_ ch: LiveStream) {
        let key = favoriteKey(ch.id)
        if favorites.contains(key) {
            favorites.remove(key)
            favoriteOrder114.removeAll { $0 == key }
        } else {
            // Migración de favoritos existentes: conservar su orden de la lista
            // actual antes de añadir uno nuevo al final.
            let existing = orderedFavorites114(channels.filter { favorites.contains(favoriteKey($0.id)) })
                .map { favoriteKey($0.id) }
            var known = Set(favoriteOrder114)
            for item in existing where !known.contains(item) {
                favoriteOrder114.append(item)
                known.insert(item)
            }
            favorites.insert(key)
            favoriteOrder114.append(key)
        }
        UserDefaults.standard.set(Array(favorites), forKey: "syn.native.favorites.v1")
        UserDefaults.standard.set(favoriteOrder114, forKey: "syn.native.favorites.order.v114")
    }
}
