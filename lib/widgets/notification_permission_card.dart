import 'package:flutter/material.dart';

import '../data/push_service.dart';
import '../theme/app_theme.dart';

/// Ana sayfa: bildirim izni vermemiş kullanıcıya sürekli görünen kart.
/// Kapatma düğmesi yoktur; izin verilince kendiliğinden kaybolur. Uygulama
/// ön plana dönünce izin yeniden okunur (kullanıcı ayarlardan açmış olabilir).
class NotificationPermissionCard extends StatefulWidget {
  final EdgeInsetsGeometry padding;
  const NotificationPermissionCard({
    super.key,
    this.padding = const EdgeInsets.fromLTRB(22, 0, 22, 14),
  });

  @override
  State<NotificationPermissionCard> createState() =>
      _NotificationPermissionCardState();
}

class _NotificationPermissionCardState
    extends State<NotificationPermissionCard> {
  late final AppLifecycleListener _life = AppLifecycleListener(
    onResume: PushService.instance.izniYenile,
  );
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _life; // dinleyiciyi başlat
    PushService.instance.izniYenile();
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  Future<void> _ask() async {
    if (_busy) return;
    setState(() => _busy = true);
    await PushService.instance.izinIste();
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: PushService.instance.izinVar,
      builder: (_, izinVar, __) {
        if (izinVar) return const SizedBox.shrink();
        return Padding(
          padding: widget.padding,
          child: Semantics(
            button: true,
            label: 'Bildirimlere izin ver',
            child: GestureDetector(
              onTap: _ask,
              behavior: HitTestBehavior.opaque,
              child: Container(
                padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AppColors.primarySoft2),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: AppColors.primarySoft,
                        borderRadius: BorderRadius.circular(11),
                      ),
                      child: const Icon(
                        Icons.notifications_active_outlined,
                        size: 20,
                        color: AppColors.primary,
                      ),
                    ),
                    const SizedBox(width: 12),
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Bildirimler kapalı',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: AppColors.ink,
                            ),
                          ),
                          SizedBox(height: 2),
                          Text(
                            'Rezervasyon onaylarını ve kampanyaları kaçırma.',
                            maxLines: 2,
                            style: TextStyle(
                              fontSize: 12.5,
                              height: 1.35,
                              color: AppColors.muted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.primary,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: _busy
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Text(
                              'İzin ver',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: Colors.white,
                              ),
                            ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
