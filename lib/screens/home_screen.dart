import 'package:flutter/material.dart';
import '../data/api.dart';
import '../data/home_config.dart';
import '../data/home_store.dart';
import '../data/location_service.dart';
import '../data/mock_data.dart';
import '../data/models.dart';
import '../theme/app_theme.dart';
import '../widgets/notification_permission_card.dart';
import '../widgets/app_icons.dart';
import '../widgets/common.dart';
import '../widgets/place_cards.dart';
import '../widgets/typewriter.dart';
import 'campaigns_screen.dart';
import 'category_screen.dart';
import 'detail_screen.dart';
import 'event_detail_screen.dart';
import 'map_screen.dart';
import 'routes_screen.dart';

class HomeScreen extends StatefulWidget {
  final VoidCallback onOpenSearch;
  final VoidCallback onOpenNotifications;

  /// Arama kutusundaki mikrofon butonu (sesli arama).
  final VoidCallback? onVoiceSearch;

  const HomeScreen({
    super.key,
    required this.onOpenSearch,
    required this.onOpenNotifications,
    this.onVoiceSearch,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

/// Çözülmüş konum tipi kısaltması.
typedef _Loc = ({double lat, double lng, bool real});

class _HomeScreenState extends State<HomeScreen> {
  final int _activeShortcut = -1; // kısayollar şimdilik tıklanmıyor

  // Konum bir kez çözülür, tüm mesafe hesaplarında paylaşılır.
  late final Future<_Loc> _loc;

  // Hero'daki konum etiketi (gerçek konumdan; gelene kadar varsayılan).
  String _locationLabel = 'Konum alınıyor…';

  late final Future<List<Category>> _categoriesFuture;
  late final Future<List<Place>> _sponsoredFuture;
  late final Future<List<Place>> _nearbyFuture;
  late final Future<List<Place>> _newestFuture;
  // Gezi Rotaları rayı — rota ekranlarından dönüşte tazelenir (final değil).
  late Future<List<GeziRota>> _popularRoutesFuture;
  late final Future<List<FeaturedEvent>> _eventsFuture;
  late final Future<List<String>> _marqueeFuture; // kayan yazı şeridi

  // Disk önbelleğinden hazır (anında gösterilecek) başlangıç verileri.
  late final List<Category> _catInit;
  late final List<Place> _spoInit;
  late final List<Place> _nearInit;
  late final List<Place> _newInit;
  late final List<FeaturedEvent> _evtInit;

  @override
  void initState() {
    super.initState();
    _loc = LocationService.resolve();
    _resolveLocationLabel();

    // Veriler HomeStore üzerinden gelir: disk cache anında (initialData),
    // ağ isteği yalnızca bu soğuk başlangıçta yapılır (bkz. HomeStore).
    final store = HomeStore.instance;
    _catInit = _prepCategories(store.cachedCategories);
    // Cache'teki sponsorlulardan süresi dolanlar ilk çizimde de gösterilmez.
    _spoInit = _cachedPlaces(
      store.cachedSponsored.where((p) => p.aktif).map((p) => p.place).toList(),
    );
    _nearInit = _cachedPlaces(store.cachedNearby.take(10).toList());
    _newInit = _cachedPlaces(store.cachedNewest);
    _evtInit = store.cachedEvents;

    // Kategori alanı: mekanı olanlar, en çok mekana sahip olandan başlayarak.
    _categoriesFuture = store.categories().then(_prepCategories);
    _sponsoredFuture = _loadSponsored();
    _nearbyFuture = _loadNearby();
    _newestFuture = _loadNewest();
    _popularRoutesFuture = RotaRepository.instance.populer(limit: 10);
    _eventsFuture = store.etkinlikler();
    _marqueeFuture = HomeRepository.instance.kayanYazilar();
  }

  /// Öne çıkan kategoriler endpoint'ten seçili ve sıralı gelir; olduğu gibi
  /// kullanılır. (Eski `/kategoriler` fallback'inde mekan sayısı olanlar öne
  /// alınır.) Not: `one_cikan_kategoriler` yanıtında `mekan_sayisi` bulunmadığı
  /// için `mekanSayisi > 0` filtresi TÜM listeyi eler — bu yüzden kaldırıldı.
  List<Category> _prepCategories(List<Category> all) {
    final hasCounts = all.any((c) => c.mekanSayisi > 0);
    if (!hasCounts) return all; // curated liste: sırayı koru
    return all.where((c) => c.mekanSayisi > 0).toList()
      ..sort((a, b) => b.mekanSayisi.compareTo(a.mekanSayisi));
  }

  /// Önbellekteki ApiPlace'leri (mesafesiz) Place kartlarına çevirir —
  /// initialData için; gerçek mesafe konum çözülünce future ile gelir.
  List<Place> _cachedPlaces(List<ApiPlace> items) => items
      .map(
        (a) => a.toPlace(
          subtitle: a.cityDistrict.isNotEmpty ? a.cityDistrict : 'Restoran',
        ),
      )
      .toList();

  /// Gerçek konumdan "İl, İlçe" etiketini çözer ve hero'ya yazar.
  Future<void> _resolveLocationLabel() async {
    final loc = await _loc;
    final label = await LocationService.cityDistrict(loc.lat, loc.lng);
    if (!mounted) return;
    setState(() => _locationLabel = label ?? 'Konum bulunamadı');
  }

  // --- Veri yükleyiciler ------------------------------------------------------

  /// ApiPlace listesini Place kartlarına çevirir.
  ///
  /// Mesafe yalnız sunucudan gelirse (`mesafe_m`/`mesafe_km`) gösterilir ve
  /// `place.distance`e yazılır; uygulama kendisi hesaplamaz (MESAFE-MOBIL.md).
  /// Alt yazı (`subtitle`):
  ///  - [preferDistance] true ve mesafe varsa → mesafe (Yakındakiler).
  ///  - aksi halde "İl · İlçe" (yoksa mesafe, o da yoksa "Restoran").
  List<Place> _toPlaces(List<ApiPlace> items, {bool preferDistance = false}) {
    return items.map((a) {
      final distance = LocationService.formatM(a.mesafeM);
      final cd = a.cityDistrict;
      final String sub;
      if (preferDistance && distance.isNotEmpty) {
        sub = distance;
      } else if (cd.isNotEmpty) {
        sub = cd;
      } else if (distance.isNotEmpty) {
        sub = distance;
      } else {
        sub = 'Restoran';
      }
      return a.toPlace(subtitle: sub, distance: distance);
    }).toList();
  }

  /// Sponsorlu restoranlar (home_page_settings → sponsorlu_restoranlar).
  Future<List<Place>> _loadSponsored() async {
    try {
      final items = await HomeStore.instance.sponsorlu();
      return _toPlaces(items);
    } catch (_) {
      return const [];
    }
  }

  /// Yakındakiler (MESAFE-MOBIL.md §2): gerçek konum varsa sunucuya gönderilir;
  /// liste sunucuda tahmini yol mesafesine göre sıralı ve `mesafe_km`'li gelir,
  /// uygulamada yeniden sıralanmaz. Konum izni yoksa konum gönderilmez ve
  /// mesafe gösterilmez (havuzdan ilk 10).
  Future<List<Place>> _loadNearby() async {
    final loc = await _loc;
    List<ApiPlace> pool;
    try {
      pool = await HomeStore.instance.yakindakiler(
        lat: loc.real ? loc.lat : null,
        lng: loc.real ? loc.lng : null,
      );
    } catch (_) {
      return MockData.nearby;
    }
    final list = _toPlaces(pool.take(10).toList(), preferDistance: true);
    return list.isEmpty ? MockData.nearby : list;
  }

  /// Yeni eklenenler (date DESC).
  Future<List<Place>> _loadNewest() async {
    try {
      final items = await HomeStore.instance.yeniEklenenler();
      return _toPlaces(items);
    } catch (_) {
      return const [];
    }
  }

  // --- Navigasyon -------------------------------------------------------------

  void _openDetail(Place p, {Object? heroTag}) {
    Navigator.push(
      context,
      detailRoute(
        builder: (_) => DetailScreen(place: p, heroTag: heroTag),
      ),
    );
  }

  void _openMap() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const MapScreen()),
    );
  }

