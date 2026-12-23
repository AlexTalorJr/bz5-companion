import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/dilink_vehicles.dart';
import '../l10n/strings.dart';
import '../services/cloud_sync_service.dart';
import '../services/native_car_channel.dart';
import '../theme/app_colors.dart';

/// v0.1.35+134: reusable make/model picker for the pair/start vehicle
/// descriptor. Used inline on the pairing screen and inside the
/// "My vehicle" dialog on the account screen.
///
/// UX contract:
///   * v0.2.54+253: one chip per supported model (bZ5, bZ3).
///   * "Other" opens free-form make + model fields: another car must not be
///     recorded as a bZ5, the server tells models apart by these strings.
///   * Head unit only, and only when nothing was saved before: the model
///     the HAL platform names is preselected. The user always sees it —
///     nothing is sent silently.
///   * Every complete selection is persisted immediately via
///     [CloudSyncService.setVehicleDescriptor]; partial states are not.
class VehicleDescriptorPicker extends StatefulWidget {
  const VehicleDescriptorPicker({super.key});

  @override
  State<VehicleDescriptorPicker> createState() =>
      _VehicleDescriptorPickerState();
}

class _VehicleDescriptorPickerState extends State<VehicleDescriptorPicker> {
  static const _kOther = '__other__';

  String? _model; // one of kSupportedModels or _kOther
  late final TextEditingController _customMake;
  late final TextEditingController _customModel;
  late final TextEditingController _name;
  // v0.1.43+142 §6: optional model year (the approval bot shows
  // "Make Model (year)"). NO VIN prefill by design — the 10th VIN char
  // is unreliable on the CN market.
  late final TextEditingController _year;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _customMake = TextEditingController();
    _customModel = TextEditingController();
    _name = TextEditingController();
    _year = TextEditingController();
    _seedFromSaved(context.read<CloudSyncService>());
    if (_model == null) _tryPlatformPrefill();
  }

  void _seedFromSaved(CloudSyncService cs) {
    final make = cs.vehDescMake;
    final model = cs.vehDescModel;
    _name.text = cs.vehDescName ?? '';
    _year.text = cs.vehDescGeneration?.toString() ?? '';
    if (make == null || make.isEmpty) return;
    if (make == kSupportedMake && kSupportedModels.contains(model)) {
      _model = model;
    } else {
      _model = _kOther;
      _customMake.text = make;
      _customModel.text = model ?? '';
    }
  }

  /// Head-unit only, best-effort. Any failure or timeout
  /// degrades to "no prefill" — never blocks the UI.
  Future<void> _tryPlatformPrefill() async {
    String? model;
    try {
      final p = await NativeCarChannel.instance
          .halActivePlatform()
          .timeout(const Duration(seconds: 2));
      model = modelOfPlatform(p['platformId']);
    } catch (_) {
      model = null;
    }
    if (!mounted || _model != null || model == null) return;
    setState(() => _model = model);
    _commit();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _customMake.dispose();
    _customModel.dispose();
    _name.dispose();
    _year.dispose();
    super.dispose();
  }

  String? get _effectiveMake => _model == null
      ? null
      : _model == _kOther
          ? _customMake.text.trim()
          : kSupportedMake;

  String? get _effectiveModel =>
      _model == _kOther ? _customModel.text.trim() : _model;

  /// Persist when the pair (make, model) is complete; debounced so the
  /// free-text path doesn't hammer prefs on every keystroke.
  void _commit() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), () {
      if (!mounted) return;
      final make = _effectiveMake;
      final model = _effectiveModel;
      if (make == null || make.isEmpty || model == null || model.isEmpty) {
        return;
      }
      context.read<CloudSyncService>().setVehicleDescriptor(
            make: make,
            model: model,
            name: _name.text,
            // v0.1.43+142 §6: unparsable/partial input → null (the
            // service re-validates the 1990..2099 band anyway).
            generation: int.tryParse(_year.text.trim()),
          );
    });
  }

  @override
  Widget build(BuildContext context) {
    final isOther = _model == _kOther;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(S.of('vehicle.model'),
          style: TextStyle(fontSize: 12, color: context.colors.fg.grey)),
      const SizedBox(height: 4),
      Wrap(spacing: 8, runSpacing: 4, children: [
        for (final m in kSupportedModels)
          ChoiceChip(
            label: Text('$kSupportedMake $m'),
            selected: _model == m,
            onSelected: (_) => setState(() {
              _model = m;
              _commit();
            }),
          ),
        ChoiceChip(
          label: Text(S.of('vehicle.other')),
          selected: isOther,
          onSelected: (_) => setState(() => _model = _kOther),
        ),
      ]),
      if (isOther) ...[
        const SizedBox(height: 8),
        TextField(
          controller: _customMake,
          decoration: InputDecoration(
            isDense: true,
            border: const OutlineInputBorder(),
            labelText: S.of('vehicle.make'),
          ),
          onChanged: (_) => _commit(),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _customModel,
          decoration: InputDecoration(
            isDense: true,
            border: const OutlineInputBorder(),
            labelText: S.of('vehicle.model'),
          ),
          onChanged: (_) => _commit(),
        ),
      ],
      if (_model != null) ...[
        const SizedBox(height: 8),
        TextField(
          controller: _name,
          decoration: InputDecoration(
            isDense: true,
            border: const OutlineInputBorder(),
            labelText: S.of('vehicle.name_label'),
            hintText: (_effectiveMake?.isNotEmpty ?? false) &&
                    (_effectiveModel?.isNotEmpty ?? false)
                ? '${_effectiveMake!} ${_effectiveModel!}'
                : null,
          ),
          onChanged: (_) => _commit(),
        ),
        // v0.1.43+142 §6: optional model year — numeric, 4 digits, same
        // debounced persist as the name field. Shared widget → shows up
        // in BOTH hosts automatically (pairing screen + "My vehicle").
        const SizedBox(height: 8),
        TextField(
          controller: _year,
          keyboardType: TextInputType.number,
          maxLength: 4,
          decoration: InputDecoration(
            isDense: true,
            counterText: '',
            border: const OutlineInputBorder(),
            labelText: S.of('vehicle.year'),
          ),
          onChanged: (_) => _commit(),
        ),
      ],
    ]);
  }
}
