// Sözleşme/aydınlatma metinleri — uygulama içinde metin olarak gösterilir
// (PDF kullanılmaz). İçerik sırayla eklenir; henüz eklenmemiş metinler için
// kLegalTexts anahtarı bulunmaz ve ekranda "yakında" notu gösterilir.

/// Bir metnin tek bir bölümü: opsiyonel başlık + paragraflar.
/// Paragraf içinde `**...**` ile yazılan kısımlar kalın gösterilir.
class LegalSection {
  final String? heading;
  final List<String> paragraphs;
  const LegalSection({this.heading, this.paragraphs = const []});
}

/// Sunucudan gelen sözleşme gövdesini ([Sozlesme.icerik], `format: markdown`)
/// ekranda gösterilecek bölümlere ayırır (SOZLESMELER.md → "Gövde biçimi").
///
/// Kural: paragraflar boş satırla ayrılır; `1. Başlık` gibi numaralı ve tek
/// satırlık bloklar bölüm başlığı sayılır, sonrasındaki paragraflar o bölüme
/// bağlanır. `**...**` işaretleri korunur (görünümde kalın gösterilir).
List<LegalSection> parseLegalBody(String body) {
  final blocks = body
      .replaceAll('\r\n', '\n')
      .split(RegExp(r'\n{2,}'))
      .map((b) => b.trim())
      .where((b) => b.isNotEmpty)
      .toList();

  final headingRe = RegExp(r'^\d+(\.\d+)*[\.\)]\s+\S');
  final sections = <LegalSection>[];
  String? heading;
  var paragraphs = <String>[];

  void flush() {
    if (heading != null || paragraphs.isNotEmpty) {
      sections.add(LegalSection(heading: heading, paragraphs: paragraphs));
    }
    heading = null;
    paragraphs = <String>[];
  }

  for (final b in blocks) {
    final tekSatir = !b.contains('\n');
    if (tekSatir && headingRe.hasMatch(b) && b.length <= 120) {
      flush();
      heading = b;
    } else {
      paragraphs.add(b);
    }
  }
  flush();
  return sections;
}

/// Veri sorumlusu / hizmet sağlayıcı künyesi. Tüm metinlerde aynı bilgiler
/// kullanılır; değişiklik gerektiğinde yalnız burası güncellenir.
class LegalInfo {
  LegalInfo._();

  static const String unvan = 'Ömer Çelik';
  static const String vergiNo = '2390997498';
  static const String adres = 'Vi\u015fnezade Mah. S\u00fcleyman Seba Cad. No: 79 \u0130\u00e7 Kap\u0131 No: 1 Akaretler, Be\u015fikta\u015f - \u0130stanbul';
  static const String destekEposta = 'destek@gezgah.com';
  static const String kvkkEposta = 'info@gezgah.com';
}

/// Onay penceresinde (ilk giriş / sürüm değişikliği) sunulan zorunlu metinler.
/// Sıra, penceredeki gösterim sırasıdır (yeni-sozlesmeler.txt, 16.12.2026).
const List<String> kOnayGerekenSozlesmeler = [
  'Kullanıcı Sözleşmesi',
  'Gizlilik ve Kişisel Veriler Aydınlatma Metni',
];