  void _openCategory(int id, String title) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => CategoryScreen(categoryId: id, title: title),
      ),
    );
  }

  /// Post type (otopark/muze/mesire/plaj) liste ekranını açar.
  void _openType(String type, String title) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => CategoryScreen(type: type, title: title),
      ),
    );
  }

  // --- Build ------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.only(bottom: 130),
      children: [
        _heroWithSearch(),
        const SizedBox(height: 14),
        // Bildirim izni yoksa sürekli görünen kart (izin verilince kaybolur).
        const NotificationPermissionCard(),
        _shortcuts(), // Tümü (home_page_settings → tumu)
        _categorySection(), // Öne çıkan kategoriler (boşsa hiç gösterilmez)
        const SizedBox(height: 22),
        _sponsoredSection(), // Sponsorlu Restoranlar (etkinlik kartı tasarımı)
        _marqueeSection(), // Kayan yazı (ERP → marquee); boşsa gösterilmez
        _placeRail(
          'Yakındakiler',
          _nearbyFuture,
          initial: _nearInit,
          fallback: MockData.nearby,
        ),
        const SizedBox(height: 18),
        _placeRail('Yeni Eklenenler', _newestFuture, initial: _newInit),
        const SizedBox(height: 18),
        _routesRail(), // Gezi Rotaları (popüler) — yeni eklenenler şablonuyla
        _featuredEventsSection(), // Öne Çıkan Etkinlikler (sponsorlu kart tasarımı)
        const SizedBox(height: 24),
      ],
    );
  }

  Widget _hero() {
    return Container(
      padding: const EdgeInsets.fromLTRB(22, 22, 22, 46),
      decoration: const BoxDecoration(
        gradient: RadialGradient(
          center: Alignment(0.7, -1.1),
          radius: 1.2,
          colors: [AppColors.primary2, AppColors.primary],
          stops: [0.0, 0.55],
        ),
        borderRadius: BorderRadius.vertical(bottom: Radius.circular(32)),
      ),
      child: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const GezgahWordmark(size: 36), // varsayılan 30 → +%20
                Row(
                  children: [
                    GlassButton(
                      icon: Icons.location_on_outlined,
                      svg: AppIcons.pin,
                      onTap: _openMap,
                    ),
                    const SizedBox(width: 10),
                    GlassButton(
                      icon: Icons.notifications_none,
                      svg: AppIcons.bell,
                      showDot: true,
                      onTap: widget.onOpenNotifications,
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 22),
            Row(
              children: [
                const AppSvgIcon(AppIcons.pin, size: 14, color: Colors.white70),
                const SizedBox(width: 6),
                Text(
                  'Konum · ',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: Colors.white.withValues(alpha: 0.78),
                  ),
                ),
                Flexible(
                  child: Text(
                    _locationLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 15),
            const Text(
              'Şehrin en iyi',
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.w600,
                height: 1.25,
                color: Colors.white,
              ),
            ),
            SizedBox(
              height: 34,
              child: Typewriter(
                phrases: MockData.typedPhrases,
                style: const TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _heroWithSearch() {
    // Arama kutusunu Stack sınırları İÇİNDE tutuyoruz. Eskiden kutu
    // `bottom: -34` ile Stack'in dışına taşıyordu; taşan alan Flutter'da
    // dokunma almadığı için ilk dokunuşlar boşa gidiyordu. Artık hero'nun
    // altına 46px yer ayırıp kutuyu `bottom: 12` ile içeride konumlandırıyoruz;
    // görünüm birebir aynı, kutunun tamamı tıklanabilir.
    return Stack(
      children: [
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [_hero(), const SizedBox(height: 46)],
        ),
        Positioned(left: 22, right: 22, bottom: 12, child: _searchBox()),
      ],
    );
  }

  Widget _searchBox() {
    return GestureDetector(
      onTap: widget.onOpenSearch,
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          boxShadow: AppShadows.search,
        ),
        child: Row(
          children: [
            const Icon(Icons.search, color: AppColors.primary),
            const SizedBox(width: 12),
            const Expanded(
              child: Text(
                'Mekan ve yemek ara…',
                style: TextStyle(fontSize: 15, color: AppColors.muted),
              ),
            ),
            Container(width: 1, height: 24, color: AppColors.line),
            const SizedBox(width: 12),
            // Sesli arama: dokununca mikrofon izni istenir ve dinlenir
            // (kutunun geri kalanı yazılı aramayı açar).
            Semantics(
              button: true,
              label: "Kedy'ye sesle sor",
              child: GestureDetector(
                onTap: widget.onVoiceSearch,
                behavior: HitTestBehavior.opaque,
                child: Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: AppColors.primary,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(
                    Icons.mic_none,
                    color: Colors.white,
                    size: 18,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// "Tümü" kısayol satırı (home_page_settings → section_key `tumu`).
  /// İkonlu hap butonlar (CategoryPill) — emoji kullanılmaz.
  Widget _shortcuts() {
    return SizedBox(
      height: 44,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 22),
        // 0: Kampanyalar (turuncu), 1: Gezi Rotaları (keşfet); sonrası
        // "Tümü" post type'ları. Kampanyalar uygulamada yalnız bu haptan
        // açılır (KAMPANYALAR.md).
        itemCount: HomeConfig.tumu.length + 2,
        separatorBuilder: (_, __) => const SizedBox(width: 10),
        itemBuilder: (_, idx) {
          if (idx == 0) {
            return CategoryPill(
              icon: Icons.local_offer_rounded,
              label: 'Kampanyalar',
              accent: PillAccent.orange,
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const CampaignsScreen()),
              ),
            );
          }
          final i = idx - 1;
          if (i == 0) {
            return CategoryPill(
              icon: Icons.explore, // yedek; asıl ikon iconWidget ile çizilir
              iconWidget: const ShipWheelIcon(size: 15),
              label: 'Gezi Rotaları',
              // Dönüşte "Gezi Rotaları" rayı tazelenir.
              onTap: () =>
                  _openRoutesAndRefresh(() => openDiscoverRoutes(context)),
            );
          }
          final s = HomeConfig.tumu[i - 1];
          return CategoryPill(
            icon: HomeConfig.iconFor(s.id),
            svg: HomeConfig.svgFor(s.id),
            label: s.name,
            active: _activeShortcut == (i - 1),
            // Bunlar kategori değil post type — type bazlı liste ekranını aç.
            onTap: s.type.isNotEmpty ? () => _openType(s.type, s.name) : null,
          );
        },
      ),
    );
  }

  /// Kayan yazı şeridi (`GET /kayan-yazilar`, KAYAN_YAZI.md). Metin yoksa
  /// (veya uç yayında değilse) şerit hiç gösterilmez; yalnız bölümler arası
  /// normal boşluk kalır.
  Widget _marqueeSection() {
    return FutureBuilder<List<String>>(
      future: _marqueeFuture,
      builder: (context, snap) {
        final items = snap.data ?? const <String>[];
        if (items.isEmpty) return const SizedBox(height: 18);
        return Column(
          children: [
            const SizedBox(height: 18),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 22),
              child: Marquee(items: items),
            ),
            const SizedBox(height: 8),
          ],
        );
      },
    );
  }

  /// Kategori vitrini — yalnızca `GET /home-page-settings/one_cikan_kategoriler`
  /// içeriği gösterilir (`/kategoriler` yedeğine düşülmez). Uç boş dönerse
  /// bölüm, üst boşluğuyla birlikte hiç gösterilmez.
  Widget _categorySection() {
    return FutureBuilder<List<Category>>(
      future: _categoriesFuture,
      initialData: _catInit,
      builder: (context, snap) {
        final cats = snap.data ?? const <Category>[];
        if (cats.isEmpty) {
          if (snap.connectionState == ConnectionState.waiting) {
            return const Padding(
              padding: EdgeInsets.only(top: 18),
              child: SizedBox(
                height: 86,
                child: Center(
                  child: SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.5,
                      color: AppColors.primary,
                    ),
                  ),
                ),
              ),
            );
          }
          return const SizedBox.shrink();
        }
        return Padding(
          padding: const EdgeInsets.only(top: 18),
          child: SizedBox(
            // Kategori adı 2 satıra kadar (ör. "Kahvaltı & Brunch").
            height: 102,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 22),
              itemCount: cats.length,
              separatorBuilder: (_, __) => const SizedBox(width: 5),
              itemBuilder: (_, i) {
                final c = cats[i];
                return GestureDetector(
                  onTap: () => _openCategory(c.id, c.name),
                  child: SizedBox(
                    width: 72,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 58,
                          height: 58,
                          decoration: BoxDecoration(
                            color: AppColors.primarySoft,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Center(
                            child: CategoryIcon(
                              icon: c.icon,
                              id: c.id,
                              color: AppColors.primary,
                              size: 24,
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          c.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 12.5,
                            height: 1.2,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }

  /// Sponsorlu Restoranlar — silinen "Yaklaşan Etkinlikler" büyük kart
  /// tasarımı burada kullanılır (görsel + karartma + sponsor rozeti + isim).
  /// Sponsorlu mekanlar (ERP → Reklam → Ana Sayfa Popüler). Aktif reklam
  /// yoksa (boş liste) ya da yüklenirken başlık dahil bölüm hiç çizilmez.
  Widget _sponsoredSection() {
    return FutureBuilder<List<Place>>(
      future: _sponsoredFuture,
      initialData: _spoInit,
      builder: (context, snapshot) {
        final places = snapshot.data ?? const <Place>[];
        if (places.isEmpty) return const SizedBox.shrink();
        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 22),
              child: SectionHead('Sponsorlu Restoranlar'),
            ),
            SizedBox(
              height: 150,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 22),
                itemCount: places.length,
                separatorBuilder: (_, __) => const SizedBox(width: 14),
                itemBuilder: (_, i) => _sponsoredCard(places[i]),
              ),
            ),
          ],
        );
      },
    );
  }

  /// Öne Çıkan Etkinlikler — sponsorlu restoranlarla aynı büyük kart tasarımı.
  /// (ERP Reklam → `/reklam/etkinlikler`; kayıt yoksa bölüm gizli)
  Widget _featuredEventsSection() {
    return FutureBuilder<List<FeaturedEvent>>(
      future: _eventsFuture,
      initialData: _evtInit,
      builder: (context, snapshot) {
        final all = snapshot.data ?? const <FeaturedEvent>[];
        // Süresi geçmiş etkinlikleri ele; yaklaşan yoksa bölümü tamamen gizle.
        final events = all.where(_isUpcomingEvent).toList();
        if (events.isEmpty) return const SizedBox.shrink();
        return Column(
          children: [
            const SizedBox(height: 26),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 22),
              child: SectionHead('Öne Çıkan Etkinlikler'),
            ),
            SizedBox(
              height: 150,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 22),
                itemCount: events.length,
                separatorBuilder: (_, __) => const SizedBox(width: 14),
                itemBuilder: (_, i) => _eventCardBig(events[i]),
              ),
            ),
          ],
        );
      },
    );
  }

  /// Etkinlik süresi geçmemiş mi? Tarih ("YYYY-MM-DD") bugünden önce değilse
  /// (veya tarih yoksa) yaklaşan sayılır.
  bool _isUpcomingEvent(FeaturedEvent e) {
    if (e.date.trim().isEmpty) return true;
    final d = DateTime.tryParse(e.date.trim());
    if (d == null) return true;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    return !DateTime(d.year, d.month, d.day).isBefore(today);
  }

  /// Sponsorlu restoran büyük kartı.
  Widget _sponsoredCard(Place p) => _bigCard(
    image: p.thumb(ThumbSize.wide),
    badgeIcon: Icons.verified,
    badgeText: 'SPONSORLU',
    title: p.name,
    metaIcon: Icons.location_on_outlined,
    metaSvg: AppIcons.pin,
    metaText: p.subtitle, // il · ilçe (koordinat yoksa)
    trailing: p.distance, // koordinat varsa mesafe (sağda)
    onTap: () => _openDetail(p),
  );

  /// Öne çıkan etkinlik kartı — HTML'deki "Yaklaşan Etkinlikler" tasarımı:
  /// sol üstte tarih rozeti (gün + ay), altta tag çipi, başlık ve saat.
  Widget _eventCardBig(FeaturedEvent e) {
    final d = DateTime.tryParse(e.date);
    const months = [
      'OCA', 'ŞUB', 'MAR', 'NİS', 'MAY', 'HAZ', //
      'TEM', 'AĞU', 'EYL', 'EKİ', 'KAS', 'ARA',
    ];
    final day = d != null ? d.day.toString() : '';
    final month = d != null ? months[d.month - 1] : '';

    return GestureDetector(
      // Etkinlik detayı (REKLAM_ALANLARI_MOBIL.md §3). Eskiden dokununca
      // hiçbir şey olmuyordu.
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => EventDetailScreen(etkinlik: e.toEtkinlik()),
        ),
      ),
      child: SizedBox(
        width: MediaQuery.of(context).size.width * 0.84,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppRadius.card),
          child: Stack(
            fit: StackFit.expand,
            children: [
              NetImage(e.thumbWide.isNotEmpty ? e.thumbWide : e.image),
              Container(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      Color(0xA6080526),
                      Color(0x40080526),
                      Color(0x14080526),
                    ],
                    stops: [0.12, 0.6, 1.0],
                  ),
                ),
              ),
              // Tarih rozeti (sağ üst)
              if (day.isNotEmpty)
                Positioned(
                  top: 14,
                  right: 14,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          day,
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                            color: AppColors.primary,
                            height: 1,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          month,
                          style: const TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            color: AppColors.primary,
                            height: 1,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              // Gövde (sol alt)
              Positioned(
                left: 14,
                right: 14,
                bottom: 14,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.3),
                        ),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.music_note, size: 12, color: Colors.white),
                          SizedBox(width: 5),
                          Text(
                            'Etkinlik',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: Colors.white,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 7),
                    Text(
                      e.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                    // Saat · mekan adı (ERP Reklam etkinliğinde mekan gelir).
                    if (e.time.trim().isNotEmpty ||
                        e.mekanAd.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Row(
                        children: [
                          Icon(
                            e.time.trim().isNotEmpty
                                ? Icons.access_time
                                : Icons.storefront_outlined,
                            size: 13,
                            color: Colors.white,
                          ),
                          const SizedBox(width: 5),
                          Expanded(
                            child: Text(
                              [
                                e.time.trim(),
                                e.mekanAd,
                              ].where((s) => s.isNotEmpty).join(' · '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: Colors.white.withValues(alpha: 0.9),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Sponsorlu restoranlar ve öne çıkan etkinliklerde kullanılan büyük kart.
  Widget _bigCard({
    required String image,
    required IconData badgeIcon,
    required String badgeText,
    required String title,
    required IconData metaIcon,
    String? metaSvg,
    required String metaText,
    String trailing = '',
    VoidCallback? onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: SizedBox(
        width: MediaQuery.of(context).size.width * 0.84,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppRadius.card),
          child: Stack(
            fit: StackFit.expand,
            children: [
              NetImage(image),
              Container(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.centerLeft,
                    end: Alignment.centerRight,
                    colors: [Color(0xA6080526), Color(0x14080526)],
                  ),
                ),
              ),
              // Rozet (sol üst)
              Positioned(
                top: 14,
                left: 14,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(badgeIcon, size: 14, color: AppColors.primary),
                      const SizedBox(width: 5),
                      Text(
                        badgeText,
                        style: const TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.primary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Positioned(
                left: 14,
                right: 14,
                bottom: 14,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        metaSvg != null
                            ? AppSvgIcon(metaSvg, size: 12, color: Colors.white)
                            : Icon(metaIcon, size: 13, color: Colors.white),
                        const SizedBox(width: 5),
                        Expanded(
                          child: Text(
                            metaText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.white.withValues(alpha: 0.9),
                            ),
                          ),
                        ),
                        if (trailing.isNotEmpty) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.3),
                              ),
                            ),
                            child: Text(
                              trailing,
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Yatay kaydırmalı kompakt mekan rayı (PopCard).
  /// Gezi Rotaları rayını yeniden yükler (rota ekranlarından dönüşte çağrılır:
  /// yeni rota, beğeni/yorum değişimi listeye yansısın).
  void _refreshRoutes() {
    if (!mounted) return;
    setState(() {
      _popularRoutesFuture = RotaRepository.instance.populer(limit: 10);
    });
  }

  /// Rota ekranını açar ve dönüşte rayı tazeler.
  Future<void> _openRoutesAndRefresh(Future<void> Function() open) async {
    await open();
    _refreshRoutes();
  }

  /// Popüler gezi rotaları rayı — "Yeni Eklenenler" ile aynı şablon (yatay
  /// kaydırmalı kompakt kartlar). Rota yoksa bölüm tamamen gizlenir.
  Widget _routesRail() {
    return FutureBuilder<List<GeziRota>>(
      future: _popularRoutesFuture,
      builder: (context, snapshot) {
        final routes = snapshot.data ?? const <GeziRota>[];
        // Henüz yükleniyorsa yer tutucu göster; boş sonuçta bölümü gizle.
        if (routes.isEmpty) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 22),
                  child: SectionHead(
                    'Gezi Rotaları',
                    onAll: () => openDiscoverRoutes(context),
                  ),
                ),
                const SizedBox(
                  height: 186,
                  child: Center(
                    child: SizedBox(
                      width: 26,
                      height: 26,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.5,
                        color: AppColors.primary,
                      ),
                    ),
                  ),
                ),
              ],
            );
          }
          return const SizedBox.shrink();
        }
        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 22),
              child: SectionHead(
                'Gezi Rotaları',
                onAll: () =>
                    _openRoutesAndRefresh(() => openDiscoverRoutes(context)),
              ),
            ),
            SizedBox(
              height: 186,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 22),
                itemCount: routes.length,
                separatorBuilder: (_, __) => const SizedBox(width: 14),
                itemBuilder: (_, i) {
                  final r = routes[i];
                  return _RouteRailCard(
                    rota: r,
                    // Detaydan dönünce ray tazelenir (beğeni/yorum sayısı).
                    onTap: () => _openRoutesAndRefresh(
                      () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => RouteDetailScreen(rotaId: r.id),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _placeRail(
    String title,
    Future<List<Place>> future, {
    List<Place> initial = const [],
    List<Place> fallback = const [],
  }) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 22),
          child: SectionHead(title),
        ),
        SizedBox(
          height: 186,
          child: FutureBuilder<List<Place>>(
            future: future,
            initialData: initial,
            builder: (context, snapshot) {
              final data = snapshot.data;
              final places = (data == null || data.isEmpty) ? fallback : data;
              if (places.isEmpty) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(
                    child: SizedBox(
                      width: 26,
                      height: 26,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.5,
                        color: AppColors.primary,
                      ),
                    ),
                  );
                }
                return const Center(
                  child: Text(
                    'Şu an gösterilecek mekan yok',
                    style: TextStyle(fontSize: 13, color: AppColors.muted),
                  ),
                );
              }
              return ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 22),
                itemCount: places.length,
                separatorBuilder: (_, __) => const SizedBox(width: 14),
                itemBuilder: (_, i) {
                  final p = places[i];
                  // Rail başlığı + id → sayfa içinde benzersiz Hero etiketi.
                  // id yoksa (mock) etiket verme → çakışma olmaz.
                  final tag = p.id > 0 ? 'rail-$title-${p.id}' : null;
                  return PopCard(
                    place: p,
                    heroTag: tag,
                    onTap: () => _openDetail(p, heroTag: tag),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}

/// Popüler gezi rotası kompakt kartı — ana sayfadaki "Gezi Rotaları" rayı için
/// (PopCard/"Yeni Eklenenler" şablonuyla birebir aynı ölçü ve stil).
class _RouteRailCard extends StatelessWidget {
  final GeziRota rota;
  final VoidCallback? onTap;
  const _RouteRailCard({required this.rota, this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 168,
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: AppColors.line),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              height: 116,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  rota.kapakGorsel.isNotEmpty
                      ? NetImage(rota.kapakGorsel)
                      : Container(
                          color: AppColors.primarySoft,
                          child: const Center(child: ShipWheelIcon(size: 34)),
                        ),
                  // Beğeni rozeti (sol alt) — kart üzerinde küçük çip.
                  Positioned(
                    left: 10,
                    bottom: 10,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.55),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const AppSvgIcon(
                            AppIcons.heart,
                            size: 11,
                            color: Colors.white,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '${rota.begeniSayisi}',
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: Colors.white,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(13, 11, 13, 13),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    rota.baslik.isEmpty ? 'Adsız rota' : rota.baslik,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Row(
                    children: [
                      const AppSvgIcon(
                        AppIcons.pin,
                        size: 12,
                        color: AppColors.primary,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '${rota.durakSayisi} durak',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppColors.muted,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
