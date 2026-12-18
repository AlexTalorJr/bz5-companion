import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../data/ecu_registry.dart';
import '../l10n/strings.dart';
import '../services/connection.dart';
import '../services/locale_service.dart';
import 'live_log_results.dart';
import '../theme/app_colors.dart';

/// v0.1.15: Live Log launcher.
///
/// Time-series polling of up to [ConnectionService.kLiveLogMaxDids]
/// user-selected (TX_ECU, RX_ECU, DID) triples.
/// Unlike Sweep (which probes each DID once across a huge range), Live Log
/// repeatedly polls a small fixed set with each cycle producing one row
/// per DID, so we can correlate values with vehicle behaviour over time.
///
/// UI flow:
///   1. User adds up to 10 DIDs via the form below (TX/RX ECU + DID hex).
///   2. Optional carState + notes annotation.
///   3. Start → progress view (cycle counter, last value per DID, Cancel).
///   4. Cancel or BLE disconnect → finalize session → tap "Open" to view results.
///
/// Sweeps work in any car state. Wakelock keeps screen on for long sessions.
class LiveLogScreen extends StatefulWidget {
  const LiveLogScreen({super.key});

  @override
  State<LiveLogScreen> createState() => _LiveLogScreenState();
}

class _DidEntry {
  String txEcu;
  String rxEcu;
  String did;
  _DidEntry({this.txEcu = '', this.rxEcu = '', this.did = ''});

  bool get isValid =>
      txEcu.length >= 3 && rxEcu.length >= 3 && did.isNotEmpty && did.length <= 4;

  String get label => '$txEcu/$did';
}

class _LiveLogScreenState extends State<LiveLogScreen> {
  // v0.1.17: default DIDs picked for driving observability. VCU 791 closes
  // 0x0038/0039/0101/0104 in motion (observed in livelog #2 — NRC 7F2231
  // for ~99% of cycles), so we default to BMS 790 + one VCU status flag:
  //   - 790/0x0005 SOC%
  //   - 790/0x0015 HV bus voltage (drops on acceleration, rises on regen)
  //   - 790/0x002B / 0x002D cell V min/max (compare under load)
  //   - 791/0x0020 stays accessible in motion (status byte: P=00 D=0C)
  // User can replace any of these via the form.
  final List<_DidEntry> _entries = [
    _DidEntry(txEcu: '790', rxEcu: '798', did: '0005'),
    _DidEntry(txEcu: '790', rxEcu: '798', did: '0015'),
    _DidEntry(txEcu: '790', rxEcu: '798', did: '002B'),
    _DidEntry(txEcu: '790', rxEcu: '798', did: '002D'),
    _DidEntry(txEcu: '791', rxEcu: '799', did: '0020'),
  ];

  final _carStateCtrl = TextEditingController(text: 'driving');
  final _notesCtrl = TextEditingController();

  int? _justFinishedId;

  /// v0.1.26: apply a built-in preset to the form (entry list + car state
  /// + notes). Used by the preset chips above the DID list.
  /// v0.2.41+240: последний применённый пресет — его наименьшая пауза
  /// между запросами ([_LivelogPresetX.minGapMs]) уходит в runLiveLog.
  _LivelogPreset? _preset;

  void _applyPreset(_LivelogPreset preset) {
    setState(() {
      _preset = preset;
      _entries
        ..clear()
        ..addAll(preset.entries.map((t) =>
            _DidEntry(txEcu: t.$1, rxEcu: t.$2, did: t.$3)));
      _carStateCtrl.text = preset.carState;
      _notesCtrl.text = preset.notes;
    });
  }

  // v0.2.34+233: экран держит ConnectionService — одно решение для
  // открытого экрана и для работы, запущенной мостом или сервером. Ссылка
  // берётся в initState: в dispose искать сервис по дереву уже нельзя.
  late final ConnectionService _keepAwakeSvc;

