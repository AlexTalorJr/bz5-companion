import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../l10n/strings.dart';
import '../services/connection.dart';
import '../services/locale_service.dart';
import 'sweep_results.dart';
import '../theme/app_colors.dart';

/// v0.1.14: In-car DID sweep launcher.
///
/// Replaces the CLI sweep workflow with a fully in-app one — pick a preset
/// (or fill the Custom form), run, watch progress, cancel if needed. Results
/// stream into the SweepRuns + SweepResults tables and can be exported via
/// the standard Data & Export screen.
///
/// Sweeps work in any car state. If running while driving, hand the device
/// to a passenger. The display stays awake while this screen is open and
/// while any sweep runs (ConnectionService.setScreenAwake, +233) so the bus
/// doesn't drop mid-scan.
///
/// One active sweep at a time. Cancel takes effect within ~1 probe period.
class SweepScreen extends StatefulWidget {
  const SweepScreen({super.key});

  @override
  State<SweepScreen> createState() => _SweepScreenState();
}

class _SweepPreset {
  final String name;
  final String description;
  /// v0.2.20+219: one or more TX addresses swept one after another;
  /// RX is always TX + 8 ([ConnectionService.rxForTx]).
  final List<String> txList;
  final String startDid;
  final String endDid;
  /// v0.2.32+231: DIDs per queue run; 0 — the whole range in one run.
  final int blockSize;
  /// v0.2.41+240: seconds per DID for the ETA when the screen-wide
  /// [_SweepScreenState._kSecPerDid] does not fit; null — that value.
  final double? secPerDid;
  const _SweepPreset({
    required this.name,
    required this.description,
    required this.txList,
    required this.startDid,
    required this.endDid,
    this.blockSize = 0,
    this.secPerDid,
  });
}

class _SweepScreenState extends State<SweepScreen> {
  static const _presets = <_SweepPreset>[
    _SweepPreset(
      name: 'VCU full',
      description: '791 — Vehicle Control Unit, 0x0000..0x1FFF (8192 DIDs, ~55 min)',
      txList: ['791'],
      startDid: '0000',
      endDid: '1FFF',
    ),
    _SweepPreset(
      name: 'VCU narrow',
      description: '791 — VCU, 0x0000..0x01FF (512 DIDs, ~3.5 min)',
      txList: ['791'],
      startDid: '0000',
      endDid: '01FF',
    ),
    // v0.1.25: dedicated VCU upper-half preset. The lower half
    // (0x0000-0x0FFF) is mostly known by now (gear, odo, status, power
    // estimates). Upper half 0x1000-0x1FFF has never been swept. Most
    // likely place to find regen current / torque request DIDs — Tesla
    // and others use the 0x1000+ range for inverter-side telemetry.
    _SweepPreset(
      name: 'VCU upper (regen hunt)',
      description: '791 — VCU upper half, 0x1000..0x1FFF (4096 DIDs, ~27 min) — '
          'unexplored zone, likely regen current / motor torque',
      txList: ['791'],
      startDid: '1000',
      endDid: '1FFF',
    ),
    _SweepPreset(
      name: 'BMS Master full',
      description: '790 — BMS Master, 0x0000..0x1FFF (~55 min)',
      txList: ['790'],
      startDid: '0000',
      endDid: '1FFF',
    ),
    _SweepPreset(
      name: 'BMS Master mid',
      description: '790 — BMS Master, 0x0000..0x0FFF (4096 DIDs, ~27 min) — '
          'driving sweep range, matches VCU mid for comparison',
      txList: ['790'],
      startDid: '0000',
      endDid: '0FFF',
    ),
    _SweepPreset(
      name: 'BMS Master narrow',
      description: '790 — BMS Master, 0x0000..0x01FF (~3.5 min)',
      txList: ['790'],
      startDid: '0000',
      endDid: '01FF',
    ),
    _SweepPreset(
      name: 'PDU / HV Junction',
      description: '740, 0x0000..0x00FF (256 DIDs, ~2 min) — '
          'pack nominal constants + PDU temps',
      txList: ['740'],
      startDid: '0000',
      endDid: '00FF',
    ),
    _SweepPreset(
      name: 'OBC',
      description: '782 — On-Board Charger, 0x0000..0x00FF (~2 min)',
      txList: ['782'],
      startDid: '0000',
      endDid: '00FF',
    ),
    // v0.2.21+220: 752/753 share part number 8816203040 with 744/745 —
    // one box on four addresses, not BMS slave packs (identity run
    // 21.10). The "BMS Slaves" preset is gone; the box is swept as 744
    // inside the climate preset below.
    _SweepPreset(
      name: 'Climate candidates',
      description: '722, 755, 716, 744, 760 — compressor, heaters, climate '
          'module (identity 21.10), 0x0000..0x03FF each (~7.5 min per ECU)',
      txList: ['722', '755', '716', '744', '760'],
      startDid: '0000',
      endDid: '03FF',
    ),
    // v0.2.32+231: the climate box 744 above 0x03FF as ONE queue of seven
    // 0x400 blocks (Friend 3), ~7.5 min each at the real 0.44 s per DID.
    // Runs untouched end to end; a stall costs one block, not the range.
    _SweepPreset(
      name: 'Climate 744, 7 blocks',
      description: '744 — climate box, 0x0400..0x1FFF in 7 blocks of 0x400 '
          '(7168 DIDs, ~53 min, one run per block)',
      txList: ['744'],
      startDid: '0400',
      endDid: '1FFF',
      blockSize: 0x400,
    ),
    // v0.2.41+240: compressor drive, heaters and the fourth climate
    // candidate above 0x03FF, every ECU in 0x400 blocks (Friend 3, 26.11:
    // duty values are looked for above 0x03FF). Most DIDs there do not
    // exist and answer at once: about 2 min per block of 1024 (Friend 3),
    // not the 0.44 s per DID of a populated range.
    _SweepPreset(
      name: 'Climate drivers 0400–1FFF',
      description: '722, 755, 760, 716 — 0x0400..0x1FFF each, blocks of 0x400 '
          '(28 runs, ~1 h at ~2 min per block of absent DIDs)',
      txList: ['722', '755', '760', '716'],
      startDid: '0400',
      endDid: '1FFF',
      blockSize: 0x400,
      secPerDid: 120 / 1024,
    ),
    _SweepPreset(
      name: 'GPS Asensing',
      description: '757 — GPS module, 0x0000..0x00FF (~2 min)',
      txList: ['757'],
      startDid: '0000',
      endDid: '00FF',
    ),
  ];

