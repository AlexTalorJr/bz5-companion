#!/usr/bin/env python3
"""Мутационная проверка гейтов regress_plus35.py.

ЗАЧЕМ ЭТОТ ИНСТРУМЕНТ СУЩЕСТВУЕТ. Зелёный гейт не значит ничего, пока
не показано, что он умеет краснеть. За окно №8 эта проверка поймала три
вещи, которых не видел никто другой: гейт, проходивший на пустом месте
(вакуумный), гейт, ронявший ВЕСЬ прогон исключением через `.index()`, и
пять гейтов, читавших собственные пояснения вместо кода. Ни один из
трёх не отличался от исправного, пока предмет проверки стоял на месте.

Правило, которое инструмент реализует: **каждый гейт обязан упасть от
отката своего предмета — и упасть именно он**.

ПОЧЕМУ ОН ЛЕЖИТ В РЕПОЗИТОРИИ, А НЕ В ПЕСОЧНИЦЕ. Первая редакция жила
в `/home/claude/mutate.py` и умерла вместе с окном №8 — 39 мутаций,
покрывавших эры BF–BK, пришлось восстанавливать с нуля по телам гейтов
(7206 строк). Дыра в передаче стоила дороже самого инструмента: без
него нельзя выполнить правило выше, а именно оно и держит качество
харнесса. Больше он из репозитория не уходит.

ДВА ПРЕДОХРАНИТЕЛЯ, И ОБА ВЫСТРЕЛИЛИ В ОКНЕ №8.

  1. **Анкер обязан встречаться РОВНО ОДИН РАЗ.** Иначе `str.replace`
     молча правит несколько мест, мутация оказывается шире задуманной,
     и красный гейт ничего не доказывает — он мог упасть от чужой
     правки. Ноль вхождений хуже вдвое: правка не применяется вообще,
     гейт остаётся зелёным, и это читается как «гейт слепой», хотя
     слепа была мутация. Оба случая → `SETUP-FAIL`, а не `FAIL`.

  2. **Падение прогона целиком — это CRASH, а не FAIL.** Гейт, роняющий
     `regress_plus35.py` исключением, не даёт НИ ОДНОЙ строки отчёта, и
     снаружи это выглядит точно как «предмет удалён, гейт покраснел».
     Разница принципиальная: в первом случае сломан инструмент, во
     втором он сработал. Именно так в +170 нашёлся гейт с `.index()`.

Мутации намеренно НЕ обязаны оставлять код компилируемым: копия живёт
в /tmp секунды, и её читает только текстовый харнесс. Обязаны они
другое — откатывать ПРЕДМЕТ гейта, а не косметику вокруг него. Правка
пробела сломала бы совпадение подстроки и дала бы зелёный отчёт о
красном гейте, ничего не проверив: это доказывает хрупкость проверки,
а не её зоркость.

Запуск из корня репозитория:
    python3 tools/mutate_gates.py            # все мутации
    python3 tools/mutate_gates.py BH BI      # только эры BH и BI
    python3 tools/mutate_gates.py BL3        # одна мутация

Код возврата 0 — все мутации подтвердились, 1 — есть подтверждённо
слепой гейт, SETUP-FAIL или CRASH.
"""
import pathlib
import shutil
import subprocess
import sys
import tempfile

ROOT = pathlib.Path('.').resolve()

KT = 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/'
AS_ = KT + 'AutostartService.kt'
BR = KT + 'BootReceiver.kt'
MK = KT + 'AutostartMarker.kt'
PF = KT + 'AutostartPrefs.kt'
MA = KT + 'MainActivity.kt'
AI = KT + 'ApkInstall.kt'
FP = KT + 'ApkFileProvider.kt'
MF = 'android/app/src/main/AndroidManifest.xml'
BY = '.github/workflows/build.yml'
ES = 'lib/services/export_service.dart'
AG = 'lib/widgets/atlas_grid.dart'
DP = 'lib/widgets/driver_panels.dart'
SC = 'lib/screens/install_update.dart'
ST = 'lib/screens/settings.dart'
L10 = 'lib/l10n/strings.dart'
CW = 'lib/screens/wide/charging_view_wide.dart'
ARM = 'lib/services/autostart_arm.dart'
A1 = 'tools/atlas_a1_check.py'
DD = 'lib/services/diag_dump_file.dart'
CH = 'lib/services/apk_install_channel.dart'
IS_ = 'lib/services/import_service.dart'
MN = 'lib/main.dart'
DM = 'lib/screens/data_management.dart'
HO = KT + 'hal/HalOut.kt'
HW = KT + 'hal/HalStreamOwner.kt'
DS = KT + 'hal/DecodedStreamSink.kt'
NP = KT + 'BydNativePlugin.kt'
DB = 'lib/data/database.dart'
HT = 'lib/services/hal_telemetry_service.dart'
BJ = 'lib/services/hal_bg_journal.dart'
TAG = 'lib/services/trip_aggregates.dart'
BTB = 'lib/services/bg_trip_builder.dart'
CONN = 'lib/services/connection.dart'
FHO = ('android/app/src/main/kotlin/com/bz5companion/bz5_companion/'
       'FlutterHalOut.kt')
UU = 'lib/data/uuid_v7.dart'
DBL = 'tools/dart_balance.py'
CS = 'lib/services/cloud_sync_service.dart'
BNP = ('android/app/src/main/kotlin/com/bz5companion/bz5_companion/'
       'BydNativePlugin.kt')
CP = 'lib/services/cell_pair.dart'
PH = 'lib/services/power_history_service.dart'
DVT = 'lib/screens/driver_view_tall.dart'
DVW = 'lib/screens/wide/driver_view_wide.dart'
BC = 'lib/widgets/band_card.dart'
SPS = 'lib/services/speed_profile_service.dart'
SPU = 'lib/screens/speed_profile.dart'
TST = 'test/speed_profile_engine_test.dart'
EXP = 'lib/widgets/atlas_export.dart'
ATW = 'lib/screens/wide/atlas_wide.dart'
DW = 'lib/screens/wide/dashboard_wide.dart'
TAB = ('android/app/src/main/kotlin/com/bz5companion/bz5_companion'
       '/hal/TelemetryDecoderTable.kt')
DSH = 'lib/screens/dashboard.dart'
HM = 'lib/screens/home.dart'
HUS = 'lib/screens/wide/head_unit_scaffold.dart'
CDO = ('android/app/src/main/kotlin/com/bz5companion/'
       'bz5_companion/hal/CompanionDecoderOverrides.kt')
CB = 'lib/widgets/charging_banner.dart'
SR = 'lib/services/soc_resolver.dart'
HTS = 'lib/services/hal_telemetry_service.dart'
RSP = 'lib/widgets/responsive.dart'
ST_ = 'lib/screens/status.dart'
DVT = 'lib/screens/driver_view_tall.dart'
OVR = ('android/app/src/main/kotlin/com/bz5companion/bz5_companion'
       '/hal/CompanionDecoderOverrides.kt')