  @override
  void initState() {
    super.initState();
    _keepAwakeSvc = context.read<ConnectionService>();
    _keepAwakeSvc.setScreenAwake(true);
  }

  @override
  void dispose() {
    _keepAwakeSvc.setScreenAwake(false);
    _carStateCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final svc = context.watch<ConnectionService>();
    // v0.1.29+60: re-render on language switch (per-screen subscription).
    context.watch<LocaleService>();
    final running = svc.liveLogRunning;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Live Log'),
        actions: [
          IconButton(
            icon: const Icon(Icons.history),
            tooltip: S.of('ll.prev_sessions'),
            onPressed: running
                ? null
                : () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => const LiveLogSessionListScreen(),
                      ),
                    ),
          ),
        ],
      ),
      body: running ? _buildRunningView(svc) : _buildLauncherView(svc),
    );
  }

  Widget _buildLauncherView(ConnectionService svc) {
    if (svc.status != ConnectionStatus.connected) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.bluetooth_disabled,
                  size: 56, color: context.colors.fg.grey600),
              const SizedBox(height: 16),
              Text(S.of('common.not_connected_title'),
                  style: const TextStyle(fontSize: 16)),
              const SizedBox(height: 8),
              Text(
                S.of('sw.connect_hint'),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: context.colors.fg.grey600),
              ),
            ],
          ),
        ),
      );
    }

    // v0.1.15: BLE channel mutex with Sweep and DTC scan.
    final busyReason = svc.sweepRunning
        ? S.of('sw.busy_sweep')
        : svc.dtcScanRunning
            ? S.of('sw.busy_dtc')
            : svc.atrvOnlyRunning
                ? S.of('ll.busy_atrv')
                : null;
    final canStart = busyReason == null;

    return ListView(
      padding: const EdgeInsets.all(8),
      children: [
        if (_justFinishedId != null) ...[
          Card(
            color: context.colors.bg.green900.withValues(alpha: 0.3),
            child: ListTile(
              leading:
                  Icon(Icons.check_circle, color: context.colors.fg.greenAccent),
              title: Text(S.of('ll.complete')),
              subtitle: Text(
                  S.of('ll.session_n').replaceFirst('{n}', '$_justFinishedId')),
              trailing: TextButton(
                child: Text(S.of('sw.open')),
                onPressed: () {
                  final id = _justFinishedId;
                  setState(() => _justFinishedId = null);
                  Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) =>
                        LiveLogResultsScreen(sessionId: id!),
                  ));
                },
              ),
            ),
          ),
          const SizedBox(height: 8),
        ],
        _section(S.of('ll.dids_hdr')),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Text(
            S.of('ll.cycle_note'),
            style: TextStyle(fontSize: 12, color: context.colors.fg.grey),
          ),
        ),
        // v0.1.26: ready-made presets for the recurring R&E scenarios.
        // Tapping a preset replaces the entire entry list + annotations
        // and forces a setState to redraw form fields. Active during
        // launcher view only; disabled while a session is running.
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
          child: Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              ActionChip(
                avatar: Icon(Icons.bolt, size: 16, color: context.colors.fg.amberAccent),
                label: const Text('DC Charging Calibration'),
                onPressed: () => _applyPreset(_LivelogPreset.dcCharging),
              ),
              ActionChip(
                avatar: Icon(Icons.power, size: 16, color: context.colors.fg.lightGreenAccent),
                label: const Text('Charge-state hunt'),
                onPressed: () => _applyPreset(_LivelogPreset.chargeStateHunt),
              ),
              ActionChip(
                avatar: const Icon(Icons.directions_car, size: 16),
                label: const Text('Default driving'),
                onPressed: () => _applyPreset(_LivelogPreset.defaultDriving),
              ),
              ActionChip(
                avatar: const Icon(Icons.gps_fixed, size: 16),
                label: const Text('GPS in motion'),
                onPressed: () => _applyPreset(_LivelogPreset.gpsInMotion),
              ),
              // v0.2.41+240: климат, 22 DID блоков 744/722/755 по шагам
              // Друга 3 (заменил «Climate 744» из семи DID).
              ActionChip(
                avatar: const Icon(Icons.ac_unit, size: 16),
                label: const Text('Climate, 22 DID'),
                onPressed: () => _applyPreset(_LivelogPreset.climate22),
              ),
              // v0.2.20+219: part number (0105) of every registry ECU that
              // has no confirmed name yet, in chunks of [_kIdentityChunk].
              for (final p in const [
                _LivelogPreset.identity1,
                _LivelogPreset.identity2,
                _LivelogPreset.identity3,
              ])
                if (p.entries.isNotEmpty)
                  ActionChip(
                    avatar: const Icon(Icons.badge_outlined, size: 16),
                    label: Text(p.chipLabel),
                    onPressed: () => _applyPreset(p),
                  ),
            ],
          ),
        ),
        ..._entries.asMap().entries.map((e) {
          final idx = e.key;
          final entry = e.value;
          // v0.1.26+5 fix: ObjectKey ties row's State to a specific
          // _DidEntry instance. When _applyPreset() rebuilds _entries
          // with brand-new instances, Flutter sees the keys changed,
          // disposes old States and creates fresh ones — so the
          // late-initialised controllers pick up the new tx/rx/did
          // values via initState. Without this, controllers stayed
          // pinned to whatever the user (or previous preset) had typed,
          // even though _entries had been replaced.
          return _DidEntryRow(
            key: ObjectKey(entry),
            entry: entry,
            onChanged: () => setState(() {}),
            onRemove: _entries.length > 1
                ? () => setState(() => _entries.removeAt(idx))
                : null,
          );
        }),
        if (_entries.length < ConnectionService.kLiveLogMaxDids)
          Padding(
            padding: const EdgeInsets.all(8),
            child: OutlinedButton.icon(
              icon: const Icon(Icons.add),
              label: Text(
                  S.of('ll.add_did')
                      .replaceFirst('{n}', '${_entries.length}')
                      .replaceFirst(
                          '{m}', '${ConnectionService.kLiveLogMaxDids}')),
              onPressed: () => setState(
                  () => _entries.add(_DidEntry(txEcu: '791', rxEcu: '799'))),
            ),
          ),
        const Divider(),
        _section(S.of('ll.annotations')),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: TextField(
            controller: _carStateCtrl,
            decoration: InputDecoration(
              labelText: S.of('ll.car_state'),
              hintText: 'e.g. driving 60 km/h steady, regen test',
              isDense: true,
            ),
          ),
        ),
        const SizedBox(height: 12),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: TextField(
            controller: _notesCtrl,
            decoration: InputDecoration(
              labelText: S.of('sw.notes'),
              hintText: 'free-form',
              isDense: true,
            ),
            maxLines: 2,
          ),
        ),
        const SizedBox(height: 24),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: ElevatedButton.icon(
            icon: Icon(Icons.fiber_manual_record, color: context.colors.fg.red),
            label: Text(S.of('ll.start')),
            style: ElevatedButton.styleFrom(
              minimumSize: const Size.fromHeight(56),
            ),
            onPressed: (canStart && _entries.every((e) => e.isValid))
                ? () => _start(svc)
                : null,
          ),
        ),
        const SizedBox(height: 8),
        // v0.2.35+234: режим «только ATRV» — напряжение адаптера раз в 5 с
        // без UDS-запросов (точка «машина спит», Друг 3). Решение о старте
        // и запретах — в ConnectionService.runAtrvOnly.
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: OutlinedButton.icon(
            icon: Icon(svc.atrvOnlyRunning ? Icons.stop : Icons.battery_std),
            label: Text(svc.atrvOnlyRunning
                ? S
                    .of('ll.atrv_only_stop')
                    .replaceFirst('{n}', '${svc.atrvOnlyCount}')
                    .replaceFirst(
                        '{v}', svc.adapterVoltage?.toStringAsFixed(2) ?? '—')
                : S.of('ll.atrv_only_start')),
            onPressed: svc.atrvOnlyRunning
                ? svc.cancelAtrvOnly
                : (svc.isBleConnected &&
                        !svc.sweepRunning &&
                        !svc.dtcScanRunning)
                    ? () => unawaited(svc.runAtrvOnly())
                    : null,
          ),
        ),
        const SizedBox(height: 8),
        if (!canStart)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              S.of('ll.busy_note').replaceFirst('{r}', busyReason!),
              style: TextStyle(fontSize: 11, color: context.colors.fg.orangeAccent),
            ),
          )
        else if (!_entries.every((e) => e.isValid))
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              S.of('ll.fill_all'),
              style:
                  TextStyle(fontSize: 11, color: context.colors.fg.orangeAccent),
            ),
          ),
      ],
    );
  }

  Widget _buildRunningView(ConnectionService svc) {
    final lastValues = svc.liveLogLastRaw;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 8),
          Row(
            children: [
              Icon(Icons.fiber_manual_record,
                  color: context.colors.fg.red, size: 16),
              const SizedBox(width: 8),
              Text(
                S
                    .of('ll.recording')
                    .replaceFirst('{n}', '${svc.liveLogCycle}'),
                style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w500,
                    letterSpacing: 1.2),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Text(S.of('ll.latest'),
              style: TextStyle(
                  fontSize: 11, letterSpacing: 1.5, color: context.colors.fg.grey)),
          const SizedBox(height: 8),
          Expanded(
            child: ListView(
              children: _entries.map((e) {
                final key = '${e.txEcu}/${e.did}';
                final value = lastValues[key];
                return Card(
                  child: ListTile(
                    dense: true,
                    leading: Container(
                      width: 8, height: 8,
                      decoration: BoxDecoration(
                          color: value != null && value.startsWith('62')
                              ? context.colors.bg.greenAccent
                              : context.colors.bg.grey,
                          shape: BoxShape.circle),
                    ),
                    title: Text('${e.txEcu} → ${e.rxEcu}  ·  0x${e.did}',
                        style: const TextStyle(
                            fontFeatures: [FontFeature.tabularFigures()])),
                    subtitle: Text(
                      value ?? S.of('ll.no_data_yet'),
                      style: TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 11,
                          color: context.colors.fg.grey),
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 16),
          ElevatedButton.icon(
            icon: const Icon(Icons.stop),
            label: const Text('Stop'),
            style: ElevatedButton.styleFrom(
              backgroundColor: context.colors.bg.redAccent,
              foregroundColor: context.colors.fg.white,
              minimumSize: const Size.fromHeight(56),
            ),
            onPressed: () => svc.cancelLiveLog(),
          ),
        ],
      ),
    );
  }

  Future<void> _start(ConnectionService svc) async {
    final specs = _entries
        .map((e) => (e.txEcu.toUpperCase(), e.rxEcu.toUpperCase(), e.did.toUpperCase().padLeft(4, '0')))
        .toList();
    final id = await svc.runLiveLog(
      didSpecs: specs,
      carState: _carStateCtrl.text.trim().isEmpty ? null : _carStateCtrl.text.trim(),
      notes: _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
      minGapMs: _preset?.minGapMs ?? 0,
    );
    if (!mounted) return;
    if (id != null) {
      setState(() => _justFinishedId = id);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(S.of('ll.start_failed'))),
      );
    }
  }

  Widget _section(String title) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Text(title,
            style: TextStyle(
                fontSize: 11,
                letterSpacing: 1.5,
                color: context.colors.fg.grey,
                fontWeight: FontWeight.w500)),
      );
}