  // Form state (Custom)
  // v0.2.20+219: one or more TX addresses; RX = TX + 8 for each.
  final _txCtrl = TextEditingController(text: '791');
  final _startCtrl = TextEditingController(text: '0000');
  final _endCtrl = TextEditingController(text: '01FF');
  final _carStateCtrl = TextEditingController(text: 'P+Ready, AC off');
  final _notesCtrl = TextEditingController();

  bool _customExpanded = false;

  // Local UI state for the "just finished" navigation prompt.
  // v0.2.20+219: a queue creates one run per ECU.
  List<int>? _justFinishedRunIds;

  /// Average seconds per DID for ETA: probe round trip + 30 ms gap.
  /// Matches the preset descriptions (8192 DIDs ≈ 55 min).
  /// v0.2.32+231: 0.4 → 0.44 — measured pace (sweep runs 21–22.10).
  static const double _kSecPerDid = 0.44;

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
    _txCtrl.dispose();
    _startCtrl.dispose();
    _endCtrl.dispose();
    _carStateCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final svc = context.watch<ConnectionService>();
    // v0.1.29+60: re-render on language switch (per-screen subscription).
    context.watch<LocaleService>();
    final running = svc.sweepRunning;

    return Scaffold(
      appBar: AppBar(
        title: const Text('DID Sweep'),
        actions: [
          IconButton(
            icon: const Icon(Icons.history),
            tooltip: S.of('sw.prev_runs'),
            onPressed: running
                ? null
                : () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => const SweepRunListScreen(),
                      ),
                    ),
          ),
        ],
      ),
      body: running ? _buildProgressView(svc) : _buildLauncherView(svc),
    );
  }

  Widget _buildProgressView(ConnectionService svc) {
    final pct = (svc.sweepProgress * 100).toStringAsFixed(1);
    // Rough ETA at _kSecPerDid: rest of this run plus every run still
    // waiting in the queue (each the same range; with blocks, the same
    // block size — the last block may be shorter).
    final remaining = svc.sweepTotal - svc.sweepDone;
    final queuedAfter = svc.sweepQueueRunning
        ? svc.sweepQueueTotal - svc.sweepQueueIndex
        : 0;
    final etaSec =
        ((remaining + queuedAfter * svc.sweepTotal) * _kSecPerDid).round();
    final etaStr = _fmtEta(etaSec);

    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 16),
          Icon(Icons.search, size: 64, color: context.colors.fg.lightBlueAccent),
          const SizedBox(height: 16),
          Text(S.of('sw.in_progress'),
              textAlign: TextAlign.center,
              style: const TextStyle(
                  fontSize: 22, fontWeight: FontWeight.w300, letterSpacing: 1.5)),
          if (svc.sweepQueueRunning && svc.sweepQueueTotal > 1) ...[
            const SizedBox(height: 8),
            Text(
              S
                  .of('sw.queue_fmt')
                  .replaceFirst('{i}', '${svc.sweepQueueIndex}')
                  .replaceFirst('{n}', '${svc.sweepQueueTotal}')
                  .replaceFirst('{tx}', svc.sweepQueueTx),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, color: context.colors.fg.grey),
            ),
          ],
          const SizedBox(height: 24),
          LinearProgressIndicator(
            value: svc.sweepProgress,
            minHeight: 8,
            backgroundColor: context.colors.bg.grey800,
            valueColor: AlwaysStoppedAnimation(context.colors.fg.lightBlueAccent),
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('${svc.sweepDone} / ${svc.sweepTotal}',
                  style: const TextStyle(
                      fontSize: 14,
                      fontFeatures: [FontFeature.tabularFigures()])),
              Text('$pct %',
                  style: const TextStyle(
                      fontSize: 14,
                      fontFeatures: [FontFeature.tabularFigures()])),
              Text(S.of('sw.eta_fmt').replaceFirst('{t}', etaStr),
                  style: TextStyle(
                      fontSize: 14,
                      color: context.colors.fg.grey,
                      fontFeatures: [FontFeature.tabularFigures()])),
            ],
          ),
          const SizedBox(height: 24),
          Card(
            color: context.colors.bg.black.withValues(alpha: 0.4),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(S.of('sw.current_did'),
                      style: TextStyle(
                          fontSize: 11,
                          letterSpacing: 1.5,
                          color: context.colors.fg.grey)),
                  const SizedBox(height: 4),
                  Text('0x${svc.sweepCurrentDid}',
                      style: const TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.w300,
                          fontFeatures: [FontFeature.tabularFigures()])),
                ],
              ),
            ),
          ),
          const Spacer(),
          ElevatedButton.icon(
            icon: const Icon(Icons.stop),
            label: Text(S.of('sw.cancel')),
            style: ElevatedButton.styleFrom(
              backgroundColor: context.colors.bg.redAccent,
              foregroundColor: context.colors.fg.white,
              minimumSize: const Size.fromHeight(56),
            ),
            onPressed: () => svc.cancelSweep(),
          ),
          const SizedBox(height: 16),
        ],
      ),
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

    // v0.1.15: BLE channel mutex — refuse if Live Log or DTC scan running.
    final busyReason = svc.liveLogRunning
        ? S.of('sw.busy_livelog')
        : svc.dtcScanRunning
            ? S.of('sw.busy_dtc')
            : null;

    return ListView(
      padding: const EdgeInsets.all(8),
      children: [
        if (busyReason != null) ...[
          Card(
            color: context.colors.bg.orange900.withValues(alpha: 0.3),
            child: ListTile(
              leading:
                  Icon(Icons.lock_outline, color: context.colors.fg.orangeAccent),
              title: Text(busyReason),
              subtitle: Text(S.of('sw.busy_note')),
            ),
          ),
          const SizedBox(height: 8),
        ],
        if (_justFinishedRunIds != null) ...[
          Card(
            color: context.colors.bg.green900.withValues(alpha: 0.3),
            child: ListTile(
              leading: Icon(Icons.check_circle, color: context.colors.fg.greenAccent),
              title: Text(S.of('sw.complete')),
              subtitle: Text(_justFinishedRunIds!.length == 1
                  ? S
                      .of('sw.run_n')
                      .replaceFirst('{n}', '${_justFinishedRunIds!.first}')
                  : S
                      .of('sw.runs_fmt')
                      .replaceFirst('{a}', '${_justFinishedRunIds!.first}')
                      .replaceFirst('{b}', '${_justFinishedRunIds!.last}')),
              trailing: TextButton(
                child: Text(S.of('sw.open')),
                onPressed: () {
                  final ids = _justFinishedRunIds!;
                  setState(() => _justFinishedRunIds = null);
                  Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => ids.length == 1
                        ? SweepResultsScreen(runId: ids.first)
                        : const SweepRunListScreen(),
                  ));
                },
              ),
            ),
          ),
          const SizedBox(height: 8),
        ],
        _section('Presets'),
        ..._presets.map((p) => _PresetTile(
              preset: p,
              onTap: busyReason == null
                  ? () => _confirmAndStart(svc, p)
                  : null,
            )),
        const Divider(),
        _section('Custom'),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _txCtrl,
                  decoration: InputDecoration(
                    labelText: S.of('sw.tx_list'),
                    hintText: '732, 760, 777',
                    helperText: S.of('sw.rx_auto'),
                    isDense: true,
                  ),
                  textCapitalization: TextCapitalization.characters,
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[0-9A-Fa-f ,]')),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _startCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Start DID (hex)',
                          hintText: '0000',
                          isDense: true,
                        ),
                        textCapitalization: TextCapitalization.characters,
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(RegExp(r'[0-9A-Fa-f]')),
                          LengthLimitingTextInputFormatter(4),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextField(
                        controller: _endCtrl,
                        decoration: const InputDecoration(
                          labelText: 'End DID (hex)',
                          hintText: '01FF',
                          isDense: true,
                        ),
                        textCapitalization: TextCapitalization.characters,
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(RegExp(r'[0-9A-Fa-f]')),
                          LengthLimitingTextInputFormatter(4),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _carStateCtrl,
                  decoration: InputDecoration(
                    labelText: S.of('sw.car_state'),
                    hintText: 'P+Ready, AC off',
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _notesCtrl,
                  decoration: InputDecoration(
                    labelText: S.of('sw.notes'),
                    hintText: 'e.g. baseline before drive sweep',
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 16),
                ElevatedButton.icon(
                  icon: const Icon(Icons.play_arrow),
                  label: Text(S.of('sw.start_custom')),
                  style: ElevatedButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                  ),
                  onPressed: busyReason == null ? () => _startCustom(svc) : null,
                ),
              ],
            ),
          ),
        ),
      ],
    );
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

  Future<void> _confirmAndStart(
      ConnectionService svc, _SweepPreset preset) async {
    final start = int.parse(preset.startDid, radix: 16);
    final end = int.parse(preset.endDid, radix: 16);
    final total = end - start + 1;
    final etaSec = (total *
            preset.txList.length *
            (preset.secPerDid ?? _kSecPerDid))
        .round();

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(preset.name),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(preset.description),
            const SizedBox(height: 12),
            Text(preset.txList
                .map((tx) => '$tx → ${ConnectionService.rxForTx(tx)}')
                .join(', ')),
            Text('Range: 0x${preset.startDid} .. 0x${preset.endDid} '
                '($total DIDs'
                '${preset.blockSize > 0 ? ', blocks of 0x${preset.blockSize.toRadixString(16).toUpperCase()}' : ''})'),
            Text('ETA: ~${_fmtEta(etaSec)}'),
            const SizedBox(height: 12),
            Text(
              S.of('sw.confirm_note'),
              style: TextStyle(fontSize: 12, color: ctx.colors.fg.grey),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Start'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    await _runAndAwait(
      svc,
      txList: preset.txList,
      startDid: preset.startDid,
      endDid: preset.endDid,
      blockSize: preset.blockSize,
      carState: _carStateCtrl.text.trim().isEmpty ? null : _carStateCtrl.text.trim(),
      notes: 'preset: ${preset.name}',
    );
  }

  Future<void> _startCustom(ConnectionService svc) async {
    final txList = ConnectionService.parseTxList(_txCtrl.text);
    final startDid = _startCtrl.text.trim().toUpperCase().padLeft(4, '0');
    final endDid = _endCtrl.text.trim().toUpperCase().padLeft(4, '0');

    if (txList == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(S.of('sw.tx_list_invalid'))),
      );
      return;
    }
    final s = int.tryParse(startDid, radix: 16);
    final e = int.tryParse(endDid, radix: 16);
    if (s == null || e == null || e < s) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(S.of('sw.bad_range'))),
      );
      return;
    }

    await _runAndAwait(
      svc,
      txList: txList,
      startDid: startDid,
      endDid: endDid,
      carState: _carStateCtrl.text.trim().isEmpty ? null : _carStateCtrl.text.trim(),
      notes: _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
    );
  }

  Future<void> _runAndAwait(
    ConnectionService svc, {
    required List<String> txList,
    required String startDid,
    required String endDid,
    int blockSize = 0,
    String? carState,
    String? notes,
  }) async {
    final runIds = await svc.runSweepQueue(
      txList: txList,
      startDidHex: startDid,
      endDidHex: endDid,
      blockSize: blockSize,
      carState: carState,
      notes: notes,
    );
    if (!mounted) return;
    if (runIds != null && runIds.isNotEmpty) {
      setState(() => _justFinishedRunIds = runIds);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(S.of('sw.start_failed'))),
      );
    }
  }

  String _fmtEta(int seconds) {
    if (seconds < 60) return '${seconds}s';
    final m = seconds ~/ 60;
    final s = seconds % 60;
    if (m < 60) return '${m}m ${s}s';
    final h = m ~/ 60;
    return '${h}h ${m % 60}m';
  }
}

class _PresetTile extends StatelessWidget {
  final _SweepPreset preset;
  final VoidCallback? onTap;
  const _PresetTile({required this.preset, this.onTap});

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return Card(
      child: ListTile(
        leading: Icon(Icons.flash_on,
            color: enabled ? context.colors.fg.lightBlueAccent : context.colors.fg.grey),
        title: Text(preset.name,
            style: TextStyle(color: enabled ? null : context.colors.fg.grey)),
        subtitle: Text(preset.description,
            style: TextStyle(
                fontSize: 12,
                color: enabled ? null : context.colors.fg.grey700)),
        trailing: Icon(Icons.chevron_right, color: context.colors.fg.grey),
        onTap: onTap,
        enabled: enabled,
      ),
    );
  }
}
