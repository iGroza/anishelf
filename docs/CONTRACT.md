# AniShelf implementation contract
New native iOS17+ SwiftUI app, no third-party dependencies. Namespace unprefixed. Swift5 language. MainActor UI/services. No copying old repository code.

Core owned by root:
struct Anime: Codable, Identifiable, Hashable { let id:Int; var name:AnimeName; var poster:Poster?; var description:String?; var year:Int?; var episodes:[Episode]?; var isOngoing:Bool?; var title:String; var posterURL:URL?; var sortedEpisodes:[Episode] }
struct AnimeName: Codable,Hashable { var main:String; var english:String? }
struct Poster: Codable,Hashable { var src:String?; var preview:String? }
struct Episode: Codable, Identifiable,Hashable { let id:String; var name:String?; var ordinal:Double; var hls480:String?; var hls720:String?; var hls1080:String?; var opening:SkipInterval?; var ending:SkipInterval?; var duration:Int?; var title:String; func streamURL(quality:VideoQuality)->URL? }
struct SkipInterval: Codable,Hashable { var start:Double?; var stop:Double? }
enum VideoQuality:String,Codable,CaseIterable,Identifiable { case p480,p720,p1080; var id:String; var title:String }
enum URLPolicy { static func remote(_ string:String?)->URL? } // only HTTPS public host no credentials
struct PlaybackProgress:Codable { var seconds:Double; var duration:Double; var completed:Bool; var updatedAt:Date }
struct Subscription:Codable,Identifiable { var id:Int { anime.id }; var anime:Anime }
struct Preferences:Codable { var quality:VideoQuality = .p720; var allowsCellular:Bool = true; var lookAhead:Int = 50; var autoPlayNext:Bool = true }
@MainActor final class LibraryStore:ObservableObject { static let shared; @Published private(set) var subscriptions:[Subscription]; @Published private(set) var progress:[String:PlaybackProgress]; @Published var preferences:Preferences; @Published var errorMessage:String?; @Published var lastChecked:Date?; @Published var isRefreshing:Bool; func subscribe(_ anime:Anime); func unsubscribe(_ id:Int); func updateAnime(_ anime:Anime); func record(episodeID:String,seconds:Double,duration:Double,completed:Bool = false); func markWatched(_ episode:Episode); func isSubscribed(_ id:Int)->Bool; func refreshSubscriptions() async; func progressFor(_ episode:Episode)->PlaybackProgress? }
actor AnimeAPI { static let shared; func catalog(search:String,page:Int) async throws -> CatalogPage; func detail(id:Int) async throws ->Anime }; struct CatalogPage:Decodable { var data:[Anime]; var meta:CatalogMeta }; CatalogMeta.pagination.totalPages:Int
struct PlaybackSelection:Identifiable { var id:String { episode.id }; var anime:Anime; var episode:Episode }

Download service owned by download agent:
@MainActor final class DownloadManager:NSObject,ObservableObject { static let shared; @Published private(set) var records:[DownloadRecord]; @Published var errorMessage:String?; func enqueue(anime:Anime,episode:Episode,automatic:Bool = false); func remove(_ record:DownloadRecord); func retry(_ record:DownloadRecord); func localURL(episodeID:String)->URL?; func reconcile() async; func cancelAutomatic(animeID:Int); var backgroundCompletion:(()->Void)? }
struct DownloadRecord:Codable,Identifiable { var id:String // episode id; var anime:Anime; var episode:Episode; var status:DownloadStatus; var progress:Double; var error:String?; var localPath:String?; var automatic:Bool }
enum DownloadStatus:String,Codable { case queued,downloading,completed,failed }
Persistence API available: enum DiskStore { static func read<T:Decodable>(_ type:T.Type,name:String)->T?; static func write<T:Encodable>(_ value:T,name:String) throws }
Download manager may use LibraryStore.shared.preferences. Must restore background URLSessions, persist queue atomically, callbacks ordered MainActor, never remove arbitrary paths. At most 2 active. separate manual non-discretionary and automatic discretionary sessions, cellular allowed user preference. Failed records require retry, avoid loops.

UI owned by views agent (excluding PlayerView.swift): RootView, CatalogView, DetailView(animeID:Int), LibraryView, DownloadsView, SettingsView, PosterView(url:URL?). Root uses TabView, environmentObject LibraryStore.shared and DownloadManager.shared injected by app. Own error presentation. Fullscreen player PlayerView(selection:PlaybackSelection). Accessible polished dark navy/teal native UI, Russian text. Catalog search debounce/cancellation, pagination, retry; detail episodes watch/download mark watched, subscribe; library + continue progress; downloads retry/delete; settings editable preferences incl lookAhead 1...200 default50, cellular, quality, autoplay. Detail fetch API, offline cached subscription fallback. No third-party image loader; use bounded ImageLoader service root provides: PosterView may use AsyncImage temporarily root replaces.

Player owned root: AVPlayerViewController + progress, opening skip, next, rate, quality, PiP/AirPlay.
Auto-download planner owned root: next N playable episodes after highest completed episode ordinal per subscription, download existing and future, limit default50 adjustable. Don't delete watched downloads automatically. Keep completed record tombstones if OS purges asset until user explicitly retries. No forced device installation.