class _DidEntryRow extends StatefulWidget {
  final _DidEntry entry;
  final VoidCallback onChanged;
  final VoidCallback? onRemove;
  const _DidEntryRow({
    super.key,
    required this.entry,
    required this.onChanged,
    this.onRemove,
  });

  @override
  State<_DidEntryRow> createState() => _DidEntryRowState();
}

class _DidEntryRowState extends State<_DidEntryRow> {
  late final TextEditingController _txCtrl;
  late final TextEditingController _rxCtrl;
  late final TextEditingController _didCtrl;

  @override
  void initState() {
    super.initState();
    _txCtrl = TextEditingController(text: widget.entry.txEcu);
    _rxCtrl = TextEditingController(text: widget.entry.rxEcu);
    _didCtrl = TextEditingController(text: widget.entry.did);
  }

  @override
  void dispose() {
    _txCtrl.dispose();
    _rxCtrl.dispose();
    _didCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hexFilter = FilteringTextInputFormatter.allow(RegExp(r'[0-9A-Fa-f]'));
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: TextField(
                controller: _txCtrl,
                decoration: const InputDecoration(
                  labelText: 'TX',
                  isDense: true,
                ),
                textCapitalization: TextCapitalization.characters,
                inputFormatters: [hexFilter, LengthLimitingTextInputFormatter(4)],
                onChanged: (v) {
                  final upper = v.toUpperCase();
                  widget.entry.txEcu = upper;
                  // v0.1.20: auto-derive RX = TX + 8 (standard UDS convention)
                  // so user doesn't have to update both. They can still
                  // override RX manually after if needed — we only fire this
                  // on TX change, not on every keystroke in the RX field.
                  final autoRx = ConnectionService.rxForTx(upper);
                  if (autoRx != null && autoRx != _rxCtrl.text) {
                    _rxCtrl.text = autoRx;
                    widget.entry.rxEcu = autoRx;
                  }
                  widget.onChanged();
                },
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: _rxCtrl,
                decoration: const InputDecoration(
                  labelText: 'RX',
                  isDense: true,
                ),
                textCapitalization: TextCapitalization.characters,
                inputFormatters: [hexFilter, LengthLimitingTextInputFormatter(4)],
                onChanged: (v) {
                  widget.entry.rxEcu = v.toUpperCase();
                  widget.onChanged();
                },
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 2,
              child: TextField(
                controller: _didCtrl,
                decoration: const InputDecoration(
                  labelText: 'DID',
                  hintText: '0000',
                  isDense: true,
                ),
                textCapitalization: TextCapitalization.characters,
                inputFormatters: [hexFilter, LengthLimitingTextInputFormatter(4)],
                onChanged: (v) {
                  // Store as user typed; pad to 4 only when starting session.
                  widget.entry.did = v.toUpperCase();
                  widget.onChanged();
                },
              ),
            ),
            if (widget.onRemove != null)
              IconButton(
                icon: Icon(Icons.remove_circle_outline,
                    color: context.colors.fg.redAccent),
                onPressed: widget.onRemove,
              ),
          ],
        ),
      ),
    );
  }
}

