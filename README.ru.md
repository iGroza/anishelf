<div align="center">
  <p><a href="README.md">English</a> · <strong>Русский</strong></p>
  <img src="docs/screenshots/icon.png" width="112" height="112" alt="Иконка AniShelf" />
  <h1>AniShelf</h1>
  <p>
    <strong>Нативный SwiftUI-клиент для просмотра аниме на iOS, iPadOS и macOS</strong><br/>
    Создан в стиле Apple Liquid Glass без единой сторонней зависимости: переключение языка RU/EN на лету, выбор акцентного цвета, несколько озвучек, умный пропуск OP/ED, мини-плеер с PiP, уведомления о новых сериях и офлайн-загрузки HLS.
  </p>
  <p>
    <img src="https://img.shields.io/badge/Swift-5.9+-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift" />
    <img src="https://img.shields.io/badge/iOS-17%2B%20%7C%20Liquid%20Glass%2026-007AFF?style=flat-square&logo=apple&logoColor=white" alt="iOS" />
    <img src="https://img.shields.io/badge/macOS-14%2B-000000?style=flat-square&logo=apple&logoColor=white" alt="macOS" />
    <img src="https://img.shields.io/badge/Dependencies-Zero-34C759?style=flat-square" alt="Без зависимостей" />
    <img src="https://img.shields.io/badge/License-MIT-blue?style=flat-square" alt="Лицензия: MIT" />
  </p>
</div>

---

## Скриншоты

### iOS (Liquid Glass)

| Каталог и расписание | Карточка и выбор озвучки | Поиск и диапазоны серий | Плеер и OP/ED | Загрузки и хранилище |
| :---: | :---: | :---: | :---: | :---: |
| <img src="docs/screenshots/ios-catalog.jpg" width="180" alt="Каталог iOS" /> | <img src="docs/screenshots/ios-detail-dubs.jpg" width="180" alt="Карточка и озвучки iOS" /> | <img src="docs/screenshots/ios-episode-search.jpg" width="180" alt="Поиск серий iOS" /> | <img src="docs/screenshots/ios-player.jpg" width="180" alt="Плеер iOS" /> | <img src="docs/screenshots/ios-downloads.jpg" width="180" alt="Загрузки iOS" /> |

### macOS

<div align="center">
  <img src="docs/screenshots/macos-catalog.jpg" width="760" alt="AniShelf на macOS" />
</div>

---

## Основные возможности

- **Apple Liquid Glass, выбор основного цвета и переключение языка RU/EN**
  - Нативные API iOS/macOS 26+ (`.glassEffect(...)`, `GlassEffectContainer`, морфинг чипов фильтров, `.buttonStyle(.glass)` / `.glassProminent`, `.backgroundExtensionEffect()`, `tabBarMinimizeBehavior(.onScrollDown)`, `tabViewBottomAccessory`) с плавным фоллбэком на `.ultraThinMaterial` для iOS 17–25 / macOS 14–25 и поддержкой **Reduce Transparency**.
  - **Мгновенная смена языка** (`Системный / Русский / English`) и **8 акцентных тем Liquid Glass** (Бирюзовый, Индиго, Фиолетовый, Розовый, Коралловый, Янтарный, Изумрудный, Небесный) без перезапуска приложения.
  - Кастомная иконка **AppIcon** в стиле Liquid Glass (Any / Dark / Tinted + набор для macOS), генерируемая скриптом `design/icon/generate_icons.swift`.
- **Мультиисточники, озвучки и русские названия серий**
  - Объединяет **AniLiberty** (API v1) и **Kodik** (множество русских озвучек с запоминанием выбора для каждого тайтла и резолвом HLS по требованию).
  - Автоматическое **слияние метаданных** с приоритетом текущего источника и фоллбэком на соседние озвучки и **AniZip** (`api.ani.zip`) — названия серий отображаются в карточке, поиске серий, верхней панели плеера, «Продолжить просмотр» и в «Загрузках».
  - Быстрый **поиск серий** с диапазонами (для сериалов на 1000+ серий), мгновенным переходом по номеру и сортировкой — доступен и в карточке, и прямо в плеере.
- **Расписание выхода серий на полке и уведомления**
  - **Обратный отсчёт до следующей серии и вкладка «Расписание»** прямо в «Моей полке» на базе батч-запросов **AniList GraphQL** (`nextAiringEpisode`) с фоллбэком на день выхода AniLiberty.
  - **Двухуровневые локальные уведомления**: мгновенные оповещения о выходе новой серии в выбранной озвучке при обновлении полки + запланированные напоминания по расписанию онгоингов с открытием карточки аниме по нажатию.
- **Нативный плеер уровня YouTube на базе `AVPlayerLayer`**
  - **Единая постоянная сессия воспроизведения**: сворачивание плеера кнопкой-шевроном и системный **Picture-in-Picture** (включая авто-PiP при сворачивании приложения) без чёрного экрана при возврате, с живым мини-плеером Liquid Glass.
  - **Автоплей и устойчивость**: мгновенный старт с сохранённой позиции, автоматическое восстановление потока при обрывах, бесшовная смена озвучки и серии.
  - **Умный пропуск OP/ED**: нативная пилюля Liquid Glass с анимированным заполнением отсчёта и кнопкой отмены (`xmark`), интеграция **AniSkip** (`api.aniskip.com`) + фоллбэк по ближайшей длительности соседней озвучки + упрощённый ручной редактор слайдеров OP/ED с авто-областью.
  - **Жесты и управление**: многократные тапы для перемотки (`10с → 15с → 20с…`), удержание для ускорения (`1.25×–4×`) со свайпом, pinch-to-fill под Dynamic Island, плавный таймлайн без отскока с зонами OP/ED, AirPlay, Now Playing / экран блокировки и горячие клавиши macOS (`Space`, `←`/`→`, `↑`/`↓`, `F`, `S`, `N`, `P`, `Esc`).
