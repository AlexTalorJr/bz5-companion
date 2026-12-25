/// v0.1.29+58: hand-rolled localization mechanism (EN/RU).
///
/// Deliberately NOT flutter_localizations / easy_localization / intl ARB
/// codegen — those drag a build-step and per-locale delegate machinery
/// for what is, in this app, a flat string table with two languages.
/// `intl` stays in the project for date formatting only (the +49
/// `initializeDateFormatting('ru')` call in main.dart is untouched).
///
/// Contract:
///   * `S.locale` is a static field holding the RESOLVED locale code
///     ('en' or 'ru' — never 'system'). LocaleService owns resolution
///     (system → platform language → ru if ru else en) and writes this
///     field BEFORE calling notifyListeners(), so any widget rebuilt by
///     the notification already sees the new language.
///   * `S.of(key)` lookup chain:
///       locale == 'ru' →  _ru[key] ?? _en[key] ?? key
///       locale == 'en' →  _en[key] ?? key
///     English is the fallback (head-unit system locale is Chinese, so
///     'system' resolves to 'en' there — agreed design).
///   * Keys are flat dotted strings. Placeholders use `{name}` and are
///     substituted at the call site via `.replaceFirst('{name}', ...)`.
///
/// What is NOT translated (project rule): DID / ECU / UDS / BLE / SOC /
/// SOH / DTC / HAL terminology, hex literals, adapter names, tool names
/// that are de-facto proper nouns (Raw Data, ECU Explorer, DID Sweep,
/// Live Log, HAL Explorer).
library;

class S {
  S._(); // static-only

  /// Resolved locale: 'en' | 'ru'. Written by LocaleService.
  static String locale = 'en';

  static String of(String key) {
    if (locale == 'ru') {
      return _ru[key] ?? _en[key] ?? key;
    }
    return _en[key] ?? key;
  }

