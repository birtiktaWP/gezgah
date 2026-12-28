import 'package:flutter/material.dart';

import '../data/consent_service.dart';
import '../data/models.dart';
import '../theme/app_theme.dart';
import 'legal_sheet.dart';

/// Sözleşme onay penceresi — üye ilk girişinden sonra (veya bir metnin sürümü
/// değiştiğinde) ortada açılan kart. Onaylanmadan uygulama kullanılamaz:
/// pencere kapatılamaz (dışına dokunma / geri tuşu kapalı), yalnız "Kabul et
/// ve devam et" ile kapanır. Onaya sunulan her metin listede bir satırdır;
/// satıra dokununca metin açılır.
///
/// Gösterilecek metinler `ConsentService.pending` üzerinden gelir
/// (`GET /sozlesmeler?tip=zorunlu`; uçlar yayında değilse gömülü yedek).
Future<void> showConsentSheet(BuildContext context) {
  return showGeneralDialog<void>(
    context: context,
    useRootNavigator: true,
    barrierDismissible: false,
    barrierLabel: 'Sözleşme onayı',
    barrierColor: Colors.black.withValues(alpha: 0.55),
    transitionDuration: const Duration(milliseconds: 220),
    pageBuilder: (_, __, ___) => const PopScope(
      canPop: false, // geri tuşuyla atlatılamaz
      child: _ConsentDialog(),
    ),
    transitionBuilder: (_, anim, __, child) {
      final a = CurvedAnimation(parent: anim, curve: Curves.easeOutCubic);
      return FadeTransition(
        opacity: a,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.96, end: 1).animate(a),
          child: child,
        ),
      );
    },
  );
}

class _ConsentDialog extends StatefulWidget {
  const _ConsentDialog();

  @override
  State<_ConsentDialog> createState() => _ConsentDialogState();
}

class _ConsentDialogState extends State<_ConsentDialog> {
  bool _saving = false;

  List<Sozlesme> get _docs => ConsentService.instance.pending;

  Future<void> _accept() async {
    if (_saving) return;
    setState(() => _saving = true);
    await ConsentService.instance.accept(_docs);
    if (mounted) Navigator.pop(context);
  }

  void _open(Sozlesme doc) {
    // Gömülü yedek kayıtlarda slug "local:<başlık>" olur → API'ye gitmesin.
    final slug = doc.slug.startsWith('local:') ? null : doc.slug;
    showLegalSheet(context, doc.baslik, slug: slug);
  }

  /// Onaya sunulan metin: onay simgesi + başlık. Dokununca metin açılır.
  Widget _madde(Sozlesme doc) {
    return InkWell(
      onTap: () => _open(doc),
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Row(
          children: [
            const Icon(
              Icons.check_circle_outline_rounded,
              size: 20,
              color: AppColors.primary,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                doc.baslik,
                style: const TextStyle(
                  fontSize: 14.5,
                  height: 1.4,
                  color: AppColors.ink,
                ),
              ),
            ),
            const SizedBox(width: 8),
            const Icon(
              Icons.chevron_right_rounded,
              size: 20,
              color: AppColors.muted,
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ilk = ConsentService.instance.ilkOnay;
    final media = MediaQuery.of(context);
    return SafeArea(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 440,
              maxHeight: media.size.height - media.padding.vertical - 32,
            ),
            child: Material(
              color: Colors.white,
              borderRadius: BorderRadius.circular(26),
              clipBehavior: Clip.antiAlias,
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(22, 28, 22, 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 60,
                      height: 60,
                      decoration: BoxDecoration(
                        color: AppColors.primarySoft,
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: const Icon(
                        Icons.task_outlined,
                        size: 30,
                        color: AppColors.primary,
                      ),
                    ),
                    const SizedBox(height: 18),
                    Text(
                      ilk
                          ? 'Gezgah\u2019a\nhoş geldin'
                          : 'Birlikte gezmeye\ndevam ediyoruz',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 22,
                        height: 1.3,
                        fontWeight: FontWeight.w700,
                        color: AppColors.primary,
                      ),
                    ),
                    const SizedBox(height: 10),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 300),
                      child: Text(
                        ilk
                            ? 'Mekanları keşfetmeye başlamadan önce kullanım '
                                  'koşullarımızı onaylaman gerekiyor.'
                            : 'Yeni özelliklerimizle birlikte kullanım '
                                  'koşullarımızı güncelledik.',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 15,
                          height: 1.5,
                          color: AppColors.muted,
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    for (final d in _docs) _madde(d),
                    const SizedBox(height: 16),
                    SizedBox(
                      width: double.infinity,
                      height: 54,
                      child: ElevatedButton(
                        onPressed: _saving ? null : _accept,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.primary,
                          foregroundColor: Colors.white,
                          disabledBackgroundColor: AppColors.primary,
                          disabledForegroundColor: Colors.white,
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        child: _saving
                            ? const SizedBox(
                                width: 22,
                                height: 22,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.2,
                                  color: Colors.white,
                                ),
                              )
                            : const Text(
                                'Kabul et ve devam et',
                                style: TextStyle(
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      'Metinlere Hesabım › Sözleşmeler bölümünden '
                      'ulaşabilirsin.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.45,
                        color: AppColors.muted,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