/// v0.1.26: built-in Live Log preset.
///
/// Each preset bundles a fixed DID list + matching car-state hint + notes,
/// surfaced as a chip above the form so the user can fill the form in one
/// tap rather than typing 7 hex addresses correctly each time.
///
/// Stored as (TX_ECU, RX_ECU, DID) records so the entry list mirrors
/// _DidEntry's structure exactly.
enum _LivelogPreset {
  /// DC fast-charge calibration session — captures all DIDs needed to
  /// validate the 0x0B00 charge counter scale, watch CC→CV transition,
  /// and track cell V / pack temp during high-power charging.
  dcCharging,

  /// v0.1.26+4: hunt for a direct "charge cable connected" DID via
  /// plug/unplug toggle on home AC charger. Runs 7 candidate DIDs in
  /// parallel with 0x0B00 counter + 1FFD precise SOC as ground truth.
  /// User toggles plug 3–5× with ~30s on / 10s off; the DID that flips
  /// synchronously with their actions is the direct charge-connected
  /// signal (replaces or augments the counter-rate detection).
  chargeStateHunt,

  /// Recreates the v0.1.17 driving-defaults entry list (BMS 790 +
  /// VCU 791 status). Useful for in-motion observability when the user
  /// has just applied a different preset and wants the default back.
  defaultDriving,

