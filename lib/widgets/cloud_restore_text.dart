/// v0.2.57+256: чем занято восстановление из облака — одни слова для окна
/// восстановления и экрана привязки. До этого экран привязки показывал
/// служебное имя состояния («fetching»).
library;

import '../l10n/strings.dart';
import '../services/cloud_sync_service.dart';

String cloudRestoreHeader(CloudRestoreStatus status, String? phase) =>
    switch (status) {
      CloudRestoreStatus.preflight => S.of('cloud.restore.hdr.validating'),
      CloudRestoreStatus.fetching => S.of(phase == 'snapshots'
          ? 'cloud.restore.hdr.fetch_snapshots'
          : 'cloud.restore.hdr.fetch_trips'),
      CloudRestoreStatus.done => S.of('cloud.restore.hdr.done'),
      CloudRestoreStatus.cancelled => S.of('cloud.restore.hdr.cancelled'),
      CloudRestoreStatus.error => S.of('cloud.restore.hdr.error'),
      CloudRestoreStatus.idle => S.of('cloud.restore.hdr.finished'),
    };