# (гейт, файл, анкер, замена, что откатывает)
#
# Замена откатывает ПРЕДМЕТ гейта. Где предмет — отсутствие чего-то
# (BF1 «нет фонового startActivity», BJ5 «ложного обоснования нет»),
# мутация это что-то возвращает; где предмет — наличие, убирает.
MUTATIONS = [
    # ─── эра BF (+169) «Автостарт, шаг 1» ───────────────────────────
    ('BF1', AS_,
     '            stopSelf()',
     '            startActivity(Intent(this, MainActivity::class.java))\n'
     '            stopSelf()',
     'вернуть фоновый запуск активити, который BAL режет молча'),
    ('BF2', AS_,
     '"resurrected: headless flags=$flags · ${ident()}"',
     '"resurrected: launch=attempted-no-throw · ${ident()}"',
     'вернуть маркеру ложное утверждение о попытке запуска'),
    # v0.1.83+182: дизъюнкция путей наверх переехала в поле lastHeadless
    # (надпись обновляется позже, чем startForeground), поэтому анкер
    # мутации переехал за ней. Предмет тот же — мост не должен потерять
    # различитель «поднялся сам».
    ('BF3', AS_,
     'lastHeadless = resurrected || bridged',
     'lastHeadless = resurrected',
     'отрезать путь моста от нотификации'),
    ('BF4', AS_,
     'buildNotification(headless: Boolean = false)',
     'buildNotification(resurrected: Boolean = false)',
     'вернуть имя признака, описывавшее один путь из двух'),
    ('BF5', MK,
     'getPackageInfo(context.packageName, 0).versionName',
     'packageName.let { null }',
     'снять чтение versionName — строки станут не привязаны к сборке'),

    # ─── эра BG (+170) «Маркер доезжает» ────────────────────────────
    ('BG1', MK,
     'File(context.filesDir, FILE_NAME).appendText(text)',
     'File("/sdcard/Download/$FILE_NAME").appendText(text)',
     'убрать вторую ступень записи — журнал снова в одном мёртвом месте'),
    ('BG2', ES,
     "ArchiveFile('autostart_marker.txt'",
     "ArchiveFile('autostart_marker_off.txt'",
     'разорвать пару имён — приватная копия не доедет экспортом'),
    ('BG3', AG,
     'Icon(Icons.star,\n                    size: m.starSize,',
     'Icon(Icons.circle,\n                    size: m.starSize,',
     'убрать звезду покрытия из клетки атласа'),
    ('BG4', DP,
     '    return FittedBox(',
     '    return Column(  // FittedBox снят\n    if (false) FittedBox(',
     'снять масштабирование ячейки — подпись поедет на разделитель'),

    # ─── эра BH (+171) «Мост автозапуска» ───────────────────────────
    ('BH1', MF,
     'android:name=".BootReceiver"',
     'android:name=".BootReceiverOff"',
     'убрать объявление ресивера из манифеста'),
    ('BH2', BR,
     '            raiseService(context, action)',
     '            scheduleBridge(context, action)',
     'сломать двухступенчатость: alarm-ветка больше не поднимает сервис'),
    ('BH3', AS_,
     '"bridged: $ACTION_BRIDGE',
     '"armed: $ACTION_BRIDGE',
     'сделать подъём мостом неотличимым от открытого владельцем'),
    ('BH4', BR,
     'result=NOT_ARMED',
     'result=IDLE',
     'снять след отказа по флагу взвода'),
    ('BH5', AS_,
     'private fun marker(line: String) = AutostartMarker.write(this, line)',
     'private fun marker(line: String) =\n'
     '        java.io.File(filesDir, "svc.txt").appendText(line)',
     'вернуть сервису свою лестницу записи — журнал раздваивается'),
    ('BH6', AS_,
     'marker("born: ${ident()} build=${appVersion()}")',
     'marker("born: up=${android.os.SystemClock.uptimeMillis()}'
     ' ${ident()} build=${appVersion()}")',
     'вернуть дубль пары up/el в строку born'),
    ('BH7', BR,
     'exact=${if (exact) "yes" else "no"}',
     'exact=yes',
     'сделать потерю точного будильника молчаливой'),
    ('BH8', MF,
     '    <uses-permission android:name='
     '"android.permission.RECEIVE_BOOT_COMPLETED" />',
     '    <!-- proven wall on this firmware -->\n'
     '    <uses-permission android:name='
     '"android.permission.RECEIVE_BOOT_COMPLETED" />',
     'вернуть в манифест снятое утверждение про стену boot-пути'),

    # ─── эра BI (+172) «Путь установки» ─────────────────────────────
    ('BI1', MF,
     'android:grantUriPermissions="true"',
     'android:grantUriPermissions="false"',
     'снять грант URI — установщик не сможет прочитать файл'),
    ('BI2', MF,
     '<package android:name="com.android.permissioncontroller" />',
     '<package android:name="com.android.permissioncontroller.off" />',
     'выбить запись видимости — проба соврёт в опасную сторону'),
    ('BI3', AI,
     'out["staged_bytes"] = if (staged.exists()) staged.length() else 0L',
     'out["staged_bytes"] = if (staged.exists()) staged.length() else 0L\n'
     '        context.startActivity(Intent(Intent.ACTION_VIEW))',
     'дать пробе побочное действие'),
    ('BI4', AI,
     'Intent.ACTION_VIEW, Intent.ACTION_INSTALL_PACKAGE',
     'Intent.ACTION_VIEW',
     'оставить одну попытку установки вместо двух'),
    ('BI5', FP,
     'values: ContentValues?): Uri? = null',
     'values: ContentValues?): Uri? = uri',
     'сделать провайдер записываемым'),
    ('BI6', SC,
     '    context.watch<LocaleService>();',
     '    // подписка на LocaleService снята',
     'снять подписку на смену языка (правило X4)'),
    ('BI7', L10,
     "'install.exported': 'Written to',",
     "'install.exported_gone': 'Written to',",
     'выбить ключ из английской карты — паритет l10n нарушен'),
    ('BI8', MA,
     '"ok" to false, "error" to "pick already in flight"',
     '"ok" to false, "error" to "busy"',
     'снять защиту от двух параллельных выборов файла'),

    # ─── эра BJ (+173) «Выключатель и правки по ревизии» ────────────
    ('BJ1', ST,
     'onChanged: _setAutostart',
     'onChanged: null',
     'сделать выключатель автозапуска недостижимым'),
    ('BJ2', PF,
     '                .putBoolean(KEY_OPT_OUT, !armed)',
     '',
     'перестать запоминать отказ — следующий запуск взведёт поверх'),
    # v0.1.83+182: сбор за тумблером появился, и прежняя надпись «сбор
    # начнётся при открытии» стала отрицанием работы, которая идёт.
    # Предмет гейта тот же — надпись обязана описывать измеренное
    # состояние; мутация возвращает ей обещание вместо измерения.
    ('BJ3', AS_,
     '    private fun collectingText(): String {',
     '    private fun collectingTextUnused(): String {',
     'убрать измерение состояния сбора — надписи снова нечем быть '
     'честной'),
    ('BJ4', MK,
     '        if (!pubDead) {',
     '        if (true) {',
     'вернуть обречённое обращение к мёртвому пути на каждую строку'),
    ('BJ5', FP,
     ' * ПОПРАВКА v0.1.74+173.',
     ' * Проверить наличие androidx.core в classpath нечем.',
     'вернуть ложное обоснование своего провайдера'),
    ('BJ6', ST,
     '    // иначе он покажет состояние, которого нет.\n'
     '    final st = await AutostartArm.state();',
     '    // иначе он покажет состояние, которого нет.\n'
     '    final st = v ? AutostartState.on : AutostartState.offByOwner;',
     'заставить переключатель верить своему намерению'),

    # ─── эра BK (+174) «Четыре долга по полю 29.07» ─────────────────
    ('BK1', MK,
     'File("$PUB_DIR/${pubFileName(context)}").appendText(text)',
     'File("/dev/null").appendText(text)',
     'увести публичное зеркало журнала в никуда — остаётся только '
     'хрупкий экспортный ZIP, который дважды приезжал обрезанным'),
    ('BK2', MK,
     'raf.seek(total - maxBytes)',
     'raf.seek(0)',
     'снять границу чтения — журнал поедет в память целиком'),
    ('BK3', BR,
     '                "START action=$action result=OK" +\n'
     '                    " · ${AutostartMarker.ident()}"',
     '                "START action=$action result=OK"',
     'убрать ident() из одной строки ресивера'),
    ('BK4', BR,
     ' * ПОПРАВКА',
     ' * Второй мост заменяет первый.',
     'вернуть ложное утверждение «дублей не бывает»'),
    ('BK5', A1,
     'def check_dump(',
     'def check_dump_off(',
     'убрать у инструмента A1 критерий применимости'),

    # ─── перепин BI2/BI4 (+176) ─────────────────────────────────────
    #
    # BI2 переписан ПО СЛЕДАМ ЭТОЙ САМОЙ МУТАЦИИ: в прежней редакции она
    # гейт не роняла — имя с суффиксом содержит имя без суффикса, и `in`
    # этого не различает. Мутация оставлена дословно как была: теперь она
    # обязана валить гейт, и это доказательство, что слепота закрыта.
    ('BI2', MF,
     '<package android:name="com.android.permissioncontroller" />',
     '<package android:name="com.android.permissioncontroller.off" />',
     'подменить имя пакета на несуществующее — видимость снова выключена'),
    ('BI4', AI,
     'Intent.ACTION_VIEW, Intent.ACTION_INSTALL_PACKAGE',
     'Intent.ACTION_VIEW',
     'оставить одну попытку установки вместо двух'),
    ('BI4', AI,
     '        activity.startActivityForResult(i, REQ_INSTALL)',
     '        activity.startActivity(i)',
     'лишить попытку возможности вернуть resultCode'),

    # ─── эра BL (+176) «Установка поверх» ───────────────────────────
    ('BL1', MF,
     'android:name=".StageActivity"',
     'android:name=".StageActivityOff"',
     'убрать из манифеста тонкую activity приёма файла'),
    ('BL2', AI,
     '        out["tree_doc_resolvers"] = resolvers(',
     '        context.startActivity(Intent(Intent.ACTION_VIEW))\n'
     '        out["tree_doc_resolvers"] = resolvers(',
     'дать расширенной пробе побочное действие'),
    ('BL3', AI,
     'ACT_SECURITY to Intent(ACT_SECURITY)',
     '"android.settings.UNUSED_DOOR" to Intent("android.settings.UNUSED")',
     'потерять одну из девяти дверей к разрешению'),
    # Вторая половина перепина +177: дверь, забытая в <queries>, отдаёт
    # пустой список резолверов при живом экране — проба врёт в самую
    # опасную сторону. Раньше эту половину не держал никто.
    ('BL3', MF,
     '<action android:name="android.settings.SECURITY_SETTINGS" />',
     '<action android:name="android.settings.SECURITY_SETTINGS_OFF" />',
     'объявить дверь в коде, но забыть её в <queries> манифеста'),
    ('BL4', AI,
     'out["exception"] = "${t.javaClass.simpleName}: ${t.message}"',
     'out["exception"] = "failed"',
     'дать попытке проглотить класс исключения'),
    ('BL5', AI,
     '    fun listApks(context: Context): Map<String, Any?> {',
     '    fun listApks(context: Context): Map<String, Any?> {\n'
     '        if (!Environment.isExternalStorageManager()) {\n'
     '            return mapOf("ok" to false, "error" to "need MANAGE")\n'
     '        }',
     'сделать MANAGE_EXTERNAL_STORAGE обязательным условием обзора'),
    ('BL6', CH,
     'available >= installed && installed > 0 && available > 0',
     'available > installed && installed > 0 && available > 0',
     'снова закрыть равную версию — единственный путь к файлу'),

    # ─── эра BM (+178) «Что сказало поле 30.07» ─────────────────────
    ('BM1', DD,
     'final fresh = await _fallbackFilename(dir);',
     'final fresh = _filename;',
     'лишить дамп свежего имени — один файл и один шанс'),

    # ─── эра BN (+179) «Журнал — приватный файл» ────────────────────
    ('BN1', MK,
     '        var privOk = false',
     '        if (!pubDead) {\n'
     '            try {\n'
     '                File("$PUB_DIR/x.txt").appendText(text)\n'
     '                return\n'
     '            } catch (t: Throwable) {\n'
     '                pubDead = true\n'
     '            }\n'
     '        }\n'
     '        var privOk = false',
     'вернуть публичную запись ПЕРЕД приватной с ранним выходом'),
    ('BN2', MK,
     'FILE_NAME.removeSuffix(".txt") + "_$code.txt"',
     'FILE_NAME.removeSuffix(".txt") + "_" + SimpleDateFormat('
     '"yyyyMMdd-HHmmss", Locale.US).format(Date()) + ".txt"',
     'вернуть ключ по времени — файл на каждый процесс'),
    ('BN3', DD,
     '    if (memo != null) return memo;',
     '',
     'снять память запасного имени — новый файл на каждый вызов'),
    ('BM2', DD,
     "reasons.add('${candidate.path}: ${e.runtimeType}: $e');",
     "reasons.add('write failed');",
     'снять причину отказа — остаётся голый вердикт'),
    ('BM3', MK,
     ' * ── ПОПРАВКА v0.1.79+178',
     ' * Публичные Downloads unwritable (fails=1) — мертвы. ──',
     'вернуть опровергнутое «публичные Downloads мертвы»'),
    ('BM4', ST,
     "S.of('settings.adv.dump_empty')",
     "S.of('settings.adv.dump_fail')",
     'снова назвать отсутствие данных отказом хранилища'),
    ('BM5', AI,
     '        if (out["error"] == null) out["error"] = '
     '"no tree intent to try"',
     '',
     'вернуть журналу подстановку «cancelled» вместо причины'),
    ('BM6', AI,
     '    fun pickContent(activity: Activity) {',
     '    fun pickContentUnused(activity: Activity) {',
     'убрать GET_CONTENT как путь к файлу'),
    ('BM7', SC,
     "S.of('install.raw.title')",
     "S.of('install.log.title')",
     'убрать пробу с экрана — читать её станет нечем'),
    ('BL7', MK,
     '            where = "priv"',
     '            where = "priv"\n            rotateIfHuge(context)',
     'позвать ротацию из write(), то есть и из boot-контекста'),
    ('BL8', AI,
     '        val tree = Uri.parse(treeUri)',
     '        if (!Environment.isExternalStorageManager()) '
     'return emptyList()\n'
     '        val tree = Uri.parse(treeUri)',
     'сделать SAF-обход зависимым от разрешения на хранилище'),

    # ─── эра BO (+180) «Импорт из архива» ───────────────────────────
    ('BO1', MN,
     '  final importApplied = await ImportService.applyPending();',
     '  final importApplied = null;',
     'убрать обмен файла до открытия базы — импорт станет немым'),
    ('BO2', IS_,
     "    'cloud_sync_cursor_canmonitor': 'can_monitor_sessions',",
     "    'cloud_sync_cursor_canmon': 'can_monitor_sessions',",
     'разойтись с сервисом в имени курсора — лавина 04.07 вернётся'),
    ('BO3', IS_,
     '      if (!allowed.contains(k)) continue;',
     '      if (false) continue;',
     'снять проверку белого списка на входе — чужой архив подменит '
     'привязку устройства'),
    ('BO4', IS_,
     '      await staged.rename(livePath);',
     '      final live = File(livePath);\n'
     '      if (await live.exists()) await live.delete();\n'
     '      await staged.rename(livePath);',
     'удалить базу до переименования — открыть окно без базы вовсе'),
    ('BO5', IS_,
     '    if (schemaVersion > appSchemaVersion) {',
     '    if (false) {',
     'принять архив со схемой новее нашей, которую Drift не опустит'),
    ('BO6', ES,
     '        ImportService.kPrefsEntry,',
     "        'prefs_unused.json',",
     'перестать писать настройки под именем, которое читает импорт'),
    ('BO7', MK,
     '        if (fallbackNoted || pubFails == 0) return',
     '        if (fallbackNoted || where == "pub") return',
     'вернуть охрану на `where` — маркер снова соврёт про отказ'),
    ('BO8', DM,
     '    exit(0);',
     '    Navigator.of(context).pop();',
     'убрать снятие процесса — отложенный импорт не применится никогда'),

    # ─── эра BP (+181) «Сбор в автостарте» ──────────────────────────
    ('BP1', DS,
     '    private var sink: HalOut? = out',
     '    private var sink: io.flutter.plugin.common.EventChannel.EventSink? '
     '= null',
     'вернуть сник к EventChannel — второй адресат потребовал бы второй '
     'копии извлечений из BigData'),
    # v0.1.86+185: анкер переписан под новую подпись `attachFlutter` —
    # плагин передаёт готовый `FlutterHalOut`, а не голый EventSink.
    # Предмет мутации прежний: плагин не смеет строить движок сам.
    ('BP2', NP,
     '                val status = HalStreamOwner.attachFlutter(\n'
     '                    ctx, FlutterHalOut(sink), platformOverrideId)',
     '                val streamSink = DecodedStreamSink(sink)\n'
     '                val halEngine = 1\n'
     '                val status = HalStreamOwner.attachFlutter(\n'
     '                    ctx, FlutterHalOut(sink), platformOverrideId)',
     'дать плагину строить свой движок — двойная подписка, которую патч '
     'и снимает'),
    ('BP3', HW,
     '        if (engine != null) {\n'
     '            streamSink?.setOut(out)\n'
     '            return\n'
     '        }',
     '        if (engine != null) {\n'
     '            stopAll()\n'
     '        }',
     'пересоздавать живой движок при передаче потока — дыра в данных и '
     'два прокси разом'),
    ('BP4', HW,
     '                "BYDAutoPowerDevice_canDataCollect",',
     '                "BYDAutoPowerDevice_disabled",',
     'сломать пару Power+BigData в единственном месте сборки целей — '
     'soc_precise, SOH и температура исчезнут молча'),
    ('BP5', HO,
     '        for (e in batch) {\n'
     '            seen.incrementAndGet()',
     '        if (full) {\n'
     '            dropped.addAndGet(batch.size.toLong())\n'
     '            return\n'
     '        }\n'
     '        for (e in batch) {\n'
     '            seen.incrementAndGet()',
     'поставить счётчики за потолок — работающий HAL прочитался бы как '
     'молчащий'),
    ('BP6', HO,
     '        if (bytes + size > CAP_BYTES) {',
     '        if (false) {',
     'снять потолок журнала — файл растёт без объявленной границы'),
    ('BP7', HT,
     '      final ing = await HalBgJournal.ingest(bgDb);',
     '      final ing = const HalBgIngestResult(present: false);',
     'убрать втягивание журнала из init() до перенаправления потока'),
    ('BP8', DB,
     '              timestamp: Value(r.at),',
     '              timestamp: Value(DateTime.now()),',
     'ставить фоновым строкам время вставки — вся поездка в одно '
     'мгновение'),
    ('BP10', HW,
     '        if (engine != null && outTag == OUT_FLUTTER) return lastStatus',
     '        if (false) return lastStatus',
     'снять охрану владельца потока — будильник моста при открытом '
     'приложении заморозит приборы'),
    ('BP9', DM,
     "      'hal_samples': await db.countAllHalSamples(),",
     '',
     'убрать главное число импорта с экрана — сверять его снова станет '
     'нечем'),

    # ─── эра BQ (+182) «Журнал: владение, идемпотентность, границы» ──
    ('BQ1', BJ,
     '      final raw = await taken.readAsString();',
     '      final raw = await live.readAsString();',
     'читать живой путь вместо забранного — строки между чтением и '
     'удалением исчезнут'),
    ('BQ2', BJ,
     '      await db.transaction(() async {',
     '      await Future<void>(() async {',
     'вернуть вставку без общей транзакции — отказ на середине '
     'гарантирует дубли'),
    ('BQ3', BJ,
     '      if (await taken.exists()) {',
     '      if (false) {',
     'втягивать остаток упавшего захода второй раз — удвоение без '
     'всякой сверки'),
    ('BQ4', BJ,
     '      if (hdr != fmt) {',
     '      if (false) {',
     'принять журнал чужого формата — мусор уедет в hal_samples молча'),
    ('BQ5', HO,
     '        ArrayBlockingQueue(QUEUE_CAPACITY),',
     '        java.util.concurrent.LinkedBlockingQueue(),',
     'снять границу очереди записи — рост памяти в foreground-сервисе'),
    ('BQ6', HO,
     '        var bytes = if (existed) f.length() else 0L',
     '        var bytes = 0L',
     'перестать спрашивать длину у файловой системы — потолок разойдётся '
     'с действительностью'),
    ('BQ7', AS_,
     '        if (HalStreamOwner.activeOut() != HalStreamOwner.OUT_FLUTTER) {',
     '        if (false) {',
     'оставить подписку без владельца при смерти сервиса'),

    # ─── эра BR (+183) «Строка журнала разбирается, и это видно» ─────
    #
    # Эра называется BR, и переменная BR выше — это BootReceiver.kt.
    # Совпадение только в буквах: первое поле кортежа — идентификатор
    # гейта, строка, и с алиасами файлов не пересекается.
    ('BR1', BJ,
     '  static BgHalRow? _parse(String line) {',
     '  static BgHalRow? _parseUnused(String line) {',
     'вернуть +182 дословно: вызов есть, объявления нет — падение '
     'kernel_snapshot'),
    ('BR2', BJ,
     "      final subtype = i < 0 ? '' : key.substring(i + 3);",
     '      final subtype = i < 0 ? null : key.substring(i + 3);',
     'отдать null вместо пустого подтипа — одна цель расщепится на две '
     'молча'),
    ('BR3', BJ,
     '        at: DateTime.fromMillisecondsSinceEpoch(ms),',
     '        at: DateTime.now(),',
     'ставить время втягивания вместо времени события — вся поездка в '
     'одно мгновение'),
    ('BR4', BJ,
     '          if (line.startsWith(\'{"_":\')) continue;',
     '          if (seenLines == 0 && line.contains(\'"_":"hdr"\')) continue;',
     'вернуть частный случай только для первой строки — строка потолка '
     'уедет в malformed'),
    ('BR5', DBL,
     "            fails.append(f'{f.name}:{name}')",
     '            pass',
     'печатать нерезолвящийся приватный вызов, но не краснеть от него'),

    # ─── эра BS (+185) «Поездка из фоновых строк» ────────────────────
    ('BS1', TAG,
     'TripDerived computeTripDerived({',
     "import '../data/database.dart';\n\nTripDerived computeTripDerived({",
     'втащить базу в чистый расчёт — зеркалом его больше не проверить'),
    ('BS2', CONN,
     '      final avgConsumption = derived.avgConsumptionKwh100km;',
     '      final avgConsumption = (energyUsedKwh != null && '
     'distanceKm != null)\n          ? (energyUsedKwh / distanceKm) * 100.0'
     '\n          : null;',
     'вернуть вторую копию формулы расхода в живой путь'),
    ('BS3', BTB,
     '    final derived = computeTripDerived(',
     '    final derived = _ownMaths(',
     'дать фоновому пути считать поездку по-своему'),
    ('BS4', BTB,
     "import '../data/database.dart';",
     "import '../data/database.dart';\nimport 'hal_telemetry_service.dart';",
     'дать строителю увидеть HAL-сервис — граница AA2 пробита'),
    ('BS5', BTB,
     '    final tripId = await db.insertTripWithStampedSamples(',
     '    final tripId = await db.insertCompletedTrip(',
     'не штамповать строки — поездки пересобираются при каждом открытии'),
    ('BS6', DB,
     '            await _addColumnIfAbsent(m, trips, trips.source);',
     '            await m.deleteTable(\'trips\');',
     'переписать таблицу поездок вместо аддитивной колонки'),
    ('BS7', FHO,
     'class FlutterHalOut(private val sink: EventChannel.EventSink) : HalOut {',
     'class FlutterHalOutMoved(private val sink: EventChannel.EventSink) : '
     'HalOut {',
     'убрать адаптер из корневого пакета — граница пакета снова не мерится'),
    ('BS8', HW,
     '    fun detachFlutter(keepCollecting: Boolean, ctx: Context) {',
     '    fun detachFlutter(keepCollecting: Boolean, ctx: Context) {\n'
     '        val keep = AutostartPrefs.isArmed(ctx) && '
     '!AutostartPrefs.optedOut(ctx)',
     'вернуть чтение настроек внутрь механизма'),
    ('BS9', HO,
     '            if (prev != null && ts - prev < throttleFor(name)) {',
     '            if (prev != null && ts - prev < THROTTLE_MS) {',
     'вернуть общий порог — таблица есть, но её никто не спрашивает'),
    ('BS10', BTB,
     '      source: kSourceHalBg,',
     '      source: null,',
     'выпустить фоновую поездку без подписи — она сойдёт за донгловую'),
    ('BS12', DB,
     '    return transaction(() async {\n      final tripId = await insertCompletedTrip(',
     '    return Future.sync(() async {\n      final tripId = await insertCompletedTrip(',
     'снять транзакцию со вставки и штампа — дубль поездки в облаке'),
    ('BS13', BTB,
     '            truncated && i == clusters.length - 1 && i > 0;',
     '            truncated && i == clusters.length - 1;',
     'откладывать и единственный обрезанный кластер — знак не сдвинется '
     'никогда'),
    ('BS14', BTB,
     '        rows.removeWhere((r) => r.timestamp.isAfter(at));',
     '        return const BgTripBuildResult('
     'scanned: 0, built: 0, discarded: 0);',
     'выходить из сборки от одной строки впереди часов — навсегда'),
    # ─── эра BT (+186) «Фоновая поездка узнаётся в облаке» ───────────
    ('BT1', BTB,
     '      extraJson: \'{"v":1,"source":"$kSourceHalBg"}\',',
     '      extraJson: null,',
     'отправить фоновую поездку без происхождения — ночной алерт на '
     'каждую'),
    ('BT2', DB,
     '        await mergeTripExtra(id, extra);',
     '        // extra пишется выше',
     'вернуть перезапись блоба целиком — чужие ключи пропадут молча'),
    ('BT3', DB,
     '      clientUuid: Value(uuidV7Deterministic(',
     '      clientUuid: Value(uuidV7(),',
     'вернуть случайный uuid — пересборка даст дубль в облаке'),
    ('BT4', UU,
     '  b[6] = 0x70 | (b[6] & 0x0F); // версия 7\n  b[8] = 0x80 | '
     '(b[8] & 0x3F); // вариант 10xx\n\n  final hex = StringBuffer();\n'
     '  for (var i = 0; i < 16; i++) {\n    if (i == 4 || i == 6 || '
     'i == 8 || i == 10) hex.write(\'-\');\n    hex.write(b[i].'
     'toRadixString(16).padLeft(2, \'0\'));\n  }\n  return hex.toString();\n}\n',
     '  b[8] = 0x80 | (b[8] & 0x3F);\n\n  final hex = StringBuffer();\n'
     '  for (var i = 0; i < 16; i++) {\n    if (i == 4 || i == 6 || '
     'i == 8 || i == 10) hex.write(\'-\');\n    hex.write(b[i].'
     'toRadixString(16).padLeft(2, \'0\'));\n  }\n  return hex.toString();\n}\n',
     'потерять версию 7 в детерминированном uuid — сервер сортирует по '
     'нему'),

    ('BT5', DBL,
     "            fails.append(f'{f.name}:await:{ln}')",
     '            pass',
     'печатать await не в том теле, но не краснеть от него'),

    ('BS11', BTB,
     '    const maxGapSec = 15;',
     '    const unusedGapSec = 15;\n    final movingShortcut = '
     'speedSamples * 3;',
     'вернуть умножение на шаг прореживания — §2 сделает время в движении '
     'втрое больше'),

    # ── эра BU (+187): архив читается, а не только находится ──
    ('BU1', IS_,
     '      if (c.readable) {\n        chosen = c;\n        break;\n      }',
     '      if (c.path.isNotEmpty) {\n        chosen = c;\n        break;'
     '\n      }',
     'вернуть выбор по наличию — чужой нечитаемый файл снова заслонит '
     'свежий'),
    ('BU2', AI,
     '    const val ARCHIVE = "imported_archive.zip"',
     '    const val ARCHIVE = "staged_archive.zip"',
     'развести имя слота между Dart и Kotlin — принятый архив ляжет мимо '
     'импорта'),
    ('BU3', IS_,
     '      out.add(await getApplicationSupportDirectory());',
     '      // свой каталог больше не кандидат',
     'убрать свой каталог из кандидатов — приём по гранту ведёт в никуда'),
    ('BU4', DM,
     '      final staged = await ApkInstallChannel.stageArchive(uri);',
     '      final staged = <String, dynamic>{};',
     'читать выбранный uri после того, как грант мог погаснуть'),
    ('BU5', MF,
     '                <data android:mimeType="application/zip" />',
     '                <data android:mimeType="application/pdf" />',
     'снять заявку на приём zip — единственный путь мимо uid закрывается'),
    ('BU6', AI,
     '            val dir = File("/storage/emulated/0/Download")',
     '            startActivity(Intent())\n'
     '            val dir = File("/storage/emulated/0/Download")',
     'дать пробе побочное действие — звать её при каждом отказе станет '
     'нельзя'),
    # ОБНОВЛЕНО (+193): прежний анкер стоял на строке отказа копии под
    # постоянным именем, а копии больше нет — мутация осела бы на пустоте и
    # честно дала SETUP-FAIL. Предмет BU7 перенесён вместе с гейтом: ложное
    # обещание не смеет вернуться в файл экспорта.
    ('BU7', ES,
     '    // ── КОПИЮ ПОД ПОСТОЯННЫМ ИМЕНЕМ БОЛЬШЕ НЕ ПИШЕМ ──',
     '    // Отказ безобиден: импорт найдёт архив перечислением.',
     'вернуть ложное обещание про безобидный отказ'),
    ('BU8', DM,
     "      tail = S.of('dataimp.cand_denied');",
     "      tail = S.of('dataimp.cand_' + 'denied');",
     'снова собирать ключ локали выражением — харнесс его не увидит'),
    ('BU9', DM,
     '      final found = await ImportService.searchArchive();',
     '      final found = await ImportService.findArchiveCandidates();',
     'вернуть выбор в экран — гейт BU1 снова станет вакуумным'),
    ('BU10', DM,
     '        picked = await _pickWithTimeout(ApkInstallChannel.pick);',
     '        picked = <String, dynamic>{};',
     'снять вторую ступень выбора файла — восстановление станет менее '
     'живучим, чем установка'),
    ('BU11', AI,
     '                "stage-archive: ok=${out["ok"]}" +',
     '                "" +',
     'лишить приём архива долговечного следа — визит ничего не расскажет'),
    ('BU12', IS_,
     '      final staged = File(p.join(support.path, kStagedName));',
     '      final staged = File(p.join(support.path, _pendingDbName));',
     'перестать убирать принятую копию — она вечно будет первой в списке'),

    # ── эра BV (+188): живой старт подхватывает фон ──
    ('BV1', HT,
     '      final join = await _findJoinableTail(db);',
     '      final _HalJoinTail? join = null;',
     'снять подхват с живого пути — один заезд снова станет двумя '
     'поездками'),
    ('BV2', DB,
     '      startedAt: Value(startedAt ?? DateTime.now()),',
     '      startedAt: Value(DateTime.now()),',
     'рождать подхваченную поездку временем открытия приложения'),
    ('BV3', HT,
     '    if (j.distanceKm > 0) _halTripDistAccumKm += j.distanceKm;',
     '    final joinedKm = j.distanceKm;',
     'увести подхваченные километры мимо аккумулятора — экран и история '
     'разойдутся'),
    ('BV4', DB,
     '              s.tripId.isNull() &\n              s.source.equals(\'hal\') &',
     '              s.source.equals(\'hal\') &',
     'штамповать без проверки на свободную строку — можно увести чужие'),
    ('BV5', HT,
     '        await db.mergeTripExtra(id, \'{"v":1,"joinedInProgress":true}\');',
     '        // происхождение не пишем',
     'отправить подхваченную поездку без происхождения — ночной алерт'),
    ('BX2', DBL,
     "            fails.append(f'{f.name}:rec:{ln}')",
     '            pass',
     'печатать расхождение арности записи, но не краснеть от него'),
    ('BX3', DBL,
     "            fails.append(f'{f.name}:nullkey:{ln}')",
     '            pass',
     'печатать nullable-ключ карты, но не краснеть от него'),
    # ── эра BY (+192): обрыв виден там, где случился ──
    ('BY1', AI,
     '            if (srcBytes > 0 && written != srcBytes) {',
     '            if (false) {',
     'перестать сверять байты с источником — обрыв снова станет успехом'),
    ('BY2', ES,
     '      if (len != expectLen) {',
     '      if (false) {',
     'не сверять длину записанного файла с ожидаемой'),
    ('BY3', DM,
     "                '${S.of('dataexp.write_warn_fmt').replaceFirst('{detail}', warn)}';",
     "                '';",
     'проверять запись, но не показывать жалобу владельцу'),
    ('BY4', IS_,
     "      if (!hasZipTail(tail)) return 'truncated';",
     '      // хвост не проверяем',
     'снова считать открываемость пригодностью'),
    ('BY5', HT,
     '    _halTripStartOdo = j.startOdo ?? _halTripStartOdo;',
     '    _halTripStartOdo ??= j.startOdo;',
     'вернуть якорь живого старта подхваченной поездке'),
    ('BY6', MA,
     '                "requestStoragePermission" -> {',
     '                "neverAskedForStorage" -> {',
     'снять запрос разрешения — read_perm=false останется без объяснения'),
    ('BY7', BNP,
     '                "detach-flutter: keepCollecting=$keepCollecting"',
     '                ""',
     'лишить отсоединение следа — подтверждать придётся заходом к машине'),

    ('BX1', DBL,
     "            fails.append(f'{f.name}:arg:{ln}')",
     '            pass',
     'печатать несовпадение типа литерала, но не краснеть от него'),
    ('BV6', HT,
     '    if (now.difference(end) >= BgTripBuilder.kMotionGap) return null;',
     '    if (now.difference(end) >= const Duration(minutes: 5)) return null;',
     'завести второе определение разрыва движения'),
    ('BV8', HT,
     '      if (!_halTripActive) return;\n      if (join != null) '
     '_adoptJoinedTail(join);',
     '      if (join != null) _adoptJoinedTail(join);',
     'вставлять строку, не проверив, жива ли ещё поездка после чтения '
     'хвоста'),
    # ── эра BW (+189): фон виден Трендам, карта сущностей целая ──
    ('BW1', BTB,
     '    await _writeSnapshots(db, window, tripId);',
     '    // снапшоты не пишем',
     'вернуть фоновые поездки без снапшотов — Тренды снова слепнут'),
    # ОБНОВЛЕНО (+193): перевод вольтов в милливольты переехал в общий
    # помощник, поэтому и мутировать надо ЕГО — там единственное место, где
    # единицы ещё можно развести с живым писателем.
    ('BW2', CP,
     '    minMv: loVolts * 1000.0,',
     '    minMv: loVolts,',
     'развести единицы с живым писателем — история читалась бы в тысячу '
     'раз мимо'),
    ('BW4', IS_,
     "    'canmonitor',\n  ];",
     '  ];',
     'снова обслуживать пять сущностей списком из четырёх'),
    ('BW5', IS_,
     '    for (final t in uuidMapTables.values) {',
     '    for (final t in uuidMapEntities) {',
     'подставлять имя сущности вместо имени таблицы — сканер соврёт '
     '«пропусков нет»'),
    ('BW6', CS,
     "                'started_at': at.toUtc().toIso8601String(),",
     '                //',
     'снять время строки с отображения — тихая привязка к чужой строке'),
    ('BW7', IS_,
     "    'bg_trip_watermark_ms',\n    // v0.2.22+221",
     '    // v0.2.22+221',
     'оставить знак строителя дома — импорт заставит перечитать все '
     'стоянки'),

    ('BV7', HT,
     '      if ((sp != null && sp > _halMovingKmh) || odoGrew) {',
     '      if (gear == null) {\n      if (sp != null && sp > _halMovingKmh) {',
     'вернуть глушение запасного пути кадром передачи'),

    # ─── эра BZ (+193) ──────────────────────────────────────────────
    ('BZ1', ST,
     "      if (context.watch<HalTelemetryService>().canUseHal)\n"
     "        SwitchListTile(\n"
     "          secondary: Icon(Icons.play_circle_outline,\n"
     "              color: context.colors.fg.lightBlueAccent),\n"
     "          title: Text(S.of('settings.autostart.title')),",
     "      if (false)\n"
     "        SwitchListTile(\n"
     "          secondary: Icon(Icons.play_circle_outline,\n"
     "              color: context.colors.fg.lightBlueAccent),\n"
     "          title: Text('settings.autostart.title'),",
     'убрать тумблер из основного списка — он снова достижим только '
     'через 15 тапов'),

    ('BZ2', ARM,
     'enum AutostartState { undecided, on, offByOwner }',
     '// enum снят',
     'снять тройное состояние — «не решали» опять неотличимо от '
     '«выключено»'),

    ('BZ3', ARM,
     "      await _ch\n          .invokeMethod<bool>('armSkipped')\n"
     "          .catchError((_) => false);\n      return;",
     '      return;',
     'вернуть молчаливый пропуск — отказ владельца снова читается как '
     'поломка'),

    ('BZ4', HT,
     '          cellSpread: Value(triple?.spreadMv),',
     '          cellSpread: Value(halCellSpreadMv),',
     'вернуть живому писателю показное значение — презентационный ноль '
     'уедет в базу'),

    # Второй анкер того же гейта: BZ4 обязан держать ОБА писателя, а не
    # один. Первая редакция мутации была подписана «BZ4b» — имени, которого
    # среди гейтов нет, и харнесс честно назвал это слепотой.
    ('BZ4', BTB,
     "      final triple = cellTriple(\n"
     "        loVolts: latest['cell_v_lowest'],",
     "      final triple = _noRule(\n"
     "        loVolts: latest['cell_v_lowest'],",
     'обойти общее правило в синтезе снапшотов'),

    ('BZ5', CP,
     'const int kCellPairWindowJournalMs = 1000;',
     'const int kCellPairWindowJournalMs = 3000;',
     'взять для журнала живое окно — три секунды дрейфа снова станут '
     '«парой»'),

    ('BZ6', HO,
     '                    lastPerName[partner] = ts - throttleFor(partner)',
     '                    // встречная запись снята',
     'снять встречную запись пары — источник опять отдаёт противофазу'),

    ('BZ7', DB,
     "              'UPDATE snapshots SET cell_spread = NULL, '",
     "              'UPDATE snapshots SET cell_spread = 0, '",
     'заменить чистку тройки обнулением разброса — выдуманные границы '
     'останутся в базе'),

    # Второй анкер BZ7: чистка снапшотов без чистки агрегата оставляла бы
    # 190 мВ ровно там, где владелец их и видит.
    ('BZ7', DB,
     "              'UPDATE trips SET max_cell_spread_mv = NULL '",
     "              'SELECT 1 -- '",
     'снять чистку агрегата — выдуманные 190 мВ останутся в Трендах'),

    ('BZ8', DVT,
     '                    samples: hist.tail(slots),',
     '                    samples: const <double?>[],',
     'отвязать экран от сервиса — гейт обязан заметить мёртвый путь '
     '(урок BU1)'),

    ('BZ9', PH,
     '    _timer = Timer.periodic(tick, (_) => _sample());',
     '    // таймер не заводим',
     'остановить такт сервиса — история снова живёт только пока смотрят'),

    ('BZ9', PH,
     '    final look = _windowHint < _filled ? _windowHint : _filled;',
     '    final look = _filled;',
     'считать масштаб по всему кольцу — один разгон прижмёт шкалу на '
     'четверть часа'),

    ('BZ10', DVW,
     '      final leftPx = (i * pitchPx).roundToDouble();',
     '      final leftPx = i * pitchPx;',
     'снять округление до пикселя — однопиксельные столбики размажутся '
     'сглаживанием'),

    ('BZ11', BC,
     '      maxLines: 1,\n      overflow: TextOverflow.ellipsis,',
     '      maxLines: 1,',
     'вернуть молчаливый обрез «около N км» — число врало в десять раз'),

    # Второй анкер BZ11: постоянное имя не должно вернуться и в сверку.
    ('BZ11', ES,
     '    final writeWarning = await _verifyWritten(zipBytes.length, [\n'
     '      File(zipPath),\n    ]);',
     '    final writeWarning = await _verifyWritten(zipBytes.length, [\n'
     '      File(zipPath),\n'
     '      File(p.join(destDir.path, ImportService.kFixedName)),\n    ]);',
     'вернуть в сверку файл, записать который мы не смогли'),

    # ── ЭРА CA (+196) ──
    #
    # Восемь гейтов, десять мутаций: у CA1 и CA4 предмет составной, и
    # снимать надо каждую половину отдельно — иначе гейт мог бы держаться
    # за одну и молча отпустить вторую.

    ('CA1', AI,
     '        AutostartMarker.write(\n'
     '            this,\n'
     '            "stage-open: action=${intent?.action ?: "-"}" +\n'
     '                " type=${intent?.type ?: "-"}"\n'
     '        )\n',
     '',
     'убрать след запуска окна приёма — отсутствие строки снова означало '
     'бы сразу «нас не звали» и «позвали и убили»'),

    ('CA1', MF,
     '            android:theme="@android:style/Theme.Translucent.NoTitleBar">',
     '            android:theme="@android:style/Theme.NoDisplay">',
     'вернуть тему, требующую закрыться до конца onResume, — окно снимут '
     'посреди копирования'),

    ('CA2', MA,
     '                "markerWrite" -> {',
     '                "markerWriteDisabled" -> {',
     'отобрать у Dart дверь в файл-журнал — путь восстановления снова '
     'рассказывал бы о себе только в память'),

    ('CA3', IS_,
     "      await AutostartArm.write('import-apply: ok=false "
     "err=staged-missing');\n",
     '',
     'отнять строку у одного из отказов применения — молчал бы ровно тот '
     'выход, ради которого журнал и заводили'),

    ('CA4', AI,
     '        val isArchive = if (byName) true else looksLikeArchive(uri)',
     '        val isArchive = byName',
     'вернуть решение по одному имени файла — при молчащем провайдере '
     'архив снова уходит в ветку APK'),

    ('CA4', AI,
     '} else if (n in ourNames) {\n                            verdict = true',
     '} else if (n in ourNames) {\n                            verdict = false',
     'заглянуть внутрь и не узнать своё — ступень есть, толку нет'),

    ('CA5', BC,
     '                Expanded(flex: 3, child: _leftBlock(context.colors)),',
     '                SizedBox(width: 200, child: _leftBlock(context.colors)),',
     'вернуть жёсткий слот в 200 dp — подпись стадии обрежется на любом '
     'экране'),

    ('CA6', ES,
     "        'screen': ScreenGeometry.snapshot(),\n",
     '',
     'убрать размер экрана из экспорта — число снова застрянет в журнале, '
     'который никто не выгружает'),

    ('CA7', PH,
     "  if (slots > PowerHistoryService.ringLength) {\n    debugPrint(",
     "  if (slots > PowerHistoryService.ringLength) {\n    if (false) "
     "debugPrint(",
     'отодвинуть запись от условия обёрткой — гейт обязан требовать её '
     'ПЕРВЫМ действием, иначе заглушить её можно не тронув ни буквы'),

    ('CA8', DM,
     "      'stage-peek:',\n",
     '',
     'выкинуть метку из показа — писатель остался, экран о нём молчит'),

    ('CA9', DM,
     '    _refreshStaged();\n',
     '',
     'перестать спрашивать про принятую копию при открытии — полоса '
     'появится только после ручного поиска, то есть с опозданием'),

    ('CA9', IS_,
     '  static Future<ArchiveCandidate?> stagedCopy() async {',
     '  static Future<ArchiveCandidate?> stagedCopyUnused() async {',
     'убрать дешёвую проверку — экрану снова придётся звать тяжёлый поиск'),

    # ── ЭРА CB (+197) ──

    ('CB1', SPS,
     'const double kBandMinSeconds = 180.0;',
     'const double kBandMinSeconds = 120.0;',
     'вернуть двухминутный замер — один спуск снова занимает треть'),

    ('CB2', SPS,
     '    final win = _ledger?.activeWindow;',
     '    final win = _displayWindow;',
     'взять окно набора карточек вместо того, в которое идёт запись — '
     'полоска снова замрёт при расхождении окон'),

    ('CB2', SPS,
     '  int? get atlasActiveWindow => _ledger?.activeWindow;',
     '  int? get atlasActiveWindowUnused => _ledger?.activeWindow;',
     'убрать доступ к активному окну — экрану нечем будет подписать откат'),

    ('CB3', SPU,
     '          tempWindow: svc.atlasActiveWindow,',
     '          tempWindow: null,',
     'перестать отдавать окно карточке — откат снова без объяснения'),

    ('CB3', BC,
     "                .of('measure.temp_window')",
     "                .of('measure.stage_maturing')",
     'подписать откат не тем словом — градусов на экране не будет'),

    ('CB4', ST,
     '          value: _autostartWillRise,',
     '          value: false,',
     'оторвать тумблер от состояния — он перестанет отвечать на свой '
     'же вопрос'),

    ('CB4', ST,
     '      _autostartState != AutostartState.offByOwner;',
     '      _autostartState == AutostartState.on;',
     'приравнять «не решали» к «выключено» — тумблер покажет выключено '
     'и через минуту перекинется сам'),

    ('CB5', CS,
     "            errCode == 'account_suspended' ||\n"
     "            errCode == 'account_deletion_pending') {\n"
     "          throw _AccountGateException(errCode!);\n"
     "        }\n"
     "      }\n"
     "      // 400 / 403 / 404 / 409 / other 4xx",
     "            errCode == 'account_deletion_pending') {\n"
     "          throw _AccountGateException(errCode!);\n"
     "        }\n"
     "      }\n"
     "      // 400 / 403 / 404 / 409 / other 4xx",
     'снять приостановку с ОДНОГО из двух путей запроса — пути разойдутся '
     'молча'),

    # v0.2.2+201: якорь переехал вместе с состоянием аккаунта в своё
    # поле. Предмет мутации прежний — обратимая приостановка не должна
    # становиться неотличимой от запрета навсегда.
    # Якорь берётся вместе с условием: одна и та же запись состояния
    # встречается и в разборе кода отказа, и в восстановлении полосы
    # при старте, и короткий образец совпал бы с обеими.
    ('CB5', CS,
     "    } else if (gate == 'account_suspended') {\n"
     '      _accountGate = CloudSyncStatus.accountSuspended;',
     "    } else if (gate == 'account_suspended') {\n"
     '      _accountGate = CloudSyncStatus.accessDenied;',
     'сделать обратимую приостановку неотличимой от запрета навсегда'),

    # v0.2.2+201: ритм опроса стал переменным, якорь переехал в
    # _armDeviceMeTimer. Предмет расширен: мало того что опрос обязан
    # быть, он обязан учащаться при отказе — это единственный канал, по
    # которому приложение узнаёт о снятии отказа.
    ('CB6', CS,
     '        : const Duration(minutes: 1);',
     '        : const Duration(minutes: 10);',
     'перестать учащать опрос при отказе — о снятии узнаем через десять '
     'минут вместо одной'),

    # v0.2.2+201: прежняя мутация целилась в сердцебиение и ловилась
    # равенством счётчиков гашения. Равенство снято намеренно — оно
    # требовало, чтобы опрос гас везде, где гаснут те два, то есть
    # запрещало саму починку. Целимся прямо в предмет: опрос обязан
    # гаснуть, когда владелец выключил обмен.
    ('CB6', CS,
     '    _deviceMeTimer?.cancel();\n    if (!_enabled || !isRegistered) return;',
     '    if (!_enabled || !isRegistered) return;',
     'перестать гасить опрос при отключении — он переживёт выключение и '
     'будет стучаться мёртвым токеном'),

    ('CB7', HM,
     '    if (w <= 0 || h <= 0) return;',
     '',
     'снять стража нулевого размера — в экспорт снова уедут нули'),

    ('CB8', HT,
     "      await AutostartArm.write('soh-load: fail · $e');",
     '',
     'вернуть немой отказ чтения оценки — три недели вслепую повторятся'),
    # +202: последний исход по порядку в теле метода. Старая редакция
    # CB8 брала окно в 2600 знаков и до него не доставала — гейт зеленел,
    # не увидев предмета. Мутация сторожит именно то, что окно теперь
    # кончается на конце метода, а не на длине.
    ('CB8', HT,
     "        await AutostartArm.write('soh-load: none · записи нет, '\n"
     "            'показываем число машины');",
     '',
     'убрать самый дальний исход чтения оценки — поймает только окно, '
     'дотянутое до конца метода'),

    ('CB8', HT,
     '    await loadHalSohEstimate();\n'
     '    // v0.2.0+199: норма изоляции.',
     '    // v0.2.0+199: норма изоляции.',
     'убрать чтение из начала запуска — оно снова окажется за тяжёлой '
     'работой или пропадёт вовсе'),

    ('CB9', TST,
     'final int _pastThreshold = kBandMinSeconds.toInt() + 10;',
     'final int _pastThreshold = 130;',
     'вернуть жёсткое число в тест — следующая смена порога снова уронит '
     'CI после зелёной церемонии'),

    # ── ЭРА CC (+199) ──

    ('CC1', EXP,
     '                      mean: _meanOf(b, w),',
     '                      mean: null,',
     'вернуть пустые клетки в картинку — переслать её снова будет незачем'),

    ('CC1', EXP,
     '      final image = await obj.toImage(pixelRatio: 2.0);',
     '      final image = await obj.toImage(pixelRatio: 1.0);',
     'вернуть прежнюю плотность — цифра в клетке расплывётся в сжатом PNG'),

    ('CC2', ATW,
     '                                textScaler: const TextScaler.linear(1.7),',
     '                                textScaler: const TextScaler.linear(1.0),',
     'открыть подробности телефонным шрифтом — нажатие ведёт на '
     'нечитаемый экран, а это хуже отсутствия нажатия'),

    ('CC2', ATW,
     "                      Text(S.of('atlas.tap_for_detail'),",
     "                      Text(S.of('atlas.view_only'),",
     'оставить подпись «подробности на телефоне» при живых клетках — '
     'экран будет врать про себя'),

    ('CC3', DW,
     "                        label: S.of('dash.insulation'),",
     "                        label: S.of('dash.total_energy'),",
     'вернуть накопительный итог вместо показателя безопасности'),

    ('CC3', HT,
     '  static const int _kInsulBaselineMin = 20;',
     '  static const int _kInsulBaselineMin = 1;',
     'объявить нормой один замер — оценка станет совпадением, а не нормой'),

    ('CC3', DW,
     '  if (mOhm < base * 0.5) return _Insul.watch;',
     '  if (mOhm < base * 0.6) return _Insul.watch;\n'
     '  if (mOhm < base * 0.5) return _Insul.watch;',
     'развести пороги по двум местам — цвет и подпись однажды разойдутся, '
     'как уже разошлись в первой редакции'),

    ('CC4', HT,
     "    if (e.name == 'insulation_resistance') {\n"
     "      unawaited(refreshInsulationBaseline());\n"
     "    }",
     '',
     'отрезать пересчёт нормы от прихода замера — норма замрёт на той, '
     'что успела набраться при запуске'),

    # v0.2.31+230: запись живёт в таблице recon (p156), перекрытие снято.
    ('CC5', TAB,
     '            Decoder("pack_voltage_fine", "V", ValueSource.DOUBLE,',
     '            Decoder("pack_voltage_fine", "V", ValueSource.INT,',
     'читать дробное напряжение как целое — придёт ноль, и весь смысл '
     'канала пропадёт молча'),

    # ── ЭРА CD (+200) ──

    # v0.2.2+201: у вызова появилось ожидание, якорь обновлён.
    ('CD1', CS,
     '      await _applyAccountGate(e);\n'
     '    } catch (e) {\n'
     '      // Heartbeat failure is non-fatal',
     '    } catch (e) {\n'
     '      // Heartbeat failure is non-fatal',
     'вернуть сердцебиению общий перехват — самый частый запрос снова '
     'проглотит отказ ворот, как это и нашёл Друг 2'),

    ('CD2', CS,
     "    if (gate == 'account_pending') {",
     "    if (gate == 'account_pending_x') {",
     'сломать единственную раскладку кодов — ожидание одобрения станет '
     'запретом навсегда'),

    # v0.2.2+201: отдельный перечень отказных состояний удалён,
    # сердцебиение спрашивает у состояния аккаунта. Предмет прежний —
    # в отказе оно обязано затихать.
    # Якорь с последующей строкой: такое же условие стоит и в единой
    # точке записи состояния, короткий образец совпал бы с обоими.
    ('CD3', CS,
     '    if (_accountGate != null) {\n'
     '      // v0.2.2+201. Здесь стояло обоснование',
     '    if (false) {\n'
     '      // v0.2.2+201. Здесь стояло обоснование',
     'вернуть сердцебиению стук раз в минуту там, где сервер отказывает'),

    ('CD4', DSH,
     '        const _AccountBanner(),',
     '',
     'снять полосу с главного экрана — состояние опять спрячется в '
     'настройках, куда владелец не заходит'),

    # v0.2.2+201: тело признака приведено к той же раскладке, которой
    # экран берёт текст. Предмет мутации прежний.
    ('CD4', CS,
     '  bool get accountNeedsAttention => accountGateStringKey(_status) != null;',
     '  bool get accountNeedsAttention => false;',
     'заставить признак всегда молчать — полоса есть, а показать ей нечего'),

    ('CD5', CS,
     'String? accountGateStringKey(CloudSyncStatus s) {',
     'String? accountGateStringKeyUnused(CloudSyncStatus s) {',
     'убрать общую раскладку слов — экраны заведут свои копии и разойдутся'),

    ('CD6', DSH,
     '      ScaffoldMessenger.of(context).showSnackBar(',
     '      debugPrint(',
     'вернуть свайпу молчание про аккаунт — тишина снова прочитается как '
     '«всё в порядке»'),

    # ─── эра CE (+201) «Состояние аккаунта — от сервера» ────────────
    # Якорь взят дословно из файла: между «on _AccountGateException» и
    # «rethrow» лежит длинное примечание, и склейка их в одну строку
    # (как было в первой редакции) в файле не встречается.
    ('CE1', CS,
     '      rethrow;\n    } catch (e) {\n      _lastPullError = e.toString();',
     '      _lastPullError = 0;\n    } catch (e) {\n      _lastPullError = e.toString();',
     'вернуть скачиванию проглатывание отказа — свайп снова погасит полосу'),

    ('CE2', CS,
     '      await _applyAccountGate(e);\n    } catch (e) {',
     '      _applyAccountGate(e);\n    } catch (e) {',
     'убрать ожидание у разбора отказа — порядок двух записей снова станет '
     'случайным'),

    ('CE3', CS,
     '      _status = _accountGate!;\n    } else if (_lastError != null',
     '      _status = CloudSyncStatus.idle;\n    } else if (_lastError != null',
     'вернуть пересчёту право затирать состояние аккаунта'),

    ('CE4', CS,
     '    _accountGate = next;',
     '    _accountGate = next;\n    if (_syncInProgress) _accountGate = null;',
     'дать постороннему условию снимать полосу без доказательства'),

    ('CE5', CS,
     '    unawaited(fetchDeviceMe());\n    notifyListeners();',
     '    notifyListeners();',
     'убрать немедленный вопрос серверу при отказе — владелец снова ждёт '
     'до десяти минут'),

    ('CE6', CS,
     '    _lastPullAt = null;\n    _armDeviceMeTimer();',
     '    _armDeviceMeTimer();',
     'не сбрасывать отсчёт скачивания при снятии отказа — короткая '
     'приостановка снова оставит обмен молчать'),

    ('CE7', CS,
     '      // v0.2.2+201. Здесь стояло обоснование',
     "      // gated — syncOnce's probe is enough traffic.\n"
     '      // v0.2.2+201. Здесь стояло обоснование',
     'вернуть ложное обоснование молчания сердцебиения'),

    ('CE8', CS,
     '    _setStatus(CloudSyncStatus.syncing);',
     '    _status = CloudSyncStatus.syncing;',
     'вернуть прямую запись на входе цикла — полоса снова гаснет в момент '
     'начала обмена'),

    ('CE9', CS,
     "      case 'deletion_pending':\n        return CloudSyncStatus.accountDeletionPending;",
     "      case 'deletion_pending_unused':\n        return CloudSyncStatus.accountDeletionPending;",
     'выбить одно из шести значений словаря состояний'),

    # Вторая мутация того же гейта: часовой на незнакомом значении. Без
    # него седьмое значение или опечатка сервера СНИМУТ полосу — это
    # опаснее, чем лишняя полоса.
    ('CE9', CS,
     "    if (next == null && raw != 'approved') {",
     '    if (false) {',
     'убрать часового на незнакомом состоянии — непонятое слово снимет '
     'полосу и возобновит обмен в стену'),

    ('CE10', CS,
     '  bool get accountNeedsAttention => accountGateStringKey(_status) != null;',
     '  bool get accountNeedsAttention => _gatedStates.contains(_status);',
     'развести признак полосы и её текст по разным спискам — экран снова '
     'сможет упасть на восклицательном знаке'),

    # ─── эра CF (+202) «Порог охвата, изоляция, немые отбраковки» ────
    ('CF1', CONN,
     '  static const double _kSohMinDeltaSocPct = 40.0;',
     '  static const double _kSohMinDeltaSocPct = 20.0;',
     'развести два порога охвата — одна таблица получит две несравнимые '
     'оценки'),
    ('CF2', HT,
     '      if (row != null && row.deltaSocCovered < _kHalSohMinDeltaSocPct) {',
     '      if (false) {',
     'снять отбор при чтении в пути HAL — узкая старая запись снова '
     'доедет до экрана'),
    ('CF3', CONN,
     '        if (row.deltaSocCovered < _kSohMinDeltaSocPct) {',
     '        if (false) {',
     'снять отбор при чтении в пути адаптера — узкая запись id=1 встанет '
     'на место отвергнутой id=2'),
    ('CF4', DSH,
     "    final sohBms = svc.readNumeric('790', '0029');",
     "    final double? sohBms = null;",
     'убрать источник нижней ступени лестницы — на месте отвергнутой '
     'оценки окажется прочерк вместо числа машины'),
    ('CF5', DW,
     '            minDeltaSocPct: hal.halSohMinDeltaSocPct,',
     '            minDeltaSocPct: 40.0,',
     'вписать порог в объяснение числом — объяснение разойдётся с '
     'проверкой при следующей смене порога'),
    ('CF6', HT,
     "    // _continuousWindow (30 с) убрана — она противоречила этой.\n"
     "    'insulation_resistance',",
     "    // _continuousWindow (30 с) убрана — она противоречила этой.",
     'убрать изоляцию из событийных — срок годности снова погасит '
     'разрешение показывать'),
    ('CF6', HT,
     "    // одной строки здесь.\n    'insulation_resistance',",
     '    // одной строки здесь.',
     'убрать изоляцию из удерживаемых — значение перестанет доходить до '
     '_lastGood, и ячейка снова станет пустой навсегда'),
    ('CF6', HT,
     '    if (_eventDriven.contains(name)) return s.value;',
     '',
     'вернуть срок годности событийному значению — разрешение показывать '
     'переживёт само значение, и ячейка станет пустой при живом '
     'разрешении'),
    ('CF7', HT,
     "      unawaited(AutostartArm.write(\n"
     "          'soh-drop: нет заряда на начало сессии, считать не из чего'));\n"
     "      return;",
     '      return;',
     'вернуть молчание первому раннему выходу — сессия снова исчезнет '
     'без следа'),
    ('CF8', DVW,
     '                          maxLines: 1,\n'
     '                          overflow: TextOverflow.ellipsis,\n',
     '',
     'снять ограничение длины с подписи на драйверском экране — длинный '
     'текст снова переполнит строку в Row'),
    ('CF7', HT,
     "      unawaited(AutostartArm.write('soh-drop: '\n"
     "          'расчёт ${sohPct.toStringAsFixed(1)}% вне коридора 50…110% · '\n"
     "          'охват ${deltaSocPct.toStringAsFixed(1)}% · '\n"
     "          'набрано ${chargeAh.toStringAsFixed(1)} А·ч'));",
     "      unawaited(AutostartArm.write('soh-drop: '\n"
     "          'расчёт вне коридора 50…110%'));",
     'оставить запись, но снять из неё все числа — журнал перестанет '
     'объяснять, насколько результат вышел за коридор'),

    # ── ЭРА CG (+203) ──
    #
    # Эра закрывает дефект, который церемония пропускала восемь версий:
    # страж, отбраковывающий 100 % данных, оставался зелёным, потому что
    # ни один прибор не смотрел на числа из машины. Мутации ниже бьют по
    # каждому гейту эры с обеих сторон.

    ('CG1', HT,
     "    'insulation_resistance': (0.01, 100),",
     "    'insulation_resistance': (1000, 100000),",
     'вернуть стража изоляции в килоомы — ровно тот дефект, что жил с '
     '+84 и отбраковывал все замеры до единого'),
    ('CG1', HT,
     "    'insulation_resistance': (0.01, 100),",
     "    'insulation_resistance': (1.0, 100),",
     'поднять низ стража до единицы — настоящее падение изоляции будет '
     'выброшено вместе с мусором, то есть ячейка промолчит именно тогда, '
     'когда обязана заговорить'),

    ('CG2', HT,
     "    return _heldValue('insulation_resistance', _coreHold);",
     "    final raw = _heldValue('insulation_resistance', _coreHold);\n"
     "    return raw == null ? null : raw * 0.001;",
     'вернуть второе умножение в геттер — на экране будет 0,0147 вместо '
     '14,7'),
    ('CG2', HT,
     '      _insulBaselineMOhm = med;',
     '      _insulBaselineMOhm = med * 0.001;',
     'вернуть умножение в расчёт нормы — приговор станет сравнивать '
     'настоящее число с нормой в тысячу раз меньшей'),
    # +228: масштаб изоляции живёт в вендорной таблице p155 (перекрытие снято).
    ('CG2', KT + 'hal/TelemetryDecoderTable.kt',
     '            Decoder("insulation_resistance", "MΩ", ValueSource.INT, scale = 0.001,',
     '            Decoder("insulation_resistance", "MΩ", ValueSource.INT, scale = 1.0,',
     'снять масштаб со стороны Kotlin — придут килоомы, и на экране '
     'окажется четырёхзначное число мегаом'),

    ('CG3', HT,
     "    'speed': (0, 220),",
     "    'speed': (0, 100),",
     'сузить стража скорости ниже наблюдённого максимума 121 — на трассе '
     'скорость будет молча пропадать'),
    ('CG3', HT,
     "    'pack_current': (-600, 600),",
     "    'pack_current': (-100, 600),",
     'сузить стража тока заряда ниже наблюдённых −193 А — быстрая зарядка '
     'станет невидимой'),

    ('CG4', HT,
     "    'motor_rpm': (-25000, 25000),",
     "    'motor_rpm': (0, 25000),",
     'вернуть стража оборотов к нулю — задний ход снова выбросит 2 % '
     'замеров, и на панели обороты в нём погаснут'),

    ('CG5', TAB,
     '            Decoder("speed", "km/h", ValueSource.INT,',
     '            Decoder("odometer", "km/h", ValueSource.INT,',
     'подписать фид чужим утверждённым именем — пара с каталогом '
     'разойдётся'),
    ('CG5', TAB,
     '        put("BYDAutoStatisticDevice|0x47300018",',
     '        put("BYDAutoStatisticDevice|0x47300019",',
     'завести фид, которого в каталоге нет вовсе — так и появляются '
     'выдуманные адреса'),

    ('CG6', TAB,
     '            Decoder("cell_idx_lowest", "", ValueSource.INT,',
     '            Decoder("cell_idx_highest", "", ValueSource.INT,',
     'вернуть перекрещенную подпись младшему номеру ячейки'),
    ('CG6', TAB,
     '            Decoder("cell_idx_highest",  "", ValueSource.INT,',
     '            Decoder("cell_idx_lowest",  "", ValueSource.INT,',
     'вернуть перекрещенную подпись старшему номеру ячейки'),

    ('CG7', IS_,
     '    final names = <String>[kStagedName, kFixedName];',
     '    final names = <String>[];',
     'опустошить список известных имён — единственная работающая на '
     'машине ступень поиска перестанет искать'),
    ('CG7', IS_,
     "        await consider(f, n == kStagedName ? 'staged' : 'fixed');",
     '        continue;',
     'выпотрошить первую ступень, оставив её литерал на месте — найденный '
     'файл не дойдёт до отбора'),

    ('CG8', DM,
     '    final bool isPhone = hal.platformProbed && !hal.canUseHal;',
     '    final bool isPhone = !hal.canUseHal;',
     'спросить признак до окончания опроса платформы — на холодном старте '
     'кнопки подменятся под пальцем'),
    ('CG8', DM,
     '            if (isPhone)\n'
     '            Padding(\n'
     '              padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),\n'
     '              child: OutlinedButton.icon(\n'
     '                icon: const Icon(Icons.attach_file),',
     '            if (!hal.canUseHal)\n'
     '            Padding(\n'
     '              padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),\n'
     '              child: OutlinedButton.icon(\n'
     '                icon: const Icon(Icons.attach_file),',
     'завести кнопке собственную проверку устройства — два признака '
     'разойдутся молча'),

    ('CG9', L10,
     "    'dataimp.help_title': 'Не получилось?',",
     '',
     'снять новый ключ из русского набора — на русском экране появится '
     'английская строка'),
    ('CG9', L10,
     "    'dataimp.step1': '1. In the car file manager pick the archive, press '",
     "    'dataimp.intro': 'Reads an export archive back.',\n"
     "    'dataimp.step1': '1. In the car file manager pick the archive, press '",
     'вернуть снятый ключ в один из языков — мёртвые ключи так и '
     'накапливаются'),

    # CC4 держал только вторую половину своего условия: мутация на
    # побочное действие В ГЕТТЕРЕ появилась только сейчас, вместе с
    # починкой окна гейта. +203.
    ('CC4', HT,
     "    return _heldValue('insulation_resistance', _coreHold);",
     '    unawaited(refreshInsulationBaseline());\n'
     "    return _heldValue('insulation_resistance', _coreHold);",
     'вернуть побочное действие в геттер, читаемый на каждой перерисовке'),

    # CH1 — полный паритет наборов, +204. Обе стороны: ключ, потерявший
    # русскую половину, и ключ, потерявший английскую.
    ('CH1', L10,
     "    'settings.dtc.title': 'Диагностика (DTC)',",
     '',
     'снять русский перевод — ключ снова живёт только в английском '
     'наборе'),
    ('CH1', L10,
     "    'settings.dtc.title': 'Diagnostics (DTC)',",
     '',
     'снять английскую половину — русский ключ остаётся без пары'),

    # CH2 — удалённые ключи, +204. Обе карты: возврат в английскую и
    # возврат в русскую.
    ('CH2', L10,
     "    'settings.adapter.not_connected': 'Not connected',",
     "    'settings.adapter.title': 'ELM327 BLE adapter',\n"
     "    'settings.adapter.not_connected': 'Not connected',",
     'вернуть мёртвый ключ в английскую карту'),
    ('CH2', L10,
     "    'trip.charging_power': 'Мощность зарядки',",
     "    'trip.charging_power': 'Мощность зарядки',\n"
     "    'trip.hv_bus_v': 'Напряжение шины HV',",
     'вернуть мёртвый ключ в русскую карту'),

    # CH3 — подсказки экрана зарядки, +204. Обе иголки по очереди.
    ('CH3', CW,
     "          label: S.of('chg.counter_hdr'),\n"
     "          value: counterRaw != null ? '$counterRaw' : '—',\n"
     "          hint: '',",
     "          label: S.of('chg.counter_hdr'),\n"
     "          value: counterRaw != null ? '$counterRaw' : '—',\n"
     "          hint: S.of('chg.counter_raw'),",
     'вернуть подсказку сырого счётчика на экран зарядки '
     '(якорь перепришпилен в +205: подпись стала ключом)'),
    ('CH3', CW,
     "        hint: chargedFromStart ? '' : sinceLaunchHint,\n"
     "      ),\n"
     "      _Metric(\n"
     "        label: S.of('chg.soc_gain'),",
     "        hint: 'ΔSOC × pack kWh',\n"
     "      ),\n"
     "      _Metric(\n"
     "        label: S.of('chg.soc_gain'),",
     'вернуть формулу прироста заряда на видимую плитку (якорь '
     'перепришпилен в +218: подсказка плитки «заряжено» стала условной '
     'в +212, серии CH–CL с тех пор не прогонялись)'),

    # CI1 — цепь ротации, +205. По мутации на каждое звено.
    ('CI1', CONN,
     "      unawaited(_rotateHalRetention());",
     "",
     'выбить крюк ротации из финализатора поездки'),
    ('CI1', CONN,
     "      final n = await db.rotateHalSamples(\n"
     "          DateTime.now().subtract(Duration(days: days)));",
     "      final n = 0;",
     'выбить вызов базы из метода ротации'),
    ('CI1', DB,
     "            ..limit(1, offset: batch - 1))",
     "            )",
     'сломать граничную порционность — удаление одним запросом'),
    ('CI1', IS_,
     "    'hal_retention_days',",
     "",
     'выбить ключ настройки из списка переезжающих prefs'),

    # CI2 — расшифровка источника, +205.
    ('CI2', DW,
     "                              color: context.colors.fg.white54)),\n"
     "                    ],\n"
     "                  ],\n"
     "                ),\n"
     "              ],\n"
     "            ),\n"
     "          ],\n"
     "        ),\n"
     "      ),\n"
     "    );\n"
     "  }\n"
     "}",
     "                              color: context.colors.fg.white54)),\n"
     "                    ],\n"
     "                  ],\n"
     "                ),\n"
     "              ],\n"
     "            ),\n"
     "            Text(\n"
     "                'live · avg cell × series count  ·  hv bus · "
     "790/0x0015 (post-contactor)',\n"
     "                style: TextStyle(fontSize: 11, color: context.colors.fg.grey)),\n"
     "          ],\n"
     "        ),\n"
     "      ),\n"
     "    );\n"
     "  }\n"
     "}",
     'вернуть расшифровку источника под напряжение пака'),

    # CI3 — нарисованность ключей, +205.
    ('CI3', CW,
     "        label: S.of('chg.imax_hdr'),",
     "        label: 'I-MAX SET',",
     'снять отрисовку ключа — ключ есть в картах, но не рисуется'),

    # CJ1 — автопоказ зарядки, +206. Обе половины проводки.
    ('CJ1', HUS,
     "                autoPushWhenVisible: true,",
     "                autoPushWhenVisible: _index == 0,",
     'вернуть ГУ старое условие — автопоказ снова только с «Вождения»'),
    ('CJ1', HM,
     "        // Auto-push only when the user is on Dashboard (index 0).\n"
     "        autoPushWhenVisible: _index == 0,",
     "        // Auto-push only when the user is on Dashboard (index 0).\n"
     "        autoPushWhenVisible: true,",
     'выровнять телефон под ГУ — автопоказ с любой вкладки телефона'),
    ('CJ1', HM,
     "        autoPushWhenVisible: true,\n"
     "        // v0.1.62+161 (§6.11): sticky plate on every tab but «Замеры».\n"
     "        showAtlasPlate: _index != 2,",
     "        autoPushWhenVisible: _index == 0,\n"
     "        // v0.1.62+161 (§6.11): sticky plate on every tab but «Замеры».\n"
     "        showAtlasPlate: _index != 2,",
     'вернуть BZ3 старое условие — высокий каркас снова ждёт «Вождение»'),

    # CK1 — цепь флага кабеля, +207. По мутации на звено.
    # v0.2.37+236: запись — в вендорной таблице recon p159.
    ('CK1', KT + 'hal/TelemetryDecoderTable.kt',
     '            Decoder("charger_connect_state", "", ValueSource.INT,',
     '            Decoder("charger_connect_candidate", "", ValueSource.INT,',
     'выбить запись декодера — события снова режутся в drop'),
    ('CK1', HT,
     "    // пропадает на первом же удержании _lastGood.\n    'charger_connect_state',",
     "    // пропадает на первом же удержании _lastGood.",
     'выбить имя из липких — флаг умирает на первом удержании'),
    ('CK1', CB,
     'bool _chargingSessionNow(ConnectionService svc, HalTelemetryService hal) =>\n'
     '    svc.isCharging ||\n'
     '    (hal.halChargerConnected ?? false) ||\n'
     '    hal.halChargingActive;',
     'bool _chargingSessionNow(ConnectionService svc, HalTelemetryService hal) =>\n'
     '    svc.isCharging;',
     'ослепить помощник до одного OBD-источника'),
    ('CK1', CB,
     '        if (mounted &&\n'
     '            _chargingSessionNow(context.read<ConnectionService>(),\n'
     '                context.read<HalTelemetryService>())) {\n'
     '          _openChargingScreen(context);\n'
     '        }',
     '        if (mounted && svc.isCharging) _openChargingScreen(context);',
     'вернуть перепроверке показа голый OBD-предикат'),
    ('CK1', CB,
     '      body: _chargingSessionNow(svc, hal)\n'
     '          ? const ChargingViewWide()',
     '      body: svc.isCharging\n'
     '          ? const ChargingViewWide()',
     'вернуть развилке маршрута голый OBD-предикат'),
    ('CK1', DVT,
     '    final isCharging = svc.isCharging || hal.halChargingActive;',
     '    final isCharging = svc.isCharging;',
     'ослепить значок ⚡ на BZ3'),

    # CI1 (+208) — второй финализатор. Обе стороны нового звена.
    ('CI1', HT,
     "    unawaited(_rotateHalRetention());",
     "",
     'выбить крюк ротации из финализатора машины HAL'),
    ('CI1', HT,
     "      final n = await db.rotateHalSamples(\n"
     "          DateTime.now().subtract(Duration(days: days)));",
     "      final n = 0;",
     'выбить вызов базы из метода ротации машины HAL'),

    # CL1 — стражи +208. Снятие и порча смысловой границы.
    ('CL1', HT,
     "    'cell_temp_lowest': (-40, 150),",
     "",
     'снять страж cell_temp_lowest — мусор 1e9 снова проходит'),
    ('CL1', HT,
     "    'cell_temp_lowest': (-40, 150),",
     "    'cell_temp_lowest': (-40, 2000000000),",
     'растянуть температурную полосу до мусора'),

    # CL2 — цепь пистолета. Kotlin-имя, липкость, заголовок.
    ('CL2', KT + 'hal/TelemetryDecoderTable.kt',
     '            Decoder("charging_gun_connect_state", "", ValueSource.INT,',
     '            Decoder("charging_gun_connect_candidate", "", ValueSource.INT,',
     'вернуть кандидатское имя — переименование наполовину'),
    ('CL2', HT,
     "    'charging_gun_connect_state',\n    // v0.2.37+236: состояние зарядки по HAL — тоже событийное.",
     "    // v0.2.37+236: состояние зарядки по HAL — тоже событийное.",
     'выбить тип пистолета из липких'),
    ('CL2', CB,
     "    final gunType = hal.halChargerTypeLabel;",
     "    final String? gunType = null;",
     'отвязать заголовок от типа пистолета'),

    # CM1 — экран зарядки на HAL, +210.
    ('CM1', CW,
     '    if (!svc.isBleConnected) return const SizedBox.shrink();',
     '',
     'вернуть карточку UDS-лога на ГУ без донгла'),
    # v0.2.14+213: анкер переехал из экрана в `resolveChargePowerKw` вместе
    # с самой цепочкой — её ждали баннер и фаза. Предмет мутации тот же:
    # отрезать HAL от выбора мощности.
    # v0.2.16+215: выражение стало возвратом числа — наклон ушёл, запись
    # тоже. Предмет тот же.
    ('CM1', SR,
     '  return kwObd > 0 ? kwObd : (kwHal ?? 0);',
     '  return kwObd;',
     'отрезать HAL-цепочку мощности — экран снова показывает тире'),
    ('CM1', CW,
     '      final hh = hal.halChargingHistory;',
     '      final hh = <HalChargePoint>[];',
     'отрезать HAL-историю — графики снова пустые'),
    # v0.2.13+212: анкер переписан вслед за расширением условия в +212
    # (память сессии по 2.6). Предмет мутации тот же — СНЯТЬ условие
    # целиком, а не сузить его; сужение проверяет CO2.
    ('CM1', CW,
     '      if (svc.isBleConnected || svc.chargingSessionSawDongle) ...[',
     '      ...[',
     'вернуть донгловые плитки на ГУ'),

    # CM2 — неисправности, +210.
    ('CM2', ST_,
     '                    ..._issueLines(status.issueRaw!, fg),',
     "                    Text(status.issueRaw!,\n"
     "                        style: TextStyle(\n"
     "                            fontSize: 12,\n"
     "                            color: fg,\n"
     "                            fontFamily: 'monospace')),",
     'вернуть сырой JSON на экран'),

    # CM3 — пистолет первичен, +210.
    ('CM3', HT,
     "    final gun = halValue('charging_gun_connect_state');\n"
     "    if (gun != null) return gun >= 1.5;\n"
     "    final v = halValue('charger_connect_state');",
     "    final v = halValue('charger_connect_state');",
     'вернуть флаг-первичность — AC-сессии снова без кабельного сигнала'),

    # CN1 — ворот 0.0 на экране мощности, +211.
    # v0.2.14+213: ворот переехал туда же, что и цепочка. Предмет тот же.
    ('CN1', SR,
     '  final kwHal = (kwHalRaw != null && kwHalRaw > 0) ? kwHalRaw : null;',
     '  final kwHal = kwHalRaw;',
     'вернуть живой 0.0 в цепь — наклон снова гасится, экран мигает «—»'),

    # CN2 — поэлементный разбор неисправностей, +211.
    ('CN2', ST_,
     '    if (it is! Map) continue;',
     '    if (it is! Map) throw const FormatException();',
     'вернуть общий throw — одна битая метка роняет весь список в сырой JSON'),

    # CO1 — честная подпись сумм сессии, +212. Два конца одной цепи:
    # снимок в сервисе и выбор источника на экране.
    ('CO1', CONN,
     '      _chargingSessionFromStart = _sawIdleBeforeCharge;',
     '      _chargingSessionFromStart = true;',
     'вернуть слепой якорь — суммы после рестарта снова притворяются '
     '«с момента подключения»'),

    ('CO1', CW,
     "    final String sinceLaunchHint = S.of('chg.since_app_launch');",
     "    final String sinceLaunchHint = S.of('chg.since_plugin');",
     'подменить подпись обратно — экран снова врёт о начале сумм'),

    # CO2 — липкие плитки донгла, +212. Экранное ИЛИ и запись флага.
    ('CO2', CW,
     '      if (svc.isBleConnected || svc.chargingSessionSawDongle) ...[',
     '      if (svc.isBleConnected) ...[',
     'вернуть мгновенный BLE в условие — плитки донгла снова мигают'),

    ('CO2', CONN,
     '    if (isBleConnected) _chargingSessionSawDongle = true;',
     '    if (false) _chargingSessionSawDongle = true;',
     'перестать запоминать донгл — память сессии пуста, ИЛИ вырождается '
     'в прежнее мигание'),

    # CP1 — баннер перестал читать донгл, +213. Два конца: подключение
    # живых источников и отсутствие мёртвого вызова.
    ('CP1', CB,
     '    final kw = resolveChargePowerKw(hal, svc);',
     '    final kw = svc.chargingPowerKw;',
     'вернуть баннеру мощность только через донгл — на голове снова '
     '«запуск…»'),

    ('CP1', CB,
     '    final soc = resolveUiSocPct(hal, svc);',
     "    final soc = svc.readNumeric('790', '0005');",
     'вернуть SOC через мёртвый UDS-вызов'),

    # CP2 — фаза живёт на любом источнике, +213.
    ('CP2', CW,
     '    final phase = resolveChargingPhase(hal, svc);',
     '    final phase = svc.chargingPhase;',
     'вернуть фазу на путь через донгл — вечный «анализ…» на голове'),

    ('CP2', SR,
     '      for (final p in halHist) {',
     '      for (final p in <HalChargePoint>[]) {',
     'отрезать HAL-историю от пика мощности — CV не отличить от CC'),

    # CP3 — высоты из замера и честный канон, +213.
    ('CP3', CW,
     '            final raw = box.maxHeight - chip - gaps - _kBottomStripH;',
     '            final raw = 800.0 - 196.0;',
     'вернуть выдуманную высоту из макета вместо замеренной'),

    ('CP3', CW,
     '                : (free * _kHeroShare)\n                    .clamp(_kHeroMinH, free - _kChartsMinH);',
     '                : free * _kHeroShare;',
     'снять нижние пороги — при мелком холсте графики уходят в минус'),

    ('CP3', RSP,
     '///   - HEAD UNIT LANDSCAPE (e.g. BZ5): 1280 × 656 dp at dpr 1.5, 15.6".',
     '///   - HEAD UNIT LANDSCAPE (e.g. BZ5): 2175 × 1224 dp, 15.6" 16:9 2.5K.',
     'вернуть в канон завышенный размер — следующий читатель снова '
     'посчитает от него'),

    # CP4 — текст не обрезается и читается, +213.
    ('CP4', CW,
     '        reservedSize: 54,',
     '        reservedSize: 38,',
     'вернуть тесную ось — метки милливольт снова лезут на линии'),

    # CQ1 — событийный ток и видимое удержание, +214.
    ('CQ1', HTS,
     "    'pack_current',\n  };",
     '  };',
     'вернуть току срок годности 90 с — на AC мощность снова гаснет между '
     'редкими событиями'),

    ('CQ1', CW,
     '            if (hal.halPackCurrentHeld)',
     '            if (false)',
     'спрятать признак удержания — минутной давности ток выглядит свежим'),

    # CQ2 — фаза судит по заряду, а не по мощности, +214.
    ('CQ2', SR,
     '  if (soc != null && soc >= 95) {',
     '  if ((soc != null && soc >= 95) || (powerKw > 0 && powerKw < 3.0)) {',
     'вернуть порог по мощности — «Почти готово» снова при 17 % на AC'),

    # CQ3 — шаг меток и честная подпись, +214.
    ('CQ3', CW,
     '        interval: (maxY - minY) <= 0 ? null : (maxY - minY) / 4,',
     '        interval: null,',
     'снять шаг меток — подписи осей снова дублируются и налезают'),

    # v0.2.16+215: подпись стала «напряжение × ток пака» — окна нет вовсе.
    # Предмет тот же: подпись не должна описывать несуществующий источник.
    ('CQ3', L10,
     "    'chg.power_formula': 'напряжение × ток батареи',",
     "    'chg.power_formula': 'Среднее по росту заряда · окно 5 мин',",
     'вернуть подпись про окно счётчика, которого больше нет'),

    # CR1 — точное напряжение липкое и любое _useHal-имя имеет держатель,
    # +215. Первая мутация роняет и CC5, и CR1, и CR3 — это ожидаемо: три
    # гейта смотрят на одну дыру с трёх сторон (имя, устройство, поток).
    ('CR1', HTS,
     "    'pack_voltage_fine',\n    // v0.1.29+82: brake_pedal is EDGE-triggered",
     "    // v0.1.29+82: brake_pedal is EDGE-triggered",
     'выбить точное напряжение из липких — мощность снова живёт от '
     'всплесков грубого канала'),
    ('CR1', HTS,
     "    final v = _useHal('pack_voltage_fine')",
     "    final v = _useHal('pack_voltage_fine_x')",
     'спросить через _useHal имя без держателя — разрешение без значения'),

    # CR2 — в цепочке мощности два звена и ни одного «≈», +215.
    ('CR2', SR,
     '  return kwObd > 0 ? kwObd : (kwHal ?? 0);',
     '  final kwSlope = kwHal == null ? hal.halEnergySlopePowerKw : null;\n'
     '  return kwObd > 0 ? kwObd : (kwHal ?? kwSlope ?? 0);',
     'вернуть наклон счётчика третьим звеном'),
    ('CR2', CW,
     "          value: kw > 0 ? kw.toStringAsFixed(1) : '—',",
     "          value: kw > 0 ? '≈${kw.toStringAsFixed(1)}' : '—',",
     'вернуть знак приблизительности на экран'),
    ('CR2', HTS,
     '      kw: halChargePowerKw,',
     '      kw: halChargePowerKw ?? halEnergySlopePowerKw,',
     'вернуть наклон в точки истории графика'),

    # CR3 — зеркало на реальном потоке, +215. Мутация ломает предмет
    # зеркала — окно удержания напряжения — и после этого модель «как
    # стало» перестаёт покрывать 100 % минут.
    ('CR3', HTS,
     '  static const _coreHold = Duration(seconds: 90);',
     '  static const _coreHold = Duration(seconds: 9);',
     'сузить окно удержания в КОДЕ — зеркало читает его оттуда, покрытие '
     'падает'),

    # CS1 — пометка удержания после 5 минут и в минутах, +216.
    ('CS1', HTS,
     '  static const Duration _kCurrentFreshFor = Duration(minutes: 5);',
     '  static const Duration _kCurrentFreshFor = Duration(seconds: 20);',
     'вернуть порог 20 с — пометка горит 85 % времени на AC'),
    ('CS1', CW,
     "                  '{n}', '${hal.halPackCurrentAgeMin ?? 0}')",
     "                  '{n}', '${hal.halPackCurrentAgeSec ?? 0}')",
     'вернуть секунды — «1146 с назад» на экране'),

    # CS2 — фаза по-водительски, без оценочного цвета, +216.
    ('CS2', L10,
     "    'chg.cc_phase': 'Полная мощность',",
     "    'chg.cc_phase': 'CC фаза',",
     'вернуть инженерный «CC фаза»'),
    ('CS2', CW,
     '      ChargingPhase.cv => context.colors.fg.white,',
     '      ChargingPhase.cv => context.colors.fg.orangeAccent,',
     'вернуть оранжевый CV — норма выглядит предупреждением'),

    # CS3 — одно время на всех экранах, +216.
    ('CS3', CW,
     '    final etaEff = resolveEtaSeconds(hal, svc);',
     '    final etaEff = hal.halEtaToFullSeconds;',
     'вернуть экрану свой ETA по темпу SOC — два времени на двух экранах'),
    ('CS3', 'lib/screens/wide/dashboard_wide.dart',
     "      if (etaH100 != null) '→100% ${fmtH(etaH100!)}',",
     "      if (powerKw > 0.1 && socPct != null)\n"
     "        '→100% ${fmtH((100 - socPct!) / 100 * 65.28 / powerKw)}',",
     'вернуть широкому дэшборду свою формулу'),

    # CS4 — перетык не обнуляет сессию, +216.
    ('CS4', HTS,
     '        if (now.difference(_halChargePausedAt!) < _kHalChargeReplugGrace) {\n'
     '          return;\n        }',
     '',
     'закрывать сессию первым кадром без зарядки — пауза зарядника '
     'обнуляет «старт N %»'),

    # CS5 — подписи на своих местах, +216.
    ('CS5', CW,
     "              if (gain != null)\n"
     "                S.of('chg.gain_since').replaceFirst('{n}', gain.toStringAsFixed(2)),\n"
     "            ],\n          ),\n        ),\n    ];",
     "            ],\n          ),\n        ),\n    ];",
     'убрать прирост с плитки ЗАРЯД'),

    # CS6 — статические обращения разрешаются, +217. Ровно та строка, что
    # уронила сборку +216 в CI.
    ('CS6', SR,
     '      (targetPct - soc) / 100 * Bz5Model.batteryCapacityKwh / kw;',
     '      (targetPct - soc) / 100 * ConnectionService.batteryCapacityKwh / kw;',
     'вернуть обращение к члену, которого нет в классе — сборка снова падает'),

    # CT1 — необработанные асинхронные ошибки идут в кольцо, +218.
    ('CT1', MN,
     '  PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {',
     '  final unusedHook = (Object error, StackTrace stack) {',
     'снять хук — ошибки снова уходят в движок мимо кольца'),

    # CT2 — кольцо едет в каждом экспорте, +218.
    ('CT2', ES,
     '      archive.addFile(ArchiveFile(kAppLogEntry, logBytes.length, logBytes));',
     '      // app log entry dropped from the archive',
     'убрать файл из архива, оставив подсчёт — экспорт молчит о журнале'),
    ('CT2', ES,
     "      'app_log_lines': appLogLines,\n",
     '',
     'убрать объём кольца из metadata — читатель не знает, что покрыто'),

    # CT3 — ни одна запись в базу из HAL-сервиса не падает молча, +218.
    ('CT3', HTS,
     '          numeric: value,\n'
     '        )\n'
     "        .catchError((Object err) => _noteDbFailure('insertHalSignal', err));",
     '          numeric: value,\n'
     '        )\n'
     '        .catchError((_) => 0);',
     'вернуть 3-секундному логгеру глотание отказа'),
    ('CT3', HTS,
     "      _noteDbFailure('openHalTripRow', e);",
     '      // silent again',
     'открытие строки поездки снова падает без слова'),
    ('CT3', HTS,
     '    if (last != null && now - last < _kDbFailLogGap) {',
     '    if (last == null && now - now < _kDbFailLogGap) {',
     'снять паузу 30 с — умирающая база затапливает кольцо'),
    ('CT3', HTS,
     '    final now = _dbFailClock.elapsed;',
     '    final now = DateTime.now().difference(DateTime(2026));',
     'вернуть паузе стенные часы — прыжок времени на старте глушит лог'),
    ('CT3', CONN,
     "        debugPrint('charging log: pack_v_sum_of_cells write failed: $e');",
     '',
     'зарядный лог: запись pack V снова молчит'),

    # CT4 — analyze в CI: только ошибки, мягко, до сборки, +218.
    ('CT4', BY,
     '        run: flutter analyze --no-fatal-infos --no-fatal-warnings lib test',
     '        run: flutter analyze lib test',
     'снять флаги — сотни info делают шаг красным всегда'),
    ('CT4', BY,
     '        continue-on-error: true\n'
     '        run: flutter analyze',
     '        run: flutter analyze',
     'сделать шаг жёстким против решения владельца'),
    ('CT4', BY,
     "        if: steps.analyze.outcome == 'failure'\n",
     '',
     'снять условие вердикта — аннотация не появляется, красный analyze '
     'невидим'),

    # CU1 — молчащий ECU пропускается, отказ — нет, +219.
    ('CU1', CONN,
     "            (errorCode == 'NO_DATA' || errorCode == 'TIMEOUT')",
     "            (errorCode != null)",
     'считать отказ 7F молчанием — живой ECU с «нет такого DID» пропускается'),
    ('CU1', CONN,
     "              if (r.error == 'NO DATA') {\n"
     "                // v0.2.20+219: the adapter got no answer from the ECU.\n",
     "              if (false) {\n"
     "                // v0.2.20+219: the adapter got no answer from the ECU.\n",
     'NO DATA снова пишется как EMPTY — молчащий ECU не пропускается никогда'),
    ('CU1', CONN,
     "          _sweepExitReason = 'silent_ecu';",
     "          _sweepExitReason ??= 'completed';",
     'выход по молчанию маскируется под completed — в notes не видно'),
    ('CU1', CONN,
     '  static const int kSweepSilentEcuProbes = 16;',
     '  static const int kSweepSilentEcuProbes = 1;',
     'порог 1 — первый же TIMEOUT выкидывает ECU'),

    # CU2 — очередь владеет каналом, +219.
    ('CU2', CONN,
     '  bool get sweepRunning => _sweepRunning || _sweepQueueRunning;',
     '  bool get sweepRunning => _sweepRunning;',
     'геттер не видит паузу между запусками — Live Log влезает в очередь'),
    ('CU2', CONN,
     "        if (exit != 'completed' && exit != 'silent_ecu') {",
     "        if (exit != 'completed') {",
     'молчащий ECU обрывает всю очередь'),
    ('CU2', CONN,
     '    if (_sweepQueueRunning) _sweepQueueCancelled = true;\n',
     '',
     'отмена останавливает один ECU, очередь едет дальше'),
    ('CU2', CONN,
     '    // v0.1.15: mutual exclusion with sweep — see runSweep for rationale.\n'
     '    if (sweepRunning) return null;',
     '    // v0.1.15: mutual exclusion with sweep — see runSweep for rationale.\n'
     '    if (_sweepRunning) return null;',
     'Live Log снова читает поле, а не геттер очереди'),
    ('CU2', 'lib/screens/sweep.dart',
     "      txList: ['722', '755', '716', '744', '760'],",
     "      txList: ['722', '755', '716', '744'],",
     'пресет климат-кандидатов потерял 760 при описании «722, 755, 716, 744, 760»'),

    # CU3 — ответ после 7F xx 78 не теряется, +219.
    ('CU3', 'lib/ble/elm327_client.dart',
     '      while (frames.length > 1 && _isPendingFrame(frames.first)) {',
     '      while (false && _isPendingFrame(frames.first)) {',
     'снова собирать «подожди» вместо настоящего ответа'),
    ('CU3', 'lib/ble/elm327_client.dart',
     "      frame.substring(6, 8) == '78';",
     "      frame.substring(6, 8) == '31';",
     'выкидывать «нет такого DID» вместо «подожди»'),

    # CU4 — пресеты имён из реестра, общий лимит, +219.
    ('CU4', 'lib/screens/live_log.dart',
     '    allBz5Ecus.where((e) => e.detailed == null).toList();',
     '    allBz5Ecus.toList();',
     'опрашивать и уже названные ECU — 30 вместо 24'),
    ('CU4', 'lib/screens/live_log.dart',
     '        if (_entries.length < ConnectionService.kLiveLogMaxDids)',
     '        if (_entries.length < 7)',
     'экран снова режет до 7 при лимите сервиса 10'),
    ('CU4', 'lib/data/ecu_registry.dart',
     "  EcuRegistryEntry(txId: '703', rxId: '70B', label: 'Unidentified (897B0)', partNumber: '897B0'),",
     "  EcuRegistryEntry(txId: '703', rxId: '70A', label: 'Unidentified (897B0)', partNumber: '897B0'),",
     'RX в реестре перестал быть TX + 8'),

    # CU6 — AC-кандидаты по каталогу, только журнал, +219.
    ('CU6', TAB,
     '            Decoder("ac_compressor_mode", "", ValueSource.INT,',
     '            Decoder("ac_defrost", "", ValueSource.INT,',
     'вернуть старое догадочное имя на fid кнопки A/C'),
    ('CU6', TAB,
     '        put("BYDAutoAcDevice|0x2FA00026",\n',
     '        put("BYDAutoAcDevice|0x2FA00027",\n',
     'декодер повешен на соседний fid — прогрев PTC снова молчит'),
    ('CU6', 'lib/services/hal_telemetry_service.dart',
     "    if (e.name.startsWith('ac_')) {\n      _logAcChange(e);\n      return;\n    }\n",
     '',
     'снять ветку — климат-тест не попадает в экспорт'),
    ('CU6', 'lib/services/hal_telemetry_service.dart',
     '    if (v == null || _acLastVal[e.name] == v) return;',
     '    if (v == null) return;',
     'писать каждое событие, а не изменение — журнал растёт без меры'),
    # CU5 — строки в обоих языках, +219.
    ('CU5', 'lib/l10n/strings.dart',
     "    'sw.queue_fmt': 'ECU {i} из {n}: {tx}',\n",
     '',
     'строка очереди пропала в русском'),

    # CV1 — один запрос за раз, +220.
    ('CV1', 'lib/ble/elm327_ble.dart',
     "    final run = _inflight.catchError((_) {}).then((_) => _sendRawNow(payload, timeout));",
     "    final run = _sendRawNow(payload, timeout);",
     'запросы снова идут параллельно — брошенный ответ попадает в чужой буфер'),
    ('CV1', 'lib/ble/elm327_ble.dart',
     "    _inflight = run.then((_) {}, onError: (_) {});\n",
     "",
     'хвост очереди не обновляется — ждать нечего'),

    # CV2 — запись ограничена, клин именуется, +220.
    ('CV2', 'lib/ble/elm327_ble.dart',
     "            .timeout(kWriteTimeout);",
     "            ;",
     'платформенная запись снова без предела'),
    ('CV2', 'lib/ble/elm327_ble.dart',
     "      } on TimeoutException {\n        _wedged = true;\n        throw const BleWedgedException();",
     "      } on TimeoutException {\n        throw const BleWedgedException();",
     'клин не запоминается — следующий запрос снова встанет за мёртвой записью'),
    ('CV2', 'lib/ble/elm327_ble.dart',
     "    _disconnected = false;\n    _wedged = false;",
     "    _disconnected = false;",
     'после переподключения транспорт навсегда «заклинен»'),

    # CV3 — повтор DID и выход ble_wedged, +220.
    ('CV3', CONN,
     "          if (attempt == 0 && _isSweepRetryable(errorCode)) {",
     "          if (false && _isSweepRetryable(errorCode)) {",
     'повтора нет — сдвиг канала снова портит строки'),
    ('CV3', CONN,
     "      errorCode == 'NULL_RESPONSE' ||\n",
     "      errorCode == 'NULL_RESPONSE' ||\n      errorCode == 'NO_DATA' ||\n",
     'повторять молчание ECU — удваивает время на мёртвом блоке'),
    ('CV3', CONN,
     "          if (_ble?.isWedged == true) {\n            errorCode = 'BLE_WEDGED';\n            _sweepExitReason = 'ble_wedged';\n            break;",
     "          if (false) {\n            errorCode = 'BLE_WEDGED';\n            _sweepExitReason = 'ble_wedged';\n            break;",
     'клин снова ждёт сторожевой таймер 180 с'),
    ('CV3', CONN,
     "              killed = true;\n              break;",
     "              break;",
     'kill из цикла попыток не доходит до цикла DID — вторая попытка после отмены'),
    ('CV3', CONN,
     "                  errorCode = 'MISALIGNED:$echoedDid≠$didHex:$raw';",
     "                  errorCode = 'MISALIGNED:$echoedDid≠$didHex';",
     'сырой ответ при MISALIGNED снова теряется'),

    # CV4 — опрос стоит на всю очередь, +220.
    ('CV4', CONN,
     "    final wasPolling = _polling;\n    if (wasPolling) {\n      _polling = false;\n      await _waitForPollIdle();\n    }\n\n    final runIds = <int>[];",
     "    final wasPolling = false;\n\n    final runIds = <int>[];",
     'опрос снова возобновляется между ECU'),

    # CV5 — реестр по номерам деталей, +220.
    ('CV5', 'lib/data/ecu_registry.dart',
     "  EcuRegistryEntry(txId: '752', rxId: '75A', label: 'Shared box 88162, address 3 of 4 (UNCONFIRMED)', partNumber: '8816203040'),",
     "  EcuRegistryEntry(txId: '752', rxId: '75A', label: 'BMS slave 3', partNumber: '8816203040'),",
     'старая догадка «BMS slave» вернулась на адрес общей коробки'),
    ('CV5', 'lib/screens/sweep.dart',
     "      name: 'Climate candidates',",
     "      name: 'BMS Slaves',",
     'пресет климат-кандидатов пропал с экрана'),

    # CV6 — разрешение чинится один раз, мост умеет очередь, +220.
    ('CV6', 'lib/services/hal_telemetry_service.dart',
     "    if (_permissionRepairTried) return;\n",
     "",
     'запрос разрешений на каждом старте потока — диалог в цикле'),
    ('CV6', 'lib/services/hal_telemetry_service.dart',
     "        if (_mode != HalSourceMode.obd2Only) {\n          await _stopStream();\n          await _startStream();\n        }\n        return;",
     "        return;",
     'разрешение выдано, а поток не перезапущен — AC молчит до перезагрузки'),
    ('CV6', 'lib/services/bridge_diag_service.dart',
     "        case 'bleStartSweepQueue':\n          body = _handleBleStartSweepQueue(args);\n          break;\n",
     "",
     'команда очереди не подключена к диспетчеру'),
    # CW1 — сырой кадр климата до декодера, по изменению пары, +221.
    ('CW1', KT + 'hal/DecodedStreamSink.kt',
     "        maybeEmitAcRaw(targetKey, subtype, intValue, doubleValue, timestampMs)\n",
     "",
     'сырой кадр климата больше не снимается'),
    ('CW1', KT + 'hal/DecodedStreamSink.kt',
     "        if (acRawLast.put(subtype, pair) == pair) return\n",
     "        acRawLast.put(subtype, pair)\n",
     'сравнение по изменению снято — пишется каждый кадр'),
    ('CW1', KT + 'hal/DecodedStreamSink.kt',
     "        val numeric: Double? = doubleValue ?: intValue?.toDouble()",
     "        val numeric: Double? = intValue?.toDouble() ?: doubleValue",
     'при обоих полях число берётся из int — ровно артефакт поездки 2'),
    ('CW1', KT + 'hal/DecodedStreamSink.kt',
     "        acRawLast.clear()\n        heatRawLast.clear()",
     "        heatRawLast.clear()",
     'смена адресата не сбрасывает память — новый адресат не видит текущее состояние'),

    # CW2 — оба пути довозят текст, +221.
    ('CW2', 'lib/services/hal_telemetry_service.dart',
     "    if (e.name.startsWith('ac_raw_')) {\n      _logAcRaw(e);\n      return;\n    }\n",
     "",
     'ac_raw уходит в ветку ac_ без текста'),
    ('CW2', 'lib/services/hal_telemetry_service.dart',
     "          text: e.text,\n",
     "",
     'живой путь пишет число без текста'),
    ('CW2', KT + 'hal/HalOut.kt',
     "            if (name.startsWith(AC_RAW_PREFIX) || name.startsWith(HEAT_RAW_PREFIX) ||\n                name.startsWith(STATE_RAW_PREFIX)) {\n                sb.append(line(e, name, ts))\n                kept++\n                continue\n            }\n",
     "",
     'журнал снова душит ac_raw по 3 с — второе нажатие теряется'),
    ('CW2', 'lib/services/hal_bg_journal.dart',
     "        text: t is String ? t : null,",
     "        text: null,",
     'читатель журнала теряет текст'),
    ('CW2', 'lib/data/database.dart',
     "              textValue: Value(r.text),\n",
     "",
     'пакетная вставка журнала не пишет текст'),

    # CW3 — мост узнаёт о токене от владельца токена, +221.
    ('CW3', 'lib/services/cloud_sync_service.dart',
     "    _announceClientToken('restore');\n",
     "",
     'восстановление снова пишет токен молча'),
    ('CW3', 'lib/services/cloud_sync_service.dart',
     "            _announceClientToken('pairing');\n",
     "",
     'привязка снова пишет токен молча'),
    ('CW3', 'lib/screens/settings.dart',
     "        onChanged: (v) async {\n          if (v) await bd.refreshTokenFromSharedStorage();",
     "        onChanged: bd.isRegistered ? null : (v) async {\n          if (v) await bd.refreshTokenFromSharedStorage();",
     'тумблер снова блокируется по токену в памяти'),
    ('CW3', 'lib/main.dart',
     "          lazy: false,\n          create: (ctx) {\n            final bd = BridgeDiagService(svc: widget.svc);",
     "          create: (ctx) {\n            final bd = BridgeDiagService(svc: widget.svc);",
     'мост снова создаётся только экраном настроек'),

    # CW4 — сеанс аккаунта из привязки, +221.
    ('CW4', 'lib/services/cloud_sync_service.dart',
     "              if (cb != null) unawaited(cb(acct));\n",
     "",
     'сеанс из привязки никуда не передаётся'),
    ('CW4', 'lib/services/account_auth_service.dart',
     "    if (_status == AccountAuthStatus.signedIn) {\n      debugPrint('AccountAuth: pairing session ignored — already signed in');\n      return;\n    }\n",
     "",
     'сеанс из привязки затирает действующий'),
    ('CW4', 'lib/main.dart',
     "            ctx.read<CloudSyncService>().onAccountSession =\n                auth.adoptPairingSession;\n",
     "",
     'колбэк сеанса не подключён'),

    # CW5 — свип уходит только готовым и только с uuid, +221.
    ('CW5', 'lib/services/cloud_sync_service.dart',
     "    if (!_uuidMapInitialDone) return;\n    final all = await _db.getAllSweepRuns();",
     "    final all = await _db.getAllSweepRuns();",
     'свипы снова уходят до маппинга — без uuid, по старому ключу'),
    ('CW5', 'lib/services/cloud_sync_service.dart',
     "      if (run.endedAt == null) return;\n",
     "",
     'незавершённый прогон снова уходит обрезанным'),
    ('CW5', 'lib/services/cloud_sync_service.dart',
     "      if (run.endedAt == null) return;\n",
     "      if (run.endedAt == null) continue;\n",
     'курсор перешагивает незавершённый прогон'),

    # CW6 — брошенные прогоны закрываются, курсор сбрасывается один раз, +221.
    ('CW6', 'lib/data/database.dart',
     "          ? '${r.notes} | exit=orphaned'\n          : 'exit=orphaned';",
     "          ? r.notes\n          : null;",
     'брошенный прогон закрывается без метки exit=orphaned'),
    ('CW6', 'lib/main.dart',
     "    final orphans = await db\n        .closeOrphanSweepRuns()\n        .timeout(const Duration(seconds: 5));",
     "    final orphans = 0;",
     'брошенные прогоны на старте не закрываются'),
    ('CW6', IS_,
     "    await prefs.remove(sweepRewindKey);\n",
     "",
     'флаг сброса переезжает из текущей установки, а не из архива'),
    ('CW6', IS_,
     "  static const String sweepRewindKey = 'cloud_sync_sweep_rewind_221';",
     "  static const String sweepRewindKey = 'cloud_sync_sweep_rewind';",
     'литерал флага разошёлся с сервисом'),
    ('CW6', 'lib/services/cloud_sync_service.dart',
     "      await prefs.setInt(_kCursorSweep, 0);\n      await prefs.setBool(_kSweepRewindDone, true);",
     "      await prefs.setBool(_kSweepRewindDone, true);",
     'флаг ставится, а курсор не сбрасывается'),
    # CX1 — таблица recon p155 и флаг носителя, +222.
    ('CX1', KT + 'hal/HAL_SYNC.manifest',
     'TelemetryDecoderTable.kt   5eab12fd107bc0c3c88eb01fb1cf7101db279e4d0e6fb99f41858bbcb4bfb47a  recon v0.10.159',
     'TelemetryDecoderTable.kt   5eab12fd107bc0c3c88eb01fb1cf7101db279e4d0e6fb99f41858bbcb4bfb47a',
     'манифест снова без версии recon'),
    ('CX1', KT + 'hal/DecodedStreamSink.kt',
     '    if (typeConflict) {\n        m["type_conflict"] = true',
     '    if (false) {\n        m["type_conflict"] = true',
     'флаг носителя теряется в снике'),
    ('CX1', HTS,
     "          text: e.typeConflict ? 'type_conflict carrier=${e.carrier}' : null,\n",
     '',
     'флаг носителя не доходит до hal_samples'),
    # CX2 — перекрытия: AC сняты, две пропавшие в p155 записи сохранены.
    ('CX2', KT + 'hal/CompanionDecoderOverrides.kt',
     '        // v0.2.23+222: the seven AC candidates added here in +219',
     '        "BYDAutoChargingDevice|0x2FF00030" to Decoder(\n            "pack_voltage_fine", "V", ValueSource.DOUBLE),\n        // v0.2.23+222: the seven AC candidates added here in +219',
     'старое перекрытие точного напряжения затеняет запись recon p156'),
    ('CX2', KT + 'hal/CompanionDecoderOverrides.kt',
     '        // v0.2.23+222: the seven AC candidates added here in +219',
     '        "BYDAutoStatisticDevice|0x47800020" to Decoder("cell_temp_lowest", "°C", ValueSource.INT),\n        // v0.2.23+222: the seven AC candidates added here in +219',
     'карантинный мусор p155 возвращён перекрытием'),
    ('CX2', KT + 'hal/CompanionDecoderOverrides.kt',
     '        // v0.2.23+222: the seven AC candidates added here in +219',
     '        "BYDAutoAcDevice|0x2FC00009" to Decoder("ac_compressor_mode", "", ValueSource.INT),\n        // v0.2.23+222: the seven AC candidates added here in +219',
     'перекрытие AC затеняет правило носителя p155'),
    # CX3 — сигналы подогрева сырой записью, +222.
    ('CX3', KT + 'hal/DecodedStreamSink.kt',
     # +226: выбор префикса; без «else -> return» пишется всё устройство.
     '            else -> return\n',
     '            else -> "heat_raw_"\n',
     'всё устройство Bodywork льётся в базу'),
    ('CX3', KT + 'hal/DecodedStreamSink.kt',
     '        if (heatRawLast.put(k, pair) == pair) return\n',
     '        heatRawLast.put(k, pair)\n',
     'сигнал подогрева пишется каждый кадр'),
    # +228: Bodywork снят; мутация возвращает его цель.
    ('CX3', KT + 'hal/HalStreamOwner.kt',
     '            TargetSpec(\n                "BYDAutoSettingDevice",',
     '            TargetSpec(\n                "BYDAutoBodyworkDevice",\n                "android.hardware.bydauto.bodywork.BYDAutoBodyworkDevice",\n                intArrayOf(0x2FA00016)\n            ),\n            TargetSpec(\n                "BYDAutoSettingDevice",',
     'вернуть цель Bodywork — класс закрыт подписью'),
    ('CX3', KT + 'hal/HalStreamOwner.kt',
     '                        CompanionDecoderOverrides.extraInstrumentFids\n',
     '                        intArrayOf()\n',
     'два fid приборной панели за границей подписки'),
    ('CX3', HTS,
     "    if (_heatRawSeen.add(e.name)) {",
     "    if (false) {",
     'первое событие подогрева не попадает в app_log'),
    # CX4 — модель разделения, +222.
    ('CX4', 'lib/services/energy_split_service.dart',
     '  static const double kRegen = 0.835;',
     '  static const double kRegen = 0.83;',
     'коэффициент разошёлся с зеркалом'),
    ('CX4', 'lib/services/energy_split_service.dart',
     '  if (climate < 0) {\n    climate = 0;\n    other = residual;\n  }',
     '  if (climate < 0) {\n    climate = 0;\n  }',
     'сумма частей перестаёт совпадать с батареей'),
    ('CX4', 'lib/services/energy_split_service.dart',
     "    final v = last['pack_voltage_fine'] ?? last['pack_voltage'];\n    final cur = last['pack_current'];",
     "    final v = last['pack_voltage'];\n    final cur = last['pack_current'];",
     'точное напряжение не используется'),
    ('CX4', 'lib/services/energy_split_service.dart',
     '      cov < EnergySplitModel.minCoverage ||\n      ePack <= 0) {\n    return EnergySplitResult(ePack, cov, covered, null, null, null);',
     '      ePack <= 0) {\n    return EnergySplitResult(ePack, cov, covered, null, null, null);',
     'разделение при дырявом покрытии'),
    # CX5 — хранение и облако, +222.
    ('CX5', CS,
     '      if (closed && t.energySplitModel != null) ...<String, dynamic>{',
     '      if (closed) ...<String, dynamic>{',
     'поездка без данных HAL стирает чужое разделение в облаке'),
    ('CX5', CS,
     "      energySplitModel: parseStrN(j['energy_split_model']),\n",
     '',
     'Restore теряет версию модели — поездка пересчитается и сотрёт облако'),
    ('CX5', 'lib/services/energy_split_service.dart',
     '    if (split.isNotEmpty) onTripsSplit?.call(split);',
     '',
     'досчитанные поездки не уходят в облако'),
    ('CX5', 'lib/services/energy_split_service.dart',
     '        await _db.writeEnergySplit(t.id, coverage: 0);',
     "        await _db.writeEnergySplit(t.id, coverage: 0, model: 'v1');",
     'поездка без данных шлёт модель с пустыми частями'),
    ('CX5', 'lib/main.dart',
     '            es.onTripsSplit = (ids) => unawaited(cs.requeueTrips(ids));\n',
     '',
     'колбэк повторной отправки не подключён'),
    # CX6 — карточка и таймаут старта, +222.
    ('CX6', 'lib/screens/trip_detail.dart',
     '    final total = packKwh ?? used ?? sum;',
     '    final total = sum;',
     'сумма частей на экране расходится со строкой «Энергия»'),
    ('CX6', 'lib/main.dart',
     '        .timeout(const Duration(seconds: 5));',
     ';',
     'зависший Drift держит белый экран до runApp'),
    # CY1 — один выбор тока, +223.
    ('CY1', 'lib/services/soc_resolver.dart',
     '  if (h != null) return (amps: h, held: hal.halPackCurrentHeld);',
     '  if (h != null) return (amps: h, held: false);',
     'удерживаемый ток выдаётся за измеренный'),
    ('CY1', 'lib/services/soc_resolver.dart',
     '  final o = svc.packCurrentA;\n  if (o != null) return (amps: o, held: false);\n',
     '',
     'на телефоне с донглом ток пропадает'),
    ('CY1', 'lib/widgets/driver_panels.dart',
     '    final current = resolvePackCurrent(hal, svc);',
     '    final current = svc.packCurrentA == null ? null : (amps: svc.packCurrentA!, held: false);',
     'экран сам выбирает источник тока'),
    # CY2 — экран скорости, +223.
    ('CY2', 'lib/widgets/driver_panels.dart',
     '                    color: current.held\n                        ? context.colors.fg.grey',
     '                    color: false\n                        ? context.colors.fg.grey',
     'удерживаемый ток не отличается от живого'),
    ('CY2', 'lib/widgets/driver_panels.dart',
     "            Text(' · ${current.amps.toStringAsFixed(1)} A',",
     "            Text(' · ${current.amps.abs().toStringAsFixed(1)} A',",
     'рекуперация теряет знак'),
    ('CY2', 'lib/widgets/driver_panels.dart',
     "            Text(' · ${current.amps.toStringAsFixed(1)} A',",
     "            Text(' · ${current.amps.round()} A',",
     'ток снова целым числом (+229)'),
    # CY3 — экран зарядки, +223.
    ('CY3', 'lib/screens/wide/charging_view_wide.dart',
     "                        .replaceFirst('{a}', amps.abs().toStringAsFixed(0)),",
     "                        .replaceFirst('{a}', amps.toStringAsFixed(0)),",
     'на зарядке ток показан с минусом'),
    ('CY3', 'lib/l10n/strings.dart',
     "    'chg.batt_va': 'батарея {v} V · {a} A',\n",
     '',
     'русская строка с током пропала'),
    # CY4 — кэш Gradle, +223.
    ('CY4', '.github/workflows/build.yml',
     '            ~/.gradle/wrapper\n',
     '',
     'дистрибутив обёртки снова качается каждый раз'),
    # CZ1 — карточка в панели истории головы, +225.
    ('CZ1', 'lib/screens/wide/history_wide.dart',
     '        EnergySplitCard(trip: trip),\n',
     '',
     'водитель на голове снова не видит карточку'),
    ('CZ1', 'lib/screens/trip_detail.dart',
     '            EnergySplitBar(shares: sh),',
     '            const SizedBox.shrink(),',
     'карточка рисует полосу не общим виджетом'),
    # CZ2 — живое разделение, +225.
    ('CZ2', 'lib/services/energy_split_service.dart',
     "      if (_livePts.isEmpty && ev == null) {\n        _setLive(t.id, null, 'hidden reason=no_data', null);",
     "      if (_livePts.isEmpty && ev == null) {\n        _setLive(t.id, LiveEnergySplit(t.id, null), 'hidden reason=no_data', null);",
     'на телефоне без HAL вечное «считается…»'),
    ('CZ2', 'lib/services/energy_split_service.dart',
     '      final r = computeTripEnergySplit(ev, _livePts, t.startedAt, now);',
     '      final r = computeTripEnergySplit(ev, rows, t.startedAt, now);',
     'живое число по последней минуте, а не накопленное — не совпадёт с карточкой'),
    # CZ5 — дочитывание по id, +225.
    ('CZ5', 'lib/services/energy_split_service.dart',
     '      _liveMaxId = upTo;\n',
     '',
     'каждую минуту поездка читается заново с начала'),
    ('CZ5', 'lib/services/energy_split_service.dart',
     '        if (!ordered) _livePts.sort((a, b) => a.ts.compareTo(b.ts));\n',
     '',
     'строки фонового журнала задним числом ломают порядок точек'),
    ('CZ5', 'lib/services/energy_split_service.dart',
     '      if (t.id != _liveTripId) _liveReset(t.id);\n',
     '',
     'точки прошлой поездки попадают в новую'),
    ('CZ5', 'lib/services/energy_split_service.dart',
     '      final rows = await _db.halSignalRowsInIdRange(\n          _liveMaxId, upTo, t.startedAt, EnergySplitModel.signals);',
     '      final rows = await _db.halSignalsBetween(\n          t.startedAt, now, EnergySplitModel.signals);',
     'вернуть чтение всей таблицы по времени раз в минуту'),
    ('CZ5', 'lib/data/database.dart',
     '              h.id.isBiggerThanValue(afterId) &\n',
     '',
     'фильтр по первичному ключу пропал — скан всей таблицы'),
    ('CZ2', 'lib/widgets/driver_panels.dart',
     '        if (tripId == null || v == null || v.tripId != tripId) {',
     '        if (v == null) {',
     'после закрытия поездки висит чужое число'),
    # CZ3 — повторная отправка, +225.
    ('CZ3', CS,
     '    _repushTripIds.addAll(ids);\n    await _saveRepushTripIds(prefs);',
     '    _pushedTripIds.removeAll(ids);\n    await _saveRepushTripIds(prefs);',
     'гонка б: id снова снимается из множества отправленных'),
    ('CZ3', CS,
     '    if (!_initialized) {\n      _repushTripIds.addAll(_readIntList(prefs, _kRepushTripIds));\n    }\n',
     '',
     'гонка а: вызов до init затирает сохранённый список'),
    ('CZ3', CS,
     '      final repushAtRead = Set<int>.of(_repushTripIds);\n      final all = await _db.getAllTrips();',
     '      final all = await _db.getAllTrips();\n      final repushAtRead = Set<int>.of(_repushTripIds);',
     'снимок списка после чтения поездок: снимется id, чья строка прочитана старой'),
    ('CZ3', CS,
     '      final resent = sent.intersection(repushAtRead);',
     '      final resent = Set<int>.of(_repushTripIds);',
     'id, поставленный во время POST, снимается без отправки'),
    ('CZ3', CS,
     '        _repushTripIds.removeAll(gone);\n',
     '',
     'id удалённой поездки остаётся в списке навсегда'),
    # +226: смысл перевёрнут — Restore список НЕ чистит (DA1).
    ('CZ3', CS,
     '    if (splitBehindCloud.isNotEmpty) {\n      _queueCloudBehind(splitBehindCloud);',
     '    _repushTripIds.clear();\n    if (splitBehindCloud.isNotEmpty) {\n      _queueCloudBehind(splitBehindCloud);',
     'Restore снова чистит список — разделение не уходит после спаривания'),
    # CZ4 — разовая постановка и импорт, +225.
    ('CZ4', CS,
     '        _repushTripIds.addAll(ids);\n        await _saveRepushTripIds(prefs);\n        await prefs.setBool(_kSplitRepushSeeded, true);',
     '        await prefs.setBool(_kSplitRepushSeeded, true);\n        _repushTripIds.addAll(ids);\n        await _saveRepushTripIds(prefs);',
     'флаг раньше списка: падение между ними теряет постановку'),
    ('CZ4', 'lib/services/import_service.dart',
     '    await prefs.remove(splitRepushSeedKey);\n',
     '',
     'архив без флага не поставит свои поездки в список'),
    ('CZ4', 'lib/services/import_service.dart',
     "  static const String repushTripIdsKey = 'cloud_sync_repush_trip_ids';",
     "  static const String repushTripIdsKey = 'cloud_sync_repush_trips';",
     'ключ импорта расходится с сервисом'),
    # +226: смена флага разовой постановки видна гейту CZ4.
    ('CZ4', CS,
     "  static const _kSplitRepushSeeded = 'cloud_sync_split_repush_226';",
     "  static const _kSplitRepushSeeded = 'cloud_sync_split_repush_225';",
     'старый флаг: на голове постановка +226 не случится'),
    # DA1 — Restore, +226.
    ('DA1', CS,
     '    if (splitBehindCloud.isNotEmpty) {\n      _queueCloudBehind(splitBehindCloud);',
     '    _repushTripIds.clear();\n    if (splitBehindCloud.isNotEmpty) {\n      _queueCloudBehind(splitBehindCloud);',
     'вернуть очистку списка в Restore (ошибка +225)'),
    ('DA1', CS,
     '      if (t.endedAt != null && restoredTripIds.contains(t.id)) {',
     '      if (t.endedAt != null) {',
     'Restore снова отмечает отправленными все локальные поездки'),
    ('DA1', CS,
     '          restoredTripIds.add(existing.id);\n',
     '',
     'найденные в облаке поездки уйдут повторно целиком'),
    ('DA1', CS,
     '        restoredTripIds.add(newLocalId);\n',
     '',
     'вставленные Restore поездки уйдут обратно на сервер'),
    ('DA1', CS,
     '            splitBehindCloud.add(existing.id);\n',
     '',
     'разделение, которого нет в облаке, после Restore не уходит'),
    ('DA1', CS,
     '      _queueCloudBehind(splitBehindCloud);\n',
     '',
     'отстающие поездки собраны, но в список не попали'),
    ('DA1', CS,
     "local.energySplitModel != null && data['energy_split_model'] == null;",
     'local.energySplitModel != null;',
     'любая поездка с разделением считается отстающей'),
    # DA2 — приём из облака, +226.
    ('DA2', CS,
     '    _pushedTripIds.add(existing.id);\n',
     '',
     'обновлённая из облака поездка уходит обратно (эхо)'),
    ('DA2', CS,
     '      _pushedTripIds.add(newId);\n      return _PullApply.inserted;\n    }\n    final existing',
     '      return _PullApply.inserted;\n    }\n    final existing',
     'вставленная из облака поездка уходит обратно (эхо)'),
    ('DA2', CS,
     "    if (data['energy_split_model'] == null) {\n      companion = companion.copyWith(",
     '    if (false) {\n      companion = companion.copyWith(',
     'облако без разделения стирает локальное'),
    ('DA2', CS,
     '        energyPackKwh: const Value.absent(),\n',
     '',
     'энергия пака стирается облачной строкой'),
    ('DA2', CS,
     '    if (_splitMissingInCloud(existing, data)) _queueCloudBehind([existing.id]);\n',
     '',
     'облако отстаёт, а поездка в список не встаёт'),
    ('DA2', CS,
     '          await _saveRepushTripIds(pagePrefs);\n',
     '',
     'список после приёма не сохраняется'),
    # DA3 — постановка +226.
    ('DA3', CS,
     '    await prefs.remove(_kSplitRepushSeededOld);\n',
     '',
     'флаг +225 копится в настройках'),
    ('DA3', 'lib/services/import_service.dart',
     "  static const String splitRepushSeedKey = 'cloud_sync_split_repush_226';",
     "  static const String splitRepushSeedKey = 'cloud_sync_split_repush_225';",
     'импорт снимает не тот флаг — архив с флагом не поставит поездки'),
    ('DA3', CS,
     "'queued for re-send (one-time, +226)');",
     "'queued for re-send (one-time, +225)');",
     'полевой маркер в app_log не отличить от +225'),
    # DA4 — карточка от пака, +226.
    ('DA4', 'lib/screens/trip_detail.dart',
     '    final total = packKwh ?? used ?? sum;',
     '    final total = used ?? sum;',
     'части снова от energy_used_kwh'),
    ('DA4', 'lib/screens/trip_detail.dart',
     '? used - packKwh : null;',
     '? packKwh - used : null;',
     'знак строки потерь перевёрнут'),
    ('DA4', 'lib/screens/trip_detail.dart',
     '            if (packLoss != null)\n',
     '            if (false)\n',
     'строки потерь нет'),
    ('DA4', 'lib/l10n/strings.dart',
     "    'trip.split_pack_loss': 'Разница с расходом по SOC',\n",
     '',
     'русской строки потерь нет'),
    # DA5 — разрешения, +226 → +228 (LIGHT снят).
    ('DA5', 'android/app/src/main/AndroidManifest.xml',
     '    <uses-permission android:name="android.permission.BYDAUTO_SETTING_COMMON" />',
     '    <uses-permission android:name="android.permission.BYDAUTO_SETTING_COMMON" />\n    <uses-permission android:name="android.permission.BYDAUTO_LIGHT_COMMON" />',
     'вернуть LIGHT_COMMON — класс Lights на bZ5 не грузится'),
    ('DA5', KT + 'BydPermissions.kt',
     '        "android.permission.BYDAUTO_SETTING_GET"          to',
     '        "android.permission.BYDAUTO_LIGHT_GET"            to "Lights",\n        "android.permission.BYDAUTO_SETTING_GET"          to',
     'вернуть LIGHT_GET в каталог запроса'),
    ('DA5', 'android/app/src/main/AndroidManifest.xml',
     '    <uses-permission android:name="android.permission.BYDAUTO_SETTING_GET" />\n',
     '',
     'SETTING_GET не объявлен'),
    ('DA5', KT + 'BydPermissions.kt',
     '        "android.permission.BYDAUTO_SETTING_COMMON"    to "Seat / wheel heating state",\n',
     '',
     'SETTING_COMMON не запрашивается'),
    # DA6 — подписка, +226 → +228.
    ('DA6', KT + 'hal/CompanionDecoderOverrides.kt',
     '        0x31000040\n    )',
     '        0x31000040, 0x1EA00034\n    )',
     'в подписку попала команда *_STATE_SET'),
    ('DA6', KT + 'hal/HalStreamOwner.kt',
     '                "android.hardware.bydauto.setting.BYDAutoSettingDevice",',
     '                "android.hardware.bydauto.settings.BYDAutoSettingsDevice",',
     'цель Setting с неверным классом'),
    # DA7 — запись и маркеры, +226.
    ('DA7', KT + 'hal/DecodedStreamSink.kt',
     '            CompanionDecoderOverrides.stateRawFids[target]?.contains(fid32) == true -> "state_raw_"\n',
     '',
     'сник отбрасывает состояния нагрузок'),
    ('DA7', KT + 'hal/HalOut.kt',
     '                name.startsWith(STATE_RAW_PREFIX)) {',
     '                false) {',
     'журнал придушивает state_raw по времени'),
    ('DA7', 'lib/services/hal_telemetry_service.dart',
     "    if (e.name.startsWith('heat_raw_') || e.name.startsWith('state_raw_')) {",
     "    if (e.name.startsWith('heat_raw_')) {",
     'Dart не пишет state_raw в hal_samples'),
    ('DA7', 'lib/services/hal_telemetry_service.dart',
     "        final err = status.errors[key];",
     "        final err = null;",
     'строки регистрации в app_log всегда «no error»'),
    # DB1 — каталог, +228.
    ('DB1', 'tools/data/bydauto_feature_ids_bz5_v0_10_56.csv',
     'Bodywork,BODYWORK_BATTERY_VOLTAGE_LEVEL,0x2FC00042,push,android.hardware.bydauto.bodywork.BYDAutoBodyworkDevice,SecurityException:BYDAUTO_BODYWORK_GET\n',
     '',
     'каталог подменён: не тот файл, что прислал Друг 3'),
    # DB2 — fid слоя companion по каталогу, +228.
    ('DB2', KT + 'hal/CompanionDecoderOverrides.kt',
     '        0x31000040\n    )',
     '        0x31000040, 0x000450BF\n    )',
     'номер с чужой прошивки — в каталоге bZ5 его нет'),
    ('DB2', KT + 'hal/CompanionDecoderOverrides.kt',
     '    val statisticStateFids: IntArray = intArrayOf(0x2F300030)',
     '    val statisticStateFids: IntArray = intArrayOf(0x2F300030)\n    val bodyworkStateFids: IntArray = intArrayOf(0x2FC00042)',
     'новый массив без привязки к классу — гейт обязан его заметить'),
    ('DB2', KT + 'hal/CompanionDecoderOverrides.kt',
     '    val extraChargingFids: IntArray = intArrayOf(0x44900842, 0x0A50000E, 0x44F00831)',
     '    val extraChargingFids: IntArray = intArrayOf(0x44900842, 0x0A50000E, 0x44F00831, 0x22900008)',
     'команда записи CHARGING_SOC_SAVE_SWITCH_SET вместо push'),
    ('DB2', KT + 'hal/CompanionDecoderOverrides.kt',
     '        "BYDAutoStatisticDevice|0x47800010" to Decoder(',
     '        "BYDAutoChargingDevice|0x000DA09B" to Decoder(\n            "energy_dc_port_temp", "°C", ValueSource.INT),\n        "BYDAutoStatisticDevice|0x47800010" to Decoder(',
     'вернуть мёртвое перекрытие старого формата'),
    ('DB2', KT + 'hal/HalStreamOwner.kt',
     '                "android.hardware.bydauto.setting.BYDAutoSettingDevice",',
     '                "android.hardware.bydauto.lights.BYDAutoLightsDevice",',
     'цель на классе, который 11.06 дал class_not_found'),
    # DB3 — подписка по каталогу, +228.
    ('DB3', KT + 'hal/HalStreamOwner.kt',
     '                "BYDAutoChargingDevice" -> spec.copy(\n                    featureIds = spec.featureIds +\n                        CompanionDecoderOverrides.extraChargingFids\n                )\n',
     '',
     'режим 12-вольтовой батареи пишется, но не подписан'),
    ('DB3', KT + 'hal/CompanionDecoderOverrides.kt',
     '    val extraStatisticFids: IntArray = intArrayOf(0x47800010)',
     '    val extraStatisticFids: IntArray = intArrayOf(0x47800010, 0x2F300030)',
     'добавка сверху дублирует вендорную подписку Statistic'),
    ('DB3', KT + 'hal/HalStreamOwner.kt',
     '            // v0.2.31+230: отдельная регистрация 12 В на Power снята',
     '            ,TargetSpec(\n                "BYDAutoPowerDevice_lowVoltage",\n                "android.hardware.bydauto.power.BYDAutoPowerDevice",\n                intArrayOf(0x1CD0003D)\n            )\n            // v0.2.31+230: отдельная регистрация 12 В на Power снята',
     'вернуть мёртвую регистрацию 12 В на Power'),
    ('DB3', KT + 'hal/CompanionDecoderOverrides.kt',
     '        "BYDAutoChargingDevice" to extraChargingFids.map',
     '        "BYDAutoPowerDevice" to powerStateFids.map { it.toLong() and 0xFFFFFFFFL }.toSet(),\n        "BYDAutoChargingDevice" to extraChargingFids.map',
     'сник снова ждёт 12 В с Power'),
    # DB4 — снятое и маркеры, +228.
    ('DB4', 'lib/services/energy_split_service.dart',
     "          'model=${r.model}');",
     "          'coolant_events=0 model=${r.model}');",
     'остался мёртвый счётчик подогрева Bodywork'),
    ('DB4', 'lib/services/hal_telemetry_service.dart',
     "        'BYDAutoSettingDevice',\n      ]) {",
     "        'BYDAutoSettingDevice',\n        'BYDAutoPowerDevice_lowVoltage',\n      ]) {",
     'строка app_log ищет снятую цель'),
    ('DB4', 'lib/screens/hal_test.dart',
     "    'state_raw_44900842': 'CHARGING_IRON_BATTERY_POWER_MODE',\n",
     "    'state_raw_1CD0003D': 'POWER_LOW_VOLTAGE',\n    'state_raw_44900842': 'CHARGING_IRON_BATTERY_POWER_MODE',\n",
     'подпись снятого сигнала осталась в HAL Test'),
    ('DA7', KT + 'hal/HalStreamOwner.kt',
     '        lastStatus = withFullGetInstanceErrors(ctx, eng.start(), targets)',
     '        lastStatus = eng.start()',
     'текст SecurityException обрезан до 80 символов'),
    ('DA7', KT + 'hal/CompanionDecoderOverrides.kt',
     '"BYDAutoSettingDevice" to settingStateFids.map',
     '"BYDAutoSettingDevice" to emptyList<Int>().map',
     'события Setting приходят, но не пишутся'),
    # DC1 — верхний отступ, +229.
    ('DC1', 'lib/widgets/charging_banner.dart',
     '            top: banner == null,\n',
     '            top: false,\n',
     'плашка атласа снова под строкой состояния'),
    ('DC1', 'lib/widgets/charging_banner.dart',
     '            removeTop: true,\n',
     '            removeTop: false,\n',
     'двойной отступ под плашкой'),
    # DC2 — стартовый SOC, +229.
    ('DC2', 'lib/services/hal_telemetry_service.dart',
     "          DateTime.now().difference(started) <= _kStartSocUpgradeWindow) {\n        debugPrint('HAL trip: start SOC '",
     "          true) {\n        debugPrint('HAL trip: start SOC '",
     # v0.2.41+240: та же проверка окна стоит у поздней защёлки остатка.
     'замена старта в любой момент поездки'),
    ('DC2', 'lib/services/hal_telemetry_service.dart',
     '        _halEnergyEma = null; // сглаживание считалось от старого старта\n',
     '',
     'сглаживание энергии тянет старый старт'),
    ('DC2', 'lib/services/hal_telemetry_service.dart',
     "      _halTripStartSocPrecise =\n          _heldValue('soc_precise', _socPreciseHold) != null;\n",
     '      _halTripStartSocPrecise = true;\n',
     'целый старт помечен точным — замены не будет'),
    ('DC2', 'lib/services/hal_telemetry_service.dart',
     '        _halTripMinSoc = p;\n        _halTripMaxSoc = p;\n',
     '',
     'минимум SOC остаётся по целому старту'),
    # DC3 — починка, +229.
    ('DC3', 'lib/services/hal_telemetry_service.dart',
     '        if (p0 <= s1) continue;\n',
     '',
     'починка трогает поездки, где заряд и правда вырос'),
    ('DC3', 'lib/services/hal_telemetry_service.dart',
     '        if (s0 != s0.roundToDouble()) continue;\n',
     '',
     'починка переписывает дробный (точный) старт'),
    ('DC3', 'lib/data/database.dart',
     '        energySplitModel: const Value(null),\n      ));\n\n  /// v0.2.30+229: снять разделение без частей',
     '      ));\n\n  /// v0.2.30+229: снять разделение без частей',
     'разделение остаётся масштабом к старой энергии'),
    ('DC3', 'lib/main.dart',
     '            hal.onTripsRepaired = (ids) =>\n                unawaited(ctx.read<CloudSyncService>().requeueTrips(ids));\n',
     '',
     'починенная поездка не уходит на сервер'),
    # DC4 — порог разделения, +229.
    ('DC4', 'lib/services/energy_split_service.dart',
     '  static const int minTripSeconds = 180;',
     '  static const int minTripSeconds = 600;',
     'порог разошёлся с зеркалом'),
    ('DC4', 'lib/services/energy_split_service.dart',
     '      split.add(t.id);',
     '      if (r.hasSplit) split.add(t.id);',
     'короткие поездки снова не уходят повторно'),
    ('DC4', 'lib/data/database.dart',
     '                t.energyMotionKwh.isNull() &\n                t.startedAt.isBiggerOrEqualValue(since)))',
     '                t.energyMotionKwh.isNull()))',
     'пересчёт сносит пак у поездок без данных HAL'),
    ('DC4', 'lib/services/import_service.dart',
     '    await prefs.remove(splitRecomputeKey);\n',
     '',
     'импорт архива не перезапускает пересчёт'),
    # ── Part DE, 0.2.31+230 ──
    ('DE1', KT + 'hal/TargetRegistry.kt',
     '                0x1AC01010.toInt(), 0x2EB00832.toInt(), 0x0A50000D.toInt(), 0x2C100818.toInt()',
     '                0x1AC01010.toInt(), 0x000B4C9A.toInt(), 0x2EB00832.toInt(), 0x0A50000D.toInt(), 0x2C100818.toInt()',
     'старый номер вернулся в потоковый список Charging'),
    ('DE1', KT + 'hal/HAL_SYNC.manifest',
     'TargetRegistry.kt          0c7682b2f8a64ef348c9bef008a369da0bda0c207e298c98fe1c685b681bab5c  recon v0.10.159',
     'TargetRegistry.kt          4c260db27c4ac5abf6275668e8d137564a3090de97b7c390f424097d7964acf4  recon v0.10.159',
     'манифест указывает на старый реестр p078'),
    ('DE2', HTS,
     "    'inverter_current': (-600, 600),\n",
     '',
     'ток инвертора снова отбрасывается до записи'),
    ('DE2', KT + 'hal/HalOut.kt',
     '            "inverter_current" to 1_000L,\n',
     '',
     'в фоновом журнале ток инвертора реже тока батареи'),
    # v0.2.35+234: запись теперь в таблице recon p158 (перекрытие снято).
    ('DE2', KT + 'hal/TelemetryDecoderTable.kt',
     '            Decoder("inverter_current", "A", ValueSource.DOUBLE,',
     '            Decoder("inverter_current", "A", ValueSource.INT,',
     'ток инвертора из целого поля — тихий ноль'),
    ('DE3', 'lib/services/energy_split_service.dart',
     "    points.any((p) => p.name == 'inverter_current')",
     "    false && points.any((p) => p.name == 'inverter_current')",
     'модель v2 никогда не выбирается'),
    ('DE3', 'lib/services/energy_split_service.dart',
     '    final pInv = v * iInv / 1000.0 / 3600.0;',
     '    final pInv = v * iInv / 1000.0 / 3600.0;\n    if (iBat - iInv < 0) ePack += v * (iInv - iBat) / 1000.0 / 3600.0;',
     'покадровая правка разности — то, от чего предостерегал Друг 3'),
    ('DE3', 'lib/services/energy_split_service.dart',
     '        model: r.model,\n      );',
     '        model: EnergySplitModel.version,\n      );',
     'v2 записывается под именем v1'),
    ('DE3', 'lib/screens/trip_detail.dart',
     '      if (EnergySplitModel.showsOther(model, sh.other))\n',
     '',
     'у v2 строка «прочего» с нулём'),
    ('DE4', 'lib/services/parked_climate.dart',
     '  static const double baseKw = 0.45;',
     '  static const double baseKw = 0.65;',
     'база карточки разошлась с параметром Друга 3'),
    ('DE4', HTS,
     '    _trackChargePresence(e.name, d);\n    _feedParkedClimate();',
     '    _trackChargePresence(e.name, d);',
     'карточка климата не получает отсчётов'),
    ('DE4', HTS,
     '      parked: !streamStopped && halGear == 1,',
     '      parked: !streamStopped,',
     'карточка климата и на ходу'),
    ('DE5', 'lib/services/energy_split_service.dart',
     '    if (noData > 0) _noteNoData(noData);',
     "    if (noData > 0) {\n      debugPrint('EnergySplit: $noData trip(s) without HAL data — skipped');\n    }",
     'строка на каждую пачку восстановления'),
    ('DE6', 'lib/ble/elm327_client.dart',
     '    await _maybeAtrv();\n    if (txId != null) await setHeader(txId);',
     '    if (txId != null) await setHeader(txId);\n    await _maybeAtrv();',
     'ATRV после заголовка — порядок команд не тот'),
    ('DE6', CONN,
     "          source: 'adapter',",
     "          source: 'hal',",
     '12 В адаптера пишутся под видом HAL'),
    ('DE7', CONN,
     '    _lastSnapshotAt = now;\n    // v0.2.31+230: у машины есть голова — снимки пишет она.\n    if (_headunitOwnsTrips) return;\n',
     '    _lastSnapshotAt = now;\n',
     'телефон пишет снимки рядом с головой'),
    ('DE7', 'lib/main.dart',
     '                !hal.canUseHal && cloud.vehicleHeadunitPresent == true;',
     '                cloud.vehicleHeadunitPresent == true;',
     'голова гасит собственные OBD-поездки'),
    ('DE8', CS,
     '    _repushTripIds.remove(t.id);\n',
     '',
     'удалённая поездка остаётся в списке повторной отправки'),
    ('DE8', CS,
     "          await _applyTripTombstone(raw, 'restore');\n",
     '',
     'restore снова пропускает tombstone'),
    # v0.2.41+240: пресет климата держит DO4 (DE9 с +240 проверяет только
    # замену семи DID на 22).
    ('DO4', 'lib/screens/live_log.dart',
     "            ('744', '74C', '0022'),",
     "            ('744', '74C', '0023'),",
     'не тот DID в пресете климата'),

    # ── Part DF, 0.2.32+231 ──
    ('DF1', CONN,
     '      out.add((start: h(b), end: h(be < e ? be : e)));',
     '      out.add((start: h(b), end: h(be)));',
     'последний блок выходит за конец диапазона'),
    ('DF1', CONN,
     '          startDidHex: it.start,\n          endDidHex: it.end,',
     '          startDidHex: startDidHex,\n          endDidHex: endDidHex,',
     'очередь гоняет весь диапазон в каждом элементе — блоки не работают'),
    ('DF1', 'lib/screens/sweep.dart',
     '      blockSize: preset.blockSize,\n',
     '',
     'экран не передаёт размер блока — пресет 744 идёт одним прогоном'),
    ('DF1', 'lib/services/bridge_diag_service.dart',
     '      blockSize: blockSize,\n',
     '',
     'мост проверяет block_size, но не передаёт'),
    ('DF2', 'lib/services/energy_split_service.dart',
     '      final k = (r.model == EnergySplitModel.version &&\n',
     '      final k = (true &&\n',
     'v2 снова масштабируется к energy_used_kwh'),
    ('DF2', 'lib/services/energy_split_service.dart',
     '  var climate = ePack - motion;\n  if (climate < 0) {\n    climate = 0;\n    motion = ePack;\n  }',
     '  var climate = ePack - motion;\n  if (climate < 0) {\n    climate = 0;\n    motion = ePack;\n  } else if (motion < 0) {\n    motion = 0;\n    climate = ePack;\n  }',
     'отрицательное движение снова обнуляется'),

    # ── Part DG, 0.2.33+232 ──
    ('DG1', 'lib/screens/speed_profile.dart',
     '          return SafeArea(\n            bottom: false,\n            child: ListView(',
     '          return SafeArea(\n            top: false,\n            bottom: false,\n            child: ListView(',
     'заголовок «Замеров» снова под строкой состояния'),
    ('DG2', 'lib/screens/driver_view_tall.dart',
     '          const ParkedClimateRow(compact: false, standalone: true),\n',
     '',
     'на BZ3 без поездки карточки климата нет'),
    ('DG3', DB,
     "    final rowId = source == 'hal' ? 2 : 1;",
     "    final rowId = source == 'hal' ? 1 : 2;",
     'замер головы ложится в строку телефона'),
    ('DG3', CS,
     '      pct <= 120 &&\n',
     '',
     'замер выше 120 % уходит и роняет всю пачку'),
    ('DG3', CS,
     '    _pushedSohUuids.add(uuid);\n    return _db.applyPulledSohHistory(',
     '    return _db.applyPulledSohHistory(',
     'строка с сервера уходит обратно на сервер'),
    ('DG3', CS,
     "          case 'soh_history':\n            sohRows.add(data);\n",
     '',
     'восстановление теряет замеры ёмкости'),
    ('DG3', DB,
     '          ..where((r) => r.clientUuid.isNull()))',
     '          ..where((r) => r.clientUuid.isNull() & r.id.equals(-1)))',
     'старые замеры без uuid не уходят никогда'),
    ('DG3', 'lib/main.dart',
     '              unawaited(hal.reloadSohAfterCloud());\n',
     '',
     'замер из облака не виден до перезапуска'),

    # ── Part DH, 0.2.34+233 ──
    ('DH0', 'tools/mirror_plus233_events.py',
     'GAP_MS = 5000',
     'GAP_MS = 500',
     'зеркало режет интервалы в 0.5 с — эталон корпуса не сходится'),
    ('DH0', 'tools/mirror_plus233_events.py',
     "        v = self.last.get('pack_voltage_fine', self.last.get('pack_voltage'))",
     "        v = self.last.get('pack_voltage', self.last.get('pack_voltage_fine'))",
     'зеркало берёт грубое напряжение'),
    ('DH1', 'lib/services/energy_split_service.dart',
     '      } else if (dt > maxGapMs) {\n        _gaps++;',
     '      } else if (dt > maxGapMs * 100) {\n        _gaps++;',
     'разрывы интегрируются как обычный интервал'),
    ('DH1', 'lib/services/energy_split_service.dart',
     '    if (tp == null || tsMs >= tp) _tPrev = tsMs;',
     '    _tPrev = tsMs;',
     'событие из прошлого отводит часы назад'),
    ('DH1', 'lib/services/energy_split_service.dart',
     "    final v = _last['pack_voltage_fine'] ?? _last['pack_voltage'];",
     "    final v = _last['pack_voltage'] ?? _last['pack_voltage_fine'];",
     'грубое напряжение вместо точного'),
    ('DH1', 'lib/services/energy_split_service.dart',
     "    return 'regen_above_shaft';",
     '    return null;',
     'нефизичная рекуперация уходит в оценку вместо отказа'),
    ('DH1', 'lib/services/energy_split_service.dart',
     '  static const double boardLowShare = 0.10;',
     '  static const double boardLowShare = 0.50;',
     'проверка минут бортовой сети ослаблена'),
    ('DH1', 'lib/services/energy_split_service.dart',
     '      final r = computeTripEnergySplit(ev, pts, t.startedAt, end);',
     '      final r = computeEnergySplitAuto(pts, t.startedAt, end);',
     'после закрытия суммы игнорируются — снова раскладка по отсчётам'),
    ('DH1', 'lib/services/energy_split_service.dart',
     '        ? computeEnergySplitEvents(events, start, end)\n        : computeEnergySplitAuto(points, start, end);',
     '        ? computeEnergySplitAuto(points, start, end)\n        : computeEnergySplitAuto(points, start, end);',
     'выбор источника потерял событийные суммы'),
    ('DH2', 'lib/services/hal_telemetry_service.dart',
     '    acc.add(e.name, v, e.ts);',
     '    acc.add(e.name, v, DateTime.now().millisecondsSinceEpoch);',
     'время прихода пачки вместо метки события'),
    ('DH2', 'lib/services/hal_telemetry_service.dart',
     '      asOf != null ? asOf.eventEnergy : _eventEnergy?.snapshot();',
     '      _eventEnergy?.snapshot();',
     'закрытие по зарядке уносит в поездку энергию зарядки'),
    ('DH2', 'lib/services/hal_telemetry_service.dart',
     '    (ev == null ? Future<void>.value() : _queueEventEnergyWrite(db, id, ev))\n        .then((_) => db.mergeTripExtra(id, eSrc))',
     '    Future<void>.value()\n        .then((_) => db.mergeTripExtra(id, eSrc))',
     'итоговые суммы не пишутся при закрытии'),
    ('DH2', 'lib/services/hal_telemetry_service.dart',
     '    _eventEnergyWrites = next;\n',
     '',
     'минутная запись может лечь поверх итоговой'),
    ('DH3', 'lib/services/energy_split_service.dart',
     '        if (EventEnergySums.fromExtra(t.extra) != null) continue;\n',
     '',
     'событийная v2 перемаркируется в оценку'),
    ('DH3', 'lib/services/energy_split_service.dart',
     '    unawaited(_relabelSampleV2());\n',
     '',
     'старые v2 по отсчётам остаются v2'),
    ('DH3', 'lib/services/import_service.dart',
     '    await prefs.remove(splitRelabelKey);\n',
     '',
     'после импорта архива перемаркировка не проходит по новой базе'),
    ('DH4', 'lib/l10n/strings.dart',
     "    'drv.cell.battery_power': 'мощность батареи',",
     "    'drv.cell.battery_power': 'мощность мотора',",
     'мощность батареи снова подписана как мощность мотора'),
    ('DH5', 'lib/services/hal_telemetry_service.dart',
     '    if (pending != null) {',
     '    if (pending != null && false) {',
     'второй запуск потока снова подписывается дважды'),
    ('DH6', 'lib/services/connection.dart',
     '        _screenAwake || sweepRunning || _liveLogRunning || _atrvOnlyRunning;',
     '        _screenAwake || _atrvOnlyRunning;',
     'очередь с сервера снова идёт с гаснущим экраном'),
    ('DH6', 'lib/screens/sweep.dart',
     '    _keepAwakeSvc.setScreenAwake(false);\n',
     '',
     'закрытый экран свипа держит экран вечно'),


    # ── Part DI, 0.2.35+234 ──
    ('DI1', 'lib/services/hal_telemetry_service.dart',
     "  double? get halBatteryPowerKw => _heldValue('battery_power_kw', _coreHold);",
     "  double? get halBatteryPowerKw => _heldValue('motor_power', _coreHold);",
     'панель читает старое имя — ячейка мощности пустая на +234'),
    ('DI1', 'lib/screens/trip_detail.dart',
     "    if (rows.length < 2) {\n      rows = await svc.db.getHalSamplesForTripByName(trip.id, 'motor_power');\n    }",
     "",
     'график мощности старых поездок пропал'),
    ('DI1', 'lib/services/cloud_sync_service.dart',
     "        halNames: ['battery_power_kw', 'motor_power']),",
     "        halNames: ['motor_power']),",
     'облачный ряд мощности новых поездок пустой'),
    ('DI1', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/hal/HalOut.kt',
     '            "battery_power_kw" to 1_000L,',
     '            "motor_power" to 1_000L,',
     'фоновый журнал режет мощность по чужому имени'),
    ('DI2', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/hal/DecodedStreamSink.kt',
     '        if (emitFirehoseFields(bufData, subtype, timestampMs)) queued = true\n',
     '',
     'поля firehose не уходят в поток'),
    ('DI2', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/hal/DecodedStreamSink.kt',
     '                if (last != null && now - last < FIREHOSE_CANDIDATE_MIN_MS) continue\n',
     '',
     'кандидаты firehose пишутся с каждым кадром'),
    ('DI3', 'lib/services/firehose_check.dart',
     '      if (tsMs - since >= mismatchHoldMs) {',
     '      if (tsMs - since >= 0) {',
     'расхождение на смене уставки сразу объявляет firehose недостоверным'),
    ('DI3', 'lib/services/firehose_check.dart',
     '      if (state == unchecked) state = ok;',
     '      state = ok;',
     'mismatch снимается первым же совпадением'),
    ('DI3', 'lib/services/hal_telemetry_service.dart',
     '    _feedFirehose(e, d);\n',
     '',
     'сверка firehose не получает событий'),
    ('DI3', 'lib/services/energy_split_service.dart',
     '      if (pb < 0) _regenBat -= pb * h;\n',
     '',
     'рекуперация в батарею всегда ноль'),
    ('DI3', 'lib/services/hal_telemetry_service.dart',
     '      regenKwh: evRegen ?? (_halRegenEnergyKwh > 0 ? _halRegenEnergyKwh : null),',
     '      regenKwh: _halRegenEnergyKwh > 0 ? _halRegenEnergyKwh : null,',
     'рекуперация поездки снова по секундным тикам'),
    ('DI3', 'lib/services/hal_telemetry_service.dart',
     '    _firehoseCheck.resetForTrip();\n',
     '',
     'ложный mismatch гасит сверку до перезапуска процесса'),
    ('DI3', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/hal/HalOut.kt',
     '            if (name in FIREHOSE_JOURNAL_SKIP) {\n                dropped.incrementAndGet()\n                continue\n            }\n',
     '',
     'кандидаты firehose забивают журнал фона'),
    ('DI3', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/hal/HalOut.kt',
     '            THROTTLE_FAST_MS + THROTTLE_MEDIUM_MS + THROTTLE_SLOW_MS +\n                FIREHOSE_CONFIRMED_MS\n',
     '            THROTTLE_FAST_MS + THROTTLE_MEDIUM_MS + THROTTLE_SLOW_MS\n',
     'подтверждённые поля firehose в журнале раз в 3 с'),
    ('DI6', 'lib/services/energy_split_service.dart',
     "        ? checkSampleSplit(computeEnergySplitV2(points, start, end), points,\n            start)",
     "        ? computeEnergySplitV2(points, start, end)",
     'оценка v2s снова без проверок — климат 48 % у 1223'),
    ('DI6', 'lib/services/energy_split_service.dart',
     '      maxGapMs: EventEnergyAccumulator.sampleGapMs);',
     '      maxGapMs: EventEnergyAccumulator.gapMs);',
     'проверка отсчётов с пределом потока — половина интервалов в разрывах'),
    ('DI6', 'lib/services/energy_split_service.dart',
     '    unawaited(_recheckSampleSplits());\n',
     '',
     'старые v2s с нефизичными частями остаются на сервере'),
    ('DI6', 'lib/services/energy_split_service.dart',
     '          if (t.startedAt.isBefore(since)) continue;\n',
     '',
     'поездки без данных стираются и уходят в «без данных»'),
    ('DI4', 'lib/screens/trip_detail.dart',
     "                  Expanded(child: Text(S.of('trip.split_from_battery'))),",
     "                  Expanded(child: Text(S.of('trip.split_pack_loss'))),",
     'строка энергии пака подписана как разница'),
    ('DI5', 'lib/services/connection.dart',
     "        final v = await client\n            .readAdapterVoltage()",
     "        final v = await client\n            .readDid('0100', tx: '7DF', rx: '7E8').then((_) => null as double?)\n            .then((_) => client.readAdapterVoltage())",
     'режим «только ATRV» шлёт UDS-запрос и будит машину'),
    ('DI5', 'lib/services/connection.dart',
     "    if (wasPolling) {\n      _polling = false;\n      await _waitForPollIdle();\n    }\n    final limit = maxDuration ?? atrvOnlyMax;",
     "    final limit = maxDuration ?? atrvOnlyMax;",
     'обычный опрос продолжает слать UDS во время режима'),
    ('DI5', 'lib/services/connection.dart',
     "    if (_sweepRunning) return null;\n    // v0.2.35+234: и с режимом «только ATRV».\n    if (_atrvOnlyRunning) return null;\n",
     "    if (_sweepRunning) return null;\n",
     'свип стартует поверх режима «только ATRV»'),
    ('DI5', 'lib/services/bridge_diag_service.dart',
     "        case 'bleStartAtrvOnly':\n          body = _handleBleStartAtrvOnly(args);\n          break;\n",
     '',
     'команда моста не доходит до режима'),
    # ── v0.2.36+235: путь firehose до фильтра, экран зарядки, порог бортовой сети (DJ) ──
    ('DJ1', HT,
     '    if (e.firehose != null) {\n      _onFirehoseField(e);\n      return;\n    }\n',
     '',
     'поля firehose снова идут общим путём и гибнут на _range'),
    ('DJ1', HT,
     "    if (e.name.startsWith('ac_raw_')) {\n      _logAcRaw(e);\n      return;\n    }\n",
     "    if (e.name.startsWith('ac_raw_')) {\n      _logAcRaw(e);\n      return;\n    }\n    if (e.firehose != null) {\n      _onFirehoseField(e);\n      return;\n    }\n",
     'ветка firehose после ветки ac_raw_ (порядок)'),
    ('DJ1', HT,
     '    if (FirehoseCheck.isHalSide(e.name)) {\n      final v = e.value;\n      if (v != null) _feedFirehose(e, v.toDouble());\n    }\n',
     '',
     'HAL-сторона пар не доходит до сверки — снова unchecked'),
    ('DJ1', HT,
     '    _trackChargePresence(e.name, d);\n    _feedParkedClimate();',
     '    _feedFirehose(e, d);\n    _trackChargePresence(e.name, d);\n    _feedParkedClimate();',
     'сверка кормится дважды — второй раз после _range'),
    ('DJ1', HT,
     '      _feedFirehose(e, d);\n      _consumeFirehose(e.name, d);',
     '      _consumeFirehose(e.name, d);',
     'подтверждённые поля не идут в сверку'),
    ('DJ1', HT,
     '      _logHalDiag(e, d, every: Duration.zero);',
     '      _logHalDiag(e, d, every: Duration.zero);\n      _latest[e.name] = (value: d, at: DateTime.now());',
     'кандидат как физика в _latest'),
    ('DJ1', HT,
     '  static const Duration _kFirehoseSampleEvery = Duration(seconds: 1);',
     '  static const Duration _kFirehoseSampleEvery = Duration(seconds: 3);',
     'подтверждённые поля раз в 3 с вместо 1 с'),
    ('DJ1', HT,
     '    if (db == null) return; // diagnostics not wired\n    final nowMs = _halDiagClock.elapsedMilliseconds;',
     '    if (db == null) return; // diagnostics not wired\n    final nowMs = DateTime.now().millisecondsSinceEpoch;',
     'порог записи снова по настенным часам'),
    ('DJ1', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/hal/DecodedStreamSink.kt',
     '            "fh" to firehose,\n',
     '',
     'синк не помечает поля firehose'),
    ('DJ1', 'lib/services/hal_telemetry_channel.dart',
     "        firehose: m['fh'] as String?,\n",
     '',
     'Dart не читает статус поля'),
    ('DJ2', HT,
     "        debugPrint('Charge: gun state ${v.toStringAsFixed(0)}'\n            '${prev == null ? '' : ' (was ${prev.toStringAsFixed(0)})'}');\n      }\n    }\n",
     "        debugPrint('Charge: gun state ${v.toStringAsFixed(0)}'\n            '${prev == null ? '' : ' (was ${prev.toStringAsFixed(0)})'}');\n      }\n      return;\n    }\n",
     'пистолет снова не доходит до _latest (return +208)'),
    ('DJ2', HT,
     '    if (_halChargeByCurrent) return true;\n',
     '',
     'признак по току не открывает экран'),
    ('DJ2', HT,
     '      if (gear.round() != 1) return false;\n',
     '',
     'признак срабатывает в D'),
    ('DJ2', HT,
     "    if (gear != null) {\n      if (gear.round() != 1) return false;\n    } else {",
     "    if (gear != null) {\n      if (gear.round() != 1) return false;\n      final speed = halValue('speed');\n      if (speed != null && speed > _halMovingKmh) return false;\n    } else {",
     'в P снова смотрим на застрявшую скорость 2 км/ч — признак не срабатывает'),
    ('DJ2', HT,
     "    'charger_connect_state': (0, 15),\n",
     '',
     'флаг кабеля снова выбрасывается фильтром _range'),
    ('DJ2', HT,
     '  static const double _kHalChargeOnsetA = -1.0;',
     '  static const double _kHalChargeOnsetA = -10.0;',
     'порог тока −10 А — AC −6 А снова не виден'),
    ('DJ2', HT,
     "    _forgetChargePresence(packCurrent: true, why: 'stream start');\n",
     '',
     'флаги и ток прошлого потока переживают старт'),
    ('DJ2', HT,
     "        _forgetChargePresence(packCurrent: false, why: 'gear $g');\n",
     '',
     'флаги кабеля переживают выезд из P'),
    ('DJ2', HT,
     '      if (_lastGood.remove(n) != null) had = true;\n',
     '',
     'липкий кэш держит старый флаг кабеля'),
    ('DJ2', HT,
     "    if (gun != null && gun < 1.5) return false;\n",
     '',
     'признак держится после выдёргивания пистолета до нового события тока'),
    ('DJ3', 'lib/services/energy_split_service.dart',
     '  static const double boardNegKw = -0.5;',
     '  static const double boardNegKw = -0.3;',
     'одиночная минута снова −0.3'),
    ('DJ3', 'lib/services/energy_split_service.dart',
     # +238: якорь перепришпилен — правило серий стало веткой выражения.
     '        : s.minutesNegative > 0 || run >= EnergySplitModel.boardRunMinutes;',
     '        : s.minutesNegative > 0 || run > EnergySplitModel.boardRunMinutes;',
     'две минуты подряд проходят'),
    ('DJ3', 'lib/services/energy_split_service.dart',
     '              _runLen = _runLastIdx == _mIdx - 1 ? _runLen + 1 : 1;',
     '              _runLen = _runLen + 1;',
     'серия не рвётся на минуте выше порога'),
    ('DJ3', 'lib/services/energy_split_service.dart',
     "        negRunMax: mn is Map && mn['run'] is num ? i(mn['run']) : null,",
     "        negRunMax: mn is Map && mn['run'] is num ? i(mn['run']) : 0,",
     'суммы до +235 проверяются новым правилом'),
    ('DH1', 'tools/mirror_plus233_events.py',
     'RUN_KW, RUN_MINUTES = -0.3, 2  # +235 (Friend 3, 13.11)',
     'RUN_KW, RUN_MINUTES = -0.3, 3  # +235 (Friend 3, 13.11)',
     'зеркало: серия из трёх минут'),
    ('DJ3', 'test/event_energy_test.dart',
     '    expect(together.negRunMax, 2);\n',
     '',
     'Dart-тест не проверяет серию'),

    # ── v0.2.37+236: зарядка по DEVICE_STATE, «залито» по счётчику, атлас по наружной температуре (DK) ──
    ('DK1', KT + 'hal/HAL_SYNC.manifest',
     'FirehoseFieldTable.kt      fc35d4a8572e7373024ab0bbacc671c701b861f8ae1537aeee7ada0abe12aae4  recon v0.10.160',
     'FirehoseFieldTable.kt      b1a0986d938c188f5a2f6b045ce7ec96bdc89559b461aae6e4356668612a25c8  recon v0.10.158',
     'манифест: таблица firehose осталась от recon v0.10.158'),
    ('DK1', KT + 'hal/TelemetryDecoderTable.kt',
     '            Decoder("charging_device_state", "", ValueSource.INT,',
     '            Decoder("charging_device_candidate", "", ValueSource.INT,',
     'декодер DEVICE_STATE не под тем именем — событие HAL не доходит'),
    ('DK1', KT + 'hal/TargetRegistry.kt',
     '                0x2EB00018.toInt(),  // CHARGING_BATTERRY_DEVICE_STATE\n',
     '',
     'DEVICE_STATE нет в подписке Charging'),
    ('DK1', KT + 'hal/CompanionDecoderOverrides.kt',
     '        "BYDAutoStatisticDevice|0x47800010" to Decoder(',
     '        "BYDAutoChargingDevice|0x2EB00832" to Decoder(\n            "charging_gun_state", "", ValueSource.INT),\n        "BYDAutoStatisticDevice|0x47800010" to Decoder(',
     'перекрытие пистолета вернулось и затеняет имя recon'),
    ('DK1', KT + 'hal/FirehoseFieldTable.kt',
     '        FirehoseField("fh_temp_out_c", 0x02FC, 0, 48, 8, 1.0, -128.0, unit = "°C",\n            confirmed = true,',
     '        FirehoseField("fh_temp_out_c", 0x02FC, 0, 48, 8, 1.0, -128.0, unit = "°C",\n            confirmed = false,',
     'наружная температура — снова кандидат, в Dart не идёт как физика'),
    ('DK2', 'lib/services/charge_state.dart',
     '  if (gun != null && gun.round() == 1) return ChargeStage.none;\n',
     '',
     'пистолет вынут, а экран держится до DEVICE_STATE 15'),
    ('DK2', 'lib/services/charge_state.dart',
     '  if (ds != 0 && ds != 1 && ds != 2 && ds != 5 && ds != 15) return null;\n',
     '',
     'число вне таблицы молча закрывает сессию'),
    ('DK2', 'lib/services/charge_state.dart',
     '    case 2:\n    case 5:\n      return ChargeStage.finished;\n',
     '    case 2:\n      return ChargeStage.charging;\n    case 5:\n      return ChargeStage.finished;\n',
     'остановка показана как идущая зарядка'),
    ('DK2', HT,
     "      ds: fds ?? halValue('charging_device_state'),",
     "      ds: halValue('charging_device_state') ?? fds,",
     'событие HAL первым — застрявшее значение побеждает текущее'),
    ('DK2', HT,
     "      gun: fgun != null ? fgun + 1 : halValue('charging_gun_connect_state'),",
     "      gun: fgun ?? halValue('charging_gun_connect_state'),",
     'пистолет firehose без сдвига шкалы: AC читается как «нет»'),
    ('DK2', HT,
     '    final stage = halChargeStage;\n    if (stage != null) return stage == ChargeStage.charging;\n',
     '',
     'этап не решает: экран снова по току'),
    ('DK2', HT,
     '    final stage = halChargeStage;\n    if (stage != null) return stage != ChargeStage.none;\n',
     '',
     'кабель при состоянии 15 снова держит баннер'),
    ('DK2', HT,
     '    if (_firehoseCheck.state == FirehoseCheck.mismatch) return;\n    if (d < guard.$1',
     '    if (d < guard.$1',
     'недостоверный firehose кормит экран и атлас'),
    ('DK2', HT,
     '        _dropFirehoseConsumed();\n        // v0.2.41+240',
     '        // v0.2.41+240',
     'расхождение сверки оставляет прежние значения в _latest'),
    ('DK2', HT,
     '    if (_fhChargeNames.contains(name)) _trackChargeStage();\n',
     '',
     'смена этапа по firehose без строки app_log и перерисовки'),
    ('DK2', HT,
     "    'fh_charging_device_state': Duration(seconds: 10),\n",
     '',
     'у поля нет окна свежести — этап всегда «не известен»'),
    ('DK2', HT,
     "        every: _kChargeEventNames.contains(e.name)\n            ? Duration.zero\n            : _halDiagThrottle);",
     "        every: _halDiagThrottle);",
     'переходы 15 → 0 → 1 теряются на пороге 3 с'),
    ('DK2', 'lib/widgets/charging_banner.dart',
     "      ChargeStage.finished => S.of('chg.stage_done'),\n      _ => null,",
     "      _ => null,",
     'баннер пишет «запуск…» при законченной зарядке'),
    ('DK2', HT,
     '  static const Duration _kFirehoseStateEvery = Duration(seconds: 60);',
     '  static const Duration _kFirehoseStateEvery = Duration(seconds: 1);',
     'поля-состояния пишутся раз в секунду — поток строк удвоен'),
    ('DK2', 'lib/services/charge_state.dart',
     '      return chargedThisPlugIn ? ChargeStage.finished : ChargeStage.plugged;',
     '      return ChargeStage.none;',
     'состояние 15 при вставленном пистолете закрывает экран (DC: 135 с без экрана)'),
    ('DK2', 'lib/services/charge_state.dart',
     '      if (gun == null) return ChargeStage.none;\n',
     '',
     'состояние 15 без данных о пистолете показывает «подключено»'),
    ('DK2', 'lib/services/charge_state.dart',
     '    if (ds == 1 || ds == 2 || ds == 5) return true;',
     '    if (ds == 1 || ds == 2 || ds == 5 || ds == 0) return true;',
     'согласование без зарядки помечает подключение как заряжавшееся'),
    ('DK2', 'lib/services/charge_state.dart',
     '  if (gun != null && gun.round() == 1) return false;\n',
     '',
     'память подключения переживает вынимание пистолета'),
    ('DK2', HT,
     '      chargedThisPlugIn: _chargedThisPlugIn,\n',
     '',
     'этап не читает память подключения — «закончена» не бывает'),
    ('DK2', HT,
     '    _chargedThisPlugIn = _running &&\n        nextChargedThisPlugIn(_chargedThisPlugIn,\n            deviceState: i.ds,\n            gun: i.gun,\n            storedRise: storedRise,\n            ctrlByte0: b0,\n            gunSeenOut: _gunSeenOut);\n',
     '',
     'память подключения не ведётся'),
    ('DK2', HT,
     '    _gunConnectLastVal = null;\n    // v0.2.37+236: память подключения',
     '    _gunConnectLastVal = null;\n    _chargedThisPlugIn = true;\n    // v0.2.37+236: память подключения',
     'сброс флагов кабеля не сбрасывает память подключения'),
    ('DK2', 'lib/screens/wide/charging_view_wide.dart',
     "      ChargeStage.plugged => S.of('chg.stage_idle'),\n",
     '',
     'экран не называет этап «подключено, зарядка не идёт»'),
    ('DK3', 'lib/screens/wide/dashboard_wide.dart',
     "                      Text('${chargedSession!.toStringAsFixed(1)} kWh',",
     "                      Text('${chargedSession!.toStringAsFixed(2)} kWh',",
     'дашборд показывает «залито» с двумя знаками, экран зарядки — с одним'),
    ('DK3', 'test/charge_state_test.dart',
     '      expect(step(15, 3), ChargeStage.finished); // кабель в порту\n',
     '',
     'Dart-тест не проверяет «закончена» при состоянии 15'),
    ('DK3', 'lib/services/charge_state.dart',
     '    _last = v;\n    if (_open && _hasBase) _sum += v - last;\n  }',
     '    _last = v;\n    if (_open && _hasBase) _sum += v;\n  }',
     'к сумме добавляется всё значение счётчика, а не прирост'),
    ('DK3', 'lib/services/charge_state.dart',
     '    _last = v;\n    if (_open && _hasBase) _sum += v - last;\n  }',
     '    _last = v;\n    _sum += v - last;\n  }',
     'счётчик копится вне сессии — рекуперация попадает в «залито»'),
    ('DK3', 'lib/services/charge_state.dart',
     '    _open = false;\n    _hasBase = false;\n    _last = null;',
     '    _open = false;\n    _hasBase = false;',
     'база остановленного потока переживает остановку'),
    ('DK3', HT,
     '    if (c != null) return c >= 0.05 ? c : null;\n',
     '',
     '«залито» снова по SOC'),
    ('DK3', HT,
     "    if (name == 'gb_cycle_regen_kwh') _chargedCounter.feed(d);\n",
     '',
     'счётчик не получает кадры'),
    ('DK3', HT,
     "      _logChargedSessionEnd('session closed');\n      _chargedCounter.close();",
     "      _logChargedSessionEnd('session closed');",
     'сессия счётчика не закрывается — следующая поездка копит рекуперацию'),
    ('DK3', HT,
     '    _chargedCounter.forget();\n    _chargedThisPlugIn = false;',
     '    _chargedThisPlugIn = false;',
     'остановка потока не забывает базу счётчика'),
    ('DK3', HT,
     '    _updateHalCharge();\n    // v0.2.37+236: контроль ∫V·I для «залито» — на тех же событиях.\n    _feedChargeIntegral();\n',
     '    _updateHalCharge();\n',
     'контроль ∫V·I не считается'),
    ('DK3', 'lib/screens/wide/charging_view_wide.dart',
     '        svcOwnsSession ? fromStart : hal.halChargedFromStart;',
     '        fromStart;',
     'подпись начала суммы спрашивает другой источник'),
    ('DK3', 'tools/mirror_plus236_charge.py',
     '            self.resets += 1\n',
     '            self.resets += 1\n            self.sum += v\n',
     'зеркало: сброс добавляет значение'),
    ('DK3', 'test/charge_state_test.dart',
     '      expect(c.resets, 1);\n',
     '',
     'Dart-тест не проверяет сброс'),
    ('DK4', HT,
     "    if (e.name == 'ac_temp_out') {\n      final v = e.value;\n      if (v != null) {\n        _outsideTempCheck.feedHal(\n            v.toDouble(), _halDiagClock.elapsedMilliseconds);\n      }\n    }\n",
     '',
     'событие HAL не доходит до сверки — ветка ac_ забирает его раньше'),
    ('DK4', 'lib/services/charge_state.dart',
     '    if (untrusted || nowMs - since < holdMs) return false;',
     '    if (untrusted) return false;',
     'отставание firehose на один отсчёт объявляется расхождением'),
    ('DK4', 'lib/services/charge_state.dart',
     '  static const int holdMs = 10000;',
     '  static const int holdMs = 600000;',
     'выдержка 10 минут — расхождение не ловится за поездку'),
    ('DK4', HT,
     '      if (_outsideTempCheck.untrusted) {\n        _latest.remove(name);\n        return;\n      }\n',
     '',
     'недостоверная температура остаётся в _latest'),
    ('DK4', HT,
     '    _firehoseCheck.resetForTrip();\n    // v0.2.37+236: сверка наружной температуры — тоже на поездку.\n    _outsideTempCheck.resetForTrip();\n',
     '    _firehoseCheck.resetForTrip();\n',
     'недостоверность не снимается с новой поездкой'),
    ('DK4', HT,
     '      _outsideTempCheck.untrusted ||\n      _firehoseCheck.state == FirehoseCheck.mismatch;',
     '      _outsideTempCheck.untrusted;',
     'расхождение общей сверки firehose не делает температуру недостоверной'),
    ('DK5', 'lib/services/speed_profile_service.dart',
     'const double kAtlasOutsideSettleS = 600.0;',
     'const double kAtlasOutsideSettleS = 60.0;',
     'окно устанавливается на первой минуте — гаражное показание уходит в атлас'),
    ('DK5', 'lib/services/speed_profile_service.dart',
     "    final t = _atlasTempC();\n    if (t != null) {\n      l.lastFreshTempC = t;",
     "    final t = _packTempC();\n    if (t != null) {\n      l.lastFreshTempC = t;",
     'окно такта снова по температуре батареи'),
    ('DK5', 'lib/services/speed_profile_service.dart',
     '    if (_hal.halOutsideTempUntrusted) return null;\n    if (_hal.halFresh(\'fh_temp_out_c\')) {',
     '    if (_hal.halFresh(\'fh_temp_out_c\')) {',
     'недостоверная температура ведёт окно'),
    ('DK5', 'lib/services/speed_profile_service.dart',
     '      l.moveS += dtS; // +236: часы предварительного периода\n',
     '',
     'часы предварительного периода стоят — окно не устанавливается'),
    ('DK5', 'lib/services/speed_profile_service.dart',
     '    if ((crossed && !cell.hasProvisional) || retry) {',
     '    if (crossed || retry) {',
     'снимок пишется до установления окна'),
    ('DK5', 'lib/services/speed_profile_service.dart',
     '        !cell.hasProvisional &&\n        _freezeRetry.remove(key);',
     '        _freezeRetry.remove(key);',
     'повтор записывает клетку с предварительной долей'),
    ('DK5', 'lib/services/speed_profile_service.dart',
     '      cell.pTimeS += dtS;\n',
     '',
     'предварительная доля не учитывается — переносить нечего'),
    ('DK5', 'lib/services/speed_profile_service.dart',
     '      src.timeS -= src.pTimeS;\n',
     '',
     'перенос удваивает время: доля остаётся и в старой клетке'),
    ('DK5', 'lib/services/speed_profile_service.dart',
     '      if (band == null || srcWin == win) {\n        src.clearProvisional();\n        continue;\n      }',
     '      if (band == null) {\n        src.clearProvisional();\n        continue;\n      }',
     'доля переносится в собственную клетку и стирается'),
    ('DK5', 'lib/services/speed_profile_service.dart',
     '    if (!live) return;\n    l.settled = true;',
     '    l.settled = true;\n    if (!live) return;',
     'конец сессии помечает следующую как установленную'),
    ('DK5', 'lib/services/speed_profile_service.dart',
     '    if (!l.settled) {\n      _settleProvisional(l, l.lastMoveTempC, frozenAtMs, live: false);\n    }\n',
     '',
     'короткая сессия пишет снимок в окне гаражного показания'),
    ('DK5', 'lib/services/speed_profile_service.dart',
     '    l.moveS = 0;\n    l.settled = false;\n    l.lastMoveTempC = null;\n    // Refresh the idle anchor too:',
     '    l.lastMoveTempC = null;\n    // Refresh the idle anchor too:',
     'новая сессия без предварительного периода'),
    ('DK5', 'lib/services/speed_profile_service.dart',
     '    // поездки такты идут в «t° неизвестна» сразу, без срока свежести.\n    if (_hal.halOutsideTempUntrusted) return null;\n',
     '    // поездки такты идут в «t° неизвестна» сразу, без срока свежести.\n',
     'недостоверная температура ещё 300 с пишет такты в прежнее окно'),
    ('DK5', 'lib/services/speed_profile_service.dart',
     '      _migrateAtlasAxis();\n      final l = _ledger;',
     '      final l = _ledger;',
     'клетки оси батареи продолжают копиться в окнах наружной температуры'),
    ('DK5', 'lib/services/speed_profile_service.dart',
     "        if (pTimeS > 1e-9) 'pt': pTimeS,\n",
     '',
     'предварительная доля не переживает смерть процесса'),
    ('DK5', 'lib/l10n/strings.dart',
     "    'atlas.cell_title': '{v} км/ч, снаружи {w}',",
     "    'atlas.cell_title': '{v} км/ч, батарея {w}',",
     'подпись клетки снова про батарею'),
    ('DK5', 'test/speed_profile_engine_test.dart',
     '    expect(rows.single.tempWindowC, 0);\n',
     '',
     'Dart-тест не проверяет окно после переноса'),

    # ── v0.2.38+237: бортовая сеть 12 В («Прочее»), подтверждение счётчика, recon v0.10.160 (DL) ──
    ('DL1', KT + 'hal/FirehoseFieldTable.kt',
     '        FirehoseField("dcdc_load_current_a", 0x02C7, 0, 48, 8, 0.5, unit = "A",\n            confirmed = true,',
     '        FirehoseField("dcdc_load_current_a", 0x02C7, 0, 48, 8, 0.5, unit = "A",\n            confirmed = false,',
     'ток 12 В — снова кандидат, в Dart идёт сырым числом'),
    ('DL1', KT + 'hal/HAL_SYNC.manifest',
     'FirehoseFieldTable.kt      fc35d4a8572e7373024ab0bbacc671c701b861f8ae1537aeee7ada0abe12aae4  recon v0.10.160',
     'FirehoseFieldTable.kt      fc35d4a8572e7373024ab0bbacc671c701b861f8ae1537aeee7ada0abe12aae4  recon v0.10.159',
     'манифест называет прежнюю версию recon'),
    ('DL2', 'lib/services/charge_state.dart',
     '      if (v >= pend && v - pend <= maxStepKwh) {',
     '      if (v >= pend) {',
     'ложный ноль подтверждается скачком на 5.9 — прибавка к «залито»'),
    ('DL2', 'lib/services/charge_state.dart',
     '    if (last == null || v < last) {\n      _pend = v;\n      return;\n    }',
     '    if (last == null) {\n      _pend = v;\n      return;\n    }\n    if (v < last) {\n      resets++;\n      _last = v;\n      return;\n    }',
     'падение — сброс сразу, без второго кадра'),
    ('DL2', 'lib/services/charge_state.dart',
     '      if (last != null && v >= last) {\n        // Вернулось прежнее значение: кандидат был ложным кадром.\n        _pend = null;\n        _last = v;\n        if (_open && _hasBase) _sum += v - last;\n        return;\n      }\n',
     '',
     'после ложного нуля счёт не возвращается к прежнему значению'),
    ('DL2', 'lib/services/charge_state.dart',
     '        if (_open) {\n          _hasBase = true;\n          _sum += v - pend;\n        }',
     '        if (_open) {\n          _hasBase = true;\n        }',
     'прирост между кандидатом и подтверждением теряется'),
    ('DL2', 'lib/services/charge_state.dart',
     '    _last = null;\n    _pend = null;\n  }',
     '    _last = null;\n  }',
     'кандидат остановленного потока переживает остановку'),
    ('DL2', 'test/charge_state_test.dart',
     '      expect(c.resets, 0);\n',
     '',
     'Dart-тест не проверяет, что ложный ноль — не сброс'),
    ('DL3', 'lib/services/energy_split_service.dart',
     '  static const double dcdcEfficiency = 0.9;',
     '  static const double dcdcEfficiency = 1.0;',
     'потери DC-DC не учтены — «прочее» занижено на десятую'),
    ('DL3', 'lib/services/energy_split_service.dart',
     # +239: якорь перепришпилен — срок держит Board12Hold.
     '      if (ba != null && _b12Hold.fresh(tp)) {',
     '      if (ba != null) {',
     'ток 12 В держится без срока — после обрыва firehose копится старое значение'),
    ('DL3', 'lib/services/energy_split_service.dart',
     '        _b12CovMs += dt;\n',
     '',
     'покрытие тока 12 В не считается — «прочего» не бывает'),
    ('DL3', 'lib/services/energy_split_service.dart',
     '  if (s.board12CoveredSeconds / s.coveredSeconds <\n      EnergySplitModel.minCoverage) {\n    return 0;\n  }\n',
     '',
     '«прочее» по обрывку тока 12 В'),
    ('DL3', 'lib/services/energy_split_service.dart',
     '  return math.min(b, climate);',
     '  return b;',
     '«прочее» больше остатка — климат уходит в минус'),
    ('DL3', 'lib/services/energy_split_service.dart',
     '  final other = board12Share(s, climate);\n  climate -= other;',
     '  final other = board12Share(s, climate);',
     '«прочее» не вычитается из климата — сумма частей больше энергии батареи'),
    ('DL3', 'lib/services/energy_split_service.dart',
     "        if (board12Kwh != null) 'b12s': _r(board12CoveredSeconds),\n",
     '',
     'покрытие 12 В не доходит до trips.extra — после перезапуска «прочего» нет'),
    ('DL3', 'lib/services/energy_split_service.dart',
     '      !twoParts(model) || other > 0;',
     '      !twoParts(model);',
     'строка «Прочее» у v2 не показывается'),
    ('DL3', 'lib/services/energy_split_service.dart',
     '    if (t != null) _b12Hold.frame(t);\n    _b12Seen = true;',
     '    if (t != null) _b12Hold.frame(t);',
     'ток 12 В приходил, а суммы говорят «не было»'),
    ('DL3', HT,
     "    if (name == 'dcdc_load_current_a') _eventEnergy?.addBoard12(d);\n",
     '',
     'ток 12 В не доходит до сумм поездки'),
    ('DL3', HT,
     '    _eventEnergy?.clearBoard12();\n',
     '',
     'недостоверный firehose продолжает кормить «прочее»'),
    ('DL3', HT,
     '      boardKw: halBoard12Kw,\n',
     '',
     'стоянка вычитает базу при известном токе 12 В'),
    ('DL3', 'lib/services/parked_climate.dart',
     '    final kw = math.max(0.0, packKw - (boardKw ?? baseKw));',
     '    final kw = math.max(0.0, packKw - baseKw);',
     'климат на стоянке не вычитает ток 12 В'),
    ('DL3', 'lib/screens/trip_detail.dart',
     '      (S.of(EnergySplitModel.climateLabelKey(model, sh.other)),',
     "      (S.of('trip.split_climate_board'),",
     'подпись климата решает экран, а не модель'),
    ('DL3', 'lib/widgets/driver_panels.dart',
     '                  if (EnergySplitModel.showsOther(v.model, sh.other))',
     '                  if (!EnergySplitModel.twoParts(v.model))',
     'живая строка не показывает «прочее» у v2'),
    ('DL3', 'tools/mirror_plus233_events.py',
     '    return min(b, climate)',
     '    return b',
     'зеркало: «прочее» больше остатка'),
    ('DL3', 'test/event_energy_test.dart',
     '    expect(s.board12CoveredSeconds, closeTo(110, 1e-6));\n',
     '',
     'Dart-тест не проверяет срок свежести тока 12 В'),
    ('DL4', HT,
     '    final on = halChargeStage == null && _halChargeByCurrent;',
     '    final on = _halChargeByCurrent;',
     'строки признака по току пишутся при известном этапе'),
    ('DL4', 'lib/services/connection.dart',
     "            if (rawHex == null && errorCode == null) errorCode = 'KILLED';\n",
     '',
     'оборванный запрос Live Log ложится пустой строкой'),

    # ── v0.2.39+238: Part DM ──
    ('DM1', 'lib/services/charge_state.dart',
     '  static const int breakSeconds = 120;',
     '  static const int breakSeconds = 5;',
     'перерыв 5 с — пропуск кадров на DC становится запасом'),
    ('DM1', 'lib/services/charge_state.dart',
     '    if (!_loaded || v <= 0 || v > maxKwh) return null;',
     '    if (v <= 0 || v > maxKwh) return null;',
     'кадры до загрузки настроек принимаются — ночная зарядка теряется'),
    ('DM1', 'lib/services/charge_state.dart',
     '    if (rise <= 0 || !_pendAfterBreak) return null;',
     '    if (rise <= 0) return null;',
     'зарядка при работающей голове идёт в запас (не вариант А)'),
    ('DM1', 'lib/services/charge_state.dart',
     '    if (pend == null || (v - pend).abs() > confirmKwh) {',
     '    if (false) {',
     'скачок без подтверждения вторым кадром'),
    ('DM1', HT,
     "      if (e.name == 'gb_remaining_energy_kwh') _feedStoredEnergy(d);\n",
     '',
     'остаток не доходит до учёта запаса'),
    ('DM1', HT,
     '    if (_firehoseCheck.state == FirehoseCheck.mismatch) return;\n    final now = DateTime.now().millisecondsSinceEpoch;',
     '    final now = DateTime.now().millisecondsSinceEpoch;',
     'недостоверный firehose кормит запас'),
    ('DM1', HT,
     '    await _loadStoredEnergy(prefs);\n',
     '',
     'прежнее значение остатка не загружается'),
    ('DM1', HT,
     '    _clearStoredEnergy();\n',
     '',
     'запас не сбрасывается в начале поездки'),
    ('DM1', HT,
     '    } else if (last != before) {\n      _persistStoredEnergy(sum: false);\n    }',
     '    }',
     'последнее значение не сохраняется — после выключения сравнивать не с чем'),
    ('DM1', 'lib/screens/wide/dashboard_wide.dart',
     '            storedKwh: hal.halStoredEnergyKwh,\n',
     '',
     'дашборд не показывает запас'),
    ('DM1', 'tools/mirror_plus236_charge.py',
     '        if rise <= 0 or not self.pend_break:',
     '        if rise <= 0:',
     'зеркало: запас при работающей голове'),
    ('DM1', 'test/charge_state_test.dart',
     '      expect(t.storedKwh, isNull);\n      expect(t.lastKwh, 30.8);\n',
     '',
     'Dart-тест не держит DC 20.11'),
    ('DM2', 'lib/services/energy_split_service.dart',
     '  static const double boardWindowKw = -0.3;',
     '  static const double boardWindowKw = -0.5;',
     'окно сравнивается с −0.5'),
    ('DM2', 'lib/services/energy_split_service.dart',
     "  if (w2 > 0) return 'board_window';\n  final neg0",
     "  if (w2 > 0 || s.minutesNegative > 0) return 'board_window';\n  final neg0",
     'шумовая минута снова бракует'),
    ('DM2', 'lib/services/energy_split_service.dart',
     '            _wPrevIdx = _mIdx;\n',
     '',
     'окна не складываются из соседних минут'),
    ('DM2', 'lib/services/energy_split_service.dart',
     "          if (windowsBelowRun != null) 'w2': windowsBelowRun,\n",
     '',
     'окна не попадают в extra — после перезапуска прежнее правило'),
    ('DM2', 'lib/services/energy_split_service.dart',
     '            if (_perMinute.length < perMinuteCap) {\n              _perMinute.add((_mIdx, kw, _mCov / 1000.0));\n            }\n',
     '            _perMinute.add((_mIdx, kw, _mCov / 1000.0));\n',
     'значения по минутам растут без предела'),
    ('DM2', 'tools/mirror_plus233_events.py',
     "    if w2 > 0:\n        return 'board_window'",
     "    if w2 > 0 or s['m_neg'] > 0:\n        return 'board_window'",
     'зеркало: шум бракует'),
    ('DM2', 'test/event_energy_test.dart',
     '    expect(energySplitCheck(noisy), isNull);\n',
     '',
     'Dart-тест не держит случай 521'),
    ('DM3', 'lib/services/energy_split_service.dart',
     '  static const int spanMs = 90000;',
     '  static const int spanMs = 900000;',
     'буфер держит 15 минут'),
    ('DM3', 'lib/services/energy_split_service.dart',
     '    if (!names.contains(name)) return;\n    _q.addLast',
     '    _q.addLast',
     'в буфер идут все сигналы'),
    ('DM3', HT,
     '    _energyRing.add(e.ts, e.name, v);\n    _maybeDumpEnergyRing(acc);\n',
     '    _maybeDumpEnergyRing(acc);\n',
     'буфер не наполняется'),
    ('DM3', HT,
     '    if (_energyDumpDone || acc.closedNoiseMinutes == 0) return;\n    _energyDumpDone = true;',
     '    if (acc.closedNoiseMinutes == 0) return;',
     'сброс на каждом событии после шумовой минуты'),
    ('DM3', HT,
     '    _energyRing.clear();\n    _energyDumpDone = false;\n',
     '',
     'сброс один раз за всю жизнь процесса'),
    ('DM3', 'lib/services/energy_dump_store.dart',
     '  static const int keep = 5;',
     '  static const int keep = 500;',
     'папка растёт'),
    ('DM3', 'lib/services/export_service.dart',
     '      for (final f in await EnergyDumpStore.list()) {',
     '      for (final f in <File>[]) {',
     'файлы не уходят в экспорт'),
    ('DM4', 'lib/ble/elm327_ble.dart',
     '    run.then((_) => _noteAnswer(),\n        onError: (Object e) => _noteFailure(e, payload));\n',
     '',
     'молчание адаптера не пишется'),
    ('DM4', 'lib/ble/elm327_ble.dart',
     '    if (e is! TimeoutException || _disconnected) return;',
     '    if (e is! TimeoutException) return;',
     'разрыв связи считается молчанием адаптера'),
    ('DM4', 'lib/services/connection.dart',
     '        final info = await _client!.initialize();',
     '        final info = AdapterInfo();\n        await _client!.initialize();',
     'первый ответ адаптера не попадает в журнал'),
    ('DM4', 'lib/services/connection.dart',
     "    debugPrint('BLE: auto-reconnect start ($savedId)');\n",
     '',
     'начало автопереподключения не пишется'),
    ('DM5', CW,
     '        child: Text(text, maxLines: 1, softWrap: false, style: style),',
     '        child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: style),',
     'плитка снова режет многоточием'),
    ('DM5', CW,
     '            for (final n in notes)\n              _FitLine(n,',
     '            for (final n in notes)\n              Text(n, maxLines: 1, overflow: TextOverflow.ellipsis,',
     'подписи плитки режутся'),
    ('DM5', 'lib/widgets/charging_banner.dart',
     "                  child: FittedBox(\n                    fit: BoxFit.scaleDown,\n                    alignment: Alignment.centerLeft,\n                    child: Text(\n                      S.of('chg.banner')",
     "                  child: SizedBox(\n                    child: Text(\n                      S.of('chg.banner')",
     'баннер не подгоняется'),
    # ── v0.2.40+239: Part DN ──
    ('DN1', 'lib/services/energy_split_service.dart',
     '  static const int maxMs = 45000;',
     '  static const int maxMs = 10000;',
     'удержание не растёт — на BZ3 снова треть покрытия'),
    ('DN1', 'lib/services/energy_split_service.dart',
     '      final base = prev == null ? p : math.min(p, prev);',
     '      final base = p;',
     'один долгий пропуск на BZ5 растягивает удержание'),
    ('DN1', 'lib/services/energy_split_service.dart',
     '      _holdMs = (base * 3 ~/ 2).clamp(minMs, maxMs);',
     '      _holdMs = base.clamp(minMs, maxMs);',
     'удержание ровно в период — кадр с задержкой рвёт покрытие'),
    ('DN1', 'lib/services/energy_split_service.dart',
     '    return last != null && nowMs - last <= _holdMs;',
     '    return last != null;',
     'ток 12 В держится без срока'),
    ('DN1', 'lib/services/energy_split_service.dart',
     '    _b12A = null;\n    _b12Hold.reset();',
     '    _b12A = null;',
     'после восстановления firehose период берётся от старого кадра'),
    ('DN1', HT,
     "    if (name == 'dcdc_load_current_a') {\n      _board12Hold.frame(_board12Clock.elapsedMilliseconds);\n    }\n",
     '',
     'стоянка не видит кадров 12 В'),
    ('DN1', HT,
     '    _board12Hold.reset();\n    _eventEnergy?.clearBoard12();',
     '    _eventEnergy?.clearBoard12();',
     'недостоверный firehose не сбрасывает период стоянки'),
    ('DN1', 'tools/mirror_plus233_events.py',
     '            base = p if self.period is None else min(p, self.period)',
     '            base = p',
     'зеркало: период без минимума'),
    ('DN1', 'test/event_energy_test.dart',
     '    expect(bz3.board12CoveredSeconds, closeTo(552, 1e-6));\n',
     '',
     'Dart-тест не держит покрытие BZ3'),
    ('DN2', 'test/event_energy_test.dart',
     '    final noisy = minutes(\n        [1.0, 1.0, 1.0, 1.0, 1.0, -1.29, 1.0, 1.0, 1.0, 1.0, 1.0]);',
     '    final noisy = minutes([1.0, -1.29, 1.0, 1.0]);',
     'тест снова на 4 минутах — падает в CI'),
    ('DN2', 'tools/mirror_plus233_events.py',
     "    ok('+238: that trip passes the check (11 minutes, one low)', s2['minutes'] == 11 and check(s2) is None)\n",
     '',
     'зеркало не прогоняет случай до вердикта'),
    # ── v0.2.41+240: Part DO ──
    ('DO1', HT,
     "    'gb_remaining_energy_kwh': (0, StoredEnergyTracker.maxKwh),\n",
     '',
     'остаток не доходит до _latest — запас хода и «потрачено» снова по SOC'),
    ('DO1', HT,
     '    return _halPackCapacityKwh * soc / 100.0;\n  }\n\n  double? get halRangeKm {',
     '    return 0;\n  }\n\n  double? get halRangeKm {',
     'запас хода мимо остатка'),
    ('DO1', HT,
     '      if (r == null || r >= r0) return _halEnergyEma;\n      raw = r0 - r;',
     '      raw = r0 - (r ?? r0);',
     'пропуск кадра остатка обнуляет «потрачено»'),
    ('DO1', HT,
     '      if (!_halTripRemOff) _halTripStartRemKwh = halRemainingKwh;\n',
     '',
     'остаток не защёлкивается вместе со стартом SOC'),
    ('DO1', HT,
     '    _halTripStartRemKwh = null;\n    _halTripRemOff = true;\n',
     '',
     'подхват хвоста: старт SOC из прошлого, энергия по остатку с сейчас'),
    ('DO1', HT,
     '          _halTripStartRemKwh = null;\n          _halEnergyEma = null;\n        }\n',
     '        }\n',
     'недостоверный firehose: поездка остаётся на замёрзшем остатке'),
    ('DO1', 'lib/services/trip_aggregates.dart',
     '    if (startRemainingKwh > endRemainingKwh) {',
     '    if (true) {',
     'рост остатка даёт отрицательную энергию'),
    ('DO1', 'lib/services/bg_trip_builder.dart',
     "      startRemainingKwh: firstOf('gb_remaining_energy_kwh'),\n",
     '',
     'фоновая поездка не видит остатка'),
    ('DO2', 'lib/services/charge_state.dart',
     '  if (storedRise) return true;\n',
     '',
     'рост остатка после сна не делает «закончена»'),
    ('DO2', HT,
     '      _trackChargeStage(storedRise: true);\n',
     '',
     'этап не пересчитывается на росте остатка'),
    ('DO3', 'lib/services/speed_profile_service.dart',
     '    if (crossed && provisional) {\n      // v0.2.41+240',
     '    if (false) {\n      // v0.2.41+240',
     'событие снова по предварительному окну'),
    ('DO3', 'lib/services/speed_profile_service.dart',
     '      if (band != null && src.pCrossed) revealBands.add(band);\n',
     '',
     'отложенное событие теряется'),
    ('DO3', 'lib/services/speed_profile_service.dart',
     "        if (pCrossed) 'px': true,\n",
     '',
     'отложенное событие не переживает смерть процесса'),
    ('DO3', 'lib/services/speed_profile_service.dart',
     '      await _revealChain;\n      try {\n        await _db.insertAtlasSnapshot(row);',
     '      try {\n        await _db.insertAtlasSnapshot(row);',
     'снимок обгоняет событие и гасит band_matured'),
    ('DO4', 'lib/services/connection.dart',
     '  static const int kLiveLogMaxDids = 22;',
     '  static const int kLiveLogMaxDids = 10;',
     'пресет 22 DID отбивается сервисом'),
    ('DO4', 'lib/services/connection.dart',
     '          if (gapMs < minGapMs && (prevEcu != null || _liveLogCycle > 1)) {\n            gapMs = minGapMs;\n          }\n',
     '',
     'паузы климата снова 80 и 200 мс'),
    ('DO4', 'lib/screens/live_log.dart',
     '      minGapMs: _preset?.minGapMs ?? 0,\n',
     '',
     'экран не передаёт паузу пресета'),
    ('DO4', 'lib/screens/live_log.dart',
     "            ('722', '72A', '0200'),\n",
     '',
     'пресет без одного DID блока 722'),
    ('DO4', 'lib/screens/live_log.dart',
     '    .skip(chunk * _kIdentityChunk)',
     '    .skip(chunk * ConnectionService.kLiveLogMaxDids)',
     'пресеты имён сливаются в одну порцию 22'),
    ('DO4', 'lib/screens/sweep.dart',
     '      secPerDid: 120 / 1024,\n',
     '',
     'оценка свипа драйверов 3.5 ч вместо часа'),
    ('DO5', HT,
     '    if (at != null && now - at <= _kCellDisplayHoldMs) return _cellDisplayPair;',
     '    if (at != null) return _cellDisplayPair;',
     'старая пара держится без срока'),
    ('DO5', HT,
     '  double? get halCellSpreadMv => halCellTripleForDisplay?.spreadMv;',
     '  double? get halCellSpreadMv => halCellTripleForRecord?.spreadMv ?? 0;',
     'снова ноль вместо удержания и прочерка'),
    ('DO5', 'lib/screens/wide/dashboard_wide.dart',
     '    final exMinV = halCumulative ? cellPair?.minMv : minV;',
     "    final exMinV = halCumulative ? (hal.halCellVLowest != null ? hal.halCellVLowest! * 1000 : null) : minV;",
     '«Автомобиль» снова вычитает удержанные значения без пары'),
    ('DO5', 'lib/screens/cells.dart',
     '    final cellPair = hal.halCellTripleForDisplay;',
     '    final cellPair = hal.halCellTripleForRecord;\n    final x = hal.halCellVLowest;',
     '«Батарея» мимо пары для показа'),
    # ── +241: Part DP, DO1/DA2 под новый текст ──
    ('DP1', 'lib/services/energy_split_service.dart',
     '  static const int boardNegMinutes = 3;',
     '  static const int boardNegMinutes = 2;',
     'порог минут ниже нуля 3 → 2'),
    ('DP1', 'lib/services/energy_split_service.dart',
     "  if (s.packKwh - (s.tractionKwh - s.regenKwh) < 0) return 'board_total';\n",
     '',
     'снята проверка итога бортовой сети'),
    ('DP1', 'lib/services/energy_split_service.dart',
     "  if (w2 > 0) return 'board_window';",
     "  if (w2 > 1) return 'board_window';",
     'окно бракует только со второго'),
    ('DP1', 'lib/services/energy_split_service.dart',
     '      neg0 > EnergySplitModel.boardNegShare * s.minutes) {',
     '      neg0 > EnergySplitModel.boardNegShare) {',
     'доля 10 % без числа минут'),
    ('DP1', 'lib/services/energy_split_service.dart',
     '            if (kw < 0) _mNeg0++;\n',
     '',
     'накопитель не считает минуты ниже нуля'),
    ('DP1', 'lib/services/energy_split_service.dart',
     "                ? _belowZeroFromPm(mn['pm'])",
     '                ? 0',
     'суммы +238…+240 без счёта по pm'),
    ('DP1', 'lib/services/energy_split_service.dart',
     '  if (dur < EnergySplitModel.minTripSeconds ||\n      s.coveredSeconds < EnergySplitModel.minTripSeconds ||',
     '  if (!eventSumsCoverTrip(s, start, end) || dur < EnergySplitModel.minTripSeconds ||\n      s.coveredSeconds < EnergySplitModel.minTripSeconds ||',
     'покрытие 0.8 снова прячет раскладку'),
    ('DP1', 'lib/services/energy_split_service.dart',
     '      final byEvents = ev != null;',
     '      final byEvents = ev != null && ev.coveredSeconds > 0;',
     'поездка с суммами снова уходит в оценку'),
    ('DP1', 'lib/services/energy_split_service.dart',
     '    events != null\n        ? computeEnergySplitEvents(events, start, end)',
     '    events != null && events.minutes > 0\n        ? computeEnergySplitEvents(events, start, end)',
     'выбор источника по минутам'),
    ('DP2', 'lib/main.dart',
     '            ctx.read<EnergySplitService>().liveSums = hal.liveEventSums;\n',
     '',
     'живая строка без сумм HAL'),
    ('DP2', 'lib/services/energy_split_service.dart',
     '      final ev = liveSums?.call(t.id) ?? EventEnergySums.fromExtra(t.extra);',
     '      final ev = EventEnergySums.fromExtra(t.extra);',
     'такт читает только extra'),
    ('DP2', 'lib/services/energy_split_service.dart',
     "        _setLive(t.id, null, 'hidden reason=${_liveHideReason(r)}', r);",
     "        _setLive(t.id, LiveEnergySplit(t.id, null, model: r.model), 'hidden reason=${_liveHideReason(r)}', r);",
     'отказ снова «считается…»'),
    ('DP2', 'lib/services/energy_split_service.dart',
     '    if (key == _liveState) return;\n',
     '',
     'строка app_log на каждый такт'),
    ('DP3', 'lib/data/database.dart',
     '"UPDATE sqlite_sequence SET seq = ? WHERE name = \'trips\' AND seq < ?",',
     '"UPDATE sqlite_sequence SET seq = ? WHERE name = \'trips\'",',
     'счётчик поездок может опуститься'),
    ('DP3', 'lib/services/cloud_sync_service.dart',
     '        if (snapCtid is int && snapCtid > maxCtid) maxCtid = snapCtid;\n',
     '',
     'номера снимков не учитываются'),
    ('DP3', 'lib/services/cloud_sync_service.dart',
     '        await _raiseTripIdFloor(maxCtid);\n        return (tripsFetched, ti, snapsFetched, si);',
     '        return (tripsFetched, ti, snapsFetched, si);',
     'отмена без подъёма счётчика'),
    ('DP3', 'lib/services/cloud_sync_service.dart',
     '    if (existing.tripId != null) return false;',
     '',
     'перепривязка переписывает привязанные снимки'),
    ('DP3', 'lib/services/cloud_sync_service.dart',
     '            if (await _relinkPulledSnapshot(existing, data, tripIdMap)) {\n              sRelinked++;\n            }\n',
     '',
     'восстановление не перепривязывает'),
    ('DP3', 'lib/services/cloud_sync_service.dart',
     '    if (t.isBefore(trip.startedAt.subtract(_kSnapBeforeStart)) ||\n        t.isAfter(end.add(_kSnapAfterEnd))) {',
     '    if (t.isBefore(trip.startedAt.subtract(_kSnapBeforeStart))) {',
     'нет проверки конца интервала'),
    ('DP3', 'lib/services/cloud_sync_service.dart',
     '        final mappedTripId = await _resolveSnapshotTripId(data, tripIdMap);',
     "        final rawTripId = data['client_trip_id'];\n        final mappedTripId = (rawTripId is int ? tripIdMap[rawTripId] : null) ??\n            await _resolveSnapshotTripId(data, tripIdMap);",
     'карта страницы по номеру снова первой'),
    ('DP4', 'lib/screens/wide/dashboard_wide.dart',
     '          live: halCumulative,',
     '          live: false,',
     '«Автомобиль» снова показывает «загрузку»'),
    ('DP4', 'lib/screens/wide/dashboard_wide.dart',
     "            Text(valueMv == null ? '—' : '$valueMv',",
     "            Text('${valueMv ?? 0}',",
     'ноль вместо прочерка'),
    ('DP4', 'lib/screens/settings.dart',
     '            if (cs.stats.pendingTrips + cs.stats.pendingSnapshots > 0) ...[',
     '            if (cs.stats.pendingTrips > 0) ...[',
     'предупреждение без снимков'),
    ('DP5', 'lib/services/hal_telemetry_service.dart',
     '      if (now - from < _kRemainingWaitMs) return null;',
     '',
     'запас не ждёт кадр остатка'),
    ('DP5', 'lib/services/hal_telemetry_service.dart',
     '    if (_running && _firehoseCheck.state != FirehoseCheck.mismatch) {',
     '    if (_running) {',
     'ожидание и при недостоверном firehose'),
    ('DP5', 'lib/services/hal_telemetry_service.dart',
     '      _running = true;\n      // v0.2.42+241: новое ожидание первого кадра остатка для запаса хода.\n      _remWaitFromMs = null;',
     '      _running = true;',
     'ожидание не начинается заново при старте потока'),
    ('DP5', 'lib/screens/wide/driver_view_wide.dart',
     '            if (rangeKm != null || rangeWait)',
     '            if (rangeKm != null)',
     '«Вождение» прячет строку вместо прочерка'),
    ('DO1', 'lib/services/hal_telemetry_service.dart',
     '    final remainingKwh = _rangeRemainingKwh;\n    if (remainingKwh == null) return null;',
     '    final remainingKwh = halRemainingKwh ?? 65.28;',
     'запас мимо запасного пути'),
    ('DA2', 'lib/services/cloud_sync_service.dart',
     '  Future<_SnapApply> _applyPulledSnapshot(Map<String, dynamic> data) async {',
     '  Future<_SnapApply> _applyPulledSnapshotX(Map<String, dynamic> data) async {',
     'граница функции приёма поездки'),
    # ── +242: каждый выход приёма снимка — _SnapApply ──
    ('DP3', 'lib/services/cloud_sync_service.dart',
     '      if (capturedAtStr is! String) return _SnapApply.skipped;',
     '      if (capturedAtStr is! String) return false;',
     'ветка старых снимков снова возвращает bool'),
    # ── +243: открытая поездка, trip_client_uuid, AC-зарядка ──
    ('DQ1', 'lib/services/cloud_sync_service.dart',
     '  static const int _kOpenTripFirstMs = 3 * 60 * 1000;',
     '  static const int _kOpenTripFirstMs = 60 * 1000;',
     'первая отправка через минуту'),
    ('DQ1', 'lib/services/cloud_sync_service.dart',
     '    if (!_uuidMapInitialDone || t.clientUuid == null) return false;\n',
     '',
     'открытая уходит без client_uuid'),
    ('DQ1', 'lib/services/cloud_sync_service.dart',
     '    return sent == null || sent.elapsedMilliseconds >= _kOpenTripEveryMs;',
     '    return true;',
     'открытая уходит каждый такт'),
    ('DQ1', 'lib/services/cloud_sync_service.dart',
     '      _trackOpenTrips(all);\n',
     '',
     'часы открытых не ведутся'),
    ('DQ1', 'lib/services/cloud_sync_service.dart',
     '          if (t.endedAt != null) t.id,\n      };\n      _pushedTripIds.addAll(sent);',
     '          t.id,\n      };\n      _pushedTripIds.addAll(sent);',
     'открытая отмечается отправленной'),
    ('DQ1', 'lib/services/cloud_sync_service.dart',
     "      if (closed) 'ended_at': t.endedAt!.toUtc().toIso8601String(),",
     "      'ended_at': t.endedAt?.toUtc().toIso8601String(),",
     'ended_at null у открытой'),
    ('DQ1', 'lib/services/cloud_sync_service.dart',
     "      if (closed) 'extra': _decodeExtraOrNull(t.extra),",
     "      'extra': _decodeExtraOrNull(t.extra),",
     'extra у открытой'),
    ('DQ1', 'lib/services/cloud_sync_service.dart',
     "      'end_soc': t.endSoc,\n",
     '',
     'end_soc не уходит — сервер обнулит'),
    ('DQ2', 'lib/services/cloud_sync_service.dart',
     '    final tripUuid = u != null && _kUuidShape.hasMatch(u) ? u : null;',
     '    final tripUuid = u;',
     'uuid без проверки формы'),
    ('DQ2', 'lib/services/cloud_sync_service.dart',
     "      if (_uuidMapInitialDone && tripUuid != null)\n        'trip_client_uuid': tripUuid,\n",
     '',
     'снимок без trip_client_uuid'),
    ('DQ2', 'lib/services/cloud_sync_service.dart',
     "    final tripUuid = data['trip_client_uuid'];\n    if (tripUuid is String) {\n      return (await _db.getTripByClientUuid(tripUuid))?.id;\n    }\n",
     '',
     'приём не читает uuid поездки'),
    ('DQ2', 'lib/services/cloud_sync_service.dart',
     '    if (tripId == null) _noteSnapWait(data);',
     '',
     'снимок приёма не ждёт поездку'),
    ('DQ2', 'lib/services/cloud_sync_service.dart',
     '    while (_snapWait.length > _kSnapWaitMax) {',
     '    while (false) {',
     'карта ожидания без потолка'),
    ('DQ2', 'lib/services/cloud_sync_service.dart',
     '        await _db.setSnapshotTripId(s.id, tripId);\n',
     '',
     'ждущие не привязываются'),
    ('DQ2', 'lib/services/cloud_sync_service.dart',
     '      await _saveSnapWait(prefs);\n      await _markRestoredPushed(',
     '      await _markRestoredPushed(',
     'Restore не сохраняет карту ожидания'),
    ('DQ3', 'lib/services/cloud_sync_service.dart',
     "      if (data['ended_at'] == null) return _PullApply.skippedOpen;\n",
     '',
     'приём вставляет открытую'),
    ('DQ3', 'lib/services/cloud_sync_service.dart',
     "        if (data['ended_at'] == null) {\n          tSkipOpen++;\n          continue;\n        }\n",
     '',
     'Restore вставляет открытую'),
    ('DQ4', 'lib/services/charge_state.dart',
     '        gun.round() == 2 &&',
     '        gun.round() >= 2 &&',
     'признак и на DC'),
    ('DQ4', 'lib/services/charge_state.dart',
     '        ctrlByte0.round() == 4) {',
     '        ctrlByte0.round() >= 4) {',
     'байт 5 (зарядка) тоже «закончена»'),
    ('DQ4', 'lib/services/hal_telemetry_service.dart',
     '    if (_firehoseCheck.state == FirehoseCheck.mismatch) return null;\n    if (_halDiagClock',
     '    if (_halDiagClock',
     'байт при недостоверном firehose'),
    ('DQ4', 'lib/services/hal_telemetry_service.dart',
     '    if (_halDiagClock.elapsedMilliseconds - at > _kCtrlByte0FreshMs) {',
     '    if (false) {',
     'байт без свежести'),
    ('DQ4', 'lib/services/hal_telemetry_service.dart',
     '        _ctrlByte0AtMs = _halDiagClock.elapsedMilliseconds;\n        _trackChargeStage();',
     '        _ctrlByte0AtMs = _halDiagClock.elapsedMilliseconds;',
     'байт не пересчитывает этап'),
    ('DQ5', 'lib/services/charge_state.dart',
     '    if (lastMono > maxLagMs || lastWall < 0 || lastWall > maxLagMs) return;',
     '    if (lastMono > maxLagMs) return;',
     'отсчёты до сна годятся'),
    ('DQ5', 'lib/services/charge_state.dart',
     '    if (win.last.mono - win.first.mono < minSpanMs) return;\n',
     '',
     'короткое окно годится'),
    ('DQ5', 'lib/services/charge_state.dart',
     '    _climate = c < 0 ? 0.0 : c;',
     '    _climate = c;',
     'климат ниже нуля'),
    ('DQ5', 'lib/services/hal_telemetry_service.dart',
     '    if (g == null || g.round() != 1) return;\n    final pack = halPowerKw;',
     '    final pack = halPowerKw;',
     'окно и на ходу'),
    ('DQ5', 'lib/services/hal_telemetry_service.dart',
     '    if (was == true || _carLoad.frozen) return;',
     '    if (_carLoad.frozen) return;',
     'повторная фиксация'),
    ('DQ5', 'lib/services/hal_telemetry_service.dart',
     '    _feedCarLoad();\n',
     '',
     'окно не кормится'),
    ('DQ5', 'lib/screens/wide/charging_view_wide.dart',
     '    final carLoad = hal.halCarLoad;',
     '    final carLoad = hal.halBoard12Kw == null ? null : (kw: hal.halBoard12Kw!, boardKw: hal.halBoard12Kw!, climateKw: null);',
     'экран считает сам'),
    ('DQ6', 'lib/l10n/strings.dart',
     "    'chg.power_hdr': 'МОЩНОСТЬ В БАТАРЕЮ',",
     "    'chg.power_hdr': 'МОЩНОСТЬ ЗАРЯДКИ',",
     'прежняя подпись'),
    ('DQ6', 'lib/widgets/charging_banner.dart',
     "      parts.add(S.of('chg.kw_into_batt')\n          .replaceFirst('{kw}', kw.toStringAsFixed(1)));",
     "      parts.add('${kw.toStringAsFixed(1)} kW');",
     'баннер без «в батарею»'),
    ('DQ7', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/hal/CompanionDecoderOverrides.kt',
     '    val extraChargingFids: IntArray = intArrayOf(0x44900842, 0x0A50000E, 0x44F00831)',
     '    val extraChargingFids: IntArray = intArrayOf(0x44900842, 0x0A50000E)',
     'тип тока AC не подписан'),
    ('DQ7', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/hal/DecodedStreamSink.kt',
     '        val fields = if (extra.isEmpty()) base else base + extra',
     '        val fields = base',
     'поле 0x448 не разбирается'),
    ('DQ7', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/hal/HalOut.kt',
     '            (FirehoseFieldTable.fields + CompanionDecoderOverrides.extraFirehoseFields)',
     '            (FirehoseFieldTable.fields)',
     'поле 0x448 в журнале'),
    ('DQ7', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/hal/CompanionDecoderOverrides.kt',
     '        FirehoseField("fh_448_b5_raw", 0x0448, 0, 40, 8,',
     '        FirehoseField("fh_thermal_448_b5", 0x0448, 0, 40, 8,',
     'прежнее имя с намёком на климат'),
    # ── +244: замечания проверки +243 ──
    ('DR1', 'lib/services/cloud_sync_service.dart',
     '      _openEverSent.add(t.id);\n',
     '',
     'открытая отправка не запоминается — строки закрытия нет'),
    ('DR1', 'lib/services/cloud_sync_service.dart',
     '      if (!_openEverSent.remove(t.id)) continue;',
     '      if (_openSeen.remove(t.id) == null) continue;',
     'строка закрытия ищет в снятых часах (+243)'),
    ('DR1', 'lib/services/cloud_sync_service.dart',
     '    _openEverSent.removeWhere((id) => !known.contains(id));\n',
     '',
     'набор растёт на удалённых поездках'),
    ('DR2', 'lib/services/charge_state.dart',
     '        !gunSeenOut &&\n',
     '',
     'байт 4 после повторной вставки'),
    ('DR2', 'lib/services/hal_telemetry_service.dart',
     '    if (g != null && g.round() == 1) _gunSeenOut = true;\n',
     '',
     'вынутый пистолет не запоминается'),
    ('DR2', 'lib/services/hal_telemetry_service.dart',
     '            ctrlByte0: b0,\n            gunSeenOut: _gunSeenOut);',
     '            ctrlByte0: b0);',
     'признак в правило не передан'),
    ('DR2', 'lib/services/hal_telemetry_service.dart',
     '    _gunSeenOut = false;\n    _carLoad.reset();\n    _carLoadGunIn = null;\n    // Listen FIRST',
     '    _carLoad.reset();\n    _carLoadGunIn = null;\n    // Listen FIRST',
     'признак переживает старт потока'),
    ('DR3', 'lib/services/cloud_sync_service.dart',
     '    _snapWait.remove(snapUuid);\n    _snapWait[snapUuid] = tripUuid;',
     '    _snapWait[snapUuid] = tripUuid;',
     'повторная запись не обновляет порядок'),
    ('DR3', 'lib/services/cloud_sync_service.dart',
     '      if (s != null && s.tripId == null) {',
     '      if (s != null) {',
     'привязанный снимок перепривязывается'),
    ('DR3', 'lib/services/cloud_sync_service.dart',
     '            if (_kUuidShape.hasMatch(k) && v is String) _snapWait[k] = v;',
     '            if (v is String) _snapWait[k] = v;',
     'числовые ключи +243 остаются'),
    ('DR4', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/hal/DecodedStreamSink.kt',
     '        val fields = if (extra.isEmpty()) base else base + extra',
     '        val fields = base + extra',
     'список на каждый кадр'),
    # ── +245: DEVICE_STATE 5, окно климата, допуск снимков, шаг открытой
    # отправки, одна отправка закрытой поездки, кадр 0x44F ──
    ('DS1', 'lib/services/charge_state.dart',
     '    case 2:\n    case 5:\n      return ChargeStage.finished;\n',
     '    case 2:\n      return ChargeStage.finished;\n',
     'состояние 5 уходит в default и при вставленном пистолете даёт «подключено»'),
    ('DS1', 'lib/services/charge_state.dart',
     '    if (ds == 1 || ds == 2 || ds == 5) return true;',
     '    if (ds == 1 || ds == 2) return true;',
     '5 не ставит память подключения — после 5 и 15 «подключено»'),
    ('DS1', 'lib/services/charge_state.dart',
     '  if (ds != 0 && ds != 1 && ds != 2 && ds != 5 && ds != 15) return null;',
     '  if (ds != 0 && ds != 1 && ds != 2 && ds != 15) return null;',
     'состояние 5 вне таблицы — этап null (как в +244)'),
    ('DS1', 'tools/mirror_plus236_charge.py',
     '    if ds is not None and round(ds) in (1, 2, 5):',
     '    if ds is not None and round(ds) in (1, 2):',
     'зеркало расходится с Dart по 5'),
    ('DS2', 'lib/services/charge_state.dart',
     '  static const int minSpanMs = 15000;',
     '  static const int minSpanMs = 60000;',
     'окно климата снова минута'),
    ('DS2', 'test/charge_state_test.dart',
     "    test('+245: DC 02.12 — 26 с в P до вставки дают климат', () {",
     "    test('+243: случай 26 с', () {",
     'теста на 26 с нет'),
    ('DS3', 'lib/services/cloud_sync_service.dart',
     '  static const Duration _kSnapAfterEnd = Duration(minutes: 10);',
     '  static const Duration _kSnapAfterEnd = Duration(minutes: 2);',
     'допуск после конца снова 2 минуты'),
    ('DS4', 'lib/services/cloud_sync_service.dart',
     '  static const int _kOpenTripEveryMs = 4 * 60 * 1000 + 30 * 1000;',
     '  static const int _kOpenTripEveryMs = 5 * 60 * 1000;',
     'порог 5 минут — шаг 6:00'),
    ('DS5', 'lib/services/cloud_sync_service.dart',
     '        if (p != null && p == _tripPrint(_tripToJson(t))) unchanged.add(t.id);\n',
     '',
     'неизменённая поездка уходит второй раз'),
    ('DS5', 'lib/services/cloud_sync_service.dart',
     '        if (p != null && p == _tripPrint(_tripToJson(t))) unchanged.add(t.id);',
     '        if (p != null) unchanged.add(t.id);',
     'досчитанное позже разделение не уходит'),
    ('DS5', 'lib/services/cloud_sync_service.dart',
     '        if (!_pushedTripIds.contains(t.id)) continue;\n',
     '',
     'не отправленная поездка снимается из списка'),
    ('DS5', 'lib/services/cloud_sync_service.dart',
     '        _sentTripPrint[batch[k].id] = _tripPrint(items[k]);',
     '',
     'отпечаток не пишется'),
    ('DS5', 'lib/services/cloud_sync_service.dart',
     '      while (_sentTripPrint.length > _kSentPrintMax) {\n        _sentTripPrint.remove(_sentTripPrint.keys.first);\n      }\n',
     '',
     'карта отпечатков растёт без предела'),
    ('DS5', 'lib/services/cloud_sync_service.dart',
     '      _repushTripIds.add(id);\n      _sentTripPrint.remove(id);',
     '      _repushTripIds.add(id);',
     'облако без разделения, а повтор отменён отпечатком'),
    ('DS5', 'lib/services/cloud_sync_service.dart',
     '    _pushedTripIds.remove(t.id);\n    _repushTripIds.remove(t.id);\n    _sentTripPrint.remove(t.id);',
     '    _pushedTripIds.remove(t.id);\n    _repushTripIds.remove(t.id);',
     'tombstone оставляет отпечаток'),
    ('DS6', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/hal/CompanionDecoderOverrides.kt',
     '        FirehoseField("fh_44f_bit43_raw", 0x044F, 0, 43, 1,',
     '        FirehoseField("fh_44f_bit43_raw", 0x044F, 0, 42, 1,',
     'бит 43 не на месте'),
    ('DS6', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/hal/CompanionDecoderOverrides.kt',
     '        FirehoseField("fh_44f_b2_raw", 0x044F, 0, 16, 8,\n',
     '        FirehoseField("fh_44f_b2_raw", 0x044F, 0, 16, 8, confirmed = true,\n',
     'кандидат объявлен подтверждённым'),
    ('DS6', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/hal/CompanionDecoderOverrides.kt',
     '        FirehoseField("fh_44f_b0_raw", 0x044F, 0, 0, 8,',
     '        FirehoseField("fh_44f_b0_raw", 0x0448, 0, 0, 8,',
     'поле в чужом кадре'),
    # ── +246: три пункта проверки +245, зонд источников темы, тема в
    # одной функции, golden-снимки тёмной темы ──
    ('DT1', 'lib/services/charge_state.dart',
     '/// не бывает, и климат не считался ни разу. Покрытие 15 с — это 16',
     '/// не бывает, и климат не считался ни разу. 15 с — это 15 отсчётов, а',
     'в комментарии снова 15 отсчётов'),
    ('DT1', 'lib/services/cloud_sync_service.dart',
     '  // приходила дважды с интервалом в минуту. Причина найдена по коду,\n  // по времени строк app_log 02.12:',
     '  // приходила дважды с интервалом в минуту. Причина по коду и app_log\n  // 02.12:',
     'прежняя формулировка причины'),
    ('DT1', 'lib/services/cloud_sync_service.dart',
     "      debugPrint('CloudSync: closed trip ${closedIds.first} sent');\n",
     '',
     'одна закрытая отправка без строки'),
    ('DT1', 'lib/services/cloud_sync_service.dart',
     "    } else if (closedIds.length > 1) {\n      debugPrint('CloudSync: closed trips ${closedIds.join(',')} sent');\n    }",
     '    }',
     'пакет закрытых без строки'),
    ('DT1', 'lib/services/cloud_sync_service.dart',
     "    for (final t in closed) {\n      if (!_openEverSent.remove(t.id)) continue;",
     "    for (final t in closed) {\n      debugPrint('CloudSync: closed trip ${t.id} sent');\n      if (!_openEverSent.remove(t.id)) continue;",
     'построчный вывод на каждую поездку пакета'),
    ('DT2', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/ThemeProbe.kt',
     '            f.addAction(Intent.ACTION_TIME_CHANGED)\n',
     '',
     'скачок времени не ловится'),
    ('DT2', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/ThemeProbe.kt',
     '            activity.unregisterReceiver(timeReceiver)',
     '            // приёмник остаётся',
     'приёмник переживает движок'),
    ('DT2', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/MainActivity.kt',
     '        themeProbe?.stop()\n',
     '',
     'cleanUpFlutterEngine не снимает зонд'),
    ('DT2', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/MainActivity.kt',
     '        themeProbe?.onConfigurationChanged(newConfig)',
     '        // смена конфигурации не доходит',
     'смена ночного режима не видна'),
    ('DT2', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/ThemeProbe.kt',
     '        if (night == lastNight) return\n',
     '',
     'строка на каждый поворот экрана'),
    ('DT2', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/ThemeProbe.kt',
     # +249: анкер по новому коду (COARSE или FINE уже есть — без вопроса).
     '        if (granted(Manifest.permission.ACCESS_COARSE_LOCATION) ||\n            granted(Manifest.permission.ACCESS_FINE_LOCATION)\n        ) {\n            requestFixes(result, false)',
     '        ActivityCompat.requestPermissions(activity, arrayOf(Manifest.permission.ACCESS_FINE_LOCATION), REQ_COARSE)\n        if (granted(Manifest.permission.ACCESS_COARSE_LOCATION) ||\n            granted(Manifest.permission.ACCESS_FINE_LOCATION)\n        ) {\n            requestFixes(result, false)',
     'второй запрос разрешения, точного'),
    ('DT2', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/ThemeProbe.kt',
     '    private fun describe(l: Location): Map<String, Any?> = mapOf(\n',
     '    private fun describe(l: Location): Map<String, Any?> = mapOf(\n        "lat" to l.latitude,\n',
     'координаты уходят в Dart'),
    ('DW2', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/ThemeProbe.kt',
     '            if (answered) return\n',
     '',
     'второй ответ кнопке после таймаута'),
    ('DW2', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/ThemeProbe.kt',
     '        private const val FIX_TIMEOUT_MS = 60_000L',
     '        private const val FIX_TIMEOUT_MS = 300_000L',
     'ожидание точки пять минут'),
    ('DT2', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/ThemeProbe.kt',
     '            if (SystemClock.elapsedRealtime() - pendingAt < PENDING_STALE_MS) {',
     '            if (true) {',
     'брошенный запрос держит кнопку навсегда'),
    ('DT3', 'lib/main.dart',
     "  ThemeProbe.install();\n",
     '',
     'события Kotlin некому принять'),
    ('DT3', 'lib/main.dart',
     "      unawaited(ThemeProbe.log('resume'));\n",
     '',
     'возврат из фона без строки'),
    ('DT3', 'lib/services/theme_probe.dart',
     "    if (reason == 'resume' &&",
     "    if (reason == 'never' &&",
     'строка на каждый возврат'),
    ('DT3', 'lib/services/export_service.dart',
     "      if (themeProbe != null) 'theme_probe': themeProbe,\n",
     '',
     'снимка нет в metadata.json'),
    ('DT3', 'lib/l10n/strings.dart',
     "    'appdiag.location.check': 'Проверить местоположение',\n",
     '',
     'кнопка без русской строки'),
    ('DT3', 'lib/services/theme_probe.dart',
     "      m['dart_off_min'] = now.timeZoneOffset.inMinutes;",
     "      m['dart_off_min'] = now.timeZoneOffset.inMinutes;\n      m['lat'] = 0;",
     'поле координаты в снимке'),
    ('DT4', 'android/app/src/main/AndroidManifest.xml',
     '    <uses-permission android:name="android.permission.ACCESS_COARSE_LOCATION" />',
     '    <uses-permission android:name="android.permission.ACCESS_COARSE_LOCATION" android:maxSdkVersion="30" />',
     'на Android 12+ кнопка получает отказ без диалога'),
    ('DT4', 'lib/main.dart',
     '    if (sdk != null && sdk <= 30) Permission.location,',
     '    Permission.location,',
     'диалог местоположения на каждом запуске головы'),
    ('DT5', 'lib/theme/app_theme.dart',
     '        seedColor: const Color(0xFF1976D2),\n        brightness: Brightness.dark,',
     '        seedColor: const Color(0xFF1976D3),\n        brightness: Brightness.dark,',
     'тема на бит другая'),
    ('DT5', 'lib/main.dart',
     # +249: MaterialApp получает обе темы; тёмная — полем _darkTheme.
     '          darkTheme: _darkTheme,',
     '          darkTheme: ThemeData(useMaterial3: true),',
     'приложение и golden на разных темах'),
    ('DT6', '.github/workflows/test.yml',
     'flutter test --exclude-tags golden --reporter expanded',
     'flutter test --reporter expanded',
     'golden без эталонов роняют Tests'),
    ('DT6', '.gitignore',
     '\ntest/golden/goldens/\n',
     '\n',
     'эталоны попадут в репозиторий'),
    ('DT6', 'test/golden/support/golden_harness.dart',
     "const kBz5 = GoldenDevice('bz5', Size(1280, 656), 1.5);",
     "const kBz5 = GoldenDevice('bz5', Size(2175, 1224), 1.0);",
     'устаревшая геометрия головы'),
    ('DT6', 'test/golden/panels_test.dart',
     "              matchesGoldenFile(goldenPath('charging_banner', d, light: light)));",
     "            findsOneWidget);",
     'баннер зарядки без снимка'),
    ('DT6', 'test/golden/settings_test.dart',
     "@Tags(['golden'])\n",
     '',
     'снимок настроек попадает в Tests'),
    ('DT6', 'test/golden/panels_test.dart',
     '                ChangeNotifierProvider<HalTelemetryService>.value(\n                    value: HalTelemetryService()),\n              ],\n              body: const Scaffold(',
     '                ChangeNotifierProvider<HalTelemetryService>(\n                    create: (_) => HalTelemetryService()),\n              ],\n              body: const Scaffold(',
     'dispose HAL зовёт канал после снимка'),

    # ═══ DU — v0.2.48+247: цвета экранов — токены темы AppColors ═══
    ('DU1', 'lib/widgets/energy_split_bar.dart',
     '      (shares.other, context.colors.chart.splitOther),',
     '      (shares.other, Colors.grey),',
     'литерал Colors.* снова в экране'),
    ('DU1', 'lib/widgets/band_card.dart',
     '                color: context.colors.atlas.t75)),',
     '                color: const Color(0xBFFFFFFF))),',
     'шестнадцатеричный литерал снова в экране'),
    ('DU1', 'lib/widgets/charging_banner.dart',
     '        color: context.colors.atlas.revealBg,',
     '        color: AtlasTokens.revealBg,',
     'вторая система цветов — статические AtlasTokens'),
    ('DU2', 'lib/theme/app_colors.dart',
     '        onBrightFill: Color.lerp(a.onBrightFill, b.onBrightFill, t)!,\n',
     '',
     'токен без строки lerp — анимация темы его потеряет'),
    ('DU2', 'lib/theme/app_theme.dart',
     '      extensions: const <ThemeExtension<dynamic>>[AppColors.dark],\n',
     '',
     'тема без расширения — экраны молча берут запасные тёмные'),
    ('DU2', 'lib/widgets/energy_split_bar.dart',
     '      (shares.other, context.colors.chart.splitOther),',
     '      (shares.other, context.colors.chart.splitOthers),',
     'ссылка на токен, которого нет в теме'),
    ('DU2', 'tools/argb_diff_check.py',
     "        chain = re.sub(r'\\s+', '', src[b:ch.end()]) if ch else ''",
     "        chain = ''",
     'сверка ARGB не видит цепочку .withValues'),
    ('DU3', 'lib/screens/cells.dart',
     '  Widget build(BuildContext context) {\n    final svc = context.watch<ConnectionService>();\n    // v0.1.29+60',
     '  Widget build(BuildContext context) {\n    final svc = context.watch<ConnectionService>();\n    final dark = Theme.of(context).brightness == Brightness.dark;\n    // v0.1.29+60',
     'проверка яркости темы в виджете'),
    ('DU4', 'lib/screens/wide/driver_view_wide.dart',
     '      old.regenFull != regenFull ||\n      !identical(old.colors, colors);',
     '      old.regenFull != regenFull;',
     'рисовальщик не перерисуется при смене темы'),
    ('DU5', '.github/workflows/golden.yml',
     '        run: python3 tools/argb_diff_check.py "$PARENT_SHA" .\n',
     '        run: echo skipped\n',
     'CI не сверяет ARGB с родителем'),
    ('DU5', '.github/workflows/golden.yml',
     '      - name: Current — compare with the parent (no update)\n        run: >\n          flutter test --tags golden\n',
     '      - name: Current — compare with the parent (no update)\n        run: >\n          flutter test --tags golden --update-goldens\n',
     'текущий коммит перезаписывает эталоны вместо сравнения'),
    ('DU5', 'test/golden/support/golden_harness.dart',
     "    throw StateError('golden: в ${dir.path} нет файлов Roboto-*.ttf');\n",
     '',
     'без Roboto снимки молча сняли бы тестовый шрифт'),
    ('DU5', 'test/golden/screens_test.dart',
     '  setUpAll(loadGoldenFonts);\n',
     '',
     'файл снимков без настоящих шрифтов'),
    ('DU6', 'lib/theme/app_colors.dart',
     '    purpleAccent: Color(0xFFE040FB),\n    onBrightFill: Color(0xFF1A0A00),',
     '    purpleAccent: Color(0xFFE040FB),\n    onBrightFill: Color(0xFF1A0A01),',
     'тёмное значение на бит другое'),
    ('DU6', 'lib/theme/app_colors.dart',
     '    greenAccent400: Color(0xFF00E676),',
     '    greenAccent400: Color(0xFF00E677),',
     'токен с именем Material не равен цвету Material'),
    ('DT5', 'lib/theme/app_theme.dart',
     '      extensions: const <ThemeExtension<dynamic>>[AppColors.dark],\n',
     '',
     'тема без AppColors'),
    ('DT6', 'test/golden/screens_test.dart',
     "              matchesGoldenFile(goldenPath('trip_cards', d, light: light)));",
     "        findsOneWidget);",
     'карточки поездки без снимка'),
    ('DT6', 'test/golden/screens_test.dart',
     '        hist.dispose();\n',
     '',
     'таймер истории висит после теста'),

    # ═══ v0.2.49+248: родитель Golden по выбору, сцены по первому прогону ═══
    ('DU5', '.github/workflows/golden.yml',
     '    inputs:\n      parent:\n',
     '    inputs:\n      base:\n',
     'у ручного запуска нет поля parent'),
    ('DU5', '.github/workflows/golden.yml',
     'else PARENT_REF="HEAD~1"; fi',
     'else PARENT_REF="HEAD"; fi',
     'пустое поле сравнивает коммит с самим собой'),
    ('DU5', '.github/workflows/golden.yml',
     '          fetch-depth: 0\n',
     '          fetch-depth: 2\n',
     'старого родителя нет в клоне'),
    ('DU5', '.github/workflows/golden.yml',
     '          git worktree add "$PARENT_DIR" "$PARENT_SHA"\n',
     '          git worktree add "$PARENT_DIR" "${{ github.event.inputs.parent }}"\n',
     'поле подставлено прямо в команду'),
    ('DT6', 'test/golden/screens_test.dart',
     '      final trip = d == kBz5;\n',
     '      final trip = true;\n',
     'BZ3 снова с поездкой — сцена падает в отладке'),
    ('DT6', 'test/golden/screens_test.dart',
     '      for (final thermal in [if (d != kPhone) ...[false, true]]) {',
     '      for (final thermal in [false, true]) {',
     'сетка ячеек снова на телефоне'),
    # ═══ v0.2.50+249: светлая тема и режимы ═══
    ('DV1', 'lib/theme/app_colors.dart',
     '    grey700: Color(0xFF74777F),',
     '    grey700: Color(0xFFBDBDBD),',
     'светлая рамка ниже контраста 3,0'),
    ('DV1', 'lib/theme/app_colors.dart',
     '    white: Color(0xFF191C20),',
     '    white: Color(0xFF9E9E9E),',
     'основной текст светлой темы ниже 4,5'),
    ('DV1', 'tools/contrast_check.py',
     "    'chart.grey800': 'сетка и пустой столбец',\n",
     '',
     'токен без пары и без причины'),
    ('DV1', 'lib/theme/app_theme.dart',
     '      extensions: const <ThemeExtension<dynamic>>[AppColors.light],\n',
     '      extensions: const <ThemeExtension<dynamic>>[AppColors.dark],\n',
     'светлая тема с тёмными токенами'),
    ('DV1', 'android/app/src/main/res/values/colors.xml',
     '<color name="theme_window_light">#FFF9F9FF</color>',
     '<color name="theme_window_light">#FFFFFFFF</color>',
     'фон окна не равен фону экрана'),
    ('DV2', 'lib/services/theme_service.dart',
     "import 'sun_times.dart';\n",
     "import 'sun_times.dart';\nimport 'hal_telemetry_service.dart';\n",
     'сервис темы знает HAL'),
    ('DV2', 'lib/main.dart',
     '          themeAnimationDuration: widget.themeService.animationDuration,\n',
     '          themeAnimationDuration: const Duration(milliseconds: 250),\n',
     'анимация не выключается вместе с системными'),
    ('DV2', 'lib/main.dart',
     '            hal.addListener(theme.checkClockJump);\n',
     '',
     'план Б не подключён к потоку HAL'),
    ('DV3', 'lib/services/import_service.dart',
     "    'theme_mode',\n  ];",
     '  ];',
     'режим темы не едет в архиве'),
    ('DV3', 'lib/services/theme_service.dart',
     "_mode = (stored != null && modes.contains(stored)) ? stored : 'dark';",
     "_mode = (stored != null && modes.contains(stored)) ? stored : 'system';",
     'без ключа — не тёмная'),
    ('DV3', 'lib/main.dart',
     '  await themeService.load();\n  themeService.start();\n  final db = AppDatabase();',
     '  final db = AppDatabase();',
     'тема не загружена до первого кадра'),
    ('DV4', 'lib/services/sun_times.dart',
     '  static const double zenith = 90.833;',
     '  static const double zenith = 90.0;',
     'зенит без рефракции'),
    ('DV4', 'tools/mirror_sun.py',
     '    tst = (minutes + eq + 4.0 * lon) % 1440.0',
     '    tst = (minutes - eq + 4.0 * lon) % 1440.0',
     'зеркало разошлось с эталоном (знак уравнения времени)'),
    ('DV4', 'lib/services/sun_times.dart',
     '    final minutes = (4.0 * m.abs()).clamp(1.0, 360.0);',
     '    final minutes = (40.0 * m.abs()).clamp(1.0, 360.0);',
     'шаг поиска перескакивает переключение'),
    ('DV5', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/ThemeGeo.kt',
     '        "lat" to round1(l.latitude),',
     '        "lat" to l.latitude,',
     'координаты уходят в Dart без округления'),
    ('DV5', 'lib/services/theme_service.dart',
     "    if (m == 'auto' && changed) unawaited(_refreshGeo(ask: true));",
     "    if (m == 'auto') unawaited(_refreshGeo(ask: true));",
     'разрешение спрашивается при каждом нажатии'),
    ('DV5', 'lib/services/theme_service.dart',
     "    // отвечает ему тем же, что и этому).\n    if (gen != _geoGen || activeMode != 'auto' || _disposed) return;\n",
     '',
     'поздний ответ геолокации применяется'),
    ('DV5', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/ThemeGeo.kt',
     '        if (!ask) {\n            result.success(mapOf<String, Any?>("status" to "no_perm"))\n            return\n        }\n',
     '',
     'разрешение спрашивается без выбора владельца'),
    ('DV5', 'lib/services/theme_service.dart',
     "        debugPrint('Theme: geo src=${r['src']} age=$age '",
     "        debugPrint('Theme: geo src=${r['src']} age=$age lat=$lat '",
     'координаты в журнале'),
    ('DV5', 'lib/services/theme_service.dart',
     '    if (_geoInFlight != 0) return;\n',
     '',
     'возврат после диалога перебивает запрос с разрешением'),
    ('DV5', 'lib/services/theme_service.dart',
     '      _geoGen++;\n      _geoInFlight = 0;\n',
     '',
     'смена режима не отменяет ответ прежнего выбора'),
    ('DV5', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/ThemeGeo.kt',
     '        if (fine) wanted.add(LocationManager.GPS_PROVIDER)',
     '        wanted.add(LocationManager.GPS_PROVIDER)',
     'gps с одним «Приблизительно» — SecurityException и 30 с ожидания'),
    ('DV5', 'lib/widgets/appearance_settings.dart',
     '            onPressed: t.askLocation,',
     '            onPressed: null,',
     'после восстановления архива разрешения не попросить'),
    ('DV6', 'lib/services/theme_service.dart',
     '      if (_started && windowChanged) {\n        _platform.window(light: b == Brightness.light);\n      }\n',
     '',
     'фон окна остаётся цветом запуска'),
    ('DV6', 'android/app/src/main/res/values-night/styles.xml',
     '    <style name="NormalTheme" parent="@android:style/Theme.Black.NoTitleBar">\n        <item name="android:windowBackground">@color/theme_window_dark</item>',
     '    <style name="NormalTheme" parent="@android:style/Theme.Black.NoTitleBar">\n        <item name="android:windowBackground">?android:colorBackground</item>',
     'ночной стиль окна не наш'),
    ('DV6', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/MainActivity.kt',
     '        if (last == "light") ThemeGeo.paintWindow(this, true)',
     '        if (last == "dark") ThemeGeo.paintWindow(this, true)',
     'окно светлое не для светлой темы'),
    ('DV7', 'lib/services/theme_service.dart',
     '        _foreground = false;\n        _timer?.cancel();\n        _timer = null;\n',
     '        _foreground = false;\n',
     'таймер живёт в фоне'),
    ('DV7', 'lib/services/theme_service.dart',
     '  static const Duration clockJump = Duration(minutes: 2);',
     '  static const Duration clockJump = Duration(minutes: 20);',
     'план Б не замечает скачок'),
    ('DV7', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/ThemeGeo.kt',
     '        cancelFix?.invoke()\n',
     '',
     'слушатели точки переживают движок'),
    ('DV8', '.github/workflows/golden.yml',
     '            if [ "$v" = "$VERSION" ] && [ -n "$target" ]; then',
     '            if [ -n "$target" ]; then',
     'ожидаемое изменение действует во всех версиях'),
    ('DV8', '.github/workflows/golden.yml',
     "          if ! grep -q 'buildLightTheme' \"$PARENT_DIR/lib/theme/app_theme.dart\"; then",
     '          if false; then',
     'родитель без светлой темы не компилирует стенд'),
    ('DV8', 'test/golden/settings_test.dart',
     '  for (final light in goldenThemes) {',
     '  for (final light in [false]) {',
     'настройки без светлого снимка'),
    ('DV8', '.github/workflows/golden.yml',
     '          --dart-define=GOLDEN_LIGHT=true --plain-name " light"\n          --reporter expanded --timeout 120s test/golden\n',
     '          --dart-define=GOLDEN_LIGHT=true --plain-name " light"\n          --reporter expanded --timeout 120s test/golden || true\n',
     'исключение в светлой теме не красит CI'),
    ('DV9', 'lib/widgets/appearance_settings.dart',
     "      if (t.systemModeAvailable) ('system', S.of('settings.appearance.system_sub')),",
     "      ('system', S.of('settings.appearance.system_sub')),",
     '«Как в системе» на голове'),
    ('DV9', 'lib/l10n/strings.dart',
     "    'settings.appearance.no_location': 'Нет местоположения, оставлена текущая тема',\n",
     '',
     'строка без русского перевода'),
    ('DT2', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/ThemeProbe.kt',
     '                    Manifest.permission.ACCESS_COARSE_LOCATION,\n                    Manifest.permission.ACCESS_FINE_LOCATION\n                ),\n                REQ_COARSE',
     '                    Manifest.permission.ACCESS_COARSE_LOCATION\n                ),\n                REQ_COARSE',
     'кнопка зонда закрепляет одно приблизительное'),
    ('DT4', 'android/app/src/main/AndroidManifest.xml',
     '    <uses-permission android:name="android.permission.ACCESS_FINE_LOCATION" />',
     '    <uses-permission android:name="android.permission.ACCESS_FINE_LOCATION" android:maxSdkVersion="30" />',
     'FINE снова только до Android 11'),
    ('DU3', 'lib/widgets/appearance_settings.dart',
     '    final mode = t.activeMode;\n    final sub = mode',
     '    final mode = Theme.of(context).brightness == Brightness.light ? \'light\' : t.activeMode;\n    final sub = mode',
     'виджет решает по яркости темы'),
    # +250: местоположение без флага, проба, незаконченное восстановление.
    ('DW1', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/ThemeGeo.kt',
     '                lm.allProviders.contains(p)\n',
     '                lm.allProviders.contains(p) && lm.isProviderEnabled(p)\n',
     'флаг источника снова решает'),
    ('DW1', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/ThemeGeo.kt',
     '        if (locationOff(lm)) {\n',
     '        if (false) {\n',
     'выключенная геолокация ждёт минуту'),
    ('DW1', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/ThemeGeo.kt',
     '                    lm.removeUpdates(l)\n',
     '',
     'подписки темы не снимаются'),
    ('DW1', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/ThemeGeo.kt',
     '        cancelFix = { if (!done) release() }\n',
     '',
     'движок ушёл, подписки остались'),
    ('DW1', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/ThemeGeo.kt',
     '        private const val FIX_TIMEOUT_MS = 60_000L',
     '        private const val FIX_TIMEOUT_MS = 30_000L',
     'срок 30 секунд'),
    ('DW1', 'lib/services/theme_service.dart',
     "            'en=${r['en'] ?? '-'} via=${r['via'] ?? '-'}'\n",
     '',
     'при удаче флага в журнале нет'),
    ('DW1', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/ThemeGeo.kt',
     '            activity.applicationContext\n',
     '            activity\n',
     'контекст экрана'),
    ('DW2', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/ThemeProbe.kt',
     '            LocationManager.PASSIVE_PROVIDER,\n',
     '',
     'passive не пробуется'),
    ('DW2', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/ThemeProbe.kt',
     '                    if (settled()) complete()\n',
     '                    complete()\n',
     'проба кончается первой точкой'),
    ('DW2', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/ThemeProbe.kt',
     '        cancelRun?.invoke(false)\n',
     '',
     'уход движка оставляет подписки'),
    ('DW2', 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/ThemeProbe.kt',
     '        mapOf("state" to "error", "value" to t.javaClass.simpleName)',
     '        mapOf("state" to "null")',
     'ошибка чтения выдаётся за пустой ключ'),
    ('DW2', 'lib/screens/app_diag.dart',
     '    if (_checkingLocation) ThemeProbe.cancelCheck();\n',
     '',
     'уход с экрана не снимает пробу'),
    ('DW2', 'lib/services/theme_probe.dart',
     "      if (_lastCheck != null) m['loc_probe'] = _lastCheck;\n",
     '',
     'пробы нет в экспорте'),
    ('DW3', 'lib/services/theme_service.dart',
     '    if (_geoRetryUsed || !_started || !_foreground) return;\n',
     '    if (!_started || !_foreground) return;\n',
     'повтор превращается в опрос'),
    ('DW3', 'lib/services/theme_service.dart',
     "    if (r?['reason'] == 'timeout') _armGeoRetry();",
     '    _armGeoRetry();',
     'повтор после отказа'),
    ('DW3', 'lib/services/theme_service.dart',
     'geoTimeout = Duration(seconds: 160)',
     'geoTimeout = Duration(seconds: 100)',
     'Dart перестаёт ждать раньше Kotlin'),
    ('DW4', 'lib/services/cloud_sync_service.dart',
     '            await _markRestorePending(minted);\n',
     '',
     'сбой после спаривания не запоминается'),
    ('DW4', 'lib/services/cloud_sync_service.dart',
     '    if (!_restoreRetries) return;\n    final Duration wait;',
     '    final Duration wait;',
     'повтор после отказа сервера'),
    ('DW4', 'lib/services/cloud_sync_service.dart',
     "    if (_restoreRetries) unawaited(_resumeRestore('launch'));\n",
     '',
     'запуск не продолжает'),
    ('DW4', 'lib/services/cloud_sync_service.dart',
     '    if (e is _AuthException) return CloudRestoreIssue.denied;\n',
     '',
     'отказ в доступе не отличается'),
    ('DW4', 'lib/services/cloud_sync_service.dart',
     '    if (_restorePending) return;\n    final prefs',
     '    final prefs',
     'полная отправка посреди восстановления'),
    ('DW5', 'lib/services/cloud_sync_service.dart',
     '    var since = _restoreSince;',
     '    var since = 0;',
     'повтор с начала'),
    ('DW5', 'lib/services/cloud_sync_service.dart',
     '    await _raiseFloorSafely();\n    // Неудача',
     '    // Неудача',
     'номер не поднимается на сбое'),
    ('DW5', 'lib/services/cloud_sync_service.dart',
     '    final late = _uuidMapInitialDone ? {..._snapLate} : const <int>{};',
     '    final late = {..._snapLate};',
     'снимок уходит без uuid'),
    ('DW6', 'lib/screens/pairing.dart',
     '          Text(S.of(cs.restoreIssueKey!),',
     '          Text(cs.restoreError!,',
     'текст исключения на экране'),
    ('DW6', 'lib/l10n/strings.dart',
     "    'cloud.restore.issue.denied':\n        'Сервер",
     "    'cloud.restore.issue.denied_x':\n        'Сервер",
     'нет русской строки'),
    ('DW4', 'lib/services/cloud_sync_service.dart',
     '      if (_restoreIssue != CloudRestoreIssue.failed ||\n          _restoreGiveUpAt != _restoreSince) {\n',
     '      if (false) {\n',
     'переключатель шлёт с половиной базы'),
    ('DW4', 'lib/services/cloud_sync_service.dart',
     '        await prefs.setBool(_kEnabled, true);\n        await _clearRestorePending(prefs);\n',
     '        await prefs.setBool(_kEnabled, true);\n',
     'успех не снимает отметку'),
    ('DW4', 'lib/services/cloud_sync_service.dart',
     '      newDeviceId = await probeRestoreToken(trimmed);\n      if (_restoreSuperseded) throw const _RestoreSuperseded();\n',
     '      newDeviceId = await probeRestoreToken(trimmed);\n',
     'старый токен затирает новый'),
    ('DW4', 'lib/services/cloud_sync_service.dart',
     '  Future<void> disconnect() async {\n    _dropRestoreAttempt();\n',
     '  Future<void> disconnect() async {\n',
     'автоповтор отменяет отключение'),
    ('DW5', 'lib/services/cloud_sync_service.dart',
     '      await _noteLateSnapshots(prefs);\n      _restoreMaxCtid',
     '      _restoreMaxCtid',
     'свои снимки теряются'),
    ('DW5', 'lib/services/cloud_sync_service.dart',
     '    if (!_restorePending) _restoreSnapMark = _cursorSnapshot;\n',
     '    _restoreSnapMark = _cursorTrip;\n',
     'граница своих снимков прыгает'),
    ('DW5', 'lib/services/cloud_sync_service.dart',
     '            sSkipUuid++;\n            _restorePageSnaps.add(existing.id);\n',
     '            sSkipUuid++;\n',
     'найденное в облаке уходит обратно'),
    ('DW5', 'lib/services/cloud_sync_service.dart',
     '          .where((t) => !_tripAwaitsUuid(t))\n',
     '',
     'поездка уходит без uuid навсегда'),
    ('DW5', 'lib/services/cloud_sync_service.dart',
     "          throw const _RetryableException(404, '/v2/sync/pull went away');\n",
     '          break;\n',
     'остаток истории теряется молча'),
    ('DW4', 'lib/services/import_service.dart',
     "    await prefs.remove('cloud_restore_since');\n",
     '',
     'импорт продолжает с места прежней базы'),
]