  /// GPS Asensing 757 + speed cross-check. Goal: see whether the GPS
  /// module emits live lat/lon once the car is moving + IMU fuses
  /// dead-reckoning. If 0120/0121/0122 stay null in motion, escalate
  /// to ECU discovery. See handoff doc → pending sweeps.
  gpsInMotion,

  /// v0.2.41+240: climate, 22 DIDs (Friend 3, 26.11): 744 refrigerant
  /// side ×12, 722 compressor drive ×6, 755 heater ×4. Raw answers only.
  /// Not polled: 0105 (part numbers) and the static 744 0018 / 0024. Run on
  /// P, 2 min per step: climate off → AUTO 23 → HI, fan 7 → A/C and LO →
  /// off. Read 0x22 only, no session change, gaps of at least 250 ms.
  climate22,

  /// v0.2.20+219: read part number DID 0105 from every ECU in
  /// `allBz5Ecus` without a detailed spec (24 ECUs: all except 702, 740,
  /// 757, 782, 790, 791), split 10 + 10 + 4. The list is built from the
  /// registry, so a new detailed spec removes that ECU from these presets
  /// automatically. Goal: real names instead of the guessed labels;
  /// looking for the A/C compressor driver and the right body controller.
  identity1,
  identity2,
  identity3,
}