  // ───────────────────────────── EN ─────────────────────────────
  static const Map<String, String> _en = {
    // Common
    'common.cancel': 'Cancel',
    'common.save': 'Save',
    'common.continue': 'Continue',
    'common.ok': 'OK',
    // v0.2.53+252: журнал зарядок, тарифы, регистрация на голове, лимиты.
    'common.when_parked': 'Available when parked',
    'pass.title': 'Battery passport',
    'pass.car_unknown': 'Car model not known',
    'pass.made': 'Made on {date}',
    'pass.by_app': 'Calculated by the BZ Companion app',
    'pass.by_app_link': 'BZ Companion app',
    'pass.data_until': 'Data up to {date}',
    'pass.check_online': 'Check online until {date}',
    'pass.battery_code': 'Battery code {code}',
    'pass.battery_made': 'Battery made on: {date}',
    'pass.battery_made_type': 'Battery made on: {date}, type {type}',
    'pass.battery_type': 'Battery type: {type}',
    'pass.type_other': 'other',
    'pass.u.mv': 'mV',
    'pass.u.v': 'V',
    'pass.u.kw': 'kW',
    'pass.u.kwh': 'kWh',
    'pass.u.ah': 'Ah',
    'pass.u.mohm': 'MΩ',
    'pass.u.km': 'km',
    'pass.disclaimer':
        'Made by the app from the car\'s data. This is not a service '
        'report and not a manufacturer\'s warranty.',
    'pass.page': '{n} of 3',
    'pass.none': '—',
    'pass.no_data': 'Not enough data yet',
    'pass.months': 'Jan,Feb,Mar,Apr,May,Jun,Jul,Aug,Sep,Oct,Nov,Dec',
    'pass.temp0': 'below 5 °C',
    'pass.temp1': '5–15 °C',
    'pass.temp2': '15–25 °C',
    'pass.temp3': 'above 25 °C',
    'pass.odometer': 'Odometer',
    'pass.capacity': 'Capacity when new',
    'pass.capacity_ah': 'In amp-hours',
    'pass.cells': 'Cells',
    'pass.soh_title': 'SOH: capacity left compared to new',
    'pass.soh_car': 'By the car\'s data (BMS)',
    'pass.soh_car_note': 'The car reports a whole number',
    'pass.soh_ah': 'Measured while charging, {ah} Ah',
    'pass.soh_ah_plain': 'Measured while charging',
    'pass.soh_one': 'One measurement on {date}, {pct} % of the charge covered',
    'pass.soh_many':
        'Median of {n} measurements, from {a} to {b} %, last on {date}',
    'pass.soh_why':
        'These are two different methods. The car keeps its own '
        'estimate, the measurement counts the amp-hours that went in '
        'during a charge. A difference of a few percent is normal.',
    'pass.soh_by_km': 'SOH by odometer',
    'pass.soh_since':
        '{soh} % since {date} and {km} km. The line is the car\'s data; the '
        'scale does not start at zero.',
    'pass.spread': 'Cell spread',
    'pass.spread_note': 'Median without load, days counted: {n}',
    'pass.spread_usual': 'Usually up to 30 mV',
    'pass.insulation': 'Insulation',
    'pass.insulation_note':
        'Median outside fast charging, days counted: {n}; briefly down to {min}',
    'pass.cycles': 'Full charges',
    'pass.cycles_note': 'Counted since {from}: {kwh} kWh divided by {cap}',
    'pass.dc': 'Fast charges, DC',
    'pass.dc_note': 'AC: {ac}, kind unknown: {un}',
    'pass.peak': 'DC peak',
    'pass.peak_note': '{date}, at {soc} % charge',
    'pass.temp': 'Battery temperature',
    'pass.temp_note': 'Over the whole recorded period',
    'pass.cells_title': 'Cells',
    'pass.by_soc': 'Spread at different charge, mV',
    'pass.by_soc_note':
        'Charge in %, current up to 6 A, median. {a} – {b}, days counted: '
        '{n}.',
    'pass.extreme': 'Which cells are at the edge most often',
    'pass.lowest': 'Lowest',
    'pass.highest': 'Highest',
    'pass.share': 'Share of time',
    'pass.no_weak':
        'There is no single clearly weak cell: {n} different cells have '
        'been the lowest.',
    'pass.weak':
        'The lowest is mostly the same cell: № {cell}, {pct} % of the '
        'time.',
    'pass.weak_usual': 'With such a spread this is not a fault.',
    'pass.by_month': 'Spread by month, mV',
    'pass.battery': 'Battery',
    'pass.trend_cold':
        'The spread is larger in the cold, so compare months within one '
        'row.',
    'pass.trend_grew':
        'At the same temperature ({temp}) the spread grew from {a} ({ma}) '
        'to {b} mV ({mb}). This is above the usual 30 mV, a service check '
        'is advised.',
    'pass.trend_usual':
        'At the same temperature ({temp}) the spread was {a} mV ({ma}) and '
        'is now {b} mV ({mb}). Up to 30 mV is usual for this type of '
        'battery.',
    'pass.trend_above':
        'At the same temperature ({temp}) the spread is {a} mV ({ma}) and '
        '{b} mV ({mb}). This is above the usual 30 mV, a service check is '
        'advised.',
    'pass.trend_plain':
        'At the same temperature ({temp}) the spread was {a} mV ({ma}) and '
        'is now {b} mV ({mb}).',
    'pass.by_month_note':
        'Median at 40–80 % charge during trips, without charging. It cannot be '
        'compared with the figures without load above.',
    'pass.volts': 'Extreme cell voltages',
    'pass.volts_note': 'Including acceleration and charging.',
    'pass.value': 'Value',
    'pass.when': 'When',
    'pass.min_v': 'Lowest',
    'pass.max_v': 'Highest',
    'pass.charging_title': 'Charging and consumption',
    'pass.kwh_by_month': 'Charged by month, kWh',
    'pass.kind': 'Kind of charge',
    'pass.count': 'Count',
    'pass.energy': 'Energy',
    'pass.kind_ac': 'Slow, AC',
    'pass.kind_dc': 'Fast, DC',
    'pass.kind_unknown': 'Unknown: no data kept',
    'pass.owner_edits':
        'Hidden by the owner: {n}. Kind set by the owner: {m}.',
    'pass.start': 'usual charge level at the start',
    'pass.of': '{a} of {b}',
    'pass.to95': 'charges to 95 % and above',
    'pass.below20': 'started below 20 %',
    'pass.below10': 'started below 10 %',
    'pass.use': 'Consumption and distance by month',
    'pass.use_row': 'kWh per 100 km',
    'pass.km_row': 'km by odometer',
    'pass.sources': 'Where the data comes from',
    'pass.src_period':
        'Recorded since {date} and {km} km. The app does not know what '
        'happened before.',
    'pass.src_energy':
        'Charge energy: {n} by the battery\'s remaining energy, {m} '
        'estimated from the charge percentage.',
    'pass.src_soh':
        'SOH measurement: amp-hours that went in while charging divided '
        'by the charge covered. The smaller the covered part, the '
        'larger the error.',
    'pass.src_cells':
        'Cell numbers are as the car reports them. Their place in the '
        'battery has not been checked.',
    'pass.src_app':
        'The figures were calculated by the app on the owner\'s device.',
    'pass.src_server':
        'The figures were calculated by the server from the data the app '
        'sent. The server did not check the data itself.',
    'pass.about': 'A three-page PDF about the battery: capacity, cells, '
        'charging, consumption. It is made on this device, no account is '
        'needed.',
    'pass.entry_sub': 'PDF for the buyer of the car',
    'pass.failed': 'The passport could not be made. The reason is in the app '
        'log.',
    'pass.show_vin': 'Show the VIN',
    'pass.show_vin_sub': 'Only in this file',
    'pass.save': 'Save the PDF',
    'pass.share_file': 'Share the PDF',
    'pass.saved': 'Saved: {path}',
    'pass.register': 'Register to keep the battery history',
    'pass.register_sub': 'It is stored only on this device now and will be '
        'lost if the app is removed without an archive.',
    'pass.show_code': 'Show the battery code',
    'pass.show_vin_code': 'Show the VIN and the battery code',
    'plink.title': 'Passport by link',
    'plink.about':
        'A web page with the same sections for 30 days. Anyone who has the '
        'link can open it. It does not show the VIN, the battery code, '
        'trips or places.',
    'plink.create': 'Create a link',
    'plink.until': 'Works until {date}',
    'plink.created': 'Made on {date}, the figures do not change',
    'plink.qr': 'QR code',
    'plink.copy': 'Copy',
    'plink.copied': 'Link copied',
    'plink.pdf': 'PDF with QR code',
    'plink.extend': 'Extend by 30 days',
    'plink.revoke': 'Turn off',
    'plink.revoke_title': 'Turn off the link?',
    'plink.revoke_body':
        'The page stops opening at once. QR codes in the PDFs already made '
        'for this link stop working too.',
    'plink.retry': 'Retry',
    'plink.err_connection': 'No connection to the server. Try again.',
    'plink.err_no_data': 'The cloud has no data of this car yet.',
    'plink.err_many':
        'There are already 10 links. Turn off one you no longer need.',
    'plink.err_gone': 'This link no longer works. Create a new one.',
    'plink.err_zone': 'The time zone of this device is not known.',
    'plink.err_rate': 'Too many requests. Wait a minute.',
    'plink.err_account':
        'Links are not available for this account now. See the account '
        'status in the settings.',
    'plink.err_other': 'The server returned an error: {code}',
    'balert.insulation': 'Battery insulation is low: {v} MΩ',
    'balert.insulation_usual': 'Battery insulation is low: {v} MΩ, usually {u}',
    'balert.spread_usual': 'Cell spread is above usual: {v} mV, usually {u}',
    'balert.advice': 'This has lasted for several days. Worth mentioning at '
        'the next service visit.',
    'charges.title': 'Charging',
    'charges.done': 'Charged: +{kwh} kWh, {soc}',
    'charges.empty':
        'No charging sessions yet. They appear here by themselves after a charge.',
    'charges.between': 'between {a} and {b}',
    'charges.peak': 'up to {kw} kW',
    'charges.loss': 'losses {kwh} kWh ({pct} %)',
    'charges.estimate': 'estimate from trips',
    'charges.price': 'Price per kWh',
    'charges.price_hint': 'Empty: the home price of that day',
    'charges.billed': 'By the meter',
    'charges.billed_hint':
        'What the socket or station counted. Losses are calculated from it',
    'charges.place': 'Place',
    'charges.kind_auto': 'By car',
    'charges.hide': 'Hide record',
    'charges.hidden': 'Record hidden',
    'charges.unhide': 'Undo',
    'charges.bad_number':
        'Check the numbers: price and meter cannot be negative, meter up to 300 kWh',
    'tariff.title': 'Tariffs',
    'tariff.none': 'Prices for charging away from home',
    'tariff.hint':
        'The home price is set in a separate line. Pick one of these for a charge in the log.',
    'tariff.home': 'Home',
    'tariff.day': 'Day',
    'tariff.night': 'Night',
    'tariff.fast': 'Fast charger',
    'tariff.other': 'Other',
    'tariff.name': 'Name',
    'tariff.price': 'Per kWh',
    'tariff.bad': 'Every tariff needs a name and a price',
    // v0.2.56+255: облако для того, кто о нём не знает
    'cloud.hint.text':
        'The history is stored only on this device. If the app is reinstalled, it will be lost.',
    'cloud.hint.save': 'Keep it in the cloud',
    'cloud.hint.later': 'Not now',
    'cloud.hint.signin':
        'Used the app before? Sign in',
    'cloud.other_ways': 'Other ways',
    'cloud.register.title': 'Sign up or sign in',
    'cloud.register.body':
        'Enter your email and the code from the letter. There is no '
        'password. The app connects this device by itself.',
    'cloud.register.button': 'Continue with email',
    'cloud.limit.daily':
        'The cloud took the daily amount for one account ({max} rows). Sending resumes: {when}. The data stays on this device.',
    'cloud.limit.initial':
        'The cloud took the first-upload amount for one account ({max} rows). Sending resumes: {when}. The data stays on this device.',
    'cloud.limit.diag':
        'The daily amount of diagnostics is used up ({max} rows), it resumes: {when}. Trips are sent as usual.',
    'cloud.limit.later': 'later today',
    'account.connect.title': 'Connect this device',
    'account.connect.body':
        'Check the car and tap Connect. Trips already in the cloud will be downloaded.',
    'account.connect.button': 'Connect',
    'account.connect.busy': 'Connecting…',
    'account.connect.done':
        'Connected. Data from the cloud is being downloaded.',
    'account.err_new_accounts':
        'Too many new accounts from this network today. Try tomorrow or over another network.',
    'account.claim_devices_limit':
        'The car already has the maximum number of devices. Revoke one you no longer use in the list below.',
    'common.close': 'Close',
    'common.loading': 'Loading…',

    // Navigation — phone bottom bar
    'nav.dashboard': 'Dashboard',
    // +163 (решение 26.07 п.15): §5 vs §9.1 conflict resolved — the nav
    // item is «Батарея» on BZ3 and the phone (the key name never
    // renames, canon §8).
    'nav.cells': 'Battery',
    'nav.history': 'History',
    'nav.settings': 'Settings',
    // Navigation — head-unit rail
    'nav.driving': 'Driving',
    'nav.vehicle': 'Vehicle',
    // v0.1.59+158: «Замеры» promoted to its own navigation section
    // (вариант B — identical third position on every form factor).
    'nav.measure': 'Measure',

    // Relative time
    'rel.s_ago': '{n}s ago',
    'rel.m_ago': '{n}m ago',
    'rel.h_ago': '{n}h ago',
    'rel.d_ago': '{n}d ago',

    // Settings — screen & sections
    'settings.title': 'Settings',
    'settings.section.connection': 'Connection',
    'settings.datasource.title': 'Where data comes from',
    'settings.datasource.subtitle': 'Where live values come from',
    'settings.datasource.auto': 'Auto (prefer HAL, fall back to OBD2)',
    'settings.datasource.hal': 'From the car',
    'settings.datasource.obd2': 'Through the adapter',
    'settings.datasource.hal_unavailable': 'Car data is not available right now',
    // v0.1.32+131: SOC source (plain-language, no SOC/BMS jargon).
    'settings.socsource.title': 'Battery percentage',
    'settings.socsource.subtitle': 'How to show the charge level',
    'settings.socsource.subtitle_obd2':
        'With an OBD2 adapter only the exact value is available',
    'settings.socsource.display': 'Same as the car',
    'settings.socsource.display_sub':
        'the same number as on the car screen',
    'settings.socsource.precise': 'Exact, from the battery',
    'settings.socsource.precise_sub':
        'real value, may differ from the car by 1–2%',
    'settings.datasource.hal_no_platform':
        'On this device only the adapter is available',
    'datasource.hal_dead_hint':
        'HAL stream is down — Settings → switch to OBD2, or restart the app',
    'settings.section.cost': 'Cost',
    'settings.section.vehicle': 'Vehicle',
    'settings.section.app': 'App',
    'settings.section.language': 'Язык / Language',

    // Settings — connection
    'settings.adapter.not_connected': 'Not connected',
    'settings.autoconnect.title': 'Auto-connect at startup',
    'settings.autoconnect.subtitle':
        'Connect to the remembered adapter when the app starts',
    'settings.scan.busy': 'Scanning…',
    'settings.scan.start': 'Find adapter',
    'settings.scan.reconnect_last': 'Reconnect to last adapter',
    'settings.disconnect': 'Disconnect',
    'settings.connected_snack': 'Connected! Switch to Dashboard',
    // v0.1.29+110: localized connection plaque (was raw enum names)
    'settings.conn.connected': 'Connected',
    'settings.conn.connecting': 'Connecting…',
    'settings.conn.scanning': 'Searching…',
    'settings.conn.error': 'Connection error',
    'settings.conn.disconnected': 'Not connected',
    'settings.conn.adapter': 'Adapter {addr}',
    'settings.device.unknown': 'Unknown device',
    // v0.1.29+110: Cloud services entry (О1) + 4-state menu summary
    'settings.cloud_services.title': 'Cloud services',
    'cloud.menu.connected': 'Connected',
    'cloud.menu.disconnected': 'History is only on this device',
    'cloud.menu.auth_error': 'Sign-in error',
    'cloud.menu.paused': 'Paused',

    // Settings — language (v0.1.29+59: System mode removed — explicit
    // EN default / RU switch only)
    'settings.language.ru': 'Русский',
    'settings.language.en': 'English',
    // v0.2.50+249: Appearance (theme mode).
    'settings.appearance.title': 'Appearance',
    'settings.appearance.light': 'Light',
    'settings.appearance.dark': 'Dark',
    'settings.appearance.auto': 'Automatic',
    'settings.appearance.auto_sub': 'Light from sunrise to sunset',
    'settings.appearance.system': 'As in the system',
    'settings.appearance.system_sub': "Follows Android's night mode",
    'settings.appearance.now_light': 'light theme',
    'settings.appearance.now_dark': 'dark theme',
    'settings.appearance.sunrise': 'Sunrise',
    'settings.appearance.sunset': 'Sunset',
    'settings.appearance.now': 'Now',
    'settings.appearance.next': 'Next switch',
    'settings.appearance.polar_day': 'The sun does not set today',
    'settings.appearance.polar_night': 'The sun does not rise today',
    'settings.appearance.no_location': 'No location, the current theme is kept',
    'settings.appearance.locating': 'Getting the location…',
    'settings.appearance.allow_location': 'Allow location',
    'settings.appearance.preview_unit': 'kWh/100 km',

    // About — hidden Advanced unlock (v0.1.29+59)
    'about.title': 'About',
    'about.adv.progress': '{n} taps to unlock Advanced',
    'about.adv.unlocked': 'Advanced tools unlocked — see Settings',
    // About — body strings (v0.1.45+144: were hardcoded EN in about.dart,
    // now localizable). App name 'BZ Companion' stays untranslated (proper
    // noun); 'OBD2 Bluetooth adapter' value stays EN (adapter name rule).
    'about.intro.body':
        'Companion app for Toyota/BYD EVs. Reads vehicle telemetry to '
        'monitor battery health, trips and charging.',
    'about.disclaimer.label': 'DISCLAIMER',
    'about.disclaimer.body':
        'This is not an official Toyota or BYD product. Readings are '
        'informational and may be inaccurate — do not rely on them for '
        'safety-critical decisions or warranty discussions.',
    'about.app.label': 'APP',
    'about.spec.version': 'Version',
    'about.spec.source': 'Source code',
    'about.spec.license': 'License',
    'about.spec.hardware': 'Hardware',

    // Settings — cost
    'settings.cost.per_kwh.title': 'Cost per kWh',
    'settings.cost.per_kwh.value': '{amount} per kWh',
    'settings.cost.per_kwh.unset': 'Not set — trip cost is not displayed',
    'settings.cost.currency.title': 'Currency symbol',
    'settings.cost.currency.value': 'Current: "{symbol}" (example: {example})',
    'dialog.cost.title': 'Cost of 1 kWh',
    'dialog.cost.label': 'Price',
    'dialog.cost.hint': 'e.g. 5.50',
    'dialog.cost.helper': 'In your currency (symbol is set below). '
        '0 = hide trip cost entirely.',
    'dialog.cost.from': 'Applies from {date}',
    'dialog.cost.from_sub': 'Trips before this day keep their price',
    'dialog.cost.for_all': 'Use this price for all trips',
    'dialog.cost.history': 'Prices',
    'dialog.cost.until': 'before {date}',
    'dialog.cost.since': 'from {date}',
    'dialog.currency.title': 'Currency symbol',
    'dialog.currency.label': 'Symbol',
    'dialog.currency.quick': 'Quick pick:',

    // Settings — vehicle
    'settings.dtc.title': 'Diagnostics (DTC)',
    'settings.dtc.subtitle': 'Read trouble codes from all ECUs (read-only)',
    'settings.about.title': 'About',
    'settings.about.subtitle': 'App info, license, disclaimer',

    // Settings — data
    'settings.data.title': 'Data & Export',
    'settings.data.subtitle':
        'Export trips/snapshots/samples to USB or cloud, clear data',

    // Settings — advanced
    'settings.advanced.title': 'Advanced',
    'settings.advanced.subtitle': 'Research and app-diagnostic tools',
    'settings.rawdata.subtitle': 'Live DID table + diagnostics sweep (wide view)',
    'settings.ecu.subtitle': 'DID registry across all ECUs, live values',
    'settings.sweep.subtitle': 'In-car ECU probe — presets and custom ranges',
    'settings.livelog.subtitle': 'Time-series polling, up to 7 DIDs at once',
    'settings.polldiag.subtitle': 'Pack current read counters, gaps, null rate',
    'settings.appdiag.title': 'App log & sync state',
    'settings.appdiag.subtitle':
        'debugPrint ring buffer + CloudSync internals (dev)',
    'settings.hal.subtitle': 'Native BYD HAL probe — status, subscriptions, logs',
    // v0.1.73+172 — install path (Advanced). Technical row labels on
    // the screen itself stay untranslated by project rule; only chrome
    // is localized.
    // v0.1.74+173 — autostart switch (Advanced, head unit only).
    'settings.autostart.title': 'App autostart',
    'settings.autostart.sub':
        'Raise the app by itself when the head unit wakes',
    // v0.1.94+193 — the real three states. «Not decided» is not «off»:
    // the next launch on the head unit arms it, and the owner has said
    // nothing either way.
    'settings.install.title': 'Install path',
    'settings.install.subtitle':
        'Probe the system installer and install an APK over this build',
    'install.title': 'Install path',
    'install.probe.title': 'Probe (read-only)',
    'install.verdict.route':
        'A system installer answers — an attempt makes sense',
    'install.verdict.noroute':
        'Nothing answers the install intent on this firmware',
    'install.grant.title': 'Allow installing apps',
    'install.grant.sub':
        'Not granted. Opens the system screen for this app',
    'install.pick.title': 'Choose APK',
    'install.pick.sub': 'System file picker — USB stick included',
    'install.run.title': 'Install',
    'install.run.sub': 'Hand the chosen file to the system installer',
    'install.log.title': 'Attempt log',
    'install.log.empty': 'Nothing tried yet',
    'install.export': 'To diag dump',
    'install.exported': 'Written to',
    // v0.1.77+176 — the install path grew a browser and a downloader.
    'install.doors.title': 'Doors to the permission',
    'install.doors.sub':
        'The number is how many activities accepted the action. '
        'Zero means this firmware has no such screen.',
    'install.tree.title': 'Point at the USB stick',
    'install.tree.sub':
        'Hand over the volume once — the grant survives a reboot',
    'install.browse.title': 'Look for APKs',
    'install.browse.sub': 'Handed-over volume first, then plain files',
    'install.browse.empty': 'No APK found yet',
    'install.update.title': 'Check for a build',
    'install.update.check': 'Ask GitHub for the latest release',
    'install.update.rate':
        'GitHub is rate-limiting this address — try later',
    'install.update.none': 'No release available',
    'install.update.offline': 'No network',
    'install.update.bad': 'Reply could not be read',
    'install.update.download': 'Download build',
    'install.update.older': 'Older than installed — refused',
    'install.update.same': 'Same build, install over the top:',
    'install.update.unknown':
        'Installed build number unreadable — refused',
    'install.update.cancel': 'Cancel',
    'install.getcontent.title': 'Choose APK (other picker)',
    'install.getcontent.sub': 'GET_CONTENT — a different action',
    'install.raw.title': 'Probe as JSON',
    'install.raw.sub': 'Readable from a photo when no file is written',

    // App diagnostics screen (v0.1.29+122)
    'appdiag.title': 'App diagnostics',
    'appdiag.cloud.header': 'Cloud sync state',
    'appdiag.log.header': 'App log',
    'appdiag.copy': 'Copy',
    'appdiag.export': 'Export',
    'appdiag.clear': 'Clear',
    'appdiag.copied': 'Log copied to clipboard',
    'appdiag.location.header': 'Location for the theme',
    'appdiag.location.hint':
        'Tries every location source for up to 60 s. Stay on this screen '
            'until the result appears, then export in the same session. '
            'Coordinates are not shown or saved; the result goes to the '
            'app log.',
    'appdiag.location.check': 'Check location',

    // Account (email OTP) — v0.1.29+124 (C2)
    'account.title': 'Account',
    'account.settings_subtitle': 'Email sign-in, device list & revoke',
    'account.intro':
        'Enter your email and we will send a code to it. There is no '
        'password. If you are new here, the account is created by '
        'itself. The history of trips, charges and the battery is kept '
        'in the cloud and comes back after the app is reinstalled.',
    'account.email_hint': 'Email',
    'account.send_code': 'Send code',
    'account.code_sent_neutral':
        'The code comes to {email} and is valid for 10 minutes. No '
        'letter? Check the Spam folder and the address.',
    'account.code_hint': 'Code from the email',
    'account.verify': 'Sign in',
    'account.resend': 'Send again',
    'account.resend_in': 'Send again in',
    'account.resend_note': 'A new code voids the previous one — only the '
        'latest code works.',
    'account.change_email': 'Use a different email',
    'account.locked_for': 'Rate-limited, wait',
    'account.signed_in_as': 'Signed in',
    'account.logout': 'Sign out',
    'account.devices_header': 'Devices',
    'account.devices_empty': 'No devices linked to this account yet.',
    'account.last_heartbeat': 'last seen',
    'account.revoked': 'REVOKED',
    'account.revoke': 'Revoke',
    'account.revoke_confirm_title': 'Revoke device access?',
    'account.revoke_confirm_body': '"{name}" will lose cloud access and '
        'stop syncing. Its local data is NOT deleted. This cannot be '
        'undone from the app.',
    'account.err_invalid_code': 'Wrong, expired (10 min) or already used '
        'code. After 5 wrong attempts the code burns — request a new one.',
    'account.err_not_allowed':
        'Sign-in with this address is closed. Try another email.',
    'account.err_rate_limited': 'Too many requests — wait a bit and retry '
        '(limit: 5 codes per hour per address).',
    'account.err_not_configured':
        'Sign-in does not work right now. Try again later.',
    'account.err_session': 'You need to sign in again.',
    'account.err_bad_email': 'Enter a valid email address.',
    'account.err_network': 'Network error — check the connection and retry.',
    'account.err_generic': 'Request failed',
    'account.claim_header': 'Pair a device',
    'account.claim_hint':
        'On the device: Settings → Cloud services → Other ways → '
        'Device pairing → Get code, then type that code here.',
    'account.claim_code_hint': 'Code from the device',
    'account.claim_button': 'Pair',
    'account.claim_ok': 'Device paired to the account',
    'account.claim_invalid': 'Unknown or expired code — get a fresh one '
        'on the device (valid 5 min).',
    'account.claim_no_vehicle':
        'The car is not known. Choose the model on the device you are '
        'connecting and get a new code there.',

    // Device pairing screen — v0.1.29+127 (C3)
    'pairing.title': 'Device pairing',
    'pairing.settings_subtitle': 'Link this device to an account '
        '(code on screen → approve on the phone)',
    'pairing.intro_fresh':
        'This device is not connected to the cloud yet. Get a code and '
        'type it on a phone that is already signed in: the history '
        'comes back by itself.',
    'pairing.intro_live':
        'This device already sends its data. Pairing adds it to the '
        'account, the data does not change.',
    'pairing.kind_headunit': 'Head unit',
    'pairing.kind_phone': 'Phone',
    'pairing.get_code': 'Get code',
    'pairing.enter_on_phone': 'On the signed-in phone: Settings → Cloud '
        'services → Account → Pair a device — and type this code:',
    'pairing.expires_in': 'Code valid for',
    'pairing.paired_fresh': 'Paired. Restoring history…',
    'pairing.paired_live': 'Paired! Device attached to the account.',
    'pairing.restore_status': 'Restore',
    'pairing.expired': 'The code expired (5 min). Get a new one.',
    'pairing.error': 'Pairing failed',
    'pairing.retry': 'Try again',
    'common.done': 'Done',

    // Cloud backup card
    'cloud.title': 'Cloud backup',
    'cloud.intro':
        'Trips, charges and the battery history are kept in the cloud '
        'and come back after the app is reinstalled or on another '
        'device.',
    'cloud.setup_btn': 'Set up with a token',
    'cloud.restore_btn': 'Restore with a token',
    'cloud.enabled': 'Enabled',
    'cloud.unknown_vehicle': '(unknown vehicle)',
    'cloud.last_sync': 'Last sync',
    'cloud.never': 'never',
    'cloud.pending': 'Pending: {t} trips, {s} snapshots, {w} sweeps, '
        '{l} live-logs',
    'cloud.unsent_warning': 'Not sent to the cloud: {t} trips, {s} '
        'snapshots. Do not uninstall the app until they are sent.',
    'cloud.sync_now': 'Sync now',
    'cloud.force_resync': 'Force full resync',
    'cloud.backup_token': 'Backup token',
    'cloud.last_restore': 'Last restore',
    // Cloud status labels
    'cloud.status.not_set_up': 'Not set up',
    'cloud.status.paused': 'Paused',
    'cloud.status.up_to_date': 'Up to date',
    'cloud.status.caught_up': 'Caught up, scheduled',
    'cloud.status.syncing': 'Syncing…',
    'cloud.status.error': 'Error — retrying',
    'cloud.status.auth_failed': 'Auth failed — re-register required',
    // v0.1.34+133: account approval gate
    'cloud.status.pending_approval': 'Waiting for approval',
    'cloud.status.access_denied': 'Access is closed',
    'cloud.status.suspended': 'Access suspended — data is kept',
    'dash.account_hint': 'Open Settings \u2192 Cloud for details',
    'cloud.status.deletion_pending': 'Account marked for deletion',
    // v0.1.42+141: device whoami (GET /v2/device/me)
    'cloud.device_me.linked': 'Linked to {email}',
    'cloud.device_me.not_linked': 'Not linked to an account',
    'cloud.device_me.unknown': 'Account link: — (tap to check)',
    'cloud.device_me.approved': 'Approved',
    'cloud.pending_approval.hint':
        'The data stays on this device. Sending starts by itself once '
        'the account is approved.',
    'cloud.access_denied.hint':
        'Cloud access is disabled for this account. Local data is intact.',
    // v0.1.35+134: vehicle descriptor (pair/start provisioning)
    'vehicle.section_title': 'Your vehicle',
    'vehicle.make': 'Make',
    'vehicle.model': 'Model',
    'vehicle.other': 'Other',
    'vehicle.name_label': 'Name (optional)',
    // v0.1.43+142 §6
    'vehicle.year': 'Year (optional)',
    'vehicle.not_set': 'Not set',
    'vehicle.pairing_hint':
        'Tell us what car this is. It will be added to your cloud '
        'account on first pairing.',
    'pairing.vehicle_required': 'Select make and model to continue',
    'account.my_vehicle': 'My vehicle',
    // Restore progress lines (inline card)
    'cloud.restoring.validating': 'Restoring: validating token…',
    'cloud.restoring.trips': 'Restoring trips: {a} new / {b} fetched',
    'cloud.restoring.snapshots':
        'Restoring snapshots: {a} new / {b} fetched (trips: {c})',
    'cloud.restoring.generic': 'Restoring…',

    // Cloud setup dialog
    'cloud.setup.title': 'Cloud backup — Setup',
    'cloud.setup.intro':
        'For those who were given a setup token. It works only once.',
    'cloud.setup.advanced': 'Advanced',
    'cloud.setup.failed': 'Setup failed',
    'cloud.setup.no_vehicles.title': 'No vehicles',
    'cloud.setup.no_vehicles.body':
        'There is no car on the server yet. Sign up by email instead: '
        'the car is added there.',
    'cloud.setup.choose_vehicle': 'Choose vehicle',
    'cloud.setup.reg_failed': 'Registration failed',
    'cloud.setup.connected_snack':
        'Connected to {name}. First sync will run in the background.',

    // Force resync dialog
    'cloud.resync.title': 'Force full resync?',
    'cloud.resync.body':
        'This re-uploads every trip, snapshot, sweep and live-log '
        'from local DB. The bridge will dedupe — old records '
        'already on the server are not duplicated. Useful after '
        'a Drift restore. May take a few minutes.',
    'cloud.resync.confirm': 'Force resync',

    // Disconnect dialog
    'cloud.disconnect.title': 'Disconnect from the cloud?',
    'cloud.disconnect.body':
        'The data on this device stays. New trips will no longer go to '
        'the cloud. You can connect again by email at any time.',
    'cloud.disconnect.confirm': 'Disconnect',

    // Restore dialog
    'cloud.restore.title': 'Restore from cloud',
    'cloud.restore.intro': "Paste the previous device's client_token. The bridge "
        'owner can look this up server-side; it has the form '
        '<device_id>.<secret>. This will REPLACE the current '
        'cloud identity — pushes resume under the restored '
        'device.',
    'cloud.restore.rejected': 'Token rejected',
    'cloud.restore.replace.title': 'Replace cloud identity?',
    'cloud.restore.replace.device': 'Device: {id}',
    'cloud.restore.replace.body': 'After confirmation:\n'
        '  • current token is replaced (current registration '
        'becomes an orphan on the server — ask owner to revoke '
        'if desired)\n'
        '  • trips + snapshots are pulled into local Drift '
        'with dedup\n'
        '  • push cursors advance past max local id so '
        'restored rows are not re-uploaded',
    'cloud.restore.replace.warning':
        'If you have driven any trips on this install '
        'since reinstalling the app, those local records '
        'will stay in the app but will NOT be uploaded '
        'under the restored identity. (To avoid this, '
        'restore immediately after reinstall.)',
    'cloud.restore.replace.note':
        'Sweeps and live-log sessions are NOT restored in '
        'this version — they remain accessible only via '
        'admin inspection on the bridge.',
    'cloud.restore.confirm': 'Restore',
    // Restore progress dialog
    'cloud.restore.hdr.validating': 'Validating token…',
    'cloud.restore.hdr.fetch_trips': 'Fetching trips…',
    'cloud.restore.hdr.fetch_snapshots': 'Fetching snapshots…',
    'cloud.restore.hdr.done': 'Restore complete',
    'cloud.restore.hdr.cancelled': 'Restore cancelled',
    'cloud.restore.hdr.error': 'Restore failed',
    'cloud.restore.hdr.finished': 'Restore finished',
    'cloud.restore.issue.no_network':
        'Restore from the cloud is not finished: no connection to the server. '
            'It continues by itself, and sync starts after it.',
    'cloud.restore.issue.no_network_once':
        'No connection to the server. Try again.',
    'cloud.restore.issue.account_hold':
        'Restore from the cloud is not finished: the server does not accept '
            'this account yet. The app checks again by itself.',
    'cloud.restore.issue.denied':
        'The server refused access. Pair the device again.',
    'cloud.restore.issue.failed':
        'Restore from the cloud stopped because of an error. Turn sync on to '
            'try again.',
    'cloud.restore.issue.failed_again':
        'Restore from the cloud stopped at the same place again. Turn sync '
            'on to work without the rest of the history: it will not be '
            'loaded.',
    'cloud.restore.issue.failed_once':
        'Restore failed. Details are in the app log.',
    'cloud.restore.issue.cancelled':
        'Restore from the cloud was stopped. Turn sync on to continue it.',
    'cloud.restore.line.trips': 'Trips: {a} new / {b} fetched',
    'cloud.restore.line.snapshots': 'Snapshots: {a} new / {b} fetched',
    'cloud.restore.done_snack': 'Restore complete: {t} trips, '
        '{s} snapshots inserted. Cloud sync resumed.',

    // Backup token dialog
    'cloud.token.none.title': 'No token to back up',
    'cloud.token.none.body':
        'There is no active client token in secure storage. '
        'Run Setup or Restore first.',
    'cloud.token.title': 'Backup client token',
    'cloud.token.intro': 'Save this token in a password manager. '
        'The server cannot recover it (sha256-hashed) — '
        "you'll need it to Restore after a head-unit "
        'reinstall.',
    'cloud.token.length': 'Length: {n} chars',
    'cloud.token.hide': 'Hide',
    'cloud.token.reveal': 'Reveal',
    'cloud.token.copy': 'Copy',
    'cloud.token.copied': 'Token copied to clipboard',

    // Bridge diagnostic card
    'bridge.title': 'Bridge diagnostic',
    'bridge.intro': 'Allows the bridge owner to push diagnostic commands to this '
        'device for sweep / live-log / native probe sessions. Uses the '
        'same registration as Cloud backup above — set that up first. '
        'Off by default.',
    'bridge.enable': 'Enable bridge diagnostic',
    'bridge.stats': 'Executed: {a}  ·  Rejected: {b}',
    'bridge.last': 'Last: {kind} ({when})',
    'bridge.status.off': 'Off',
    'bridge.status.register_first': 'Register via Cloud backup first',
    'bridge.status.listening': 'Listening for commands',
    'bridge.status.executing': 'Executing {kind}…',
    'bridge.status.error': 'Error — retrying',
    'bridge.status.auth_failed': 'Auth failed — re-register via Cloud backup',

    // ── v0.1.29+60: driver panels / dashboards ──
    'drv.speed': 'SPEED',
    'drv.soc': 'STATE OF CHARGE',
    'drv.this_trip': 'THIS TRIP',
    'drv.trip_cost': 'TRIP COST',
    'drv.cell.distance': 'distance',
    'drv.cell.energy': 'energy used',
    'drv.cell.consumption': 'consumption',
    'drv.cell.duration': 'duration',
    'drv.cell.peak': 'peak speed',
    'drv.cell.avg_moving': 'avg moving',
    'drv.cell.avg_speed': 'avg speed',
    'drv.calculating': 'calculating…',
    'drv.split_calculating': 'calculating…',
    'drv.power': 'Power',
    'drv.regen': 'Regen',
    'drv.odo': 'Odo',
    'drv.cell_spread': 'Cell spread',
    'drv.hal_extras': 'MOTOR',
    'drv.cell.trip_a': 'trip A',
    'drv.cell.trip_b': 'trip B',
    'drv.cell.motor_rpm': 'motor rpm',
    'drv.cell.motor_torque': 'torque',
    'drv.cell.battery_power': 'battery power',
    'drv.cell.motor_temp': 'motor temp',
    'drv.cell.inverter_temp': 'inverter temp',
    'common.not_connected_title': 'Adapter not connected',
    'common.not_connected_hint': 'Open Settings and tap "Find adapter"',
    'common.no_data': 'No data',

    'dashw.pause_polling': 'Pause polling',
    'dashw.start_polling': 'Start polling',
    'dash.range': 'RANGE',
    'dash.packv_live': 'PACK VOLTAGE (LIVE)',
    'dash.nominal': 'NOMINAL',
    'dash.not_charging': 'Not charging',
    // v0.2.39+238: зарядка на стоянке по остатку BMS, до первой поездки.
    'dash.stored': 'Stored while parked: +{n} kWh',
    'dash.charging': 'CHARGING',
    'dash.connected': 'Connected',
    'dash.this_session': 'THIS SESSION',
    'dash.battery': 'BATTERY',
    'dash.odometer': 'ODOMETER',
    'dash.cycles': 'CYCLES',
    'dash.total_energy': 'TOTAL ENERGY',
    'dash.inverter': 'INVERTER',
    'dash.pawl_engaged': 'PAWL ENGAGED',
    'dash.pawl_released': 'PAWL RELEASED',
    'dash.pawl_engaged_sub': 'parking lock active',
    'dash.pawl_released_sub': 'mechanical lock disengaged',
    'dash.pawl_engaged_long': 'Parking pawl engaged',
    'dash.pawl_released_long': 'Parking pawl released',
    'dash.pack_extremes_loading': 'Pack extremes: loading…',
    'dash.pack_extremes': 'PACK EXTREMES (across {n} cells)',
    'dash.cell_n': 'cell #{n}',
    'dash.cell_dash': 'cell #—',
    'dash.modules_hdr': '{n} MODULES · MIN..MAX mV · TEMP',
    'dash.gear_hdr': 'GEAR',
    'dash.min_hdr': 'MIN',
    'dash.max_hdr': 'MAX',
    'dash.no_temp': 'no temp',
    'dash.find_hint': 'Settings → Find adapter',
    // v0.1.40+139: phone stale dashboard (last known snapshot cards).
    'dash.stale.title': 'Last known state',
    'dash.stale.updated': 'Updated {age}',
    // v0.1.43+142 §3
    'dash.stale.batt_temp': 'Battery °C',
    'dash.cells_title': 'Cells',
    'dash.range_s': 'Range',
    'dash.range_inline': 'Range ~{n} km',
    'dash.battery_s': 'Battery',
    'dash.odometer_s': 'Odometer',
    'dash.eta100': 'ETA to 100%',
    // v0.1.44+143: charging-banner session stats.
    'dash.eta80': 'ETA to 80%',
    'dash.chg_delta': '+{d}% this session',
    'dash.this_session_inline': 'This session: ',
    'dash.trip_live': 'Trip #{id} · LIVE',
    'dash.kwh_used': '{e} kWh used',
    'dash.consumption_s': 'Consumption',
    'dash.cells_balance': 'CELLS BALANCE',

    'cells.tab_balance': 'Cells balance',
    'cells.tab_thermal': 'Thermal',
    'cells.empty': 'No data. Connect to the car.',
    'spread.usual': 'normal',
    'spread.raised': 'above usual',
    'spread.high': 'have it checked',
    'spread.unrated': 'not rated',
    'spread.edge_note':
        'A nearly empty or nearly full battery always shows a larger spread.',
    'cells.balance_fmt': 'Spread: {q}',
    'cells.even': ' — even',
    'cells.normal': ' — normal',
    'cells.uneven': ' — uneven',
    'cells.check_cooling': ' — check cooling',
    'cells.spread_d': 'SPREAD Δ',
    'cells.modules_hdr': '{m} MODULES · {c} CELLS TOTAL',
    'cells.no_temp_sensor': 'no temp sensor',
    // v0.1.29+102: HAL cumulative balance (BMS min/max pair, dongle-free).
    'cells.hal_cumulative_note':
        'Pack minimum and maximum cell voltage.',
    'cells.min_v': 'Min',
    'cells.max_v': 'Max',
    'cells.pack_temp': 'Pack temp',
    // v0.1.43+142 §1
    'cells.insulation': 'Insulation',
    // v0.1.29+108: honest BZ3 battery-state screen (dongle-free). Title no
    // longer promises a per-cell picture we can't deliver without a dongle.
    'cells.tab_state': 'Battery state',
    'cells.state_intro':
        'Live battery summary. Per-cell voltages need an adapter.',
    'cells.spread_bar': 'Cell voltage spread',
    'cells.soc': 'SOC',
    'cells.soh': 'SOH',

    'hist.title': 'History',
    'hist.hdr': 'HISTORY',
    'hist.tab_trips': 'Trips',
    'hist.tab_trends': 'Trends',
    'hist.tab_measure': 'Measure',

    // v0.1.52+151 «Замеры» — speed profile + 0–100
    'measure.status_idle': 'No session',
    'measure.status_running': 'recording',
    'measure.status_stopped': 'stopped, can be saved',
    'measure.min': 'min',
    'measure.bands': 'bands',
    'measure.chart_title': 'Consumption per speed band',
    'measure.no_data':
        'No bands yet. Hold a steady speed between 40 and 180 km/h and '
            'they will appear',
    'measure.kwh100': 'kWh/100 km',
    'measure.range_suffix': 'km per charge',
    'measure.m': 'm',
    'measure.s': 's',
    'measure.z100_title': '0–100 runs',
    'measure.z100_best': 'Best',
    'measure.z100_none':
        'No 0–100 runs yet. Only runs that reach a real 100 are counted',
    'measure.z100_sec': 's',
    'measure.band': 'Band',
    // v0.1.94+193 — the band's real window, derived from
    // kBandHalfWidthKmh. Six km/h out of every ten belong to no band, and
    // without this line a stalled bar reads as a broken instrument.
    'measure.band_window': '{lo}–{hi} km/h',
    'measure.cold_pack': 'cold battery',
    'measure.temp_passport': 'Battery temperature: min / avg / max',
    'measure.sleep_note':
        'While the head unit screen is asleep, nothing is measured',
    'measure.maturing': 'Bands maturing',
    'measure.of': 'of',
    // +163 «Замеры по контракту, заход A»: статус-чип §6.2, карточки
    // полос §6.1, пустые состояния 2d/3d, 0–100 §6.6, намерение п.6.
    'measure.chip_rec': 'Recording, {v} km/h',
    'measure.chip_rec_nv': 'Recording',
    'measure.chip_rec_tail': 'steady time counting',
    'measure.chip_parked': 'Parked, steady time not counting',
    'measure.stage_maturing': 'maturing',
    'measure.stage_matured': 'matured, this drive\u2019s measurement',
    'measure.of_120': '{s} s of {m}',
    'measure.range_est': 'about {km} km',
    'measure.in_atlas': 'in atlas {x} over {n} {trips}',
    'measure.trip_one': 'drive',
    'measure.trip_few': 'drives',
    'measure.trip_many': 'drives',
    // +164 [2d/3d]: the empty screen answers three questions in order
    // and none other. `empty_title`/`empty_ghost` keep their keys — the
    // wording is replaced, the identifiers are not (canon §8).
    'measure.empty_title': 'Consumption counts itself while you drive',
    'measure.empty_body': 'Hold a steady speed for two minutes and a band '
        'appears: how much the car uses at exactly that speed. Nothing '
        'to press',
    'measure.empty_ghost': 'this is what a band looks like once steady '
        'time builds up',
    'measure.empty_z100': 'The run starts by itself when you pull away. '
        'Accelerate without stopping and the time records itself',
    'measure.empty_atlas': 'Bands from a drive land here: speed × outside '
        'temperature. The first cell appears after your first drive.',
    // +164 [6d/6f/6g]: the band chart.
    'measure.chart_sub': 'kWh per 100 km, all drives',
    'measure.chart_note': 'A grey bar means no steady time in that band '
        'yet. The highlight is the most economical of the ones that '
        'have it',
    'measure.chart_note_short': 'Grey bars: no steady time yet',
    // +164 [3b] §6.8: the sync card.
    'measure.sync_title': 'Sync with phone',
    'measure.sync_sub': 'Cloud connected',
    'measure.z100_ready': 'Starts by itself when you pull away',
    'measure.z100_last': 'last',
    'measure.intent_hold': 'Hold {v} km/h for {t} more',
    'measure.intent_new': 'opens a new atlas cell',
    'measure.intent_refine': 'refines the measurement already collected',
    'measure.intent_ctx': 'it is {t}° outside right now, exactly the right '
        'window',
    'measure.t_half': 'half a minute',
    'measure.t_one': 'a minute',
    'measure.t_onehalf': 'a minute and a half',
    'measure.t_two': 'two minutes',
    'settings.adv.dump': 'Measure diag dump',
    'settings.adv.dump_sub': 'Session + ledger JSON into '
        'bz5_companion_diag.md',
    'settings.adv.dump_ok': 'Dump written:',
    'settings.adv.dump_fail': 'Dump not written:',
    'settings.adv.dump_empty':
        'Nothing to dump yet — no session and no ledger',
    // +160: parking summary card (§132 of the UI contract).
    'measure.card_trip': '{km} km, outside {t}°',
    'measure.card_trip_nt': '{km} km',
    'measure.card_matured': 'Band {v} matured: {x} kWh/100, about {km} km '
        'of range',
    'measure.card_matured_nr': 'Band {v} matured: {x} kWh/100',
    'measure.card_cell': 'Atlas: new cell {v} km/h at {w}°',
    'measure.card_cell_nt': 'Atlas: new cell {v} km/h, temperature unknown',
    'measure.card_star': 'Band {v}: {lvl}, {n} drives now',
    'measure.card_star_silver': 'silver',
    'measure.card_star_gold': 'gold',
    'measure.card_loot': 'Band {v}: +{s} s of steady driving, {a} of {m} s '
        'collected',
    'measure.card_loot_flat': '+{s} s of steady driving',
    'measure.card_soon': 'Band {v} almost matured',
    // ── v0.1.62+161 «Атлас» patch 3: grid / year row / cell detail /
    // sticky plate / export image. The 1.1 draft renamed the feature to
    // «Альманах» and swapped the star for a chevron — BOTH reverted by
    // owner decision 25.07: the word stays «Атлас», the coverage mark
    // stays a star with bronze / silver / gold tints. Metals are shown,
    // never named, in these strings.
    'atlas.title': 'Atlas',
    'atlas.months_full': 'January,February,March,April,May,June,July,'
        'August,September,October,November,December',
    'atlas.kmh': 'km/h',
    'atlas.snap_one': 'reading',
    'atlas.snap_few': 'readings',
    'atlas.snap_many': 'readings',
    'atlas.select_hint': 'Pick a dashed cell: that is the goal for the '
        'next drive',
    'atlas.pending_note': 'A dashed cell with a number has already earned '
        'its two minutes. It becomes a full cell when the drive ends',
    'measure.intent_title': 'On the next drive',
    'measure.intent_at': 'at outside temperature',
    'measure.intent_note': 'Steady time in this cell continues from the '
        'last drive. No seconds and no percentages here: the goal is '
        'named by speed and temperature',
    'measure.intent_take': 'Take it',
    'measure.intent_other': 'Another cell',
    'measure.intent_taken': 'Goal taken: {v} km/h at {w}',
    'measure.intent_taken_note': 'no reminders, the card waits at a stop',
    'measure.intent_drop': 'Drop',
    'atlas.title_hu': 'ATLAS',
    'atlas.counts': '{n} {cells}, {m} {bands}',
    'atlas.cell_one': 'cell',
    'atlas.cell_few': 'cells',
    'atlas.cell_many': 'cells',
    'atlas.band_one': 'speed',
    'atlas.band_few': 'speeds',
    'atlas.band_many': 'speeds',
    'atlas.day_one': 'day',
    'atlas.day_few': 'days',
    'atlas.day_many': 'days',
    'atlas.session_one': 'drive',
    'atlas.session_few': 'drives',
    'atlas.session_many': 'drives',
    'atlas.counts_view': '{n} {cells}, {m} {bands}',
    'atlas.season_ctx':
        '{month}, outside from {lo} to {hi}°. Cold columns open '
        'in winter',
    'atlas.season_ctx_nr': '{month}. Temperature columns open as you drive',
    'atlas.year_title': 'YEAR',
    'atlas.year_summary': 'Collected over {n} {days}, {month} is running. '
        'The full picture takes a year.',
    'atlas.months': 'jan,feb,mar,apr,may,jun,jul,aug,sep,oct,nov,dec',
    'atlas.legend_one': '1 drive',
    'atlas.legend_five': '5 drives',
    'atlas.legend_fifteen': '15 drives',
    'atlas.legend_marks': 'the more drives, the more exact the number',
    'atlas.speed_cost': '{slow} instead of {fast} km/h: {km} km further on '
        'the remaining charge (measured at {temp} °C)',
    'trip.reason_usual': 'Usual consumption',
    'trip.reason_more': 'Consumption {n} % above usual',
    'trip.reason_less': 'Consumption {n} % below usual',
    'trip.reason_climate_more': 'more went to climate',
    'trip.reason_climate_less': 'less went to climate',
    'trip.reason_speed_more': 'higher speed',
    'trip.reason_speed_less': 'lower speed',
    'trip.reason_note': 'Usual: the 100 km before this trip',
    'atlas.grid_note': 'Dashed cells are neighbours you can open next. '
        'Blank space means you have not driven there yet',
    'atlas.window_rare': 'rare weather, outside {w}°',
    'atlas.window_hot': 'hot weather, outside {w}°',
    'atlas.window_unknown': 'no temperature',
    'atlas.view_only': 'view only, details on the phone',
    'atlas.tap_for_detail': 'tap a cell for details',
    'dash.insulation': 'INSULATION',
    'dash.insul_normal': 'normal for this car',
    'dash.insul_watch': 'below usual — worth a look',
    'dash.insul_alarm': 'low — have it checked',
    'dash.insul_charging': 'charging — dip is normal',
    'dash.insul_learning': 'learning what is normal',
    'atlas.parked_chip': 'Parked',
    'atlas.tab_atlas': 'Atlas',
    'atlas.tab_forecast': 'Forecast',
    'atlas.tab_arc': 'Battery health',
    'atlas.stub':
        'This section appears once there is history across '
        'seasons.',
    'atlas.empty': 'Empty so far. The first cell appears after 2 minutes of '
        'steady driving at one speed.',
    'atlas.load_failed': 'Could not read the atlas:',
    'atlas.cell_title': '{v} km/h, outside {w}',
    'atlas.cell_sub': 'minimum, average, maximum in kWh per 100 km',
    'atlas.cell_sub_single': 'kWh per 100 km, a single reading',
    'atlas.cell_sessions': '{n} {sessions}',
    'atlas.cell_steady': 'Steady driving {s} s, {n} {snaps}',
    'atlas.cell_dist': 'HOW THE READINGS SPREAD',
    'atlas.cell_snapshots': 'READINGS',
    'measure.plate_title': 'Trip results, {n} new',
    'export.title': 'Atlas image',
    'export.share': 'Share',
    'export.caption': '1080×1350 image · the whole map',
    'export.failed': 'Did not work out:',
    'export.share_subject': 'BZ Companion atlas',
    'export.share_text': 'Speed consumption map from BZ Companion.',
    'export.month_line': 'atlas · {month} {year}',
    'export.hero_mature': 'Collected over {n} {days} · longest at {v} km/h '
        'at {w} · {x} kWh per 100 km',
    'export.hero_early': 'Started {n} {days} ago · first cell {v} km/h at '
        '{w} · {x} kWh per 100 km',
    'export.hero_none': 'Atlas started · {month}. The first cells appear after '
        '2 minutes of steady driving at one speed.',
    'export.legend_open': 'a reading',
    'export.legend_multi': 'several drives',
    'export.legend_best': 'the most time',
    'export.legend_rare': 'rare weather',
    'export.legend_ahead': 'not driven yet',
    'export.footer': 'Speeds 40–140 km/h · outside temperature −20 to +40° · '
        'the whole map.',
    'hist.empty_title': 'No trips yet',
    'hist.empty_hint': 'Drive, and the history fills in by itself. '
        'A phone needs the adapter for that.',
    'hist.active_fmt': 'ACTIVE · {dur}',
    'hist.active_trip': 'ACTIVE TRIP',
    'hist.distance': 'DISTANCE',
    'hist.energy': 'ENERGY',
    'hist.energy_used': 'ENERGY USED',
    'hist.avg_cons': 'AVG CONSUMPTION',
    'hist.peak_power': 'PEAK POWER',
    'hist.peak_kw': 'PEAK kW',
    'hist.time': 'TIME',
    'hist.dist': 'DIST',
    'hist.avg': 'AVG',
    'hist.temp': 'TEMP',
    'hist.max_temp_chip': 'max {t}°C',

    // ── trends ──
    'trends.empty_title': 'No trips in this period',
    'trends.empty_hint': 'Trends is built from completed trips. Take a drive '
        'with the adapter connected — totals, consumption and charts will '
        'appear here.',
    'trends.total_fmt': 'total {km} km · {n} trips',
    'trends.cost_total_fmt': 'total {c} {v} · {n} mo',
    'trends.avg_cons_fmt': 'avg {x} kWh/100km · {n} trips',
    'trends.avg_regen_fmt': 'avg {x}% · {n} trips',
    'trends.soh_fmt': 'was {a}% → now {b}% · {n} pts',
    'trends.sec_totals': 'Period totals',
    'trends.sec_cumulative': 'Cumulative',
    'trends.sec_efficiency': 'Driving efficiency',
    'trends.sec_health': 'Battery health',
    'trends.cumulative_dist': 'Cumulative distance',
    'trends.cumulative_dist_sub': 'km running total',
    'trends.km': 'km',
    'trends.cost_by_month': 'Cost by month',
    'trends.cost_by_month_sub': '{v} for energy',
    'trends.avg_cons': 'Avg consumption',
    'trends.kwh100': 'kWh/100km',
    'trends.regen_share': 'Regen share',
    'trends.regen_share_sub': '% of energy returned',
    'trends.soh_sub': '% capacity · slow degradation',
    // v0.1.31+130 (Trends v2): period bars + SOH combo + cell spread.
    'trends.cons_by_period': 'Consumption by period',
    'trends.cons_by_period_sub': 'kWh/100km · weighted average per bar',
    'trends.regen_by_period': 'Regen share by period',
    'trends.regen_by_period_sub': '% of energy returned per bar',
    'trends.cell_spread': 'Cell voltage spread',
    'trends.cell_spread_sub': 'peak of a trip under load; always larger near empty and full',
    'trends.mv': 'mV',
    'trends.soh_combo_sub': 'dots = Ah method · line = BMS',
    'trends.soh_accumulating': 'Ah: accumulating · BMS: {c}%',
    'trends.soh_combo_fmt': 'Ah: {a}→{b}% ({n} est.) · BMS: {c}%',
    'trends.avg_cons_period_fmt': 'avg {x} kWh/100km',
    'trends.avg_regen_period_fmt': 'avg {x}% · {n} periods',
    'trends.coverage_fmt': 'odometer {x} km · trips {y} km ({z}%)',
    'trends.est_range_fmt': '≈ {n} km per 100%',
    'trends.cell_spread_fmt': 'was {a} → now {b} mV · {n} trips',
    'trends.cell_spread_peak': ' · peak {p} mV',
    'trends.m_dist': 'Distance',
    'trends.m_energy': 'Energy',
    'trends.m_spent': 'Spent',
    'trends.m_regen': 'Regenerated',
    'trends.m_km_fmt': '{n} km',
    'trends.m_kwh_fmt': '{n} kWh',
    'trends.not_enough': '{n} point(s) — not enough for a chart',

    // ── trip detail ──
    'trip.title': 'Trip #{id}',
    'trip.soc_vs_time': 'SOC vs time',
    'trip.battery_temp': 'Battery temperature',
    'trip.pack_v_filtered': 'Pack voltage (filtered)',
    // v0.1.29+128: snapshot-fallback charts
    'trip.chart_src_snapshots': '· BMS snapshots (~1/min)',
    // v0.1.43+142 §4
    'trip.chart_src_series': '· downsampled series',
    // v0.1.43+142 §2
    'soh.computed_at': 'estimate: {age}',
    'soh.recomputed_snack': 'Battery health recomputed: {pct}%',
    // v0.2.3+202
    'soh.need_wider': 'needs a {min}% charge span',
    'soh.need_wider_last': 'charge span {last}% of {min}% needed',
    'trip.chart_error': 'Chart failed to load',
    'trip.charging_power': 'Charging power',
    'trip.power_profile': 'Power / regen',
    'trip.energy_split': 'Where the energy went',
    'trip.split_motion': 'Driving',
    'trip.split_climate': 'Climate & heating',
    'trip.split_other': 'Other',
    'trip.split_climate_board': 'Climate & on-board',
    'trip.split_climate_hv': 'Climate',
    // v0.2.34+233: раскладка по отсчётам hal_samples (v2s).
    'trip.split_estimate': 'estimate',
    'settings.adapter_12v': '12 V (adapter): {v} V',
    'cloud.headunit_yes': 'head unit in the car',
    'cloud.headunit_no': 'no head unit',
    'drv.parked_climate': 'Climate & heating',
    'drv.parked_climate_mean': 'mean',
    'trip.split_pack_loss': 'Difference vs SOC-based use',
    // v0.2.35+234: энергия пака по току батареи (итог поездки — по SOC).
    'trip.split_from_battery': 'From the battery (by current)',
    'trip.split_note': 'Estimate from battery current; more accurate on longer trips',
    'trip.traction': 'Traction',
    'trip.regen': 'Regen',
    'trip.regen_recovered': '⚡ {kwh} kWh back into the battery · peak {peak} kW',
    'trip.completed': 'COMPLETED',
    'trip.running_suffix': ' (running)',
    'trip.total_suffix': ' total',
    'trip.m_distance': 'Distance',
    'trip.m_energy_used': 'Energy used',
    'trip.m_total_cost': 'Total cost',
    'trip.m_avg_cons': 'Avg consumption',
    'trip.m_soc_range': 'SOC range during trip',
    'trip.m_temp_range': 'Battery temp range',
    'trip.m_cell_spread': 'Max cell spread',
    'trip.m_peak_speed': 'Peak speed',
    'trip.m_avg_moving': 'Avg moving speed',
    'trip.m_avg_speed': 'Avg speed',
    'trip.m_time_moving': 'Time moving / idle',
    'trip.m_energy_precise': 'Energy (precise SOC)',
    'trip.m_samples': 'Samples logged',
    'trip.metrics_hdr': 'TRIP METRICS',
    'trip.odometer_hdr': 'ODOMETER',
    'trip.time_breakdown': 'TIME BREAKDOWN',
    'trip.moving_fmt': 'Moving  {d}',
    'trip.idle_fmt': 'Idle    {d}',
    'trip.speed_dist': 'SPEED DISTRIBUTION',
    'trip.no_speed_data': 'No speed data for this trip',
    'trip.no_samples': 'No samples recorded for this trip at all\n'
        '(trip detection or polling was inactive)',
    'trip.all_idle': 'All samples were at 0 km/h (idle trip)',
    'trip.only_n_points': 'Only {n} point(s)',

    // ── diagnostics (DTC) ──
    'dtc.not_connected': 'Not connected. Connect the adapter in Settings.',
    'dtc.json_copied': 'JSON copied to clipboard',
    'dtc.title': 'Diagnostics (DTC)',
    'dtc.copy_json': 'Copy JSON',
    'dtc.scan_hdr': 'DTC SCAN',
    'dtc.scanning_cur': 'Scanning: {cur}',
    'dtc.last_scan': 'Last scan: {t}',
    'dtc.scan_desc': 'Read fault codes from 9 ECUs. Read-only.',
    'dtc.scanning': 'Scanning…',
    'dtc.run_again': 'Run again',
    'dtc.run_scan': 'Run scan',
    'dtc.progress': '{a} / {b} ECU',
    'dtc.active_found': '{n} active fault(s) found',
    'dtc.clean_no_active': 'Clean (no active faults)',
    'dtc.all_clean': 'All ECUs clean',
    'dtc.summary': '{e} ECU scanned · {a} active · {r} readiness · {i} with entries',
    'dtc.n_active': '{n} active fault(s)',
    'dtc.n_readiness': '{n} readiness flags',
    'dtc.probe_error': 'probe error',
    'dtc.clean': 'clean',
    'dtc.ext_session': 'Extended session not opened',
    'dtc.no_dtc': 'No DTCs',
    'dtc.tap_run': 'Tap "Run scan" to read DTCs',
    'dtc.scan_takes': 'A scan takes ~30 seconds. Polling is paused during '
        'the scan to keep BLE load down.',
    'dtc.flags_hdr': 'Status flags meaning:',
    'dtc.flag_active': 'Active fault — a real fault right now',
    'dtc.flag_readiness': 'Readiness — test not yet performed (not a fault)',

    // ── data & export ──
    'dataexp.sec_storage': 'STORAGE',
    'dataexp.sec_export': 'EXPORT',
    'dataexp.sec_cleanup': 'CLEANUP',
    'dataexp.counting': 'Counting…',
    'dataexp.export_intro': 'Builds a zip archive with all selected data and '
        'opens the system "Share" sheet. The file can be saved to a USB '
        'stick via the file manager, sent to cloud storage or a messenger.',
    'dataexp.trips_sub': 'trips.csv — opens in Excel/Numbers',
    'dataexp.snapshots_sub': 'snapshots.csv — data behind long-term charts',
    'dataexp.samples_sub': 'samples.sqlite — binary DB dump (compact), '
        'opens in DB Browser',
    'dataexp.livelogs_sub':
        'live_log_sessions.csv + live_log_entries.csv (time-series)',
    'dataexp.exporting': 'Exporting: {stage}...',
    'dataexp.share_btn': 'Share',
    'dataexp.save_btn': 'Save to Downloads',
    'dataexp.hu_note': 'The file lands in the system Downloads folder. '
        'Open it from the built-in file manager and copy it to a USB stick.',
    'dataexp.pick_title': 'What to include ({n} of 5)',
    // Data management — category names (+204): the storage counters
    // and the export pick list read these instead of code literals.
    'datamgmt.cat.trips': 'Trips',
    'datamgmt.cat.snapshots': 'Snapshots',
    'datamgmt.cat.raw_samples': 'Raw samples',
    'datamgmt.cat.hal_samples': 'HAL samples',
    'datamgmt.cat.sweep_runs': 'Sweep runs',
    'datamgmt.cat.sweep_results': 'Sweep results',
    'datamgmt.cat.livelog_sessions': 'Live Log sessions',
    'dataexp.cleanup_warn': 'Deletion is irreversible. Export your data '
        'before clearing.',
    'dataexp.clear_samples': 'Clear raw samples',
    'dataexp.clear_samples_sub': 'Delete all detailed measurements (DID history)',
    'dataexp.clear_samples_q': 'Delete all raw samples?',
    'dataexp.clear_samples_desc': 'Trips and Snapshots stay, but detailed '
        'measurements will be lost. This is the largest table.',
    'dataexp.n_samples_deleted': '{n} samples deleted',
    'dataexp.clear_snapshots': 'Clear snapshots',
    'dataexp.clear_snapshots_sub': 'Empties the long-term charts (Trends)',
    'dataexp.clear_snapshots_q': 'Delete all snapshots?',
    'dataexp.clear_snapshots_desc': 'Trends charts (24h / 7d / 30d / 1y / '
        'all) will be empty. Data starts accumulating again within 2-10 '
        'minutes.',
    'dataexp.n_snapshots_deleted': '{n} snapshots deleted',
    // HAL samples retention + manual clear (+205).
    'dataexp.db_size': 'Database size',
    'dataexp.db_sub': 'Oldest HAL sample: {oldest} · last cleanup: {clean}',
    'dataexp.hal_retention': 'HAL samples retention',
    'dataexp.hal_retention_desc':
        'Samples older than the window are deleted automatically at '
        'launch and once a day. Detailed charts of older trips are '
        'lost. Trips, charges and the battery passport stay. HAL '
        'samples never leave the device.',
    'dataexp.retention.unlimited': 'No limit',
    'dataexp.retention.days90': '90 days',
    'dataexp.retention.days30': '30 days',
    'dataexp.retention.days7': '7 days',
    'dataexp.clear_hal': 'Clear HAL samples',
    'dataexp.clear_hal_sub': 'The largest table; detailed trip charts are '
        'built from it',
    'dataexp.clear_hal_q': 'Delete all HAL samples?',
    'dataexp.clear_hal_desc': 'Detailed trip charts on this device will be '
        'lost. HAL samples never leave the device.',
    'dataexp.n_hal_deleted': 'HAL samples deleted: {n}',
    'dataexp.clear_trips': 'Clear all trips',
    'dataexp.clear_trips_sub': 'Deletes trips + linked samples (cascade)',
    'dataexp.clear_trips_q': 'Delete all trips and samples?',
    'dataexp.clear_trips_desc': 'Trip history and all measurements inside '
        'them will be lost. Snapshots stay.',
    'dataexp.trips_samples_deleted': '{t} trips and {s} samples deleted',
    'dataexp.clear_sweeps': 'Clear sweep results',
    'dataexp.clear_sweeps_sub': 'Deletes the logs of all DID scans',
    'dataexp.clear_sweeps_q': 'Delete all sweep results?',
    'dataexp.clear_sweeps_desc': 'In-car DID scan history will be lost. '
        'Useful when sweep results take a lot of space.',
    'dataexp.runs_results_deleted': '{r} runs and {s} results deleted',
    'dataexp.clear_livelogs': 'Clear Live Log sessions',
    'dataexp.clear_livelogs_sub': 'Deletes all time-series recordings',
    'dataexp.clear_livelogs_q': 'Delete all Live Log sessions?',
    'dataexp.clear_livelogs_desc': 'Time-series polling history will be '
        'lost. Export your data before clearing.',
    'dataexp.sessions_entries_deleted': '{a} sessions and {b} entries deleted',
    'dataexp.saved_fmt': 'Saved ({size}): {summary}\nPath: {path}',
    'dataexp.shared_fmt': 'Shared ({size}): {summary}',
    'dataexp.share_cancelled_fmt':
        'Archive created ({size}): {summary}. Share cancelled.',
    'dataexp.error_fmt': 'Error: {e}',
    'dataexp.export_failed_fmt': 'Export failed: {e}',
    'common.delete': 'Delete',

    // ── restore from archive (v0.1.81+180) ──
    'dataimp.rep_title': 'Restore report',
    'dataimp.rep_full': 'Everything the manifest promised is back',
    'dataimp.rep_short': 'Some tables came back short — see the pairs below',
    'dataimp.rep_onesided': 'The manifest was unreadable, so only the '
        'restored counts are known',
    'dataimp.rep_unknown': 'unknown',
    'dataimp.rep_dismiss': 'Got it',
    'dataimp.sec_restore': 'RESTORE FROM ARCHIVE',
    'dataimp.step1': '1. In the car file manager pick the archive, press '
        'Share and choose BZ Companion.',
    'dataimp.step2': '2. Come back here. The "Archive accepted" bar appears '
        'at the top — press Restore.',
    'dataimp.step3': '3. Press "Close app". The database is swapped on the '
        'next process start, so until the app is closed you still see the '
        'old data.',
    'dataimp.phone_note': 'On a phone open "Did not work?" below and use '
        '"Pick a file myself" to hand the archive over. After Restore press '
        '"Close app" — the database is swapped on the next process start.',
    'dataimp.help_title': 'Did not work?',
    'dataimp.uid_hint': 'A reinstall changes the app identifier, so files '
        'left by the previous install are unreadable. Hand the archive over '
        'with Share instead of looking for it on storage.',
    'dataimp.find_btn': 'Find archive',
    'dataimp.looking': 'Looking…',
    'dataimp.found_fmt': 'Archive: {size}, exported {at}, schema {schema}\n'
        '{summary}',
    'dataimp.with_settings_fmt': 'Also restore settings ({n})',
    'dataimp.no_settings': 'This archive carries no settings',
    'dataimp.restore_btn': 'Restore',
    'dataimp.confirm_q': 'Replace all local data?',
    'dataimp.confirm_desc': 'Everything currently stored on this device is '
        'replaced by the archive contents ({summary}). The swap happens on '
        'the next app start. Device identity and cloud bookkeeping are not '
        'restored.',
    'dataimp.staged': 'Queued. Close the app to apply.',
    'dataimp.stage_failed_fmt': 'Could not queue: {e}',
    'dataimp.pending_title': 'Restore queued',
    'dataimp.pending_sub': 'Applied on the next app start.',
    'dataimp.cancel': 'Cancel',
    'dataimp.close_btn': 'Close the app now',
    'dataimp.close_note': 'Reopening is not enough on its own: the process outlives the window here, and the swap runs at process start. Closing from this button makes it happen.',
    'dataimp.bad_fmt': 'Archive unusable: {code} ({detail})',
    'dataimp.pick_btn': 'Choose the file myself',
    'dataimp.cand_denied': 'no access (written by an earlier install)',
    'dataimp.cand_bad': 'unreadable',
    'dataimp.denied_hint': 'Uninstalling changes the app id, and files left '
        'by the previous install stop opening. Use "Choose the file myself" '
        'and point at the archive — that grant does not depend on the id.',
    'dataimp.probe_btn': 'Storage probe',
    'dataimp.staged_here': 'An archive was received — {size}. It is in the list below; press Restore.',
    'dataimp.trace_title': 'Receive and restore log ({n} lines)',
    'dataimp.trace_empty': 'No lines yet — nothing has been received or restored since this install.',
    'dataimp.bad_truncated': 'The archive arrived incomplete — the end of '
        'the zip is missing. Copy it again and hand it over once more.',
    'dataimp.bad_denied': 'No access to this file. It was written by an '
        'earlier install; use "Choose the file myself".',
    'dataimp.bad_notfound': 'No archive found. Export one, or point at a '
        'file yourself.',
    'dataimp.bad_cancelled': 'No file was chosen.',
    'dataimp.bad_stage': 'The file could not be copied in. Try handing it '
        'over from the file manager instead.',
    'dataexp.write_warn_fmt': 'Written file failed its own check: {detail}',

    // ── polling diagnostics ──
    'polld.title': 'Polling diagnostics',
    'polld.ok_reads': 'ok reads',
    'polld.getter_calls': 'getter calls',
    'polld.getter_nulls': 'getter nulls',
    'polld.null_rate': 'null rate',
    'polld.current_gap': 'current gap',
    'polld.max_gap': 'max gap',
    'polld.reset': 'Reset counters',
    'polld.how_to': 'How to read this:\n'
        '\u2022 If max gap stays under ~3000 ms, the 2-second stale-gate '
        'on packCurrentA is the proximate cause of any flicker — '
        'one cycle of bad luck is enough.\n'
        '\u2022 If max gap climbs into 10000+ ms, the transport is '
        'stalling for real (790-chain stall or BLE loss under '
        'burst load).\n'
        '\u2022 null rate reflects what the UI saw, not what came over '
        'the wire — high rate with low max gap means the UI is '
        'polling faster than the cycle refills the cache.',

    // ── research tools (Advanced) ──
    'raw.title': 'Raw Data',
    'raw.ecu_modules': 'ECU MODULES',
    'raw.dids_live': '{n} DIDs · live',
    'raw.no_data': 'No data. Polling has not reached this ECU yet,\nor it is not responding.',
    'raw.diag_hdr': 'DIAGNOSTICS',
    'raw.diag_can_run':
        'Run a DID sweep to capture raw responses for analysis. Available while parking.',
    'raw.diag_locked':
        'Locked while driving. Diagnostics sweep saturates BLE for several minutes — engage parking (gear = P) to enable.',
    'raw.run_sweep': 'Run sweep',
    'raw.coming_soon':
        'Diagnostics UI coming in next release. For now use bz5_scanner CLI on Mac.',
    'raw.ecu_bms_master': 'cells, SOC, pack stats',
    'raw.ecu_vcu': 'gear, odometer, parking',
    'raw.ecu_pdu': 'pack nominal const + PDU temps',
    'raw.ecu_obc': 'on-board charger',
    'raw.ecu_slave': 'sub-pack',
    'ecux.title': 'All ECUs (30)',

    // ── sweep / live log (Advanced) ──
    'sw.prev_runs': 'Previous sweep runs',
    'sw.in_progress': 'Sweep in progress',
    'sw.eta_fmt': 'ETA {t}',
    'sw.current_did': 'CURRENT DID',
    'sw.cancel': 'Cancel sweep',
    'sw.connect_hint': 'Connect to ELM327 via Settings → ELM327 BLE adapter.',
    'sw.busy_livelog': 'Live Log is currently running',
    'sw.busy_dtc': 'DTC scan is currently running',
    'sw.busy_sweep': 'DID Sweep is currently running',
    'sw.busy_note': 'Sweep will be available when the other operation finishes.',
    'sw.complete': 'Sweep complete',
    'sw.run_n': 'Run #{n}',
    'sw.open': 'Open',
    'sw.car_state': 'Car state (optional)',
    'sw.notes': 'Notes (optional)',
    'sw.start_custom': 'Start custom sweep',
    'sw.confirm_note': 'Normal polling will be paused during the sweep. '
        'Screen stays awake. Cancel anytime.',
    'sw.tx_list_invalid': 'Enter one or more TX addresses: 3 hex digits each, 700..7FF',
    'sw.tx_list': 'TX ECUs (hex, comma-separated)',
    'sw.rx_auto': 'RX = TX + 8 for every ECU; swept one after another',
    'sw.queue_fmt': 'ECU {i} of {n}: {tx}',
    'sw.runs_fmt': 'Runs #{a} .. #{b}',
    'sw.bad_range': 'Invalid DID range',
    'sw.start_failed': 'Failed to start sweep',
    'll.prev_sessions': 'Previous live-log sessions',
    'll.busy_note': '{r}. Live Log will be available when the other operation finishes.',
    // v0.2.35+234: режим «только ATRV».
    'll.busy_atrv': 'ATRV-only mode is running',
    'll.atrv_only_start': 'ATRV only (no UDS, every 5 s)',
    'll.atrv_only_stop': 'Stop ATRV · {n} readings · {v} V',
    'll.complete': 'Live log complete',
    'll.session_n': 'Session #{n}',
    'll.dids_hdr': 'DIDs to poll (up to 7)',
    'll.cycle_note': 'One cycle = one request to each DID in turn. With 5 '
        'DIDs a cycle is ~1.2 s (~0.8 Hz overall). Entries stream into the '
        'DB — cancelling loses no data.',
    'll.add_did': 'Add DID ({n}/{m})',
    'll.annotations': 'Annotations',
    'll.car_state': 'Car state',
    'll.fill_all': 'Fill in all fields: TX, RX (3+ hex), DID (1-4 hex, padded automatically).',
    'll.recording': 'RECORDING — cycle {n}',
    'll.latest': 'LATEST VALUES',
    'll.no_data_yet': '(no data yet)',
    'll.start': 'Start Live Log',
    'll.start_failed': 'Failed to start live-log',
    'sw.history': 'Sweep history',
    'sw.no_runs': 'No sweep runs yet',
    'sw.no_runs_hint': 'Run a sweep from Settings → DID Sweep '
        'or from Raw Data → Run sweep on head unit.',
    'sw.share_run': 'Share this run',
    'sw.save_downloads': 'Save to Downloads',
    'sw.no_match': 'No results match filter',
    'sw.range_fmt': 'Range: 0x{a} .. 0x{b} ({n} DIDs)',
    'sw.valid_fmt': '{v} valid · {e} no response or error',
    'sw.car_state_fmt': 'Car state: {s}',
    'sw.notes_fmt': 'Notes: {s}',
    'sw.error_fmt': 'Error: {e}',
    'sw.saved_fmt': 'Saved: {p}',
    'sw.export_failed_fmt': 'Export failed: {e}',
    'll.history': 'Live Log history',
    'll.no_sessions': 'No live-log sessions yet',
    'll.no_sessions_hint': 'Run a session from Settings → Live Log.',
    'll.share_session': 'Share this session',
    'll.cycles_entries_fmt': '{c} cycles · {e} entries',
    'll.no_entries': 'No entries',
    'hist.temp_range': 'TEMP RANGE',
    'hist.soc_over_time': 'SOC over time',
    'hist.collecting': 'Collecting data…',
    'hist.battery_temp': 'Battery temp',
    'hist.pack_voltage': 'Pack voltage',

    // v0.2.44+243: pack power while charging is what goes into the battery,
    // not the charger output: with the car on, its own loads take a share
    // (export 30.11: ~3 kW charger, +1.5…2.0 kW into the pack).
    'chg.power_hdr': 'POWER INTO BATTERY',
    // v0.2.17+216: the paragraph about quantization noise and three charger
    // types was engineering text at 13 dp; on the head unit power appears
    // within the 20 s debounce, so the line lives seconds and said the
    // wrong thing. Driver language now.
    'chg.calc_note': 'measuring power…',
    // v0.2.15+214: said "up to 10 min" while _kHalSlopeMaxSpan is 5 — text
    // and code had drifted apart. Also shortened: at 13 dp the old wording
    // was clipped mid-word by the +213 ellipsis ("окно до 10…" in the field
    // photo), so the one number that mattered never made it to the screen.
    'chg.power_formula': 'battery voltage × current',
    // v0.2.17+216: driver language for the phase. "CC"/"CV" mean nothing
    // to a driver; what they need is whether the car is at full power or
    // already tapering.
    'chg.analyzing': 'checking…',
    'chg.cv_phase': 'Tapering · power is dropping',
    'chg.almost_done': 'Almost done',
    'chg.phase': 'PHASE',
    'chg.gain_since': '+{n}% since plug-in',
    'chg.eta100': 'ETA TO 100%',
    // v0.2.17+216: ETA comes from power now, no data-collection wait.
    'chg.eta_wait': 'waiting for power and charge level',
    'chg.eta_note': 'at current power · slower near the end',
    'chg.batt_v': 'battery {v} V',
    'chg.batt_va': 'battery {v} V · {a} A',
    // v0.2.44+243: the car's own loads while charging (12 V live, climate
    // taken before plug-in).
    'chg.car_load': 'car uses ~{kw} kW',
    'chg.car_load_12v': 'car uses ~{kw} kW (12 V)',
    'chg.kw_into_batt': '{kw} kW into battery',
    'chg.batt_v_none': 'battery —',
    'chg.collecting': 'collecting… ({n} samples)',
    'chg.power': 'POWER INTO BATTERY',
    'chg.kw_vs_min': 'kW vs minutes',
    'chg.mv_vs_min_spread': 'mV vs min · current spread {s} mV',
    'chg.mv_vs_min': 'mV vs min',
    'chg.bat_temp': 'BATTERY TEMP',
    'chg.c_vs_min_now': '°C vs min · now {t} °C',
    'chg.c_vs_min': '°C vs min',
    'chg.charged': 'CHARGED',
    'chg.stored': 'STORED',
    'chg.stored_hint': 'while parked · BMS estimate',
    'chg.soc_gain': 'SOC GAIN',
    'chg.since_plugin': 'since plug-in',
    // v0.2.14+213: charging-screen redesign strings.
    'chg.cc_phase': 'Full power',
    // v0.2.15+214: shown instead of the formula note when pack current is
    // being HELD (event-driven signal, gaps of minutes are normal).
    'chg.current_held': 'current data {n} min old',
    'chg.charge_hdr': 'CHARGE',
    'chg.soc_start': 'start {n} %',
    'chg.soc_target': 'target 100 %',
    'chg.collecting_sub': 'collecting data · {n} of 2 samples',
    // v0.2.13+212: shown instead of 'since plug-in' when the session anchor
    // did NOT coincide with a real plug-in (app started or restarted while
    // the car was already charging). The sums are real, their start is not.
    'chg.since_app_launch': 'since app launch',
    // v0.1.29+94: per-module UDS charge logger
    'chg.log.idle': 'Module charge log',
    'chg.log.active': 'Module charge log — RECORDING',
    'chg.log.hint': 'Start before plugging in (captures baseline + current onset)',
    'chg.log.stats': '{rows} rows · ~{pass}s per module pass',
    'chg.log.start': 'Start log',
    'chg.log.stop': 'Stop log',
    'chg.session': 'SESSION',
    'chg.session_sub': 'this charging session',
    'chg.counter_hdr': 'COUNTER 0B00',
    'chg.imax_hdr': 'I-MAX SET',
    'chg.lt1min': '<1 min',
    'chg.eta_m': '~{m} min',
    'chg.dur_m': '{m} min',
    'chg.dur_hm': '{h}h {m}m',
    'chg.banner': 'Charging • {detail}',
    'chg.starting': 'starting…',
    'chg.stage_idle': 'Connected, not charging',
    'chg.stage_wait': 'Negotiating',
    'chg.stage_done': 'Finished',
    'chg.session_title': 'Charging session',
    'chg.session_ended': 'Charging session ended',
    // ── v0.1.29+100: Status screen (car_status provider) ──
    'status.title': 'Status',
    'status.subtitle': 'Vehicle health and service',
    'status.refresh': 'Refresh',
    'status.platform.header': 'Platform',
    'status.platform.engine': 'Engine',
    'status.platform.auto': 'auto-detected',
    'status.platform.override': 'manual override',
    'status.platform.unknown': 'Unrecognised DiLink',
    'status.loading': 'Loading…',
    'status.unavailable': 'Service data unavailable',
    'status.unavailable_sub':
        'The vehicle status provider could not be read on this device.',
    'status.health.ok': 'No errors',
    'status.health.ok_sub': 'no active faults',
    'status.health.fault': 'Faults present',
    'status.health.fault_sub': 'active faults: {n}',
    'status.health.known_sub': 'known faults: {n}',
    'status.issue.mark': 'Known',
    'status.issue.unmark': 'Not known',
    'status.issue.code': 'Code {id}',
    'status.health.codes': 'The car reports',
    'status.health.codes_sub': 'code names for this model are not known yet',
    'status.issue.seen': 'noticed {time}',
    'status.notices': 'Messages',
    'status.health.unknown': 'Status unknown',
    'status.health.unknown_sub': 'no health signal',
    'status.service.header': 'Service',
    'status.service.remaining': 'to next service',
    'status.service.remaining_unknown': 'odometer needed for estimate',
    'status.service.overdue': 'overdue',
    'status.service.threshold_unknown': 'the car gave no service mileage',
    'status.service.threshold': 'service at',
    'status.service.odometer': 'odometer',
    'status.entry.title': 'Vehicle status',
    'status.entry.overdue': 'service overdue by {km} km',
    'status.entry.to_service': 'to service {km} km',
    'status.unit.km': 'km',
  };

