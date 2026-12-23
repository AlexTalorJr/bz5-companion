/// v0.2.54+253: одна фраза под поездкой — «Расход на 24 % выше обычного:
/// скорость выше». Считает tripReason, здесь чтение базы и показ.
library;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/database.dart';
import '../data/trip_extra.dart';
import '../l10n/strings.dart';
import '../services/connection.dart';
import '../services/trip_reason.dart';
import '../theme/app_colors.dart';

ReasonTrip? _reasonTrip(Trip t) {
  final km = t.distanceKm, kwh = t.energyUsedKwh;
  if (km == null || kwh == null) return null;
  return (
    km: km,
    kwh: kwh,
    climateKwh: t.energyClimateKwh,
    speedHist: TripExtra.parse(t.extra).speedHist,
  );
}

Future<TripReason?> loadTripReason(AppDatabase db, Trip trip) async {
  final me = _reasonTrip(trip);
  if (me == null || trip.endedAt == null) return null;
  return tripReason(
    me,
    [
      for (final p in await db.closedTripsBefore(trip.startedAt))
        if (_reasonTrip(p) case final r?) r
    ],
    atlas: await db.atlasMeanByBand(),
    climateKw: await db.averageClimateKw(),
  );
}

/// Текст фразы; null — сказать нечего.
String? tripReasonText(TripReason? r) {
  if (r == null) return null;
  if (r.percent == 0) return S.of('trip.reason_usual');
  final more = r.percent > 0;
  final text = S
      .of(more ? 'trip.reason_more' : 'trip.reason_less')
      .replaceFirst('{n}', '${r.percent.abs()}');
  if (r.causes.isEmpty) return text;
  String cause(TripCause c) => switch (c) {
        TripCause.climate => more
            ? S.of('trip.reason_climate_more')
            : S.of('trip.reason_climate_less'),
        TripCause.speed => more
            ? S.of('trip.reason_speed_more')
            : S.of('trip.reason_speed_less'),
      };
  return '$text: ${r.causes.map(cause).join(', ')}';
}

class TripReasonLine extends StatefulWidget {
  final Trip trip;
  const TripReasonLine({super.key, required this.trip});

  @override
  State<TripReasonLine> createState() => _TripReasonLineState();
}

class _TripReasonLineState extends State<TripReasonLine> {
  late Future<TripReason?> _future;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(TripReasonLine old) {
    super.didUpdateWidget(old);
    if (old.trip != widget.trip) _load();
  }

  void _load() => _future =
      loadTripReason(context.read<ConnectionService>().db, widget.trip);

  @override
  Widget build(BuildContext context) => FutureBuilder<TripReason?>(
        future: _future,
        builder: (context, snap) {
          final text = tripReasonText(snap.data);
          if (text == null) return const SizedBox.shrink();
          return Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(text, style: const TextStyle(fontSize: 16)),
                Text(S.of('trip.reason_note'),
                    style: TextStyle(
                        fontSize: 12, color: context.colors.fg.grey)),
              ],
            ),
          );
        },
      );
}