/// v0.2.20+219: registry ECUs whose part number is not read yet.
final List<EcuRegistryEntry> _unnamedEcus =
    allBz5Ecus.where((e) => e.detailed == null).toList();

/// v0.2.41+240: identity presets stay in chunks of 10 (10 + 10 + 4) —
/// tied to the Live Log limit they would merge into one run of 22 when the
/// limit grew, and three chips would become one.
const int _kIdentityChunk = 10;

List<(String, String, String)> _identityChunk(int chunk) => _unnamedEcus
    .skip(chunk * _kIdentityChunk)
    .take(_kIdentityChunk)
    .map((e) => (e.txId, e.rxId, '0105'))
    .toList();

extension _LivelogPresetX on _LivelogPreset {
  /// (TX, RX, DID) triples populating the form entry list.
  List<(String, String, String)> get entries => switch (this) {
        _LivelogPreset.identity1 => _identityChunk(0),
        _LivelogPreset.identity2 => _identityChunk(1),
        _LivelogPreset.identity3 => _identityChunk(2),
        _LivelogPreset.dcCharging => const [
            ('790', '798', '1FFD'), // Precise SOC (0.01% resolution)
            ('790', '798', '0015'), // HV bus
            ('790', '798', '0B00'), // Charge counter — KEY for scale calibration
            ('790', '798', '002B'), // Min cell V (mV)
            ('790', '798', '002D'), // Max cell V (mV)
            ('790', '798', '002F'), // Battery temp (°C, offset -40)
            ('782', '78A', '000C'), // Max charge current setpoint — catches CC→CV
          ],
        _LivelogPreset.chargeStateHunt => const [
            // Suspected direct charge-connected DIDs to verify by plug/unplug
            // toggle. The one(s) that flip synchronously with cable
            // connect/disconnect events become the new primary detection.
            ('791', '799', '0099'), // suspected ★★ — 0/1/2 (Off/AC/DC?)
            ('791', '799', '0016'), // "Mode" — unknown semantics, worth watching
            ('782', '78A', '0006'), // Charge V target — station dictates on plug-in
            ('782', '78A', '000C'), // Charge I max — same
            ('782', '78A', '0008'), // OBC temp — should rise on AC charging
            ('790', '798', '0B00'), // Counter — ground truth (rises = real charging)
            ('790', '798', '1FFD'), // Precise SOC — extra ground truth
          ],
        _LivelogPreset.defaultDriving => const [
            ('790', '798', '0005'),
            ('790', '798', '0015'),
            ('790', '798', '002B'),
            ('790', '798', '002D'),
            ('791', '799', '0020'),
          ],
        _LivelogPreset.climate22 => const [
            ('744', '74C', '0007'),
            ('744', '74C', '0008'), // evaporator outlet pressure, kPa?
            ('744', '74C', '0009'), // compressor outlet pressure, kPa (~1.0 MPa)
            ('744', '74C', '0010'), // refrigerant temperature, −40
            ('744', '74C', '0011'), // second temperature, −40
            ('744', '74C', '0012'),
            ('744', '74C', '0013'),
            ('744', '74C', '0014'),
            ('744', '74C', '0015'),
            ('744', '74C', '0017'),
            ('744', '74C', '0021'),
            ('744', '74C', '0022'),
            ('722', '72A', '0001'), // compressor drive
            ('722', '72A', '0004'),
            ('722', '72A', '0005'),
            ('722', '72A', '000E'),
            ('722', '72A', '0100'),
            ('722', '72A', '0200'),
            ('755', '75D', '0111'), // heater
            ('755', '75D', '0112'),
            ('755', '75D', '0113'),
            ('755', '75D', '0116'),
          ],
        _LivelogPreset.gpsInMotion => const [
            ('757', '75F', '0120'), // GPS data slot 1 (null when parked)
            ('757', '75F', '0121'), // GPS data slot 2
            ('757', '75F', '0122'), // GPS data slot 3
            ('740', '748', '0008'), // Vehicle speed (cross-check)
            ('790', '798', '002F'), // Battery temp (context)
          ],
      };