  // ───────────────────────────── RU ─────────────────────────────
  static const Map<String, String> _ru = {
    // Common
    'common.cancel': 'Отмена',
    'common.save': 'Сохранить',
    'common.continue': 'Продолжить',
    'common.ok': 'OK',
    // v0.2.53+252: журнал зарядок, тарифы, регистрация на голове, лимиты.
    'common.when_parked': 'Доступно на стоянке',
    'pass.title': 'Паспорт батареи',
    'pass.car_unknown': 'Модель машины неизвестна',
    'pass.made': 'Составлен {date}',
    'pass.by_app': 'Посчитано приложением BZ Companion',
    'pass.by_app_link': 'Приложение BZ Companion',
    'pass.data_until': 'Данные по {date}',
    'pass.check_online': 'Проверить на сайте до {date}',
    'pass.battery_code': 'Код батареи {code}',
    'pass.battery_made': 'Батарея выпущена: {date}',
    'pass.battery_made_type': 'Батарея выпущена: {date}, тип {type}',
    'pass.battery_type': 'Тип батареи: {type}',
    'pass.type_other': 'другой',
    'pass.u.mv': 'мВ',
    'pass.u.v': 'В',
    'pass.u.kw': 'кВт',
    'pass.u.kwh': 'кВт·ч',
    'pass.u.ah': 'А·ч',
    'pass.u.mohm': 'МОм',
    'pass.u.km': 'км',
    'pass.disclaimer':
        'Составлено приложением по данным автомобиля. Это не заключение '
        'сервиса и не гарантия производителя.',
    'pass.page': '{n} из 3',
    'pass.none': 'нет',
    'pass.no_data': 'Данных пока мало',
    'pass.months': 'янв,фев,мар,апр,май,июн,июл,авг,сен,окт,ноя,дек',
    'pass.temp0': 'ниже 5 °C',
    'pass.temp1': '5–15 °C',
    'pass.temp2': '15–25 °C',
    'pass.temp3': 'выше 25 °C',
    'pass.odometer': 'Пробег',
    'pass.capacity': 'Ёмкость новой',
    'pass.capacity_ah': 'По току',
    'pass.cells': 'Ячейки',
    'pass.soh_title': 'SOH: сколько ёмкости осталось от новой',
    'pass.soh_car': 'По данным машины (BMS)',
    'pass.soh_car_note': 'Машина передаёт целое число',
    'pass.soh_ah': 'По замеру на зарядке, {ah} А·ч',
    'pass.soh_ah_plain': 'По замеру на зарядке',
    'pass.soh_one': 'Один замер {date}, пройдено {pct} % заряда',
    'pass.soh_many': 'Медиана, замеров {n}, от {a} до {b} %, последний {date}',
    'pass.soh_why':
        'Это два разных способа. Машина ведёт свою оценку, замер '
        'считает ампер-часы, вошедшие на зарядке. Расхождение в '
        'несколько процентов обычно.',
    'pass.soh_by_km': 'SOH по пробегу',
    'pass.soh_since':
        '{soh} % с {date} и {km} км. Линия: данные машины, шкала начинается '
        'не с нуля.',
    'pass.spread': 'Разброс ячеек',
    'pass.spread_note': 'Медиана без нагрузки, учтено дней: {n}',
    'pass.spread_usual': 'Обычно до 30 мВ',
    'pass.insulation': 'Изоляция',
    'pass.insulation_note':
        'Медиана вне быстрой зарядки, учтено дней: {n}; кратко до {min}',
    'pass.cycles': 'Полных зарядов',
    'pass.cycles_note':
        'За период учёта с {from}: {kwh} кВт·ч, делённые на {cap}',
    'pass.dc': 'Быстрых зарядок, DC',
    'pass.dc_note': 'На AC: {ac}, вид неизвестен: {un}',
    'pass.peak': 'Пик на DC',
    'pass.peak_note': '{date}, при {soc} % заряда',
    'pass.temp': 'Температура батареи',
    'pass.temp_note': 'За весь период учёта',
    'pass.cells_title': 'Ячейки',
    'pass.by_soc': 'Разброс при разном заряде, мВ',
    'pass.by_soc_note':
        'Заряд в %, ток не больше 6 А, медиана. {a}–{b}, учтено дней: {n}.',
    'pass.extreme': 'Какие ячейки чаще крайние',
    'pass.lowest': 'Самая низкая',
    'pass.highest': 'Самая высокая',
    'pass.share': 'Доля времени',
    'pass.no_weak':
        'Одной явно слабой ячейки нет: самой низкой бывали разные, '
        'всего {n}.',
    'pass.weak':
        'Самой низкой чаще всего бывает одна и та же ячейка: № {cell}, '
        '{pct} % времени.',
    'pass.weak_usual': 'При таком разбросе это не неисправность.',
    'pass.by_month': 'Разброс по месяцам, мВ',
    'pass.battery': 'Батарея',
    'pass.trend_cold':
        'На холоде разброс больше, поэтому сравнивать месяцы можно '
        'только внутри одной строки.',
    'pass.trend_grew':
        'При одинаковой температуре ({temp}) разброс вырос с {a} ({ma}) до '
        '{b} мВ ({mb}). Это больше обычных 30 мВ, стоит проверить батарею в '
        'сервисе.',
    'pass.trend_usual':
        'При одинаковой температуре ({temp}) разброс был {a} мВ ({ma}), '
        'сейчас {b} мВ ({mb}). Для такой батареи обычны значения до 30 мВ.',
    'pass.trend_above':
        'При одинаковой температуре ({temp}) разброс {a} мВ ({ma}) и {b} мВ '
        '({mb}). Это больше обычных 30 мВ, стоит проверить батарею в '
        'сервисе.',
    'pass.trend_plain':
        'При одинаковой температуре ({temp}) разброс был {a} мВ ({ma}), '
        'сейчас {b} мВ ({mb}).',
    'pass.by_month_note':
        'Медиана при заряде 40–80 % в поездках, без зарядки. С числами без '
        'нагрузки выше не сравнивается.',
    'pass.volts': 'Крайние напряжения ячеек',
    'pass.volts_note': 'С учётом разгона и зарядки.',
    'pass.value': 'Значение',
    'pass.when': 'Когда',
    'pass.min_v': 'Самое низкое',
    'pass.max_v': 'Самое высокое',
    'pass.charging_title': 'Зарядки и расход',
    'pass.kwh_by_month': 'Заряжено по месяцам, кВт·ч',
    'pass.kind': 'Вид зарядки',
    'pass.count': 'Сколько',
    'pass.energy': 'Энергия',
    'pass.kind_ac': 'Медленная, AC',
    'pass.kind_dc': 'Быстрая, DC',
    'pass.kind_unknown': 'Неизвестно: данных не осталось',
    'pass.owner_edits': 'Скрыто владельцем: {n}. Вид указан владельцем: {m}.',
    'pass.start': 'обычный заряд в начале зарядки',
    'pass.of': '{a} из {b}',
    'pass.to95': 'зарядок до 95 % и выше',
    'pass.below20': 'начинали ниже 20 %',
    'pass.below10': 'начинали ниже 10 %',
    'pass.use': 'Расход и пробег по месяцам',
    'pass.use_row': 'кВт·ч на 100 км',
    'pass.km_row': 'км по одометру',
    'pass.sources': 'Откуда эти данные',
    'pass.src_period':
        'Учёт с {date} и {km} км. Что было раньше, приложение не знает.',
    'pass.src_energy':
        'Энергия зарядок: {n} посчитано по остатку батареи, {m} оценено '
        'по проценту заряда.',
    'pass.src_soh':
        'Замер SOH: ампер-часы, вошедшие на зарядке, делятся на '
        'пройденную часть заряда. Чем она меньше, тем больше ошибка.',
    'pass.src_cells':
        'Номера ячеек такие, как их передаёт машина. Место в батарее по '
        'номеру не проверялось.',
    'pass.src_app': 'Числа посчитаны приложением на устройстве владельца.',
    'pass.src_server':
        'Числа посчитал сервер по данным, которые прислало приложение. Сами '
        'данные он не проверял.',
    'pass.about': 'PDF на три страницы: ёмкость, ячейки, зарядки, расход. '
        'Составляется на этом устройстве, аккаунт не нужен.',
    'pass.entry_sub': 'PDF для покупателя машины',
    'pass.failed': 'Паспорт не составлен. Причина в журнале приложения.',
    'pass.show_vin': 'Показать VIN',
    'pass.show_vin_sub': 'Только в этом файле',
    'pass.save': 'Сохранить PDF',
    'pass.share_file': 'Поделиться PDF',
    'pass.saved': 'Сохранено: {path}',
    'pass.register': 'Зарегистрируйтесь, чтобы история батареи не пропала',
    'pass.register_sub': 'Сейчас она хранится только на этом устройстве и '
        'пропадёт, если удалить приложение без архива.',
    'pass.show_code': 'Показать код батареи',
    'pass.show_vin_code': 'Показать VIN и код батареи',
    'plink.title': 'Паспорт по ссылке',
    'plink.about':
        'Страница в интернете с теми же разделами на 30 дней. Откроет '
        'любой, у кого есть ссылка. VIN, кода батареи, поездок и мест на '
        'ней нет.',
    'plink.create': 'Создать ссылку',
    'plink.until': 'Действует до {date}',
    'plink.created': 'Создана {date}, числа не меняются',
    'plink.qr': 'QR-код',
    'plink.copy': 'Скопировать',
    'plink.copied': 'Ссылка скопирована',
    'plink.pdf': 'PDF с QR-кодом',
    'plink.extend': 'Продлить на 30 дней',
    'plink.revoke': 'Отключить',
    'plink.revoke_title': 'Отключить ссылку?',
    'plink.revoke_body':
        'Страница сразу перестанет открываться. QR-коды в уже сделанных для '
        'неё PDF тоже перестанут работать.',
    'plink.retry': 'Повторить',
    'plink.err_connection': 'Нет связи с сервером. Попробуйте ещё раз.',
    'plink.err_no_data': 'В облаке пока нет данных этой машины.',
    'plink.err_many': 'Уже есть 10 ссылок. Отключите ненужную.',
    'plink.err_gone': 'Эта ссылка больше не действует. Создайте новую.',
    'plink.err_zone': 'Не удалось узнать часовой пояс устройства.',
    'plink.err_rate': 'Слишком много запросов. Подождите минуту.',
    'plink.err_account':
        'Для этого аккаунта ссылки сейчас недоступны. Состояние аккаунта: в '
        'настройках.',
    'plink.err_other': 'Сервер ответил ошибкой: {code}',
    'balert.insulation': 'Изоляция батареи низкая: {v} MΩ',
    'balert.insulation_usual': 'Изоляция батареи низкая: {v} MΩ, обычно {u}',
    'balert.spread_usual': 'Разброс ячеек больше обычного: {v} mV, обычно {u}',
    'balert.advice': 'Так уже несколько дней. Стоит сказать об этом на '
        'ближайшем обслуживании.',
    'charges.title': 'Зарядки',
    'charges.done': 'Зарядка: +{kwh} kWh, {soc}',
    'charges.empty':
        'Зарядок пока нет. Они появятся здесь сами после зарядки.',
    'charges.between': 'между {a} и {b}',
    'charges.peak': 'до {kw} kW',
    'charges.loss': 'потери {kwh} kWh ({pct} %)',
    'charges.estimate': 'оценка по поездкам',
    'charges.price': 'Цена 1 kWh',
    'charges.price_hint': 'Пусто: домашняя цена того дня',
    'charges.billed': 'По счётчику',
    'charges.billed_hint':
        'Сколько насчитала розетка или станция. По нему считаются потери',
    'charges.place': 'Место',
    'charges.kind_auto': 'По машине',
    'charges.hide': 'Скрыть запись',
    'charges.hidden': 'Запись скрыта',
    'charges.unhide': 'Вернуть',
    'charges.bad_number':
        'Проверьте числа: цена и счётчик не бывают отрицательными, счётчик до 300 kWh',
    'tariff.title': 'Тарифы',
    'tariff.none': 'Цены для зарядок не дома',
    'tariff.hint':
        'Домашняя цена задаётся отдельной строкой. Эти выбираются у записи в журнале зарядок.',
    'tariff.home': 'Дом',
    'tariff.day': 'День',
    'tariff.night': 'Ночь',
    'tariff.fast': 'Быстрая станция',
    'tariff.other': 'Другой',
    'tariff.name': 'Название',
    'tariff.price': 'За 1 kWh',
    'tariff.bad': 'У каждого тарифа нужны название и цена',
    // v0.2.56+255: облако для того, кто о нём не знает
    'cloud.hint.text':
        'История хранится только на этом устройстве. Если переустановить приложение, она пропадёт.',
    'cloud.hint.save': 'Сохранять в облаке',
    'cloud.hint.later': 'Не сейчас',
    'cloud.hint.signin':
        'Уже пользовались приложением? Войдите',
    'cloud.other_ways': 'Другие способы',
    'cloud.register.title': 'Регистрация или вход',
    'cloud.register.body':
        'Введите email и код из письма. Пароля нет. Приложение само '
        'подключит это устройство.',
    'cloud.register.button': 'Продолжить с email',
    'cloud.limit.daily':
        'Облако приняло дневной объём одного аккаунта ({max} строк). Отправка продолжится: {when}. Данные остаются на этом устройстве.',
    'cloud.limit.initial':
        'Облако приняло объём первой загрузки одного аккаунта ({max} строк). Отправка продолжится: {when}. Данные остаются на этом устройстве.',
    'cloud.limit.diag':
        'Дневной объём диагностики исчерпан ({max} строк), отправка продолжится: {when}. Поездки уходят как обычно.',
    'cloud.limit.later': 'позже сегодня',
    'account.connect.title': 'Подключить это устройство',
    'account.connect.body':
        'Проверьте машину и нажмите «Подключить». Поездки, которые уже есть в облаке, загрузятся сюда.',
    'account.connect.button': 'Подключить',
    'account.connect.busy': 'Подключаю…',
    'account.connect.done': 'Подключено. Загружаются данные из облака.',
    'account.err_new_accounts':
        'С этой сети сегодня уже создано несколько аккаунтов. Попробуйте завтра или через другую сеть.',
    'account.claim_devices_limit':
        'К машине уже подключено предельное число устройств. Отключите ненужное в списке ниже.',
    'common.close': 'Закрыть',
    'common.loading': 'Загрузка…',

    // Navigation — phone bottom bar
    'nav.dashboard': 'Дашборд',
    'nav.cells': 'Батарея',
    'nav.history': 'История',
    'nav.settings': 'Настройки',
    // Navigation — head-unit rail
    'nav.driving': 'Вождение',
    'nav.vehicle': 'Автомобиль',
    'nav.measure': 'Замеры',

    // Relative time
    'rel.s_ago': '{n} с назад',
    'rel.m_ago': '{n} мин назад',
    'rel.h_ago': '{n} ч назад',
    'rel.d_ago': '{n} дн назад',

    // Settings — screen & sections
    'settings.title': 'Настройки',
    'settings.section.connection': 'Подключение',
    'settings.datasource.title': 'Откуда брать данные',
    'settings.datasource.subtitle': 'Откуда брать живые значения',
    'settings.datasource.auto': 'Авто (HAL, при сбое — OBD2)',
    'settings.datasource.hal': 'Из автомобиля',
    'settings.datasource.obd2': 'Через адаптер',
    'settings.datasource.hal_unavailable': 'Данные из автомобиля сейчас недоступны',
    // v0.1.32+131: источник SOC (без жаргона SOC/BMS).
    'settings.socsource.title': 'Процент заряда',
    'settings.socsource.subtitle': 'Как показывать заряд батареи',
    'settings.socsource.subtitle_obd2':
        'С OBD2-адаптером доступно только точное значение',
    'settings.socsource.display': 'Как в машине',
    'settings.socsource.display_sub':
        'то же число, что на экране автомобиля',
    'settings.socsource.precise': 'Точный, от батареи',
    'settings.socsource.precise_sub':
        'реальное значение, может отличаться от машины на 1–2%',
    'settings.datasource.hal_no_platform':
        'На этом устройстве доступен только адаптер',
    'datasource.hal_dead_hint':
        'HAL-стрим не идёт — Настройки → переключитесь на OBD2 или перезапустите приложение',
    'settings.section.cost': 'Стоимость',
    'settings.section.vehicle': 'Автомобиль',
    'settings.section.app': 'Приложение',
    'settings.section.language': 'Язык / Language',
    // v0.2.50+249: «Внешний вид» (режим темы).
    'settings.appearance.title': 'Внешний вид',
    'settings.appearance.light': 'Светлая',
    'settings.appearance.dark': 'Тёмная',
    'settings.appearance.auto': 'Автоматически',
    'settings.appearance.auto_sub': 'Светлая от восхода до заката',
    'settings.appearance.system': 'Как в системе',
    'settings.appearance.system_sub': 'По ночному режиму Android',
    'settings.appearance.now_light': 'светлая тема',
    'settings.appearance.now_dark': 'тёмная тема',
    'settings.appearance.sunrise': 'Восход',
    'settings.appearance.sunset': 'Закат',
    'settings.appearance.now': 'Сейчас',
    'settings.appearance.next': 'Следующее переключение',
    'settings.appearance.polar_day': 'Солнце сегодня не заходит',
    'settings.appearance.polar_night': 'Солнце сегодня не восходит',
    'settings.appearance.no_location': 'Нет местоположения, оставлена текущая тема',
    'settings.appearance.locating': 'Определяем местоположение…',
    'settings.appearance.allow_location': 'Разрешить местоположение',
    'settings.appearance.preview_unit': 'кВт·ч/100 км',

    // Settings — connection
    'settings.adapter.not_connected': 'Не подключен',
    'settings.autoconnect.title': 'Автоподключение при запуске',
    'settings.autoconnect.subtitle':
        'Подключаться к запомненному адаптеру при запуске приложения',
    'settings.scan.busy': 'Поиск...',
    'settings.scan.start': 'Найти адаптер',
    'settings.scan.reconnect_last': 'Подключиться к последнему адаптеру',
    'settings.disconnect': 'Отключить',
    'settings.connected_snack': 'Подключено! Перейдите на Дашборд',
    // v0.1.29+110: локализованная плашка статуса (были enum-имена)
    'settings.conn.connected': 'Подключено',
    'settings.conn.connecting': 'Подключение…',
    'settings.conn.scanning': 'Поиск…',
    'settings.conn.error': 'Ошибка подключения',
    'settings.conn.disconnected': 'Не подключено',
    'settings.conn.adapter': 'Адаптер {addr}',
    'settings.device.unknown': 'Неизвестное устройство',
    // v0.1.29+110: пункт «Облачные сервисы» (О1) + 4 состояния строки
    'settings.cloud_services.title': 'Облачные сервисы',
    'cloud.menu.connected': 'Подключены',
    'cloud.menu.disconnected': 'История только на этом устройстве',
    'cloud.menu.auth_error': 'Ошибка входа',
    'cloud.menu.paused': 'На паузе',

    // About — hidden Advanced unlock (v0.1.29+59)
    'about.title': 'О приложении',
    'about.adv.progress': 'Ещё {n} тапов до Advanced',
    'about.adv.unlocked': 'Инструменты Advanced разблокированы — в Настройках',
    // About — тело (v0.1.45+144). 'BZ Companion' не переводим (имя);
    // значение Hardware 'OBD2 Bluetooth adapter' остаётся EN (имя адаптера).
    'about.intro.body':
        'Приложение-компаньон для электромобилей Toyota/BYD. Читает '
        'телеметрию машины: здоровье батареи, поездки и зарядку.',
    'about.disclaimer.label': 'ДИСКЛЕЙМЕР',
    'about.disclaimer.body':
        'Это не официальный продукт Toyota или BYD. Показания '
        'информационные и могут быть неточными — не полагайтесь на них '
        'для решений, связанных с безопасностью, или для разговоров о гарантии.',
    'about.app.label': 'ПРИЛОЖЕНИЕ',
    'about.spec.version': 'Версия',
    'about.spec.source': 'Исходный код',
    'about.spec.license': 'Лицензия',
    'about.spec.hardware': 'Оборудование',

    // Settings — cost
    'settings.cost.per_kwh.title': 'Стоимость 1 кВт·ч',
    'settings.cost.per_kwh.value': '{amount} за 1 кВт·ч',
    'settings.cost.per_kwh.unset':
        'Не настроено — стоимость поездки не показывается',
    'settings.cost.currency.title': 'Символ валюты',
    'settings.cost.currency.value': 'Текущий: "{symbol}" (пример: {example})',
    'dialog.cost.title': 'Стоимость 1 кВт·ч',
    'dialog.cost.label': 'Цена',
    'dialog.cost.hint': 'Например: 5.50',
    'dialog.cost.helper': 'В вашей валюте (символ — ниже в настройках). '
        '0 = выключить отображение стоимости.',
    'dialog.cost.from': 'Действует с {date}',
    'dialog.cost.from_sub': 'Поездки до этого дня останутся по своей цене',
    'dialog.cost.for_all': 'Применить эту цену ко всем поездкам',
    'dialog.cost.history': 'Цены',
    'dialog.cost.until': 'до {date}',
    'dialog.cost.since': 'с {date}',
    'dialog.currency.title': 'Символ валюты',
    'dialog.currency.label': 'Символ',
    'dialog.currency.quick': 'Быстрый выбор:',

    // Settings — vehicle
    'settings.dtc.title': 'Диагностика (DTC)',
    'settings.dtc.subtitle': 'Считать коды ошибок со всех ECU (только чтение)',
    'settings.about.title': 'О приложении',
    'settings.about.subtitle': 'Информация, лицензия, дисклеймер',

    // Settings — data
    'settings.data.title': 'Данные и экспорт',
    'settings.data.subtitle': 'Экспорт поездок, снимков и замеров на флешку или в облако, очистка',

    // Settings — advanced
    'settings.advanced.title': 'Расширенные',
    'settings.advanced.subtitle':
        'Инструменты исследования и диагностики приложения',
    'settings.rawdata.subtitle': 'Live DID таблица + diagnostics sweep (wide view)',
    'settings.ecu.subtitle': 'Реестр DID со всех ECU, live значения',
    'settings.sweep.subtitle': 'In-car ECU probe — presets и custom диапазоны',
    'settings.livelog.subtitle': 'Time-series polling до 7 DIDs одновременно',
    'settings.polldiag.subtitle': 'Счётчики чтения pack current, gaps, null rate',
    'settings.appdiag.title': 'Журнал приложения и синк',
    'settings.appdiag.subtitle':
        'Кольцевой буфер debugPrint + состояние CloudSync (dev)',
    'settings.hal.subtitle': 'Нативный BYD HAL — статус, подписки, логи',
    // v0.1.73+172 — путь установки (Расширенные).
    // v0.1.74+173 — выключатель автозапуска (Расширенные, только ГУ).
    'settings.autostart.title': 'Автозапуск приложения',
    'settings.autostart.sub':
        'Поднимать приложение самостоятельно при пробуждении ГУ',
    'settings.install.title': 'Путь установки',
    'settings.install.subtitle':
        'Проба системного установщика и установка APK поверх',
    'install.title': 'Путь установки',
    'install.probe.title': 'Проба (только чтение)',
    'install.verdict.route':
        'Системный установщик отзывается — попытка имеет смысл',
    'install.verdict.noroute':
        'На этой прошивке на установку не отзывается никто',
    'install.grant.title': 'Разрешить установку приложений',
    'install.grant.sub':
        'Не выдано. Откроет системный экран для этого приложения',
    'install.pick.title': 'Выбрать APK',
    'install.pick.sub': 'Системный выбор файла, флешка в том числе',
    'install.run.title': 'Установить',
    'install.run.sub': 'Отдать выбранный файл системному установщику',
    'install.log.title': 'Журнал попытки',
    'install.log.empty': 'Пока ничего не пробовали',
    'install.export': 'В диаг-дамп',
    'install.exported': 'Записано в',
    // v0.1.77+176 — у пути установки появились обозреватель и загрузка.
    'install.doors.title': 'Двери к разрешению',
    'install.doors.sub':
        'Число — сколько активити приняло действие. Ноль значит, что '
        'такого экрана на прошивке нет.',
    'install.tree.title': 'Указать флешку',
    'install.tree.sub':
        'Отдайте том один раз — доступ переживёт перезагрузку',
    'install.browse.title': 'Искать APK',
    'install.browse.sub': 'Сначала отданный том, потом обычные файлы',
    'install.browse.empty': 'Пока ни одного APK не найдено',
    'install.update.title': 'Проверить сборку',
    'install.update.check': 'Спросить у GitHub последний релиз',
    'install.update.rate':
        'GitHub ограничил число запросов с этого адреса — позже',
    'install.update.none': 'Релиза нет',
    'install.update.offline': 'Сети нет',
    'install.update.bad': 'Ответ не разобрался',
    'install.update.download': 'Скачать сборку',
    'install.update.older': 'Старее установленной — отказ',
    'install.update.same': 'Та же сборка, поставить поверх:',
    'install.update.unknown':
        'Номер установленной сборки не прочитан — отказ',
    'install.update.cancel': 'Отмена',
    'install.getcontent.title': 'Выбрать APK (другой выбор)',
    'install.getcontent.sub': 'GET_CONTENT — другое действие',
    'install.raw.title': 'Проба целиком, JSON',
    'install.raw.sub': 'Читается с фотографии, когда файл не пишется',

    // App diagnostics screen (v0.1.29+122)
    'appdiag.title': 'Диагностика приложения',
    'appdiag.cloud.header': 'Состояние облачной синхронизации',
    'appdiag.log.header': 'Журнал приложения',
    'appdiag.copy': 'Копировать',
    'appdiag.export': 'Экспорт',
    'appdiag.clear': 'Очистить',
    'appdiag.copied': 'Журнал скопирован в буфер обмена',
    'appdiag.location.header': 'Местоположение для темы',
    'appdiag.location.hint':
        'Пробует все источники местоположения до 60 с. Не уходите с этого '
            'экрана до результата, затем сделайте экспорт в том же сеансе. '
            'Координаты не показываются и не сохраняются, итог уходит в '
            'журнал.',
    'appdiag.location.check': 'Проверить местоположение',

    // Account (email OTP) — v0.1.29+124 (C2)
    'account.title': 'Аккаунт',
    'account.settings_subtitle': 'Вход по email, устройства и отзыв доступа',
    'account.intro':
        'Введите email, на него придёт код. Пароля нет. Если вы здесь '
        'впервые, аккаунт создастся сам. История поездок, зарядок и '
        'батареи будет храниться в облаке и вернётся после '
        'переустановки приложения.',
    'account.email_hint': 'Email',
    'account.send_code': 'Отправить код',
    'account.code_sent_neutral':
        'Код придёт на {email} и действует 10 минут. Письма нет? '
        'Проверьте папку «Спам» и сам адрес.',
    'account.code_hint': 'Код из письма',
    'account.verify': 'Войти',
    'account.resend': 'Отправить снова',
    'account.resend_in': 'Повторно через',
    'account.resend_note': 'Новый код аннулирует предыдущий — работает '
        'только самый свежий.',
    'account.change_email': 'Другой email',
    'account.locked_for': 'Лимит запросов, подождите',
    'account.signed_in_as': 'Вход выполнен',
    'account.logout': 'Выйти',
    'account.devices_header': 'Устройства',
    'account.devices_empty': 'К аккаунту пока не привязано ни одного '
        'устройства.',
    'account.last_heartbeat': 'был на связи',
    'account.revoked': 'ОТОЗВАНО',
    'account.revoke': 'Отозвать',
    'account.revoke_confirm_title': 'Отозвать доступ устройства?',
    'account.revoke_confirm_body': '«{name}» потеряет доступ к облаку и '
        'перестанет синхронизироваться. Локальные данные на устройстве НЕ '
        'удаляются. Отменить из приложения нельзя.',
    'account.err_invalid_code': 'Код неверный, просроченный (10 минут) или '
        'уже использованный. После 5 ошибок код сгорает — запросите новый.',
    'account.err_not_allowed':
        'Вход с этим адресом закрыт. Попробуйте другой email.',
    'account.err_rate_limited': 'Слишком много запросов — подождите и '
        'повторите (лимит: 5 кодов в час на адрес).',
    'account.err_not_configured':
        'Вход сейчас не работает. Попробуйте позже.',
    'account.err_session': 'Нужно войти заново.',
    'account.err_bad_email': 'Введите корректный email.',
    'account.err_network': 'Ошибка сети — проверьте соединение и повторите.',
    'account.err_generic': 'Запрос не выполнен',
    'account.claim_header': 'Привязать устройство',
    'account.claim_hint':
        'На устройстве: Настройки → Облачные сервисы → Другие способы '
        '→ Привязка устройства → Получить код, затем введите этот код '
        'здесь.',
    'account.claim_code_hint': 'Код с устройства',
    'account.claim_button': 'Привязать',
    'account.claim_ok': 'Устройство привязано к аккаунту',
    'account.claim_invalid': 'Код неизвестен или истёк — получите новый '
        'на устройстве (действует 5 минут).',
    'account.claim_no_vehicle':
        'Машина не указана. Выберите модель на устройстве, которое '
        'подключаете, и получите на нём новый код.',

    // Device pairing screen — v0.1.29+127 (C3)
    'pairing.title': 'Привязка устройства',
    'pairing.settings_subtitle': 'Привязать это устройство к аккаунту '
        '(код на экране → подтверждение на телефоне)',
    'pairing.intro_fresh':
        'Это устройство ещё не подключено к облаку. Получите код и '
        'введите его на телефоне, где вы уже вошли: история вернётся '
        'сама.',
    'pairing.intro_live':
        'Это устройство уже отправляет данные. Привязка добавит его в '
        'аккаунт, данные не изменятся.',
    'pairing.kind_headunit': 'Головное устройство',
    'pairing.kind_phone': 'Телефон',
    'pairing.get_code': 'Получить код',
    'pairing.enter_on_phone':
        'На телефоне, где вы уже вошли: Настройки → Облачные сервисы → '
        'Аккаунт → Привязать устройство. Введите там этот код:',
    'pairing.expires_in': 'Код действует ещё',
    'pairing.paired_fresh': 'Устройство привязано. Восстанавливаю историю…',
    'pairing.paired_live': 'Привязано! Устройство прикреплено к '
        'аккаунту.',
    'pairing.restore_status': 'Восстановление',
    'pairing.expired': 'Код истёк (5 минут). Получите новый.',
    'pairing.error': 'Привязка не удалась',
    'pairing.retry': 'Попробовать снова',
    'common.done': 'Готово',

    // Cloud backup card
    'cloud.title': 'Облачный бэкап',
    'cloud.intro':
        'Поездки, зарядки и история батареи хранятся в облаке и '
        'возвращаются после переустановки приложения или на другом '
        'устройстве.',
    'cloud.setup_btn': 'Подключить по токену',
    'cloud.restore_btn': 'Восстановить по токену',
    'cloud.enabled': 'Включено',
    'cloud.unknown_vehicle': '(неизвестный автомобиль)',
    'cloud.last_sync': 'Последняя синхронизация',
    'cloud.never': 'никогда',
    'cloud.pending': 'В очереди: {t} поездок, {s} снимков, {w} сканирований, {l} сессий '
        'опроса',
    'cloud.unsent_warning': 'Не отправлено в облако: поездок {t}, снимков '
        '{s}. Не удаляйте приложение, пока они не уйдут.',
    'cloud.sync_now': 'Синхронизировать',
    'cloud.force_resync': 'Полный ресинк',
    'cloud.backup_token': 'Сохранить токен',
    'cloud.last_restore': 'Последнее восстановление',
    // Cloud status labels
    'cloud.status.not_set_up': 'Не настроено',
    'cloud.status.paused': 'Приостановлено',
    'cloud.status.up_to_date': 'Актуально',
    'cloud.status.caught_up': 'Синхронизировано, по расписанию',
    'cloud.status.syncing': 'Синхронизация…',
    'cloud.status.error': 'Ошибка — повтор',
    'cloud.status.auth_failed': 'Ошибка авторизации — нужна перерегистрация',
    // v0.1.34+133: account approval gate
    'cloud.status.pending_approval': 'Ожидает подтверждения',
    'cloud.status.access_denied': 'Доступ закрыт',
    'cloud.status.suspended': 'Доступ приостановлен, данные целы',
    'dash.account_hint': 'Подробности в Настройках \u2192 Облако',
    'cloud.status.deletion_pending': 'Аккаунт помечен на удаление',
    // v0.1.42+141: device whoami (GET /v2/device/me)
    'cloud.device_me.linked': 'Привязано к {email}',
    'cloud.device_me.not_linked': 'Не привязано к аккаунту',
    'cloud.device_me.unknown': 'Привязка: — (нажмите для проверки)',
    'cloud.device_me.approved': 'Подтверждено',
    'cloud.pending_approval.hint':
        'Данные остаются на этом устройстве. Отправка начнётся сама, '
        'когда аккаунт одобрят.',
    'cloud.access_denied.hint':
        'Облачный доступ для аккаунта отключён. Локальные данные целы.',
    // v0.1.35+134: vehicle descriptor (pair/start provisioning)
    'vehicle.section_title': 'Ваш автомобиль',
    'vehicle.make': 'Марка',
    'vehicle.model': 'Модель',
    'vehicle.other': 'Другое',
    'vehicle.name_label': 'Название (необязательно)',
    // v0.1.43+142 §6
    'vehicle.year': 'Год (необязательно)',
    'vehicle.not_set': 'Не указан',
    'vehicle.pairing_hint':
        'Укажите, что это за машина. При первой привязке она появится '
        'в вашем облачном аккаунте.',
    'pairing.vehicle_required': 'Выберите марку и модель, чтобы продолжить',
    'account.my_vehicle': 'Мой автомобиль',
    // Restore progress lines (inline card)
    'cloud.restoring.validating': 'Восстановление: проверка токена…',
    'cloud.restoring.trips': 'Восстановление поездок: {a} новых / {b} получено',
    'cloud.restoring.snapshots':
        'Восстановление снимков: {a} новых / {b} получено (поездок: {c})',
    'cloud.restoring.generic': 'Восстановление…',

    // Cloud setup dialog
    'cloud.setup.title': 'Облачный бэкап — настройка',
    'cloud.setup.intro':
        'Для тех, кому дали токен настройки. Он одноразовый.',
    'cloud.setup.advanced': 'Дополнительно',
    'cloud.setup.failed': 'Ошибка настройки',
    'cloud.setup.no_vehicles.title': 'Нет автомобилей',
    'cloud.setup.no_vehicles.body':
        'На сервере ещё нет машины. Зарегистрируйтесь по email: машина '
        'добавится там.',
    'cloud.setup.choose_vehicle': 'Выберите автомобиль',
    'cloud.setup.reg_failed': 'Ошибка регистрации',
    'cloud.setup.connected_snack':
        'Подключено к {name}. Первая синхронизация пройдёт в фоне.',

    // Force resync dialog
    'cloud.resync.title': 'Полный ресинк?',
    'cloud.resync.body': 'Повторно выгружает все поездки, снимки, сканирования и сессии опроса '
        'из локальной базы. Сервер отбрасывает дубли — записи, уже '
        'существующие там, не задвоятся. Полезно после восстановления из архива. '
        'Может занять несколько минут.',
    'cloud.resync.confirm': 'Ресинк',

    // Disconnect dialog
    'cloud.disconnect.title': 'Отключиться от облака?',
    'cloud.disconnect.body':
        'Данные на этом устройстве останутся. Новые поездки в облако '
        'попадать не будут. Подключиться снова можно в любой момент по '
        'email.',
    'cloud.disconnect.confirm': 'Отключить',

    // Restore dialog
    'cloud.restore.title': 'Восстановление из облака',
    'cloud.restore.intro': 'Вставьте токен клиента (client_token) прежнего '
        'устройства. Владелец сервера может его посмотреть; формат '
        '<device_id>.<secret>. Текущая облачная идентичность '
        'будет ЗАМЕНЕНА — выгрузка продолжится от имени '
        'восстановленного устройства.',
    'cloud.restore.rejected': 'Токен отклонён',
    'cloud.restore.replace.title': 'Заменить облачную идентичность?',
    'cloud.restore.replace.device': 'Устройство: {id}',
    'cloud.restore.replace.body': 'После подтверждения:\n'
        '  • текущий токен заменяется (текущая регистрация '
        'останется сиротой на сервере — попросите владельца '
        'отозвать при желании)\n'
        '  • поездки и снимки подтягиваются с сервера, '
        'дубли отбрасываются\n'
        '  • уже восстановленные записи повторно '
        'не выгружаются',
    'cloud.restore.replace.warning':
        'Если на этой установке уже были поездки после '
        'переустановки приложения, эти локальные записи '
        'останутся в приложении, но НЕ будут выгружены '
        'под восстановленной идентичностью. (Чтобы избежать — '
        'восстанавливайтесь сразу после переустановки.)',
    'cloud.restore.replace.note': 'Сканирования и сессии опроса в этой версии НЕ восстанавливаются — '
        'они доступны только через админ-инспекцию на сервере.',
    'cloud.restore.confirm': 'Восстановить',
    // Restore progress dialog
    'cloud.restore.hdr.validating': 'Проверка токена…',
    'cloud.restore.hdr.fetch_trips': 'Загрузка поездок…',
    'cloud.restore.hdr.fetch_snapshots': 'Загрузка снимков…',
    'cloud.restore.hdr.done': 'Восстановление завершено',
    'cloud.restore.hdr.cancelled': 'Восстановление отменено',
    'cloud.restore.hdr.error': 'Ошибка восстановления',
    'cloud.restore.hdr.finished': 'Восстановление закончено',
    'cloud.restore.issue.no_network':
        'Восстановление из облака не закончено: нет связи с сервером. '
            'Продолжится само, после этого включится синхронизация.',
    'cloud.restore.issue.no_network_once':
        'Нет связи с сервером. Попробуйте ещё раз.',
    'cloud.restore.issue.account_hold':
        'Восстановление из облака не закончено: сервер пока не принимает '
            'этот аккаунт. Приложение проверит само.',
    'cloud.restore.issue.denied':
        'Сервер отказал в доступе. Привяжите устройство заново.',
    'cloud.restore.issue.failed':
        'Восстановление из облака остановилось из-за ошибки. Включите '
            'синхронизацию, чтобы попробовать ещё раз.',
    'cloud.restore.issue.failed_again':
        'Восстановление из облака снова остановилось на том же месте. '
            'Включите синхронизацию, чтобы работать без остальной истории: '
            'она не загрузится.',
    'cloud.restore.issue.failed_once':
        'Восстановление не удалось. Подробности в журнале приложения.',
    'cloud.restore.issue.cancelled':
        'Восстановление из облака остановлено. Включите синхронизацию, '
            'чтобы продолжить.',
    'cloud.restore.line.trips': 'Поездки: {a} новых / {b} получено',
    'cloud.restore.line.snapshots': 'Снимки: {a} новых / {b} получено',
    'cloud.restore.done_snack': 'Восстановлено: {t} поездок, '
        '{s} снимков добавлено. Облачная синхронизация продолжена.',

    // Backup token dialog
    'cloud.token.none.title': 'Нет токена для сохранения',
    'cloud.token.none.body': 'В защищённом хранилище нет активного токена клиента. Сначала '
        'выполните настройку или восстановление.',
    'cloud.token.title': 'Сохранить токен клиента',
    'cloud.token.intro': 'Сохраните этот токен в менеджере паролей. '
        'Сервер хранит только его отпечаток '
        'и восстановить токен не может — '
        'он понадобится для восстановления после переустановки '
        'на головном устройстве.',
    'cloud.token.length': 'Длина: {n} символов',
    'cloud.token.hide': 'Скрыть',
    'cloud.token.reveal': 'Показать',
    'cloud.token.copy': 'Копировать',
    'cloud.token.copied': 'Токен скопирован в буфер обмена',

    // Bridge diagnostic card
    'bridge.title': 'Удалённая диагностика',
    'bridge.intro': 'Позволяет владельцу сервера присылать диагностические '
        'команды на это устройство: сканирования и опрос датчиков. '
        'Использует ту же регистрацию, что и облачный бэкап выше — '
        'сначала настройте его. По умолчанию выключено.',
    'bridge.enable': 'Включить удалённую диагностику',
    'bridge.stats': 'Выполнено: {a}  ·  Отклонено: {b}',
    'bridge.last': 'Последняя: {kind} ({when})',
    'bridge.status.off': 'Выключено',
    'bridge.status.register_first': 'Сначала зарегистрируйтесь через облачный бэкап',
    'bridge.status.listening': 'Ожидание команд',
    'bridge.status.executing': 'Выполняется {kind}…',
    'bridge.status.error': 'Ошибка — повтор',
    'bridge.status.auth_failed':
        'Ошибка авторизации — перерегистрация через облачный бэкап',

    // ── v0.1.29+60: driver panels / dashboards ──
    'drv.speed': 'СКОРОСТЬ',
    'drv.soc': 'УРОВЕНЬ ЗАРЯДА',
    'drv.this_trip': 'ТЕКУЩАЯ ПОЕЗДКА',
    'drv.trip_cost': 'СТОИМОСТЬ',
    'drv.cell.distance': 'расстояние',
    'drv.cell.energy': 'энергия',
    'drv.cell.consumption': 'расход',
    'drv.cell.duration': 'длительность',
    'drv.cell.peak': 'макс. скорость',
    'drv.cell.avg_moving': 'средняя в движении',
    'drv.cell.avg_speed': 'средняя скорость',
    'drv.calculating': 'расчёт…',
    'drv.split_calculating': 'считается…',
    'drv.power': 'Мощность',
    'drv.regen': 'Рекуперация',
    'drv.odo': 'Пробег',
    'drv.cell_spread': 'Разброс',
    'drv.hal_extras': 'МОТОР',
    'drv.cell.trip_a': 'счётчик A',
    'drv.cell.trip_b': 'счётчик B',
    'drv.cell.motor_rpm': 'обороты',
    'drv.cell.motor_torque': 'момент',
    'drv.cell.battery_power': 'мощность батареи',
    'drv.cell.motor_temp': 'темп. мотора',
    'drv.cell.inverter_temp': 'темп. инвертора',
    'common.not_connected_title': 'Адаптер не подключен',
    'common.not_connected_hint': 'Перейдите в Настройки и нажмите «Найти адаптер»',
    'common.no_data': 'Нет данных',

    'dashw.pause_polling': 'Остановить опрос',
    'dashw.start_polling': 'Запустить опрос',
    'dash.range': 'ЗАПАС ХОДА',
    'dash.packv_live': 'НАПРЯЖЕНИЕ ПАКА · СЕЙЧАС',
    'dash.nominal': 'НОМИНАЛ',
    'dash.not_charging': 'Не заряжается',
    // v0.2.39+238: зарядка на стоянке по остатку BMS, до первой поездки.
    'dash.stored': 'Запасено за стоянку: +{n} kWh',
    'dash.charging': 'ЗАРЯДКА',
    'dash.connected': 'Подключено',
    'dash.this_session': 'ЭТА СЕССИЯ',
    'dash.battery': 'БАТАРЕЯ',
    'dash.odometer': 'ПРОБЕГ',
    'dash.cycles': 'ЦИКЛЫ',
    'dash.total_energy': 'ЭНЕРГИЯ ВСЕГО',
    'dash.inverter': 'ИНВЕРТОР',
    'dash.pawl_engaged': 'ПАРКОВОЧНЫЙ ЗАМОК',
    'dash.pawl_released': 'ЗАМОК СНЯТ',
    'dash.pawl_engaged_sub': 'механический замок включён',
    'dash.pawl_released_sub': 'механический замок выключен',
    'dash.pawl_engaged_long': 'Парковочный замок включён',
    'dash.pawl_released_long': 'Парковочный замок снят',
    'dash.pack_extremes_loading': 'Экстремумы пака: загрузка…',
    'dash.pack_extremes': 'ЭКСТРЕМУМЫ ПАКА ({n} ячеек)',
    'dash.cell_n': 'ячейка #{n}',
    'dash.cell_dash': 'ячейка #—',
    'dash.modules_hdr': '{n} МОДУЛЕЙ · МИН..МАКС mV · ТЕМП',
    'dash.gear_hdr': 'ПЕРЕДАЧА',
    'dash.min_hdr': 'МИН',
    'dash.max_hdr': 'МАКС',
    'dash.no_temp': 'нет темп.',
    'dash.find_hint': 'Настройки → Найти адаптер',
    // v0.1.40+139: стейл-дашборд телефона (последний снапшот).
    'dash.stale.title': 'Последние данные',
    'dash.stale.updated': 'Обновлено {age}',
    // v0.1.43+142 §3
    'dash.stale.batt_temp': 'Батарея °C',
    'dash.cells_title': 'Ячейки',
    'dash.range_s': 'Запас',
    'dash.range_inline': 'Запас ~{n} km',
    'dash.battery_s': 'Батарея',
    'dash.odometer_s': 'Пробег',
    'dash.eta100': 'До 100%',
    // v0.1.44+143: charging-banner session stats.
    'dash.eta80': 'До 80%',
    'dash.chg_delta': '+{d}% за сессию',
    'dash.this_session_inline': 'Эта сессия: ',
    'dash.trip_live': 'Поездка #{id} · идёт',
    'dash.kwh_used': '{e} kWh израсходовано',
    'dash.consumption_s': 'Расход',
    'dash.cells_balance': 'БАЛАНС ЯЧЕЕК',

    'cells.tab_balance': 'Баланс ячеек',
    'cells.tab_thermal': 'Термо',
    'cells.empty': 'Нет данных. Подключитесь к автомобилю.',
    'spread.usual': 'в норме',
    'spread.raised': 'выше обычного',
    'spread.high': 'проверить',
    'spread.unrated': 'без оценки',
    'spread.edge_note':
        'Почти пустая и почти полная батарея всегда показывает больший '
        'разброс.',
    'cells.balance_fmt': 'Разброс: {q}',
    'cells.even': ' — равномерно',
    'cells.normal': ' — норма',
    'cells.uneven': ' — неравномерно',
    'cells.check_cooling': ' — проверь охлаждение',
    'cells.spread_d': 'РАЗБРОС Δ',
    'cells.modules_hdr': '{m} МОДУЛЕЙ · {c} ЯЧЕЕК ВСЕГО',
    'cells.no_temp_sensor': 'нет датчика темп.',
    // v0.1.29+102: HAL-кумулятив (пара min/max от BMS, без донгла).
    'cells.hal_cumulative_note':
        'Минимальное и максимальное напряжение ячейки в пакете.',
    'cells.min_v': 'Мин',
    'cells.max_v': 'Макс',
    'cells.pack_temp': 'Темп. пакета',
    // v0.1.43+142 §1
    'cells.insulation': 'Изоляция',
    // v0.1.29+108: честный экран состояния батареи на BZ3 (без донгла).
    'cells.tab_state': 'Состояние батареи',
    'cells.state_intro':
        'Сводка по батарее в реальном времени. Напряжения по ячейкам — нужен адаптер.',
    'cells.spread_bar': 'Разброс напряжений ячеек',
    'cells.soc': 'Заряд',
    'cells.soh': 'Здоровье',

    'hist.title': 'История',
    'hist.hdr': 'ИСТОРИЯ',
    'hist.tab_trips': 'Поездки',
    'hist.tab_trends': 'Тренды',
    'hist.tab_measure': 'Замеры',

    // v0.1.52+151 «Замеры» — скоростной профиль + 0–100
    'measure.status_idle': 'Сессии нет',
    'measure.status_running': 'идёт',
    'measure.status_stopped': 'остановлена, можно сохранить',
    'measure.min': 'мин',
    'measure.bands': 'полос',
    'measure.chart_title': 'Расход по полосам скорости',
    'measure.no_data':
        'Полос пока нет. Держите ровную скорость от 40 до 180 км/ч, '
            'и они появятся',
    'measure.kwh100': 'кВт·ч/100 км',
    'measure.range_suffix': 'км на заряде',
    'measure.m': 'м',
    'measure.s': 'с',
    'measure.z100_title': 'Замеры 0–100',
    'measure.z100_best': 'Лучший',
    'measure.z100_none':
        'Разгонов до сотни пока нет. Считаются только те, что дошли '
            'до 100',
    'measure.z100_sec': 'с',
    'measure.band': 'Полоса',
    // v0.1.94+193 — настоящее окно полосы, выведенное из
    // kBandHalfWidthKmh. Шесть км/ч из десяти не принадлежат никакой
    // полосе, и без этой строки замерший бар читается как сбой прибора.
    'measure.band_window': '{lo}–{hi} км/ч',
    'measure.cold_pack': 'холодная батарея',
    'measure.temp_passport': 'Температура батареи: мин / сред / макс',
    'measure.sleep_note':
        'Пока экран головного устройства спит, замер не идёт',
    'measure.maturing': 'Полосы зреют',
    'measure.of': 'из',
    // +163 «Замеры по контракту, заход A»: статус-чип §6.2, карточки
    // полос §6.1, пустые состояния 2d/3d, 0–100 §6.6, намерение п.6.
    'measure.chip_rec': 'Запись, {v} км/ч',
    'measure.chip_rec_nv': 'Запись',
    'measure.chip_rec_tail': 'ровное время идёт',
    'measure.chip_parked': 'Стоянка, ровное время не идёт',
    'measure.stage_maturing': 'зреет',
    'measure.stage_matured': 'дозрела, замер этой поездки',
    'measure.of_120': '{s} с из {m}',
    'measure.range_est': 'около {km} км',
    'measure.in_atlas': 'в атласе {x} за {n} {trips}',
    'measure.trip_one': 'поездка',
    'measure.trip_few': 'поездки',
    'measure.trip_many': 'поездок',
    // +164 [2d/3d]: пустой экран отвечает на три вопроса по порядку и
    // больше ни на какие. Ключи empty_title/empty_ghost сохранены —
    // меняется формулировка, не идентификатор (канон §8).
    'measure.empty_title': 'Расход считается сам, пока вы едете',
    'measure.empty_body': 'Подержите ровную скорость две минуты, и появится '
        'полоса: сколько машина ест именно на этой скорости. Нажимать '
        'ничего не нужно',
    'measure.empty_ghost': 'так выглядит полоса, когда наберётся '
        'ровное время',
    'measure.empty_z100': 'Замер стартует сам, когда тронетесь. Разгонитесь '
        'без остановок, и время запишется',
    'measure.empty_atlas': 'Полосы за поездку ложатся сюда: скорость × '
        'температура снаружи. Первая клетка появится после первой поездки.',
    // +164 [6d/6f/6g]: график по полосам.
    'measure.chart_sub': 'кВт·ч на 100 км, все поездки',
    'measure.chart_note': 'Серый столбец значит, что время в этой полосе '
        'ещё не набрано. Подсвечена самая экономичная из набранных',
    'measure.chart_note_short': 'Серые столбцы: время ещё не набрано',
    // +164 [3b] §6.8: карточка синхронизации.
    'measure.sync_title': 'Синхронизация с телефоном',
    'measure.sync_sub': 'Облако подключено',
    'measure.z100_ready': 'Стартует сам, когда тронетесь',
    'measure.z100_last': 'последний',
    'measure.intent_hold': 'Подержи {v} км/ч ещё {t}',
    'measure.intent_new': 'откроет новую клетку в атласе',
    'measure.intent_refine': 'уточнит уже собранный замер',
    'measure.intent_ctx': 'сейчас снаружи {t}°, как раз то окно',
    'measure.t_half': 'полминуты',
    'measure.t_one': 'минуту',
    'measure.t_onehalf': 'полторы минуты',
    'measure.t_two': 'две минуты',
    'settings.adv.dump': 'Диаг-дамп замеров',
    'settings.adv.dump_sub': 'JSON сессии и леджера в '
        'bz5_companion_diag.md',
    'settings.adv.dump_ok': 'Дамп записан:',
    'settings.adv.dump_fail': 'Дамп не записан:',
    'settings.adv.dump_empty':
        'Писать нечего — ни сессии, ни леджера',
    // +160: карточка итогов на стоянке (строки §132 контракта).
    'measure.card_trip': '{km} км, снаружи {t}°',
    'measure.card_trip_nt': '{km} км',
    'measure.card_matured': 'Полоса {v} дозрела: {x} кВт·ч/100, это около '
        '{km} км запаса',
    'measure.card_matured_nr': 'Полоса {v} дозрела: {x} кВт·ч/100',
    'measure.card_cell': 'Атлас: новая клетка {v} км/ч при {w}°',
    'measure.card_cell_nt': 'Атлас: новая клетка {v} км/ч, температура '
        'неизвестна',
    'measure.card_star': 'Полоса {v}: {lvl}, уже {n} поездок',
    'measure.card_star_silver': 'серебро',
    'measure.card_star_gold': 'золото',
    'measure.card_loot': 'Полоса {v}: +{s} с ровной езды, накоплено {a} '
        'из {m} с',
    'measure.card_loot_flat': '+{s} с ровной езды',
    'measure.card_soon': 'Полоса {v} почти дозрела',
    // ── v0.1.62+161 «Атлас» патч 3: сетка / строка ГОДА / детализация /
    // липкая плашка / экспортная картинка. Переименование в «Альманах» и
    // шеврон вместо звезды ОТМЕНЕНЫ решением Alex 25.07 — слово
    // «Атлас» остаётся, знак покрытия остаётся звездой (бронза /
    // серебро / золото как оттенки, словами не называются).
    'atlas.title': 'Атлас',
    'atlas.months_full': 'январь,февраль,март,апрель,май,июнь,июль,'
        'август,сентябрь,октябрь,ноябрь,декабрь',
    'atlas.kmh': 'км/ч',
    'atlas.snap_one': 'замер',
    'atlas.snap_few': 'замера',
    'atlas.snap_many': 'замеров',
    'atlas.select_hint': 'Выберите клетку с пунктиром: это цель на '
        'следующую поездку',
    'atlas.pending_note': 'Клетка с пунктиром и числом уже набрала свои '
        'две минуты. Полноценной она станет, когда поездка закончится',
    'measure.intent_title': 'В следующей поездке',
    'measure.intent_at': 'при температуре снаружи',
    'measure.intent_note': 'Ровное время в этой клетке продолжится с '
        'прошлой поездки. Секунд и процентов здесь нет: цель названа '
        'скоростью и температурой',
    'measure.intent_take': 'Взять',
    'measure.intent_other': 'Другая клетка',
    'measure.intent_taken': 'Намерение взято: {v} км/ч при {w}',
    'measure.intent_taken_note': 'напоминания не будет, карточка ждёт '
        'на стоянке',
    'measure.intent_drop': 'Снять',
    'atlas.title_hu': 'АТЛАС',
    'atlas.counts': '{n} {cells}, {m} {bands}',
    // Три формы — первое, что покажет поле, это n = 1.
    'atlas.cell_one': 'клетка',
    'atlas.cell_few': 'клетки',
    'atlas.cell_many': 'клеток',
    'atlas.band_one': 'скорость',
    'atlas.band_few': 'скорости',
    'atlas.band_many': 'скоростей',
    'atlas.day_one': 'день',
    'atlas.day_few': 'дня',
    'atlas.day_many': 'дней',
    'atlas.session_one': 'поездка',
    'atlas.session_few': 'поездки',
    'atlas.session_many': 'поездок',
    'atlas.counts_view': '{n} {cells}, {m} {bands}',
    'atlas.season_ctx':
        '{month}, снаружи от {lo} до {hi}°. Холодные столбцы '
        'откроются зимой',
    'atlas.season_ctx_nr':
        '{month}. Столбцы по температуре откроются '
        'по мере езды',
    'atlas.year_title': 'ГОД',
    'atlas.year_summary': 'Собрано за {n} {days}, идёт {month}. '
        'Полная картина набирается за год.',
    'atlas.months': 'янв,фев,мар,апр,май,июн,июл,авг,сен,окт,ноя,дек',
    'atlas.legend_one': '1 поездка',
    'atlas.legend_five': '5 поездок',
    'atlas.legend_fifteen': '15 поездок',
    'atlas.legend_marks': 'чем больше поездок, тем точнее число',
    'atlas.speed_cost': '{slow} вместо {fast} km/h: на остатке заряда на '
        '{km} km дальше (по замерам при {temp} °C)',
    'trip.reason_usual': 'Обычный расход',
    'trip.reason_more': 'Расход на {n} % выше обычного',
    'trip.reason_less': 'Расход на {n} % ниже обычного',
    'trip.reason_climate_more': 'больше ушло на климат',
    'trip.reason_climate_less': 'меньше ушло на климат',
    'trip.reason_speed_more': 'скорость выше',
    'trip.reason_speed_less': 'скорость ниже',
    'trip.reason_note': 'Обычный: за 100 km до этой поездки',
    'atlas.grid_note': 'Пунктиром показаны соседние клетки: их можно '
        'открыть следующими. Пустое место значит, что туда ещё не ездили',
    'atlas.window_rare': 'редкая погода, снаружи {w}°',
    'atlas.window_hot': 'жаркая погода, снаружи {w}°',
    'atlas.window_unknown': 'без температуры',
    'atlas.view_only': 'просмотр, подробности на телефоне',
    'atlas.tap_for_detail': 'нажмите на клетку для подробностей',
    'dash.insulation': 'ИЗОЛЯЦИЯ',
    'dash.insul_normal': 'обычно для этой машины',
    'dash.insul_watch': 'ниже обычного, стоит присмотреться',
    'dash.insul_alarm': 'низко, показать специалисту',
    'dash.insul_charging': 'на зарядке просадка обычна',
    'dash.insul_learning': 'копим, что для неё обычно',
    'atlas.parked_chip': 'Стоянка',
    'atlas.tab_atlas': 'Атлас',
    'atlas.tab_forecast': 'Прогноз',
    'atlas.tab_arc': 'Здоровье батареи',
    'atlas.stub': 'Раздел появится, когда наберётся история за разные '
        'сезоны.',
    'atlas.empty': 'Пока пусто. Первая клетка появится после 2 минут ровной '
        'езды на одной скорости.',
    'atlas.load_failed': 'Не удалось прочитать атлас:',
    'atlas.cell_title': '{v} км/ч, снаружи {w}',
    'atlas.cell_sub': 'минимум, среднее, максимум в кВт·ч на 100 км',
    'atlas.cell_sub_single': 'кВт·ч на 100 км, один замер',
    'atlas.cell_sessions': '{n} {sessions}',
    'atlas.cell_steady': 'Ровная езда {s} с, {n} {snaps}',
    'atlas.cell_dist': 'КАК РАСПРЕДЕЛИЛИСЬ ЗАМЕРЫ',
    'atlas.cell_snapshots': 'ЗАМЕРЫ',
    'measure.plate_title': 'Итоги поездки, {n} новых',
    'export.title': 'Картинка атласа',
    'export.share': 'Поделиться',
    'export.caption': 'Картинка 1080×1350 · вся карта целиком',
    'export.failed': 'Не получилось:',
    'export.share_subject': 'Атлас BZ Companion',
    'export.share_text': 'Карта расхода по скоростям из BZ Companion.',
    'export.month_line': 'атлас · {month} {year}',
    'export.hero_mature': 'Собрано за {n} {days} · дольше всего — {v} км/ч '
        'при {w} · {x} кВт·ч на 100 км',
    'export.hero_early': 'Начато {n} {days} назад · первая клетка — {v} км/ч '
        'при {w} · {x} кВт·ч на 100 км',
    'export.hero_none': 'Атлас начат · {month}. Первые клетки появятся после '
        '2 минут ровной езды на одной скорости.',
    'export.legend_open': 'был замер',
    'export.legend_multi': 'несколько поездок',
    'export.legend_best': 'больше всего времени',
    'export.legend_rare': 'редкая погода',
    'export.legend_ahead': 'ещё не ездили',
    'export.footer': 'Скорости 40–140 км/ч · температура снаружи от −20 '
        'до +40° · вся карта целиком.',
    'hist.empty_title': 'Поездок пока нет',
    'hist.empty_hint': 'Поезжайте, и история начнёт заполняться сама. '
        'Телефону для этого нужен адаптер.',
    'hist.active_fmt': 'АКТИВНА · {dur}',
    'hist.active_trip': 'АКТИВНАЯ ПОЕЗДКА',
    'hist.distance': 'РАССТОЯНИЕ',
    'hist.energy': 'ЭНЕРГИЯ',
    'hist.energy_used': 'ЭНЕРГИЯ',
    'hist.avg_cons': 'СРЕДНИЙ РАСХОД',
    'hist.peak_power': 'ПИК МОЩНОСТИ',
    'hist.peak_kw': 'ПИК kW',
    'hist.time': 'ВРЕМЯ',
    'hist.dist': 'ДИСТ',
    'hist.avg': 'СРЕДН',
    'hist.temp': 'ТЕМП',
    'hist.max_temp_chip': 'макс {t}°C',

    // ── trends ──
    'trends.empty_title': 'Нет поездок за этот период',
    'trends.empty_hint': 'Тренды строятся по завершённым поездкам. Сделайте поездку с '
        'подключённым адаптером — итоги, расход и графики появятся здесь.',
    'trends.total_fmt': 'итого {km} км · {n} поезд.',
    'trends.cost_total_fmt': 'итого {c} {v} · {n} мес',
    'trends.avg_cons_fmt': 'средн. {x} кВт·ч/100км · {n} поезд.',
    'trends.avg_regen_fmt': 'средн. {x}% · {n} поезд.',
    'trends.soh_fmt': 'было {a}% → сейчас {b}% · {n} точ.',
    'trends.sec_totals': 'Итоги за период',
    'trends.sec_cumulative': 'Накопительно',
    'trends.sec_efficiency': 'Эффективность вождения',
    'trends.sec_health': 'Здоровье батареи',
    'trends.cumulative_dist': 'Пробег накопительно',
    'trends.cumulative_dist_sub': 'км нарастающим итогом',
    'trends.km': 'км',
    'trends.cost_by_month': 'Затраты по месяцам',
    'trends.cost_by_month_sub': '{v} за энергию',
    'trends.avg_cons': 'Средний расход',
    'trends.kwh100': 'кВт·ч/100км',
    'trends.regen_share': 'Доля рекуперации',
    'trends.regen_share_sub': '% возвращённой энергии',
    'trends.soh_sub': '% ёмкости · медленная деградация',
    // v0.1.31+130 (Trends v2): периодные бары + SOH-комбо + разбаланс.
    'trends.cons_by_period': 'Расход по периодам',
    'trends.cons_by_period_sub': 'кВт·ч/100км · взвешенное среднее на бар',
    'trends.regen_by_period': 'Рекуперация по периодам',
    'trends.regen_by_period_sub': '% возвращённой энергии на бар',
    'trends.cell_spread': 'Разброс ячеек',
    'trends.cell_spread_sub': 'пик поездки под нагрузкой; у краёв заряда всегда больше',
    'trends.mv': 'мВ',
    'trends.soh_combo_sub': 'точки = Ah-метод · линия = BMS',
    'trends.soh_accumulating': 'Ah: накапливается · BMS: {c}%',
    'trends.soh_combo_fmt': 'Ah: {a}→{b}% ({n} изм.) · BMS: {c}%',
    'trends.avg_cons_period_fmt': 'средн. {x} кВт·ч/100км',
    'trends.avg_regen_period_fmt': 'средн. {x}% · {n} период.',
    'trends.coverage_fmt': 'одометр {x} км · записано {y} км ({z}%)',
    'trends.est_range_fmt': '≈ {n} км на 100%',
    'trends.cell_spread_fmt': 'было {a} → сейчас {b} мВ · {n} поезд.',
    'trends.cell_spread_peak': ' · пик {p} мВ',
    'trends.m_dist': 'Пробег',
    'trends.m_energy': 'Энергия',
    'trends.m_spent': 'Потрачено',
    'trends.m_regen': 'Рекуперировано',
    'trends.m_km_fmt': '{n} км',
    'trends.m_kwh_fmt': '{n} кВт·ч',
    'trends.not_enough': '{n} точка — мало для графика',

    // ── trip detail ──
    'trip.title': 'Поездка #{id}',
    'trip.soc_vs_time': 'SOC во времени',
    'trip.battery_temp': 'Температура батареи',
    'trip.pack_v_filtered': 'Напряжение пака (фильтр.)',
    // v0.1.29+128: графики из снапшотов
    'trip.chart_src_snapshots': '· BMS-снапшоты (~1/мин)',
    // v0.1.43+142 §4
    'trip.chart_src_series': '· сжатый ряд',
    // v0.1.43+142 §2
    'soh.computed_at': 'оценка: {age}',
    'soh.recomputed_snack': 'SOH пересчитан: {pct}%',
    // v0.2.3+202
    'soh.need_wider': 'нужен охват заряда {min} %',
    'soh.need_wider_last': 'охват {last} % из нужных {min} %',
    'trip.chart_error': 'График не загрузился',
    'trip.charging_power': 'Мощность зарядки',
    'trip.power_profile': 'Мощность / реген',
    'trip.energy_split': 'Куда ушла энергия',
    'trip.split_motion': 'Движение',
    'trip.split_climate': 'Климат и подогрев',
    'trip.split_other': 'Прочее',
    'trip.split_climate_board': 'Климат и бортовая сеть',
    // v0.2.38+237: v2 с током 12 В — подогревы ушли в «Прочее».
    'trip.split_climate_hv': 'Климат',
    'trip.split_estimate': 'оценка',
    'settings.adapter_12v': '12 В (адаптер): {v} В',
    'cloud.headunit_yes': 'в машине есть голова',
    'cloud.headunit_no': 'головы в машине нет',
    'drv.parked_climate': 'Климат и подогревы',
    'drv.parked_climate_mean': 'среднее',
    'trip.split_pack_loss': 'Разница с расходом по SOC',
    'trip.split_from_battery': 'Из батареи по току',
    'trip.split_note': 'Оценка по току батареи, точнее на длинных поездках',
    'trip.traction': 'Тяга',
    'trip.regen': 'Реген',
    'trip.regen_recovered': '⚡ {kwh} кВт·ч в батарею · пик {peak} кВт',
    'trip.completed': 'ЗАВЕРШЕНА',
    'trip.running_suffix': ' (идёт)',
    'trip.total_suffix': ' всего',
    'trip.m_distance': 'Расстояние',
    'trip.m_energy_used': 'Энергия',
    'trip.m_total_cost': 'Стоимость',
    'trip.m_avg_cons': 'Средний расход',
    'trip.m_soc_range': 'Диапазон SOC за поездку',
    'trip.m_temp_range': 'Диапазон темп. батареи',
    'trip.m_cell_spread': 'Макс. разброс ячеек',
    'trip.m_peak_speed': 'Макс. скорость',
    'trip.m_avg_moving': 'Средняя в движении',
    'trip.m_avg_speed': 'Средняя скорость',
    'trip.m_time_moving': 'Движение / простой',
    'trip.m_energy_precise': 'Энергия (точный SOC)',
    'trip.m_samples': 'Записано сэмплов',
    'trip.metrics_hdr': 'МЕТРИКИ ПОЕЗДКИ',
    'trip.odometer_hdr': 'ПРОБЕГ',
    'trip.time_breakdown': 'СТРУКТУРА ВРЕМЕНИ',
    'trip.moving_fmt': 'Движение  {d}',
    'trip.idle_fmt': 'Простой  {d}',
    'trip.speed_dist': 'РАСПРЕДЕЛЕНИЕ СКОРОСТИ',
    'trip.no_speed_data': 'Нет данных скорости за поездку',
    'trip.no_samples': 'Сэмплы за поездку не записаны вовсе\n'
        '(детект поездки или опрос были неактивны)',
    'trip.all_idle': 'Все сэмплы на 0 km/h (стоянка)',
    'trip.only_n_points': 'Только {n} точка(и)',

    // ── diagnostics (DTC) ──
    'dtc.not_connected': 'Не подключено. Подключите адаптер в Настройках.',
    'dtc.json_copied': 'JSON скопирован в буфер обмена',
    'dtc.title': 'Диагностика (DTC)',
    'dtc.copy_json': 'Копировать JSON',
    'dtc.scan_hdr': 'СКАН DTC',
    'dtc.scanning_cur': 'Сканирую: {cur}',
    'dtc.last_scan': 'Последний скан: {t}',
    'dtc.scan_desc': 'Считать коды ошибок с 9 ECU. Только чтение.',
    'dtc.scanning': 'Сканирую…',
    'dtc.run_again': 'Повторить',
    'dtc.run_scan': 'Запустить скан',
    'dtc.progress': '{a} / {b} ECU',
    'dtc.active_found': 'Найдено активных ошибок: {n}',
    'dtc.clean_no_active': 'Чисто (активных ошибок нет)',
    'dtc.all_clean': 'Все ECU чистые',
    'dtc.summary': 'Блоков: {e} · активных: {a} · готовность: {r} · с записями: {i}',
    'dtc.n_active': '{n} активных ошибок',
    'dtc.n_readiness': '{n} флагов готовности',
    'dtc.probe_error': 'ошибка пробы',
    'dtc.clean': 'чисто',
    'dtc.ext_session': 'Расширенная сессия не открыта',
    'dtc.no_dtc': 'Нет DTC',
    'dtc.tap_run': 'Нажмите «Запустить скан», чтобы считать DTC',
    'dtc.scan_takes': 'Сканирование занимает ~30 секунд. Опрос приостанавливается на время '
        'скана, чтобы не нагружать BLE.',
    'dtc.flags_hdr': 'Значение статус-флагов:',
    'dtc.flag_active': 'Активная — ошибка присутствует прямо сейчас',
    'dtc.flag_readiness': 'Готовность — самопроверка ещё не выполнена (это не ошибка)',

    // ── data & export ──
    'dataexp.sec_storage': 'ХРАНИЛИЩЕ',
    'dataexp.sec_export': 'ЭКСПОРТ',
    'dataexp.sec_cleanup': 'ОЧИСТКА',
    'dataexp.counting': 'Подсчёт...',
    'dataexp.export_intro': 'Создаёт zip-архив со всеми выбранными данными и '
        'открывает системное меню "Поделиться". Можно сохранить файл через '
        '"Проводник" на флешку, отправить в облако или мессенджер.',
    'dataexp.trips_sub': 'trips.csv — открывается в Excel/Numbers',
    'dataexp.snapshots_sub': 'snapshots.csv — данные для долговременных графиков',
    'dataexp.samples_sub': 'samples.sqlite — компактная копия базы, открывается в DB Browser',
    'dataexp.livelogs_sub': 'live_log_sessions.csv + live_log_entries.csv (опрос по времени)',
    'dataexp.exporting': 'Экспорт: {stage}...',
    'dataexp.share_btn': 'Поделиться',
    'dataexp.save_btn': 'Сохранить в Downloads',
    'dataexp.hu_note': 'Файл появится в системной папке Downloads. Откройте '
        'его штатным проводником машины и скопируйте на флешку.',
    'dataexp.pick_title': 'Что включить ({n} из 5)',
    // Страница данных — имена категорий (+204): счётчики хранилища
    // и список экспорта читают их вместо литералов в коде.
    'datamgmt.cat.trips': 'Поездки',
    'datamgmt.cat.snapshots': 'Снимки',
    'datamgmt.cat.raw_samples': 'Сырые замеры',
    'datamgmt.cat.hal_samples': 'Замеры HAL',
    'datamgmt.cat.sweep_runs': 'Запуски сканирования',
    'datamgmt.cat.sweep_results': 'Результаты сканирования',
    'datamgmt.cat.livelog_sessions': 'Сессии журнала опроса',
    'dataexp.cleanup_warn': 'Удаление данных безвозвратно. Перед очисткой '
        'рекомендуем сделать экспорт.',
    'dataexp.clear_samples': 'Очистить сырые замеры',
    'dataexp.clear_samples_sub': 'Удалить все детальные замеры (история DID)',
    'dataexp.clear_samples_q': 'Удалить все сырые замеры?',
    'dataexp.clear_samples_desc': 'Поездки и снимки сохранятся, но детальные замеры будут утеряны. Это '
        'самая объёмная таблица.',
    'dataexp.n_samples_deleted': 'Удалено замеров: {n}',
    'dataexp.clear_snapshots': 'Очистить снимки',
    'dataexp.clear_snapshots_sub': 'Очистит долговременные графики (Тренды)',
    'dataexp.clear_snapshots_q': 'Удалить все снимки?',
    'dataexp.clear_snapshots_desc': 'Графики Трендов (сутки / неделя / месяц / год / всё) будут пустыми. Данные '
        'начнут накапливаться заново через 2-10 минут.',
    'dataexp.n_snapshots_deleted': 'Удалено снимков: {n}',
    // Ротация замеров HAL + ручная очистка (+205).
    'dataexp.db_size': 'Размер базы',
    'dataexp.db_sub': 'Самый старый замер: {oldest} · последняя чистка: {clean}',
    'dataexp.hal_retention': 'Хранение замеров HAL',
    'dataexp.hal_retention_desc':
        'Замеры старше окна удаляются автоматически при запуске и раз '
        'в сутки. Детальные графики старых поездок пропадут. Поездки, '
        'зарядки и паспорт батареи остаются. В облако замеры HAL не '
        'выгружаются.',
    'dataexp.retention.unlimited': 'Без ограничения',
    'dataexp.retention.days90': '90 суток',
    'dataexp.retention.days30': '30 суток',
    'dataexp.retention.days7': '7 суток',
    'dataexp.clear_hal': 'Очистить замеры HAL',
    'dataexp.clear_hal_sub': 'Самая объёмная таблица; из неё строятся '
        'детальные графики поездок',
    'dataexp.clear_hal_q': 'Удалить все замеры HAL?',
    'dataexp.clear_hal_desc': 'Детальные графики поездок на этом устройстве '
        'будут утеряны. В облако замеры HAL не выгружаются.',
    'dataexp.n_hal_deleted': 'Удалено замеров HAL: {n}',
    'dataexp.clear_trips': 'Очистить все поездки',
    'dataexp.clear_trips_sub': 'Удаляет поездки и связанные с ними замеры',
    'dataexp.clear_trips_q': 'Удалить все поездки и замеры?',
    'dataexp.clear_trips_desc': 'История поездок и все замеры в них будут утеряны. Снимки останутся.',
    'dataexp.trips_samples_deleted': 'Удалено поездок: {t}, замеров: {s}',
    'dataexp.clear_sweeps': 'Очистить результаты сканирований',
    'dataexp.clear_sweeps_sub': 'Удалит журналы всех DID-сканирований',
    'dataexp.clear_sweeps_q': 'Удалить все результаты сканирований?',
    'dataexp.clear_sweeps_desc': 'История DID-сканирований в машине будет утеряна. Полезно, если '
        'результаты занимают много места.',
    'dataexp.runs_results_deleted': 'Удалено запусков: {r}, результатов: {s}',
    'dataexp.clear_livelogs': 'Очистить сессии журнала опроса',
    'dataexp.clear_livelogs_sub': 'Удалит все записи опроса по времени',
    'dataexp.clear_livelogs_q': 'Удалить все сессии журнала опроса?',
    'dataexp.clear_livelogs_desc': 'История опроса по времени будет утеряна. Перед очисткой рекомендуем '
        'экспортировать данные.',
    'dataexp.sessions_entries_deleted': 'Удалено сессий: {a}, записей: {b}',
    'dataexp.saved_fmt': 'Сохранено ({size}): {summary}\nПуть: {path}',
    'dataexp.shared_fmt': 'Поделено ({size}): {summary}',
    'dataexp.share_cancelled_fmt':
        'Архив создан ({size}): {summary}. Поделиться отменено.',
    'dataexp.error_fmt': 'Ошибка: {e}',
    'dataexp.export_failed_fmt': 'Экспорт не удался: {e}',
    'common.delete': 'Удалить',

    // ── восстановление из архива (v0.1.81+180) ──
    'dataimp.rep_title': 'Отчёт о восстановлении',
    'dataimp.rep_full': 'Всё, что обещал манифест, на месте',
    'dataimp.rep_short': 'Часть таблиц вернулась не полностью — пары чисел '
        'ниже',
    'dataimp.rep_onesided': 'Манифест не прочитался, поэтому известно только '
        'восстановленное',
    'dataimp.rep_unknown': 'неизвестно',
    'dataimp.rep_dismiss': 'Понятно',
    'dataimp.sec_restore': 'ВОССТАНОВЛЕНИЕ ИЗ АРХИВА',
    'dataimp.step1': '1. В проводнике машины выберите архив, нажмите '
        '«Поделиться» и укажите BZ Companion.',
    'dataimp.step2': '2. Вернитесь сюда. Сверху появится полоса «Принят '
        'архив» — нажмите «Восстановить».',
    'dataimp.step3': '3. Нажмите «Закрыть приложение». База подменяется при '
        'следующем запуске процесса, поэтому до закрытия вы видите прежние '
        'данные.',
    'dataimp.phone_note': 'На телефоне откройте «Не получилось?» ниже и '
        'отдайте архив кнопкой «Выбрать файл самому». После «Восстановить» '
        'нажмите «Закрыть приложение» — база подменяется при следующем '
        'запуске процесса.',
    'dataimp.help_title': 'Не получилось?',
    'dataimp.uid_hint': 'После переустановки идентификатор приложения '
        'меняется, и файлы прежней установки прочитать нельзя. Отдавайте '
        'архив через «Поделиться», а не ищите его в хранилище.',
    'dataimp.find_btn': 'Найти архив',
    'dataimp.looking': 'Ищу…',
    'dataimp.found_fmt': 'Архив: {size}, выгружен {at}, схема {schema}\n'
        '{summary}',
    'dataimp.with_settings_fmt': 'Восстановить и настройки ({n})',
    'dataimp.no_settings': 'В этом архиве настроек нет',
    'dataimp.restore_btn': 'Восстановить',
    'dataimp.confirm_q': 'Заменить все локальные данные?',
    'dataimp.confirm_desc': 'Всё, что сейчас хранится на устройстве, '
        'заменяется содержимым архива ({summary}). Замена произойдёт при '
        'следующем запуске приложения. Привязка устройства и учёт облака '
        'не восстанавливаются.',
    'dataimp.staged': 'Запланировано. Закройте приложение для применения.',
    'dataimp.stage_failed_fmt': 'Не удалось запланировать: {e}',
    'dataimp.pending_title': 'Восстановление запланировано',
    'dataimp.pending_sub': 'Применится при следующем запуске.',
    'dataimp.cancel': 'Отменить',
    'dataimp.close_btn': 'Закрыть приложение',
    'dataimp.close_note': 'Просто открыть заново недостаточно: процесс здесь живёт дольше окна, а обмен происходит при старте процесса. Эта кнопка снимает его наверняка.',
    'dataimp.bad_fmt': 'Архив не годен: {code} ({detail})',
    'dataimp.pick_btn': 'Выбрать файл самому',
    'dataimp.cand_denied': 'нет доступа (написан прежней установкой)',
    'dataimp.cand_bad': 'не читается',
    'dataimp.denied_hint': 'Удаление меняет идентификатор приложения, и файлы '
        'от прежней установки перестают открываться. Нажмите «Выбрать файл '
        'самому» и укажите архив — этот доступ от идентификатора не зависит.',
    'dataimp.probe_btn': 'Проба хранилища',
    'dataimp.staged_here': 'Принят архив — {size}. Он в списке ниже, нажмите «Восстановить».',
    'dataimp.trace_title': 'Журнал приёма и восстановления ({n} строк)',
    'dataimp.trace_empty': 'Строк пока нет — с этой установки ничего не принимали и не восстанавливали.',
    'dataimp.bad_truncated': 'Архив передан не целиком — конца zip нет. '
        'Скопируйте файл заново и отдайте ещё раз.',
    'dataimp.bad_denied': 'К этому файлу нет доступа: его написала прежняя '
        'установка. Нажмите «Выбрать файл самому».',
    'dataimp.bad_notfound': 'Архив не найден. Сделайте экспорт или укажите '
        'файл сами.',
    'dataimp.bad_cancelled': 'Файл не выбран.',
    'dataimp.bad_stage': 'Файл не удалось принять. Попробуйте отдать его '
        'из проводника через «Поделиться».',
    'dataexp.write_warn_fmt': 'Записанный файл не прошёл самопроверку: '
        '{detail}',

    // ── polling diagnostics ──
    'polld.title': 'Диагностика опроса',
    'polld.ok_reads': 'успешных чтений',
    'polld.getter_calls': 'вызовов геттера',
    'polld.getter_nulls': 'null от геттера',
    'polld.null_rate': 'доля null',
    'polld.current_gap': 'текущий разрыв',
    'polld.max_gap': 'макс. разрыв',
    'polld.reset': 'Сбросить счётчики',
    'polld.how_to': 'Как это читать:\n'
        '\u2022 Если max gap держится ниже ~3000 ms, причина мерцаний — '
        '2-секундный stale-gate на packCurrentA: одного неудачного цикла '
        'достаточно.\n'
        '\u2022 Если max gap уходит в 10000+ ms — транспорт реально '
        'стопорится (стопор 790-цепочки или потеря BLE под burst-нагрузкой).\n'
        '\u2022 null rate отражает то, что видел UI, а не то, что пришло по '
        'проводу — высокий rate при низком max gap значит, что UI опрашивает '
        'быстрее, чем цикл наполняет кэш.',

    // ── research tools (Advanced) ──
    'raw.title': 'Raw Data',
    'raw.ecu_modules': 'МОДУЛИ ECU',
    'raw.dids_live': '{n} DIDs · live',
    'raw.no_data': 'Нет данных. Polling ещё не достиг этого ECU,\nили он не отвечает.',
    'raw.diag_hdr': 'ДИАГНОСТИКА',
    'raw.diag_can_run':
        'Запустить DID sweep для захвата raw-ответов на анализ. Доступно на парковке.',
    'raw.diag_locked':
        'Заблокировано в движении. Diagnostics sweep насыщает BLE на несколько минут — включите парковку (gear = P).',
    'raw.run_sweep': 'Запустить sweep',
    'raw.coming_soon':
        'UI диагностики появится в следующем релизе. Пока используйте bz5_scanner CLI на Mac.',
    'raw.ecu_bms_master': 'ячейки, SOC, статистика пака',
    'raw.ecu_vcu': 'передача, одометр, парковка',
    'raw.ecu_pdu': 'номиналы пака + температуры PDU',
    'raw.ecu_obc': 'бортовое зарядное',
    'raw.ecu_slave': 'суб-пак',
    'ecux.title': 'Все ECU (30)',

    // ── sweep / live log (Advanced) ──
    'sw.prev_runs': 'Предыдущие sweep-запуски',
    'sw.in_progress': 'Sweep выполняется',
    'sw.eta_fmt': 'ETA {t}',
    'sw.current_did': 'ТЕКУЩИЙ DID',
    'sw.cancel': 'Отменить sweep',
    'sw.connect_hint': 'Подключитесь к ELM327 через Настройки → ELM327 BLE adapter.',
    'sw.busy_livelog': 'Сейчас выполняется Live Log',
    'sw.busy_dtc': 'Сейчас выполняется DTC-скан',
    'sw.busy_sweep': 'Сейчас выполняется DID Sweep',
    'sw.busy_note': 'Sweep станет доступен после завершения другой операции.',
    'sw.complete': 'Sweep завершён',
    'sw.run_n': 'Запуск #{n}',
    'sw.open': 'Открыть',
    'sw.car_state': 'Состояние машины (опц.)',
    'sw.notes': 'Заметки (опц.)',
    'sw.start_custom': 'Запустить custom sweep',
    'sw.confirm_note': 'Обычный polling будет приостановлен на время sweep. '
        'Экран не погаснет. Можно отменить в любой момент.',
    'sw.tx_list_invalid': 'Укажите один или несколько TX: по 3 hex-цифры, 700..7FF',
    'sw.tx_list': 'TX ECU (hex, через запятую)',
    'sw.rx_auto': 'RX = TX + 8 для каждого ECU; опрашиваются по очереди',
    'sw.queue_fmt': 'ECU {i} из {n}: {tx}',
    'sw.runs_fmt': 'Запуски #{a} .. #{b}',
    'sw.bad_range': 'Некорректный диапазон DID',
    'sw.start_failed': 'Не удалось запустить sweep',
    'll.prev_sessions': 'Предыдущие live-log сессии',
    'll.busy_note': '{r}. Live Log станет доступен после завершения другой операции.',
    'll.busy_atrv': 'Идёт режим «только ATRV»',
    'll.atrv_only_start': 'Только ATRV (без UDS, раз в 5 с)',
    'll.atrv_only_stop': 'Стоп ATRV · {n} отсчётов · {v} В',
    'll.complete': 'Live log завершён',
    'll.session_n': 'Сессия #{n}',
    'll.dids_hdr': 'DIDs для опроса (до 7)',
    'll.cycle_note': 'Один цикл = один запрос к каждому DID подряд. С 5 DIDs '
        'цикл ~1.2 сек (~0.8 Hz общая частота). Записи в БД stream-ом — '
        'отмена не потеряет данные.',
    'll.add_did': 'Добавить DID ({n}/{m})',
    'll.annotations': 'Аннотации',
    'll.car_state': 'Состояние машины',
    'll.fill_all': 'Заполните все поля: TX, RX (3+ hex), DID (1-4 hex, padded автоматически).',
    'll.recording': 'ЗАПИСЬ — цикл {n}',
    'll.latest': 'ПОСЛЕДНИЕ ЗНАЧЕНИЯ',
    'll.no_data_yet': '(данных пока нет)',
    'll.start': 'Запустить Live Log',
    'll.start_failed': 'Не удалось запустить live-log',
    'sw.history': 'История sweep',
    'sw.no_runs': 'Sweep-запусков пока нет',
    'sw.no_runs_hint': 'Запустите sweep из Настройки → DID Sweep '
        'или из Raw Data → Run sweep на головном устройстве.',
    'sw.share_run': 'Поделиться запуском',
    'sw.save_downloads': 'Сохранить в Downloads',
    'sw.no_match': 'Нет результатов по фильтру',
    'sw.range_fmt': 'Диапазон: 0x{a} .. 0x{b} ({n} DIDs)',
    'sw.valid_fmt': '{v} валидных · {e} без ответа или ошибка',
    'sw.car_state_fmt': 'Состояние машины: {s}',
    'sw.notes_fmt': 'Заметки: {s}',
    'sw.error_fmt': 'Ошибка: {e}',
    'sw.saved_fmt': 'Сохранено: {p}',
    'sw.export_failed_fmt': 'Экспорт не удался: {e}',
    'll.history': 'История Live Log',
    'll.no_sessions': 'Live-log сессий пока нет',
    'll.no_sessions_hint': 'Запустите сессию из Настройки → Live Log.',
    'll.share_session': 'Поделиться сессией',
    'll.cycles_entries_fmt': '{c} циклов · {e} записей',
    'll.no_entries': 'Нет записей',
    'hist.temp_range': 'ДИАПАЗОН ТЕМП',
    'hist.soc_over_time': 'SOC во времени',
    'hist.collecting': 'Накопление данных...',
    'hist.battery_temp': 'Температура батареи',
    'hist.pack_voltage': 'Напряжение пака',

    // v0.2.44+243: мощность пака на зарядке — то, что идёт в батарею, а не
    // отдача зарядного: на включённой машине часть берут её потребители
    // (экспорт 30.11: зарядное около 3 кВт, в пак +1.5…2.0 кВт).
    'chg.power_hdr': 'МОЩНОСТЬ В БАТАРЕЮ',
    // v0.2.17+216: абзац про шум квантования и три типа зарядки — инженерный
    // текст в 13 dp; на голове мощность появляется за 20 с дебаунса, строка
    // живёт секунды и говорит не о том. Теперь по-водительски.
    'chg.calc_note': 'определяем мощность…',
    // v0.2.15+214: было «окно до 10 минут» при константе 5 — текст и код
    // разошлись. И укорочено: на 13 dp прежняя формулировка обрезалась
    // многоточием из +213 ровно на числе («окно до 10…» на фото), то есть
    // единственное важное в ней до экрана не доходило.
    'chg.power_formula': 'напряжение × ток батареи',
    // v0.2.17+216: фаза по-водительски. «CC»/«CV» водителю ничего не
    // говорят; ему нужно знать, идёт ли зарядка полной мощностью или уже
    // сбавляет.
    'chg.analyzing': 'определяем…',
    'chg.cv_phase': 'Дозаряд · мощность снижается',
    'chg.almost_done': 'Почти готово',
    'chg.phase': 'ФАЗА',
    'chg.gain_since': '+{n}% с подключения',
    'chg.eta100': 'ДО 100%',
    // v0.2.17+216: время считается по мощности, накопления данных нет.
    'chg.eta_wait': 'ждём мощность и уровень заряда',
    'chg.eta_note': 'по текущей мощности · к концу медленнее',
    // Единицы латиницей, как везде в приложении (kW, V, A, mV).
    'chg.batt_v': 'батарея {v} V',
    'chg.batt_va': 'батарея {v} V · {a} A',
    // v0.2.44+243: потребители машины на зарядке (12 В — живое, климат —
    // до подключения).
    'chg.car_load': 'машина потребляет ~{kw} kW',
    'chg.car_load_12v': 'машина потребляет ~{kw} kW (12 В)',
    'chg.kw_into_batt': '{kw} kW в батарею',
    'chg.batt_v_none': 'батарея —',
    'chg.collecting': 'накопление… ({n} сэмплов)',
    'chg.power': 'МОЩНОСТЬ В БАТАРЕЮ',
    'chg.kw_vs_min': 'kW по минутам',
    'chg.mv_vs_min_spread': 'mV по мин · разброс {s} mV',
    'chg.mv_vs_min': 'mV по мин',
    'chg.bat_temp': 'ТЕМП БАТАРЕИ',
    'chg.c_vs_min_now': '°C по мин · сейчас {t} °C',
    'chg.c_vs_min': '°C по мин',
    'chg.charged': 'ЗАРЯЖЕНО',
    'chg.stored': 'ЗАПАСЕНО',
    'chg.stored_hint': 'за стоянку · оценка BMS',
    'chg.soc_gain': 'ПРИРОСТ SOC',
    'chg.since_plugin': 'с момента подключения',
    // v0.2.14+213: строки редизайна экрана зарядки.
    'chg.cc_phase': 'Полная мощность',
    // v0.2.15+214: ставится вместо строки формулы, когда ток пака
    // УДЕРЖИВАЕТСЯ (сигнал событийный, разрывы в минуты — норма).
    'chg.current_held': 'данные тока {n} мин назад',
    'chg.charge_hdr': 'ЗАРЯД',
    'chg.soc_start': 'старт {n} %',
    'chg.soc_target': 'цель 100 %',
    'chg.collecting_sub': 'сбор данных · {n} из 2 сэмплов',
    // v0.2.13+212: ставится вместо «с момента подключения», когда якорь
    // сессии не совпал с втычкой (приложение поднялось или перезапустилось
    // уже на зарядке). Цифры настоящие, а вот их начало — нет.
    'chg.since_app_launch': 'с запуска приложения',
    // v0.1.29+94: per-module UDS charge logger
    'chg.log.idle': 'Лог модулей на заряде',
    'chg.log.active': 'Лог модулей — ИДЁТ ЗАПИСЬ',
    'chg.log.hint': 'Запусти ДО подключения зарядки (поймает исходный уровень и старт '
        'тока)',
    'chg.log.stats': '{rows} строк · ~{pass}с на проход модулей',
    'chg.log.start': 'Старт лога',
    'chg.log.stop': 'Стоп лога',
    'chg.session': 'СЕССИЯ',
    'chg.session_sub': 'на текущей зарядке',
    'chg.counter_hdr': 'СЧЁТЧИК 0B00',
    'chg.imax_hdr': 'ЛИМИТ ТОКА',
    'chg.lt1min': '<1 мин',
    'chg.eta_m': '~{m} мин',
    'chg.dur_m': '{m} мин',
    'chg.dur_hm': '{h}ч {m}м',
    'chg.banner': 'Зарядка • {detail}',
    'chg.starting': 'запуск…',
    // v0.2.37+236: этапы без тока (таблица Друга 3, 21.11).
    'chg.stage_idle': 'Подключено, зарядка не идёт',
    'chg.stage_wait': 'Согласование',
    'chg.stage_done': 'Закончена',
    'chg.session_title': 'Сессия зарядки',
    'chg.session_ended': 'Зарядка завершена',
    // ── v0.1.29+100: экран Статус (провайдер car_status) ──
    'status.title': 'Статус',
    'status.subtitle': 'Состояние авто и ТО',
    'status.refresh': 'Обновить',
    'status.platform.header': 'Платформа',
    'status.platform.engine': 'Движок',
    'status.platform.auto': 'определена автоматически',
    'status.platform.override': 'ручной выбор',
    'status.platform.unknown': 'Неизвестная DiLink',
    'status.loading': 'Загрузка…',
    'status.unavailable': 'Данные сервиса недоступны',
    'status.unavailable_sub':
        'Провайдер статуса автомобиля не прочитан на этом устройстве.',
    'status.health.ok': 'Нет ошибок',
    'status.health.ok_sub': 'активных неисправностей нет',
    'status.health.fault': 'Есть неисправности',
    'status.health.fault_sub': 'активных неисправностей: {n}',
    'status.health.known_sub': 'известных неисправностей: {n}',
    'status.issue.mark': 'Известная',
    'status.issue.unmark': 'Снять отметку',
    'status.issue.code': 'Код {id}',
    'status.health.codes': 'Машина сообщает',
    'status.health.codes_sub': 'названия кодов этой модели пока неизвестны',
    'status.issue.seen': 'замечено {time}',
    'status.notices': 'Сообщения',
    'status.health.unknown': 'Статус неизвестен',
    'status.health.unknown_sub': 'нет сигнала о состоянии',
    'status.service.header': 'ТО (обслуживание)',
    'status.service.remaining': 'до следующего ТО',
    'status.service.remaining_unknown': 'для оценки нужен одометр',
    'status.service.overdue': 'ТО просрочено',
    'status.service.threshold_unknown': 'машина не сообщила пробег ТО',
    'status.service.threshold': 'порог ТО',
    'status.service.odometer': 'одометр',
    'status.entry.title': 'Состояние авто',
    'status.entry.overdue': 'ТО просрочено на {km} км',
    'status.entry.to_service': 'до ТО {km} км',
    'status.unit.km': 'км',
  };
}