- **Офлайн-загрузки HLS, стабильность в фоне и iCloud Drive**
  - Скачивание HLS-потоков AniLiberty и Kodik в офлайн-пакеты `.movpkg` через `AVAssetDownloadURLSession` (до 2 одновременных загрузок, очередь сохраняется между запусками).
  - **Автозагрузка серий вперёд**: скользящее окно (`1…200`, по умолчанию `50`), реальный подсчёт занятого места на диске, принудительное удаление и опциональная автоочистка просмотренных серий через 24 часа.
  - **Защита от выгрузки в фоне**: асинхронное сохранение JSON на выделенной фоновой очереди, автоматическая очистка кэша постеров при уходе в фон / memory warning и корректное управление `AVAudioSession`.
  - **Синхронизация прогресса через iCloud Drive**: синхронизируется только JSON прогресса (`NSFileCoordinator`), скачанные видео остаются исключительно на устройстве.
- **Безопасность и приватность**
  - Строгие HTTPS-белые списки доменов (`URLPolicy`), ограничение размеров ответов, даунсэмплинг постеров (`ImageLoader`), строгая проверка контейнера песочницы для загрузок и ноль сторонних SDK или трекеров.

---

## Архитектура

```text
AniShelf/
├── AniShelfApp.swift # Точка входа, жизненный цикл Scene, BGAppRefreshTask, обновление на macOS
├── Core/             # Models, Localization, LibraryStore, PlaybackSession, PlayerEngines,
│                     # MetadataMerger, CleanupPlanner, ICloudProgressSync, DiskStore
├── Services/         # AniLibertyAPI, KodikService, AniSkipService, EpisodeMetadataService,
│                     # AiringScheduleService, EpisodeNotificationService, ImageLoader, DownloadManager
├── Views/            # RootView, CatalogView, DetailView, EpisodePickerView, PlayerView,
│                     # SkipTimingsEditorSheet, LibraryView, DownloadsView, SettingsView, LiquidGlass
└── Assets.xcassets/
AniShelfTests/        # Юнит-тесты моделей, парсеров, пропусков OP/ED, уведомлений и загрузок
design/icon/          # Генератор иконки Liquid Glass (CoreGraphics Swift-скрипт)
scripts/              # Скрипт экспорта Ad-Hoc .ipa для установки через iMazing
project.yml           # Спецификация XcodeGen (таргеты iOS + macOS)
```

---

## Требования и сборка

### Необходимое ПО
- macOS с Xcode 16+ (проверено на SDK Xcode 26/27)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

### 1. Генерация проекта Xcode
```bash
# Опционально: перегенерировать ассеты AppIcon
swift design/icon/generate_icons.swift

# Сгенерировать AniShelf.xcodeproj из project.yml
xcodegen generate
```

### 2. Сборка и тесты без подписи (Симулятор и macOS)
```bash
# Юнит-тесты в симуляторе iOS
xcodebuild -project AniShelf.xcodeproj \
  -scheme AniShelf \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  CODE_SIGNING_ALLOWED=NO test

# Сборка приложения для macOS
xcodebuild -project AniShelf.xcodeproj \
  -scheme AniShelfMac \
  -destination 'platform=macOS' \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGN_ENTITLEMENTS=AniShelf/AniShelfMac-Personal.entitlements \
  build
```

### 3. Установка подписанной Release-сборки на iPhone

#### Вариант A — Экспорт Ad-Hoc `.ipa` (платный Apple Developer Program, например для iMazing)
```bash
TEAM_ID=<YOUR_TEAM_ID> BUNDLE_ID=dev.igroza.AniShelf ./scripts/export-adhoc-ipa.sh
# Создаст dist/AniShelf-iOS-AdHoc.ipa (с полной поддержкой iCloud Drive)
```

#### Вариант B — Прямая установка через `xcodebuild` + `devicectl` (бесплатный Personal Team)
Бесплатные Personal Team не поддерживают iCloud. Используйте `AniShelf/AniShelf-Personal.entitlements` для локального режима:

```bash
xcodebuild -project AniShelf.xcodeproj \
  -scheme AniShelf \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -allowProvisioningUpdates \
  DEVELOPMENT_TEAM=<YOUR_TEAM_ID> \
  CODE_SIGN_STYLE=Automatic \
  CODE_SIGN_ENTITLEMENTS=AniShelf/AniShelf-Personal.entitlements \
  -derivedDataPath build/DerivedDataRelease \
  build

xcrun devicectl device install app \
  --device <DEVICE_UDID> \
  build/DerivedDataRelease/Build/Products/Release-iphoneos/AniShelf.app
```

---

## Дисклеймер и благодарности

AniShelf — личный open-source и образовательный проект под лицензией [MIT](LICENSE).
Все данные каталога, видеопотоки, озвучки, тайминги OP/ED, расписание выхода и метаданные серий предоставляются публичными сторонними сервисами ([AniLiberty](https://aniliberty.top), [AniList](https://anilist.co), [AniSkip](https://aniskip.com), [AniZip](https://ani.zip) и публичные плееры Kodik) и принадлежат их правообладателям.