/// Başlık → bölümler eşlemesi. Anahtar, Sözleşmeler listesindeki başlıkla aynı.
/// Kaynak: yeni-sozlesmeler.txt (16.12.2026). Eski 6 metnin (KVKK Aydınlatma,
/// Gizlilik, Çerez, İade ve Cayma, Açık Rıza Metni) yerini alır.
const Map<String, List<LegalSection>> kLegalTexts = {
  'Kullanıcı Sözleşmesi': [
    LegalSection(
      paragraphs: [
        '**Sürüm:** kullanici-v2 · **Yürürlük:** 16.12.2026',
      ],
    ),
    LegalSection(
      heading: '1. Taraflar ve kabul',
      paragraphs: [
        'İşbu Kullanıcı Sözleşmesi ("Sözleşme"), Ömer Çelik ("Gezgah", "biz") ile Gezgah mobil uygulamasını, gezgah.com web sitesini, QR menü sayfalarını ve bunlara bağlı hizmetleri ("Platform") kullanan gerçek kişi ("Kullanıcı", "siz") arasında kurulmuştur. Sözleşme, Kullanıcı\'nın uygulama içindeki onay kutusunu işaretlemesiyle kurulur. Onay anı, onaylanan sürüm ve hesap bilgisi elektronik olarak kaydedilir.',
        '**Hizmet sağlayıcı:** Ömer Çelik\n**Vergi numarası:** 2390997498\n**Adres:** Vişnezade Mah. Süleyman Seba Cad. No: 79 İç Kapı No: 1 Akaretler, Beşiktaş - İstanbul\n**Destek e-postası:** destek@gezgah.com\n**KVKK başvuru e-postası:** info@gezgah.com\n**Telefon:** 0552 701 77 73',
        'Ek-1 (İçerik Kuralları), Ek-2 (Kampanya Katılım Koşulları) ve Ek-3 (Gezgah Plus Abonelik, İade ve Cayma Koşulları) bu Sözleşme\'nin ayrılmaz parçasıdır.',
      ],
    ),
    LegalSection(
      heading: '2. Yaş ve ehliyet',
      paragraphs: [
        '18 yaşından küçük Kullanıcı, Platform\'u velisinin veya yasal temsilcisinin onayı ve gözetimiyle kullanabilir. Rezervasyon, ödeme ve abonelik gibi hukuki sonuç doğuran işlemleri yalnızca fiil ehliyetine sahip kişiler yapabilir.',
      ],
    ),
    LegalSection(
      heading: '3. Hizmetin kapsamı ve Gezgah\'ın rolü',
      paragraphs: [
        '3.1. Gezgah; mekânların (restoran, kafe, plaj, park, mesire alanı, otopark, müze vb.) keşfedilmesini, fotoğraf, özellik, menü, fiyat, çalışma saati, iletişim, konum ve yol tarifi bilgilerine ulaşılmasını, yemek ve mekân aramasını (sesli arama dâhil), favorilere eklemeyi, etkinlik ve kampanyaların görüntülenmesini, gezi rotası oluşturmayı ve paylaşmayı, rezervasyon talebi iletmeyi ve Kedy yapay zekâ asistanından yararlanmayı sağlayan dijital bir keşif platformudur.',
        '3.2. Gezgah, işletmelerin sunduğu mal ve hizmetlerin satıcısı veya sağlayıcısı değildir. Yeme-içme ve diğer hizmetlere ilişkin sözleşme Kullanıcı ile ilgili işletme arasında kurulur. Ödeme doğrudan işletmeye yapılır.',
        '3.3. Keşif ve arama ücretsizdir. Bazı ek özellikler Gezgah Plus üyeliğiyle sunulur (Ek-3).',
      ],
    ),
    LegalSection(
      heading: '4. Üyelik ve hesap güvenliği',
      paragraphs: [
        '4.1. Platform\'un bir bölümü üyelik olmadan kullanılabilir. Üyelikte Kullanıcı doğru, güncel ve kendisine ait bilgileri verir. Her kişi tek hesap kullanır; hesap devredilemez.',
        '4.2. Kullanıcı, hesabının güvenliğinden ve hesabı üzerinden yapılan işlemlerden sorumludur. Gezgah; güvenlik, dolandırıcılığın önlenmesi ve hukuki yükümlülükler nedeniyle telefon veya e-posta doğrulaması ya da ek bilgi isteyebilir.',
      ],
    ),
    LegalSection(
      heading: '5. Mekân bilgileri, menüler, fiyatlar ve filtreler',
      paragraphs: [
        '5.1. Mekân özellikleri, menüler, fiyatlar, iletişim bilgileri, çalışma saatleri, fotoğraflar, etkinlik ve kampanya bilgileri; işletme tarafından Gezgah Pro üzerinden, işletmenin Gezgah ekibine ilettiği bilgilerle veya Gezgah ekibinin saha ve içerik çalışmasıyla girilir.',
        '5.2. Fiyat, çalışma saati, doluluk, ürün bulunabilirliği, etkinlik içeriği ve benzeri bilgiler anlık değişebilir. Gezgah bilgilerin güncel kalması için makul özeni gösterir; işletmenin son dakika değişikliklerinden, hatalı bildirimlerinden ve üçüncü taraf kaynaklardaki hatalardan sorumlu değildir.',
        '5.3. Gezgah QR menü sisteminde yayınlanan menülerde Gezgah, kendisine iletilen bilgilerin teknik olarak doğru gösterilmesi için özen gösterir. Menü içeriği, fiyat, ürün açıklaması, alerjen, porsiyon, stok ve kampanya koşulları bakımından sorumluluk ilgili işletmeye aittir. Alerjen, kalori ve besin değeri bilgileri bilgilendirme amaçlıdır; kalori değerleri tahminî olabilir. Alerjisi veya özel beslenme ihtiyacı olan Kullanıcı sipariş öncesinde işletmeden teyit almalıdır.',
        '5.4. Otopark, Wi-Fi, çocuk alanı, engelsiz erişim, evcil hayvan uygunluğu, vale, mescit gibi filtreler işletme beyanına veya Gezgah ekibinin gözlemine dayanır ve keşfi kolaylaştırmak içindir. Kullanıcı kendisi için kritik olan özellikleri işletmeden teyit etmelidir.',
      ],
    ),
    LegalSection(
      heading: '6. Doğrulanmış ve manuel eklenen mekânlar; görseller',
      paragraphs: [
        '6.1. Doğrulanmış mekânlar, Gezgah ekibince incelenen veya işletmeyle temas kurularak doğrulanan mekânlardır. Manuel eklenen mekânlar keşif önerisi amacıyla eklenmiş olabilir ve bilgilerinin tamamı işletmece doğrulanmamış olabilir.',
        '6.2. Gezgah; kalite, güvenlik, hukuki uygunluk, işletme talebi veya teknik gereklilik nedeniyle bir mekânı yayına alabilir, gizleyebilir, kategorisini değiştirebilir veya yayından kaldırabilir.',
        '6.3. Mekân fotoğraf ve videoları Gezgah ekibince çekilebilir veya işletmece iletilebilir. Gezgah görselleri düzenleyebilir, sıralayabilir veya kaldırabilir.',
      ],
    ),
    LegalSection(
      heading: '7. Harita, konum ve açık alanlar',
      paragraphs: [
        '7.1. Uzaklık, rota ve yol tarifi bilgileri cihaz konumuna, harita sağlayıcısına ve bağlantı koşullarına göre değişebilir; mutlak doğruluğu garanti edilmez.',
        '7.2. Park, mesire alanı, plaj, koy ve otoparklara ilişkin bilgiler (özellikler, ücret, açık/kapalı durumu, doluluk) Gezgah ekibinin incelemesine veya mevcut kaynaklara dayanır; mevsim, hava durumu, idari kararlar ve tadilat nedeniyle değişebilir. Gezgah bu alanların kullanım güvenliğini veya anlık durumunu garanti etmez.',
      ],
    ),
    LegalSection(
      heading: '8. Sponsorlu içerikler ve reklamlar',
      paragraphs: [
        '8.1. Platform\'da ana sayfada, arama sonuçlarında, kategori ve mekân sayfalarında, video alanlarında ve bildirimlerde reklam veya sponsorlu içerik gösterilebilir. Bu içerikler "sponsorlu", "reklam" veya "öne çıkan" ibaresiyle diğer içeriklerden açıkça ayrılır.',
        '8.2. Sponsorlu gösterim, Gezgah\'ın ilgili işletmenin hizmet kalitesini garanti ettiği anlamına gelmez. Reklam veren işletmenin hizmet, fiyat, kampanya ve taahhütlerinden o işletme sorumludur.',
      ],
    ),
    LegalSection(
      heading: '9. Rezervasyon',
      paragraphs: [
        '9.1. Kullanıcı, anlaşmalı işletmeler için rezervasyon talebi oluşturabilir. Talebin iletilmesi rezervasyonun kesinleştiği anlamına gelmez; rezervasyon işletmenin onayıyla kesinleşir. İşletme talebi onaylayabilir, reddedebilir veya farklı saat önerebilir.',
        '9.2. İşletme; kapasite, özel gün, hava koşulları veya operasyonel nedenlerle rezervasyonu iptal edebilir veya değiştirebilir. Kullanıcı uygulama bildirimi, SMS, e-posta, telefon veya WhatsApp ile bilgilendirilir.',
        '9.3. Kullanıcı gelemeyeceği rezervasyonu makul süre önce iptal eder.',
        '9.4. Gezgah üzerinden depozito veya ön ödeme alınmamaktadır. Rezervasyonlarda ön ödeme özelliği ileride sunulursa tutar, iptal ve iade koşulları ödemeden önce Kullanıcı\'ya açıkça gösterilir ve ayrıca onayı alınır.',
      ],
    ),
    LegalSection(
      heading: '10. QR menü ve QR sipariş',
      paragraphs: [
        'QR sipariş özelliğinin açık olduğu işletmelerde verilen sipariş işletmeye iletilir. Bu özellik bir ödeme aracı değildir; tahsilat işletme tarafından yapılır.',
      ],
    ),
    LegalSection(
      heading: '11. Kampanyalar',
      paragraphs: [
        '11.1. İşletmeler Platform\'da üç türde kampanya yayınlayabilir: (a) tüm menüde indirim, (b) ürün bazlı indirim, (c) "1 alana 1 bedava" ve benzeri koşullu kampanyalar.',
        '11.2. Kampanyayı düzenleyen ve uygulamakla yükümlü olan, kampanyayı yayınlayan işletmedir. İşletme kampanyanın geçerli olduğu gün ve saatleri ve kampanyadan yararlanabilecek toplam kişi sayısını belirler.',
        '11.3. Kampanyadan, işletmede yetkili kişinin gösterdiği QR kodu Gezgah uygulamasıyla okutarak yararlanırsınız. Kampanya önceden ayırtılamaz ve rezerve edilemez; kontenjan, QR kodu okutma sırasına göre dolar. Siz işletmeye ulaşmadan veya QR kodu okutmadan önce son hak başka bir kullanıcı tarafından kullanılabilir ve kampanya size kalmayabilir.',
        '11.4. Kampanyadan yararlanma koşullarının tamamı Ek-2\'de düzenlenmiştir.',
      ],
    ),
    LegalSection(
      heading: '12. Kedy yapay zekâ asistanı',
      paragraphs: [
        '12.1. Kedy; mekân arama, filtreleme, öneri ve sohbet deneyimi sunan yapay zekâ destekli bir asistandır. Yanıtlar Platform\'daki bilgiler ve yapay zekâ modelinin çıktılarıyla üretilir; her zaman doğru, güncel veya eksiksiz olmayabilir.',
        '12.2. Kedy\'nin yanıtları bağlayıcı bir taahhüt, sağlık veya gıda güvenliği tavsiyesi, hukuki ya da finansal görüş değildir. Fiyat, alerjen ve kampanya bilgilerinde işletmenin güncel beyanı esas alınır.',
        '12.3. Kullanıcı Kedy\'ye sağlık bilgisi, şifre, ödeme bilgisi veya başkasına ait kişisel veri yazmamalıdır.',
      ],
    ),
    LegalSection(
      heading: '13. Favoriler, değerlendirme ve puan',
      paragraphs: [
        '13.1. Kullanıcı mekân ve etkinlikleri favorilerine ekleyebilir; favoriler hesabında saklanır.',
        '13.2. Kullanıcı işletmelere puan ve yorum verebilir ("değerlendirme"). Değerlendirmeler Gezgah\'ta herkese açık yayınlanmaz; yalnızca ilgili işletmenin yetkili hesabına Gezgah Pro üzerinden gösterilir ve hizmet kalitesinin ölçülmesi için Gezgah tarafından işlenir. Gezgah ileride değerlendirmeleri herkese açık hâle getirirse, önceden verilmiş değerlendirmeler Kullanıcı ayrıca bilgilendirilmeden ve kendisine seçim hakkı tanınmadan yayınlanmaz.',
        '13.3. Değerlendirmeler Ek-1\'deki kurallara tabidir.',
      ],
    ),
    LegalSection(
      heading: '14. Gezi rotaları ve kullanıcı içeriği',
      paragraphs: [
        'Gezi rotaları, rota yorumları, yüklenen görseller ve bunlara verilen beğeni/beğenmeme tepkileri herkese açıktır ve Ek-1\'deki İçerik Kuralları\'na tabidir.',
      ],
    ),
    LegalSection(
      heading: '15. Bildirimler ve iletişim',
      paragraphs: [
        '15.1. Hesap, güvenlik, rezervasyon ve sözleşme değişikliği gibi hizmete ilişkin bilgilendirmeler uygulama içi bildirim, anlık bildirim, SMS, e-posta veya WhatsApp mesajıyla yapılır.',
        '15.2. Genel duyurular, yenilikler ve bilgilendirmeler Gezgah\'ın resmî WhatsApp kanalından paylaşılır. Kanalı takip etmek isteğe bağlıdır ve dilediğiniz an bırakılabilir. Kanalın kullanımı ayrıca WhatsApp\'ın kendi koşullarına tabidir. Hukuki sonuç doğuran bildirimler yalnızca kanaldan yapılmaz; ayrıca uygulama içinden iletilir.',
        '15.3. Reklam, kampanya ve tanıtım içerikli iletiler yalnızca ayrıca verdiğiniz Ticari Elektronik İleti İzni kapsamında gönderilir. Bu izni vermemek Platform\'u kullanmanıza engel değildir.',
      ],
    ),
    LegalSection(
      heading: '16. Kullanıcının yükümlülükleri',
      paragraphs: [
        'Kullanıcı Platform\'u hukuka ve dürüstlük kuralına uygun kullanır. Sahte hesap açmak, başkası adına işlem yapmak, işletmeleri yanıltmak, hileli rezervasyon oluşturmak, kampanyaları kötüye kullanmak, QR kodlarını kopyalamak, bot veya otomasyon kullanmak, veri kazımak, tersine mühendislik yapmak, yanlış konum veya kimlik bilgisi vermek ve Platform\'un güvenliğini zorlamak yasaktır.',
      ],
    ),
    LegalSection(
      heading: '17. Fikrî mülkiyet',
      paragraphs: [
        'Gezgah adı ve logosu, Kedy markası, yazılım, tasarım, arayüz, veri tabanı yapısı, kategori ve filtre kurgusu ile Gezgah\'ın ürettiği metin, fotoğraf ve videolar Gezgah\'a veya lisans verenlerine aittir. Kullanıcı\'ya yalnızca kişisel, sınırlı, devredilemez ve münhasır olmayan bir kullanım hakkı tanınır; içerikler Gezgah\'ın yazılı izni olmadan kopyalanamaz, çoğaltılamaz, ticari amaçla kullanılamaz.',
      ],
    ),
    LegalSection(
      heading: '18. Hizmet değişiklikleri ve erişim',
      paragraphs: [
        'Gezgah Platform\'un özelliklerini geliştirebilir, değiştirebilir veya kaldırabilir. Bakım, güvenlik, teknik arıza veya mevzuata uyum nedeniyle erişim geçici olarak kesilebilir. Ücretli bir özelliğin kaldırılması hâlinde kullanılmayan döneme ilişkin tüketici hakları saklıdır.',
      ],
    ),
    LegalSection(
      heading: '19. Sorumluluk',
      paragraphs: [
        '19.1. Gezgah Platform\'u makul özenle sunar. İşletmelerin fiilî hizmet kalitesinden, fiyatlandırmasından, ürünlerinden, menü ve alerjen bilgisinden, kampanyayı uygulamasından, rezervasyon kapasitesinden ve etkinlik iptallerinden ilgili işletme sorumludur. Gezgah; üçüncü taraf harita, ödeme ve iletişim altyapılarından, internet bağlantısından ve cihaz sorunlarından kaynaklanan aksaklıklardan sorumlu değildir.',
        '19.2. Bu Sözleşme\'nin hiçbir hükmü Gezgah\'ın kastından veya ağır kusurundan doğan sorumluluğunu ve tüketicinin emredici hükümlerden doğan haklarını sınırlamaz.',
      ],
    ),
    LegalSection(
      heading: '20. Hesabın silinmesi, askıya alınması ve fesih',
      paragraphs: [
        '20.1. Kullanıcı hesabını Hesabım ekranından dilediği an silebilir. Silme sonrasında kişisel veriler, mevzuattaki saklama yükümlülükleri ve devam eden uyuşmazlıklar saklı kalmak üzere silinir, yok edilir veya anonim hâle getirilir.',
        '20.2. Gezgah; Sözleşme\'ye aykırılık, sahte işlem, güvenlik tehdidi veya işletmelere ve diğer kullanıcılara zarar verilmesi hâlinde hesabı askıya alabilir veya kapatabilir. Kullanıcı\'ya gerekçesi bildirilir; Kullanıcı destek@gezgah.com üzerinden itiraz edebilir.',
      ],
    ),
    LegalSection(
      heading: '21. Sözleşme değişiklikleri',
      paragraphs: [
        'Gezgah; mevzuat, Platform özellikleri veya veri işleme faaliyetlerindeki değişiklikler nedeniyle bu Sözleşme\'yi güncelleyebilir. Esaslı değişiklikler yürürlüğe girmeden önce uygulama içinde yeniden onayınıza sunulur ve ayrıca WhatsApp kanalından duyurulur. Yeni sürümü onaylamayan Kullanıcı hesabını silebilir; onaylanmayan sürüm o Kullanıcı bakımından geçmişe dönük sonuç doğurmaz.',
      ],
    ),
    LegalSection(
      heading: '22. Kişisel veriler',
      paragraphs: [
        'Kişisel verilerin işlenmesine ilişkin bilgiler Gizlilik ve Kişisel Veriler Aydınlatma Metni\'nde yer alır. Bu metin bir sözleşme hükmü değil, bilgilendirmedir.',
      ],
    ),
    LegalSection(
      heading: '23. Uygulanacak hukuk ve uyuşmazlık',
      paragraphs: [
        'Bu Sözleşme Türk hukukuna tabidir. Tüketici sıfatını taşıyan Kullanıcı, 6502 sayılı Kanun\'daki parasal sınırlara göre yerleşim yerindeki veya işlemin yapıldığı yerdeki Tüketici Hakem Heyeti\'ne veya Tüketici Mahkemesi\'ne başvurabilir.',
      ],
    ),
    LegalSection(
      heading: 'EK-1: İÇERİK KURALLARI (GEZİ ROTALARI, YORUM VE DEĞERLENDİRMELER)',
      paragraphs: [
        '1. Kapsam. Bu kurallar; gezi rotalarını, rota yorumlarını, işletmelere verilen puan ve yorumları (değerlendirmeler), yüklenen görselleri ve bunlara verilen beğeni/beğenmeme tepkilerini ("Kullanıcı İçeriği") kapsar.',
        '2. Gezi rotaları. Rota; sıralı mekân listesi, başlık, açıklama, kapak görseli, durak notları ve Kullanıcı\'nın beyan ettiği harcama bilgisinden oluşur. Rota "herkese açık" veya "gizli" yayınlanabilir. Herkese açık rotalar Platform\'da ve Gezgah\'ın tanıtım mecralarında, rotayı oluşturanın adı ve profil görseliyle gösterilir. Gizli rotaları yalnızca sahibi görür. Rota oluşturma özelliği Gezgah Plus üyeliğine bağlı olabilir.',
        '3. Bir mekânın rotada yer alması, o mekânla Gezgah arasında ticari ilişki bulunduğu veya mekânın rotayı onayladığı anlamına gelmez. Rota içeriği ve harcama bilgisi, rotayı oluşturanın kişisel görüş ve beyanıdır.',
        '4. Rota sahibi rotasını düzenleyebilir, gizleyebilir, yorumlara kapatabilir veya silebilir. Rota silindiğinde bağlı yorum ve tepkiler de erişilemez olur. Rotadan üretilip üçüncü kişilerce indirilmiş paylaşım görselleri Gezgah\'ın kontrolünde olmadığından silme işlemi bu kopyaları kapsamaz.',
        '5. Değerlendirmeler. Değerlendirmeler herkese açık yayınlanmaz; yalnızca ilgili işletmeye gösterilir. Her üyenin bir mekân için tek değerlendirmesi olur; yeni gönderim eskisini günceller. Değerlendirmeler ve rota yorumları gerçek ve kişisel deneyime dayanmalıdır. Ücret, indirim, hediye veya başka bir menfaat karşılığı yazılan, birden çok hesapla tekrarlanan, rakip işletmeyi hedef alan veya puanı yapay biçimde etkilemeye yönelik değerlendirmeler yasaktır. Bir kampanyadan yararlanmış olmak tek başına değerlendirme yazmaya engel değildir; ancak işletme kampanyayı olumlu yorum şartına bağlayamaz.',
        '6. Beğeni ve beğenmeme tepkileri yalnızca sıralama verisidir; içeriğin doğruluğunu onaylamaz. İşletme yetkilileri kendi işletmelerinin yer aldığı rotalara işletme rozetiyle yorum yapabilir.',
        '7. Yasaklı içerik. Hakaret, küfür, tehdit, nefret söylemi ve ayrımcılık; asılsız suçlama ve iftira; üçüncü kişilere ait kişisel veriler (çalışan adı, telefon numarası, araç plakası, kamera görüntüsü vb.); gizli reklam, spam ve başka platformlara yönlendirme; hukuka aykırı ürün veya hizmet tanıtımı; müstehcen içerik; başkasının kimliğine bürünme; otomatik araç veya çok sayıda hesapla manipülasyon; ilgisiz içerik.',
        '8. Lisans. Kullanıcı İçeriği üzerindeki haklar içeriği oluşturana aittir. Kullanıcı, içeriğini yayınlamakla Gezgah\'a; içeriğin Platform\'da ve Platform\'un tanıtım mecralarında kullanılması, çoğaltılması, yayılması, işlenmesi (boyutlandırma, kapak ve paylaşım görseli üretimi gibi) ve umuma iletilmesi için dünya çapında, bedelsiz, alt lisans verilebilir, münhasır olmayan bir kullanım hakkı tanır. İçerik silindiğinde bu hak ileriye dönük olarak sona erer.',
        '9. Kullanıcı; yüklediği görsellerin kendisine ait olduğunu veya gerekli izinleri aldığını, görsellerdeki kişilerin rızasının bulunduğunu ve içeriğin üçüncü kişilerin haklarını ihlal etmediğini beyan eder.',
        '10. Moderasyon. Gezgah, 5651 sayılı Kanun kapsamında yer sağlayıcıdır; Kullanıcı İçeriğini yayından önce denetlemekle yükümlü değildir. Kurallara aykırı içeriği kaldırabilir, gizleyebilir veya sıralamasını değiştirebilir; tekrarı hâlinde hesabı askıya alabilir. İçeriği kaldırılan Kullanıcı\'ya bilgi verilir. Kaldırma, içeriğin hukuka aykırılığının kabulü anlamına gelmez.',
        '11. Bildirim. Hukuka aykırı olduğu düşünülen içerik; içeriğin adresi, ihlalin niteliği ve gerekçesiyle destek@gezgah.com adresine bildirilir. Bildirimler makul sürede değerlendirilir.',
        '12. Kullanıcı İçeriği onu oluşturanın görüşüdür; Gezgah içeriğin doğruluğunu taahhüt etmez. Beğeni sayıları ve rota istatistikleri bilgilendirme amaçlıdır.',
      ],
    ),
    LegalSection(
      heading: 'EK-2: KAMPANYA KATILIM KOŞULLARI',
      paragraphs: [
        '1. Kampanyanın tarafı. Kampanyalar ilgili işletme tarafından Gezgah Pro üzerinden oluşturulur. İndirim oranını, kapsamdaki ürünleri, geçerli gün ve saatleri ve kampanyadan yararlanabilecek toplam kişi sayısını (kontenjan) işletme belirler. Kampanyayı uygulamakla yükümlü olan işletmedir. Gezgah kampanyanın duyurulmasına ve kullanımın doğrulanmasına aracılık eder; satışın tarafı değildir.',
      ],
    ),
    LegalSection(
      heading: '2. Kampanya türleri.',
      paragraphs: [
        'a) Tüm menüde indirim: Belirtilen oran, kampanya ekranında gösterilen istisnalar dışında tüm menü ürünlerine uygulanır.\nb) Ürün bazlı indirim: İndirim yalnızca kampanyada belirtilen ürünlere uygulanır.\nc) Koşullu kampanya ("1 alana 1 bedava" vb.): Fayda, kampanya ekranında belirtilen koşulun yerine getirilmesine bağlıdır; bedelsiz verilecek ürün kampanya ekranında belirtilen üründür.\nMevzuat gereği alkollü içkiler ve tütün mamulleri hiçbir kampanyanın kapsamında değildir.',
        '3. Yararlanma. Kampanyadan yararlanmak için hesabınıza giriş yapmış olmanız ve işletmede, yetkili kişinin Gezgah Pro uygulamasında gösterdiği QR kodu Gezgah uygulamasıyla okutmanız gerekir. Kampanya hakkı yalnızca QR kodun okutulduğu ve sistemin kullanımı onayladığı anda doğar. QR kod okutulmadan kampanya uygulanmaz.',
      ],
    ),
    LegalSection(
      heading: '4. Süre, kontenjan ve rezerve edilememe.',
      paragraphs: [
        '4.1. Kampanya yalnızca işletmenin belirlediği gün ve saat aralığında ve belirlediği toplam kişi sayısı (kontenjan) dolmadığı sürece geçerlidir. Süre bittiğinde veya kontenjan dolduğunda kampanya kendiliğinden sona erer.\n4.2. Kampanya önceden ayırtılamaz, rezerve edilemez ve sizin adınıza bekletilemez. Kampanyayı uygulamada görüntülemeniz, favorilerinize eklemeniz, işletmeye rezervasyon yaptırmanız, işletmeye doğru yola çıkmanız, işletmeye gelmiş veya sipariş vermiş olmanız size kampanya hakkı kazandırmaz.\n4.3. Kontenjan, QR kodu okutma sırasına göre dolar. Siz işletmeye ulaşmadan veya QR kodu okutmadan hemen önce son hak başka bir kullanıcı tarafından kullanılabilir; bu durumda kampanya size kalmaz ve ürün veya hizmet için işletmenin normal fiyatı uygulanır.\n4.4. Uygulamada gösterilen kalan kişi sayısı bilgilendirme amaçlıdır ve anlık değişir; gösterilen sayı ile QR okutma anındaki durum farklı olabilir.\n4.5. Kontenjanın dolması veya sürenin bitmesi nedeniyle kampanyadan yararlanamamanız hâlinde Gezgah\'ın ve işletmenin kampanyayı uygulama, yol ve zaman masrafınızı karşılama veya başka bir telafi sunma yükümlülüğü yoktur.',
        '5. Tek kullanım. Her Kullanıcı aynı kampanyadan yalnızca bir kez yararlanabilir. Kullanım hakkı kişiseldir; devredilemez, satılamaz, nakde çevrilemez, sonraki bir tarihe aktarılamaz.',
        '6. Birleştirme. İşletme kampanya ekranında aksini belirtmedikçe kampanyalar birbiriyle ve işletmenin diğer indirimleriyle birleştirilemez.',
        '7. Kullanımın kaydı. QR kodun okutulmasıyla kullanım kaydedilir ve kontenjandan düşülür. Sipariş vermeden önce QR kodu okutup kampanyanın onaylandığını görmeniz önerilir. Kayıttan sonra siparişten vazgeçilirse kullanım hakkının iadesi işletmenin onayına bağlıdır. Ürünün tükenmesi gibi işletmeden kaynaklanan nedenlerle kampanya uygulanamazsa kullanım hakkınız iade edilir.',
        '8. Fiyat. İndirim, işletmenin menüsünde yer alan tüm vergiler dâhil satış fiyatı üzerinden hesaplanır. İndirim oranının, indirimden önceki fiyatın ve kampanya koşullarının doğruluğundan işletme sorumludur.',
        '9. Değişiklik ve sona erme. İşletme kampanyayı ileriye dönük olarak değiştirebilir veya sona erdirebilir. Değişiklikten önce QR kod okutularak kazanılmış kullanım hakkı bundan etkilenmez.',
        '10. Kötüye kullanım. Birden fazla hesap açılması, QR kodun kopyalanması veya ekran görüntüsüyle kullanılması, sistemin yanıltılması hâllerinde Gezgah ilgili kullanımı geçersiz sayabilir ve hesabı askıya alabilir.',
        '11. Şikâyet. Kampanya uygulanmaz veya eksik uygulanırsa önce işletmeye, sonuç alınamazsa destek@gezgah.com adresine başvurabilirsiniz. Gezgah kullanım kayıtlarını inceler, işletmeden açıklama ister ve sonucu size bildirir. İşletmeye karşı Tüketici Hakem Heyeti\'ne veya Tüketici Mahkemesi\'ne başvurma hakkınız saklıdır.',
      ],
    ),
    LegalSection(
      heading: 'EK-3: GEZGAH PLUS ABONELİK, İADE VE CAYMA KOŞULLARI (ÖN BİLGİLENDİRME)',
      paragraphs: [
        '1. Sağlayıcı. Ömer Çelik, vergi numarası 2390997498, Vişnezade Mah. Süleyman Seba Cad. No: 79 İç Kapı No: 1 Akaretler, Beşiktaş - İstanbul, destek@gezgah.com, 0552 701 77 73.',
        '2. Hizmetin niteliği. Gezgah Plus, uygulama içinden satın alınan dijital içerik ve abonelik hizmetidir; fiziksel ürün veya teslimat yoktur. Abonelik, satın almanın tamamlanmasıyla anında kullanıma açılır. Kapsam, süre ve tüm vergiler dâhil toplam bedel satın alma ekranında gösterilir.',
        '3. Ödeme. Bedel iOS\'ta Apple App Store, Android\'de Google Play üzerinden tahsil edilir. Gezgah kart bilgilerinize erişmez.',
        '4. Otomatik yenileme ve iptal. Abonelik, dönem bitiminden en az 24 saat önce iptal edilmedikçe aynı süreyle kendiliğinden yenilenir. İptal, cihazınızın uygulama mağazası hesap ayarlarından dilediğiniz an yapılabilir ve mevcut dönemin sonunda geçerli olur; dönem sonuna kadar Plus özelliklerini kullanmaya devam edersiniz. Ücretsiz deneme sunulmuşsa, deneme bitiminden en az 24 saat önce iptal edilmeyen abonelik ücretli olarak devam eder.',
        '5. Cayma hakkı. Mesafeli Sözleşmeler Yönetmeliği\'nin 15. maddesi uyarınca, elektronik ortamda anında ifa edilen hizmetlere ve tüketiciye anında teslim edilen gayrimaddi mallara ilişkin sözleşmelerde cayma hakkı kullanılamaz. Gezgah Plus satın alma anında kullanıma açıldığından 14 günlük cayma hakkı bulunmamaktadır. Satın alma ekranında bu bilgiyi gördüğünüzü ve hizmetin hemen başlamasını istediğinizi ayrıca onaylarsınız.',
        '6. İade. Hizmetin teknik arıza nedeniyle hiç sunulamaması, mükerrer veya hatalı tahsilat hâllerinde iade talep edebilirsiniz. Talepler öncelikle satın almanın yapıldığı mağaza üzerinden iletilir (Apple için reportaproblem.apple.com, Google Play için mağaza içi iade akışı); ayrıca destek@gezgah.com adresine hesap bilgisi, satın alma tarihi ve makbuz numarasıyla yazabilirsiniz. Onaylanan iadeler ödemenin yapıldığı yöntemle yapılır.',
        '7. Şikâyet ve uyuşmazlık. Şikâyetlerinizi destek@gezgah.com adresine iletebilir; parasal sınırlara göre Tüketici Hakem Heyeti\'ne veya Tüketici Mahkemesi\'ne başvurabilirsiniz.',
      ],
    ),
  ],
  'Gizlilik ve Kişisel Veriler Aydınlatma Metni': [
    LegalSection(
      paragraphs: [
        '**Sürüm:** aydinlatma-v2 · **Yürürlük:** 16.12.2026',
      ],
    ),
    LegalSection(
      paragraphs: [
        'Bu metin, 6698 sayılı Kişisel Verilerin Korunması Kanunu ("KVKK") m.10 uyarınca sizi bilgilendirmek için hazırlanmıştır; önceki KVKK Aydınlatma Metni, Gizlilik Politikası ve Çerez Politikası\'nın yerini alır. Bu metni okumanız bir rıza beyanı değildir.',
      ],
    ),
    LegalSection(
      heading: '1. Veri sorumlusu',
      paragraphs: [
        '**Veri sorumlusu:** Ömer Çelik ("Gezgah")\n**Vergi numarası:** 2390997498\n**Adres:** Vişnezade Mah. Süleyman Seba Cad. No: 79 İç Kapı No: 1 Akaretler, Beşiktaş - İstanbul\n**KVKK başvuru e-postası:** info@gezgah.com · Destek: destek@gezgah.com',
      ],
    ),
    LegalSection(
      heading: '2. İşlenen kişisel veriler',
      paragraphs: [
        '**a) Kimlik ve iletişim:** ad, soyad, telefon numarası, e-posta; isteğe bağlı profil görseli, doğum tarihi, cinsiyet.\n**b) Kullanım ve tercih:** arama geçmişi, favoriler, görüntülenen mekân ve etkinlikler, dil ve bildirim tercihleri.\n**c) Rezervasyon ve sipariş:** tarih, saat, kişi sayısı, talep notu, durum; QR sipariş içeriği.\n**d) Kampanya:** yararlanılan kampanya, ilgili işletme, QR kodun okutulduğu tarih ve saat, kullanım durumu.\n**e) Kullanıcı içeriği:** gezi rotaları, rota yorumları, tepkiler, yüklenen görseller, gönderim tarihi; işletmelere verdiğiniz puan ve yorumlar (değerlendirmeler).\n**f) Konum:** yalnızca izin verdiğinizde cihazın anlık konumu.\n**g) Ses:** yalnızca sesli aramayı başlattığınızda, arama sorgusuna dönüştürülen ses girdisi.\n**h) Kedy:** asistana yazdığınız veya söylediğiniz sorgular ve verilen yanıtlar.\n**i) Abonelik:** Gezgah Plus abonelik durumu. Ödeme Apple App Store veya Google Play üzerinden alınır; kart bilgileriniz Gezgah\'a ulaşmaz.\n**j) Cihaz ve işlem güvenliği:** cihaz belirteci, işletim sistemi, uygulama sürümü, IP adresi, oturum ve işlem kayıtları, hata kayıtları, bildirim belirteci.\n**k) İzin ve onay kayıtları:** sözleşme onayı, açık rıza ve ticari ileti izni/ret kayıtları (tarih, saat, sürüm, kanal).\n**l) Destek ve iletişim:** e-posta, telefon veya WhatsApp üzerinden bize ilettiğiniz talep ve yazışmalar.',
      ],
    ),
    LegalSection(
      heading: '3. İşleme amaçları ve hukuki sebepler',
      paragraphs: [
        'a) Üyeliğin oluşturulması, kimlik doğrulama, keşif, arama, sesli arama, favori, harita, rota, rezervasyon, QR sipariş ve Kedy hizmetlerinin sunulması; Plus aboneliğinin doğrulanması — sözleşmenin kurulması ve ifası (KVKK m.5/2-c).\nb) Kampanya kullanımının doğrulanması, kişi başı tek kullanım ve kontenjan kuralının uygulanması — sözleşmenin ifası (m.5/2-c).\nc) Hizmete ilişkin bilgilendirmelerin (hesap, güvenlik, rezervasyon, sözleşme değişikliği) iletilmesi — sözleşmenin ifası (m.5/2-c).\nd) Güvenliğin sağlanması, dolandırıcılık ve kötüye kullanımın önlenmesi, içerik moderasyonu, hata giderme, hizmetin geliştirilmesi, anonim istatistik üretimi, değerlendirmelerin ilgili işletmeye gösterilmesi — meşru menfaat (m.5/2-f).\ne) İşlem ve trafik kayıtlarının, muhasebe kayıtlarının ve ticari ileti izin kayıtlarının tutulması; yetkili makam taleplerinin karşılanması — hukuki yükümlülük (m.5/2-ç) ve kanunlarda açıkça öngörülme (m.5/2-a).\nf) Şikâyet ve uyuşmazlıkların çözümü — bir hakkın tesisi, kullanılması veya korunması (m.5/2-e).\ng) Herkese açık yayınladığınız rota ve yorumlarda ad ve profil görselinizin gösterilmesi — sözleşmenin ifası (m.5/2-c) ve tarafınızca alenileştirme (m.5/2-d).\nh) Konum verisiyle yakındaki mekânların ve uzaklığın gösterilmesi — açık rıza (m.5/1).\ni) Kullanım verilerinize göre kişiselleştirilmiş kampanya, sponsorlu mekân ve öneri sunulması; pazarlama amaçlı tanımlayıcıların kullanılması — açık rıza (m.5/1).\nj) Reklam, kampanya ve tanıtım içerikli iletilerin gönderilmesi — açık rıza (m.5/1) ve 6563 sayılı Kanun kapsamındaki onay.',
      ],
    ),
    LegalSection(
      heading: '4. Toplama yöntemi',
      paragraphs: [
        'Veriler; üyelik formu, hesap, rezervasyon, kampanya (QR okutma), değerlendirme ve rota ekranları, Kedy sohbeti, sesli arama, cihaz izinleri, çerez ve benzeri teknolojiler, destek talepleri ve sistem kayıtları aracılığıyla otomatik veya kısmen otomatik yollarla toplanır.',
      ],
    ),
    LegalSection(
      heading: '5. Kampanyalarda paylaşım',
      paragraphs: [
        'QR kodu okuttuğunuzda kampanya kullanımınız (hesabınız, kampanya, işletme, tarih ve saat) kaydedilir; bu kayıt kişi başı tek kullanım ve kontenjan kuralının uygulanması için zorunludur. İşletmeye kampanyanın geçerli olduğu ve kullanıldığı bilgisi ile kullanımı doğrulamak için gerekli asgari bilgi (profil adınız gibi) gösterilir. Telefon numaranız ve e-posta adresiniz kampanya nedeniyle işletmeyle paylaşılmaz. İşletmelere sunulan kampanya raporları toplu ve kimliksizdir.',
      ],
    ),
    LegalSection(
      heading: '6. Konum ve mikrofon',
      paragraphs: [
        'Konum paylaşımı isteğe bağlıdır; yalnızca yakınlık, harita ve yol tarifi için kullanılır, sürekli takip yapılmaz. Mikrofon yalnızca sesli aramayı başlattığınızda kullanılır; arka planda dinleme yapılmaz. Her iki izin cihaz ayarlarından kapatılabilir; kapalıyken temel özellikler çalışmaya devam eder.',
      ],
    ),
    LegalSection(
      heading: '7. Kedy',
      paragraphs: [
        'Kedy\'ye ilettiğiniz sorgular yanıt üretmek, güvenlik kontrolleri yapmak ve hizmet kalitesini iyileştirmek için işlenir. Yanıtların üretilmesinde OpenAI (ABD) yapay zekâ altyapısı kullanılır; sorgunuz yanıt üretilmesi için bu sağlayıcıya iletilir. Kedy\'ye sağlık bilgisi gibi özel nitelikli veri, şifre, ödeme bilgisi veya başkasına ait kişisel veri yazmayınız.',
      ],
    ),
    LegalSection(
      heading: '8. Herkese açık içerik ve değerlendirmeler',
      paragraphs: [
        'Bir rotayı herkese açık yayınladığınızda veya bir rotaya yorum yaptığınızda adınız, profil görseliniz, içerik metniniz, görselleriniz ve gönderim tarihi diğer kullanıcılara ve internet kullanıcılarına görünür. İçeriğinizi dilediğiniz an düzenleyebilir, gizleyebilir veya silebilirsiniz; silinen içerik yedeklerde kısa süre kalabilir.',
        'İşletmelere verdiğiniz puan ve yorumlar herkese açık yayınlanmaz; yalnızca ilgili işletmenin yetkili hesabına gösterilir.',
      ],
    ),
    LegalSection(
      heading: '9. Verilerin aktarıldığı taraflar',
      paragraphs: [
        'Kişisel verileriniz satılmaz. Yalnızca aşağıdaki alıcılara, belirtilen amaçla sınırlı aktarılır:\na) İlgili işletme: rezervasyon talebinin yürütülmesi için ad, soyad, telefon, tarih, saat, kişi sayısı, talep notu; QR sipariş içeriği; kampanya kullanım bilgisi; işletmeye gösterilen değerlendirmeler.\nb) Hizmet sağlayıcılar: barındırma, veri tabanı, güvenlik ve içerik dağıtım, SMS, e-posta, anlık bildirim, harita, analitik, hata izleme, yapay zekâ ve mesajlaşma (WhatsApp) altyapısı sunan firmalar.\nc) Uygulama mağazaları (Apple, Google): abonelik işlemleri için.\nd) Mali müşavir, hukuk danışmanı ve denetçiler: yasal yükümlülükler ve hakların korunması için.\ne) Yetkili kamu kurumları, mahkemeler ve icra daireleri: mevzuat gereği.',
      ],
    ),
    LegalSection(
      heading: '10. Yurt dışına aktarım',
      paragraphs: [
        'Sunucularımız ve veri tabanımız Türkiye\'dedir. Aşağıdaki sağlayıcılar yurt dışında yerleşiktir ve hizmetin gereği olarak sınırlı veri bu sağlayıcıların altyapısından geçer:\n- Cloudflare (ABD): güvenlik, saldırı önleme ve içerik dağıtımı; IP adresi ve bağlantı verileri.\n- Apple ve Google (ABD): anlık bildirim ve uygulama mağazası abonelik altyapısı; bildirim belirteci ve abonelik durumu.\n- OpenAI (ABD): Kedy yanıtlarının üretilmesi; Kedy\'ye ilettiğiniz sorgular.\n- WhatsApp LLC / Meta Platforms (ABD): WhatsApp kanalı ve mesajları; telefon numarası ve mesaj içeriği.\nBu aktarımlar KVKK m.9 uyarınca yeterlilik kararına veya Kişisel Verileri Koruma Kurulu\'nun ilan ettiği standart sözleşme gibi uygun güvencelere dayanılarak yapılır.',
      ],
    ),
    LegalSection(
      heading: '11. WhatsApp üzerinden iletişim',
      paragraphs: [
        'Gezgah genel duyurularını resmî WhatsApp kanalından paylaşır. Kanalı takip etmeniz isteğe bağlıdır; takip sırasında WhatsApp\'ın işlediği veriler WhatsApp\'ın kendi gizlilik koşullarına tabidir. Size WhatsApp üzerinden doğrudan mesaj gönderilmesi hâlinde telefon numaranız bu amaçla işlenir ve mesaj içeriğiyle birlikte yurt dışında yerleşik WhatsApp LLC / Meta Platforms altyapısından geçer. Tanıtım içerikli mesajlar yalnızca izniniz varsa gönderilir.',
      ],
    ),
    LegalSection(
      heading: '12. Çerezler ve benzeri teknolojiler',
      paragraphs: [
        'Mobil uygulamada tarayıcı çerezi yerine ağırlıklı olarak cihaz üzerinde yerel depolama (oturum ve cihaz belirteci, tercih ve önbellek kayıtları) kullanılır; web sitesinde ve QR menü sayfalarında çerezler kullanılır.\na) Zorunlu: oturum, cihaz doğrulama, güvenlik, hız sınırlama. Hizmetin çalışması için gereklidir; rızaya tabi değildir.\nb) Tercih: dil, favoriler, arama geçmişi, onay kayıtları gibi tercihlerinizin hatırlanması.\nc) Performans ve analiz: ekran kullanımı, hata ve çökme kayıtları; toplu ve istatistiki ölçüm.\nd) Pazarlama ve kişiselleştirme: yalnızca açık rıza vermişseniz kullanılır.\nÜçüncü taraf sağlayıcılar (harita, mağaza abonelik altyapısı, bildirim, analitik) kendi tanımlayıcılarını kullanabilir. Tercihlerinizi uygulama ayarlarından, cihaz ayarlarından (konum, bildirim, reklam tanımlayıcısı) ve web sitesinde tarayıcı ayarlarından veya çerez tercih panelinden yönetebilirsiniz. Uygulamayı kaldırdığınızda cihazdaki yerel kayıtlar silinir.',
      ],
    ),
    LegalSection(
      heading: '13. Saklama süreleri',
      paragraphs: [
        'Verileriniz, işlendikleri amaç için gerekli olan süre kadar saklanır. Süreler şu ölçütlere göre belirlenir:\na) Hesap, profil ve tercih verileri: hesabınız açık olduğu sürece saklanır; hesabınızı sildikten sonra en geç 30 gün içinde silinir veya anonim hâle getirilir.\nb) Kullanıcı içeriği (rotalar, yorumlar, görseller): siz silene veya hesabınız kapanana kadar saklanır.\nc) Rezervasyon, sipariş, kampanya kullanım ve değerlendirme kayıtları ile destek ve WhatsApp yazışmaları: bunlardan doğabilecek uyuşmazlıklar için öngörülen zamanaşımı süresi boyunca saklanır.\nd) Sözleşme onayı, açık rıza ve ticari ileti izin kayıtları: mevzuatın öngördüğü süre boyunca saklanır.\ne) Giriş ve trafik kayıtları ile Kedy sohbet geçmişi: güvenlik ve hizmetin sunulması için gerekli olan süre ve mevzuatın öngördüğü süre boyunca saklanır.\nSüre sonunda veriler silinir, yok edilir veya anonim hâle getirilir. Devam eden bir uyuşmazlık varsa ilgili veriler uyuşmazlık sonuçlanana kadar saklanır. Kimliksizleştirilmiş istatistikler süresiz tutulabilir. Belirli bir veri türünün saklama süresini info@gezgah.com adresinden öğrenebilirsiniz.',
      ],
    ),
    LegalSection(
      heading: '14. Güvenlik',
      paragraphs: [
        'Veriler yetkisiz erişime, kayba ve ifşaya karşı teknik ve idari tedbirlerle korunur (aktarımda şifreleme, erişim yetkilendirmesi, kayıt izleme). Bir veri ihlali hâlinde Kişisel Verileri Koruma Kurulu ve etkilenen kişiler mevzuattaki sürelerde bilgilendirilir.',
      ],
    ),
    LegalSection(
      heading: '15. Çocuklar',
      paragraphs: [
        '18 yaşından küçükler Platform\'u veli veya yasal temsilci gözetiminde kullanmalıdır. Bir çocuğa ait verinin veli izni olmadan işlendiğini düşünüyorsanız info@gezgah.com adresine yazabilirsiniz.',
      ],
    ),
    LegalSection(
      heading: '16. Haklarınız ve başvuru',
      paragraphs: [
        'KVKK m.11 uyarınca; verilerinizin işlenip işlenmediğini öğrenme, bilgi talep etme, işleme amacını ve amaca uygun kullanılıp kullanılmadığını öğrenme, yurt içinde veya yurt dışında aktarıldığı üçüncü kişileri bilme, eksik veya yanlış işlenmişse düzeltilmesini isteme, şartları oluşmuşsa silinmesini veya yok edilmesini isteme, bu işlemlerin aktarılan üçüncü kişilere bildirilmesini isteme, münhasıran otomatik sistemlerle analiz sonucu aleyhinize bir sonuç çıkmasına itiraz etme ve zararın giderilmesini talep etme haklarına sahipsiniz. Verdiğiniz açık rızaları dilediğiniz an geri alabilirsiniz.',
        'Başvurularınızı, hesabınızda kayıtlı e-posta adresinizden info@gezgah.com adresine veya yazılı olarak yukarıdaki adrese iletebilirsiniz. Başvurular en geç 30 gün içinde ücretsiz sonuçlandırılır; işlemin ayrıca bir maliyet gerektirmesi hâlinde Kurul\'un belirlediği tarifedeki ücret alınabilir.',
      ],
    ),
    LegalSection(
      heading: '17. Değişiklikler',
      paragraphs: [
        'Bu metin güncellenebilir. Güncel sürüm uygulamada ve gezgah.com\'da yayınlanır; önemli değişiklikler uygulama içi bildirimle ve WhatsApp kanalından duyurulur.',
      ],
    ),
  ],
  'Açık Rıza Beyanları': [
    LegalSection(
      paragraphs: [
        '**Sürüm:** acikriza-v2 · **Yürürlük:** 16.12.2026',
      ],
    ),
    LegalSection(
      paragraphs: [
        'Açık rıza vermek zorunda değilsiniz. Rıza vermemeniz yalnızca ilgili özelliğin çalışmamasına yol açar; Platform\'u kullanmaya devam edersiniz. Rızanızı uygulama ayarlarından veya info@gezgah.com adresine yazarak dilediğiniz an geri alabilirsiniz. Bu beyanlar açılışta değil, ilgili özellik ilk kullanıldığında, ayrı ve önceden işaretlenmemiş olarak sunulur.',
      ],
    ),
    LegalSection(
      heading: '3.1. Konum (konum özelliği ilk açıldığında)',
      paragraphs: [
        '"Yakınımdaki mekânların, etkinliklerin ve açık alanların gösterilmesi, uzaklık bilgisi sunulması ve harita deneyimi için konum verimin Gezgah tarafından işlenmesine açık rıza veriyorum."',
      ],
    ),
    LegalSection(
      heading: '3.2. Kişiselleştirilmiş öneri ve pazarlama (Ayarlar ekranında)',
      paragraphs: [
        '"Favorilerim, arama geçmişim, görüntülediğim mekân ve etkinlikler ile konum tercihlerim kullanılarak bana özel kampanya, sponsorlu mekân, etkinlik ve öneri içerikleri sunulmasına ve bu amaçla pazarlama tanımlayıcılarının kullanılmasına açık rıza veriyorum."',
      ],
    ),
  ],
  'Ticari Elektronik İleti İzni': [
    LegalSection(
      paragraphs: [
        '**Sürüm:** ileti-v1 · **Yürürlük:** 16.12.2026',
      ],
    ),
    LegalSection(
      paragraphs: [
        '"Ömer Çelik (Gezgah) tarafından; Gezgah\'a ve Gezgah\'ta yer alan işletmelere ait kampanya, indirim, etkinlik, yenilik ve tanıtım içerikli ticari elektronik iletilerin aşağıda seçtiğim kanallardan tarafıma gönderilmesine ve iletişim bilgilerimin bu amaçla işlenmesine onay veriyorum.\n[ ] Anlık bildirim   [ ] SMS   [ ] E-posta   [ ] WhatsApp mesajı   [ ] Arama"',
        'Bu onayı dilediğiniz an, gerekçe göstermeden ve ücretsiz olarak; uygulamadaki bildirim ayarlarından, iletide yer alan ret seçeneğinden, İleti Yönetim Sistemi üzerinden veya destek@gezgah.com adresine yazarak geri alabilirsiniz. Ret talebiniz en geç 3 iş günü içinde uygulanır.',
        'Hesap, güvenlik, rezervasyon ve sözleşme değişikliği gibi hizmete ilişkin bilgilendirmeler ticari elektronik ileti değildir ve bu izinden bağımsız gönderilir. Gezgah\'ın WhatsApp kanalını takip etmek bu izinden ayrıdır; kanal dilediğiniz an takipten çıkarılabilir.',
      ],
    ),
  ],
};