/// v0.2.3+202: строка о том, чего не хватает для собственной оценки
/// состояния батареи.
///
/// Показывается на месте подписи «оценка: N назад», когда своей оценки
/// нет, — и тогда в самой ячейке стоит число машины. Владелец должен
/// видеть не пустоту, а условие: сколько нужно и сколько было в
/// последний раз.
///
/// Живёт здесь, а не в каждом из трёх экранов, потому что это
/// локализованная строка с числом. Три копии такой строки разойдутся
/// молча — расхождение видно только глазами и только на устройстве.
///
/// [minDeltaSocPct] — требуемый охват, берётся у сервиса, а не пишется
/// числом, чтобы порог и объяснение не могли разойтись.
/// [lastDeltaSocPct] — охват последней отбракованной записи, или null,
/// если отбраковывать было нечего.
String sohMissingReasonText({
  required double minDeltaSocPct,
  double? lastDeltaSocPct,
}) {
  final min = minDeltaSocPct.toStringAsFixed(0);
  if (lastDeltaSocPct == null) {
    return S.of('soh.need_wider').replaceFirst('{min}', min);
  }
  return S
      .of('soh.need_wider_last')
      .replaceFirst('{min}', min)
      .replaceFirst('{last}', lastDeltaSocPct.toStringAsFixed(0));
}