FOOTER = 'PASS '


def run_regress(cwd):
    """Прогон харнесса. Возвращает (вердикт, набор упавших гейтов, вывод).

    Вердикт `crash` отделён от `ok` намеренно: гейт, роняющий прогон,
    снаружи неотличим от сработавшего, а это разные события.
    """
    try:
        p = subprocess.run(
            [sys.executable, 'tools/regress_plus35.py'],
            cwd=cwd, capture_output=True, text=True, timeout=300)
    except subprocess.TimeoutExpired:
        return 'crash', set(), '(timeout)'
    out = (p.stdout or '') + (p.stderr or '')
    # Отчёт с итоговой строкой — единственное доказательство, что
    # харнесс дошёл до конца, а не умер на середине.
    if p.returncode not in (0, 1) or FOOTER not in out:
        return 'crash', set(), out
    failed = set()
    for line in out.split('\n'):
        line = line.strip()
        if line.startswith('[FAIL]'):
            rest = line[len('[FAIL]'):].strip()
            failed.add(rest.split()[0] if rest else '?')
    return 'ok', failed, out


def main():
    wanted = [a.upper() for a in sys.argv[1:]]
    picked = [m for m in MUTATIONS
              if not wanted or any(m[0] == w or m[0].startswith(w)
                                   for w in wanted)]
    if not picked:
        print(f'нет мутаций по фильтру {wanted}')
        return 1

    print('=' * 68)
    print(f'МУТАЦИОННАЯ ПРОВЕРКА ГЕЙТОВ — {len(picked)} мутаций')
    print('=' * 68)

    # Базовая линия: на неизменённом дереве прогон обязан быть зелёным.
    # Без неё красный гейт под мутацией ничего не значит — он мог быть
    # красным и до неё.
    base_verdict, base_failed, base_out = run_regress(ROOT)
    if base_verdict == 'crash':
        print('BASELINE CRASH — харнесс не проходит на чистом дереве')
        print(base_out[-2000:])
        return 1
    if base_failed:
        print(f'BASELINE НЕ ЗЕЛЁНАЯ: {sorted(base_failed)}')
        return 1
    print('базовая линия чистая: 0 FAIL\n')

    good, blind, setup, crash = [], [], [], []
    for gate, rel, anchor, repl, note in picked:
        src = ROOT / rel
        if not src.exists():
            setup.append((gate, f'файла нет: {rel}'))
            print(f'  [SETUP-FAIL] {gate}: файла нет: {rel}')
            continue
        text = src.read_text()
        n = text.count(anchor)
        if n != 1:
            setup.append((gate, f'анкер встречается {n} раз в {rel}'))
            print(f'  [SETUP-FAIL] {gate}: анкер встречается {n} раз '
                  f'в {rel} (нужно ровно 1)')
            continue
        with tempfile.TemporaryDirectory(prefix='mut_') as tmp:
            work = pathlib.Path(tmp) / 'tree'
            shutil.copytree(ROOT, work,
                            ignore=shutil.ignore_patterns(
                                '.git', '__pycache__', 'build', '.dart_tool'))
            tgt = work / rel
            tgt.write_text(text.replace(anchor, repl, 1))
            verdict, failed, out = run_regress(work)
        if verdict == 'crash':
            crash.append((gate, note))
            print(f'  [CRASH] {gate}: мутация РОНЯЕТ прогон — '
                  f'гейт бросает исключение вместо FAIL')
            print('          ' + out.strip().split('\n')[-1][:120])
            continue
        if gate in failed:
            extra = sorted(failed - {gate})
            tail = f' (попутно: {", ".join(extra)})' if extra else ''
            good.append(gate)
            print(f'  [OK] {gate} упал от «{note}»{tail}')
        else:
            blind.append((gate, note))
            print(f'  [BLIND] {gate} НЕ упал от «{note}» — '
                  f'гейт не держит свой предмет')
            if failed:
                print(f'          вместо него упали: {sorted(failed)}')

    print('=' * 68)
    print(f'OK {len(good)} · BLIND {len(blind)} · '
          f'SETUP-FAIL {len(setup)} · CRASH {len(crash)}')
    for g, n in blind:
        print(f'  BLIND      {g} — {n}')
    for g, n in setup:
        print(f'  SETUP-FAIL {g} — {n}')
    for g, n in crash:
        print(f'  CRASH      {g} — {n}')
    print('=' * 68)
    return 1 if (blind or setup or crash) else 0


if __name__ == '__main__':
    sys.exit(main())