  /// Chip text for the identity presets: "ECU identity 1/3 (701..732)".
  String get chipLabel {
    final e = entries;
    final n = switch (this) {
      _LivelogPreset.identity1 => 1,
      _LivelogPreset.identity2 => 2,
      _LivelogPreset.identity3 => 3,
      _ => 0,
    };
    // Only called for a non-empty preset (the chip is hidden otherwise).
    return 'ECU identity $n/3 (${e.first.$1}..${e.last.$1})';
  }

  String get carState => switch (this) {
        _LivelogPreset.identity1 ||
        _LivelogPreset.identity2 ||
        _LivelogPreset.identity3 =>
          'P+Ready, A/C on',
        _LivelogPreset.dcCharging => 'DC charging',
        _LivelogPreset.chargeStateHunt => 'AC plug/unplug toggle',
        _LivelogPreset.defaultDriving => 'driving',
        _LivelogPreset.gpsInMotion => 'driving, GPS test',
        _LivelogPreset.climate22 => 'P+Ready, climate steps',
      };

  /// v0.2.41+240: smallest gap between requests, ms (0 — the adaptive
  /// schedule of runLiveLog as is).
  int get minGapMs => this == _LivelogPreset.climate22 ? 250 : 0;

  String get notes => switch (this) {
        _LivelogPreset.identity1 ||
        _LivelogPreset.identity2 ||
        _LivelogPreset.identity3 =>
          'ECU identity: part number 0105 on unnamed registry ECUs. '
              'Two or three cycles are enough.',
        _LivelogPreset.dcCharging => 'DC charging — calibration session',
        _LivelogPreset.chargeStateHunt =>
            'Hunt for direct charge-connected DID. Toggle plug 3–5× with ~30s on / 10s off. Look for a DID flipping synchronously with cable events.',
        _LivelogPreset.defaultDriving => '',
        _LivelogPreset.gpsInMotion =>
            'Looking for live lat/lon in 757/0120-0122 with motion + IMU fusion',
        _LivelogPreset.climate22 =>
            'Climate 22 DID: 2 min per step — climate off, AUTO 23, HI fan 7, '
                'A/C and LO, off (10 min). Raw only; recon marks the steps.',
      };
}
