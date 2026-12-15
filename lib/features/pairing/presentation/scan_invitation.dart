import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

Future<String?> scanInvitation(
  BuildContext context,
  String Function(String, String) t,
) {
  var scanned = false;
  return Navigator.push<String>(
    context,
    MaterialPageRoute(
      builder: (ctx) => Scaffold(
        appBar: AppBar(title: Text(t('Сканировать QR-код', 'Scan QR code'))),
        body: MobileScanner(
          errorBuilder: (_, _) => Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                t(
                  'Камера недоступна. Разрешите доступ в настройках или вставьте приглашение вручную.',
                  'Camera unavailable. Allow camera access in settings or paste an invitation.',
                ),
              ),
            ),
          ),
          onDetect: (capture) {
            for (final item in capture.barcodes) {
              if (!scanned &&
                  item.format == BarcodeFormat.qrCode &&
                  item.rawValue != null &&
                  ctx.mounted &&
                  ModalRoute.of(ctx)?.isCurrent == true) {
                scanned = true;
                Navigator.pop(ctx, item.rawValue);
              }
            }
          },
        ),
      ),
    ),
  );
}
