package com.bz5companion.bz5_companion

import android.Manifest
import android.app.Activity
import android.app.UiModeManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import androidx.core.app.ActivityCompat
import io.flutter.plugin.common.MethodChannel
import java.util.Date
import java.util.TimeZone

/**
 * v0.2.47+246 — ЗОНД ИСТОЧНИКОВ ТЕМЫ.
 *
 * Только чтение и журнал, поведения для водителя нет. Отвечает на три
 * вопроса, без которых «Автоматически» и «Как в системе» в +248
 * проектировались бы вслепую:
 *   1. меняет ли голова (и телефон) ночной режим Android — `uiMode`;
 *   2. какой пояс и как ведут себя часы — пояс, смещение, AUTO_TIME,
 *      скачки настенного времени (приход времени GPS после загрузки);
 *   3. даёт ли устройство местоположение стороннему приложению —
 *      провайдеры, их включённость, есть ли последняя известная точка.
 *
 * Координаты не читаются в журнал и не уходят в Dart НИКОГДА: только
 * есть/нет, возраст и точность. Разрешение на местоположение здесь не
 * запрашивается, кроме одного случая — кнопка «Проверить местоположение»
 * на экране диагностики ([checkLocation]), по нажатию владельца.
 *
 * Канал свой (`bz5/theme_probe`), а не BydNativePlugin: тот про HAL
 * машины, а это про устройство Android, и на телефоне он должен работать
 * так же.
 */
class ThemeProbe(
    private val activity: Activity,
    private val channel: MethodChannel
) {
    companion object {
        const val CHANNEL = "bz5/theme_probe"
        /** Свой код запроса: не пересекается с REQ_STORAGE_PERM (0x5A11)
         *  и BYDAUTO-разрешениями. */
        const val REQ_COARSE = 0x5A12
        /** Срок пробы: холодный старт GPS под открытым небом. */
        private const val FIX_TIMEOUT_MS = 60_000L
        private const val UPDATE_MS = 1_000L
        /** Имя в журнале → ключ Settings.Secure. Списки сравниваются
         *  системой с НАЧАЛОМ имени пакета. */
        private val SECURE_KEYS = listOf(
            "mode" to "location_mode",
            "allowed" to "location_providers_allowed",
            "black" to "locationPackagePrefixBlacklist",
            "white" to "locationPackagePrefixWhitelist"
        )
        /** Запрос разрешения без ответа дольше этого считается брошенным
         *  (диалог не показался), следующее нажатие начинает заново. */
        private const val PENDING_STALE_MS = 90_000L
    }

    /** Настенные минус монотонные часы. Разница двух значений — скачок
     *  настенного времени; монотонные часы скачков не делают. */
    private var wallMinusUptime = wallOffset()
    private var lastNight = nightName(activity.resources.configuration.uiMode)
    private var receiverOn = false
    private var pendingCheck: MethodChannel.Result? = null
    private var pendingAt = 0L
    /** Идущая проба: снять подписки; true — ещё и ответить «отменено». */
    private var cancelRun: ((Boolean) -> Unit)? = null

    private val timeReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val now = wallOffset()
            val jump = now - wallMinusUptime
            wallMinusUptime = now
            val tz = TimeZone.getDefault()
            send(mapOf<String, Any?>(
                "kind" to "time",
                "action" to (intent.action ?: "-"),
                "jump_ms" to jump,
                "tz_id" to tz.id,
                "tz_off_min" to tz.getOffset(System.currentTimeMillis()) / 60000
            ))
        }
    }

    private fun wallOffset(): Long =
        System.currentTimeMillis() - SystemClock.elapsedRealtime()

    /** Регистрация приёмника смены времени, пояса и даты. Системные
     *  широковещательные — флаг экспорта для них не нужен. */
    fun start() {
        if (receiverOn) return
        try {
            val f = IntentFilter()
            f.addAction(Intent.ACTION_TIME_CHANGED)
            f.addAction(Intent.ACTION_TIMEZONE_CHANGED)
            f.addAction(Intent.ACTION_DATE_CHANGED)
            activity.registerReceiver(timeReceiver, f)
            receiverOn = true
        } catch (t: Throwable) {
            send(mapOf<String, Any?>(
                "kind" to "error",
                "what" to "receiver: ${t.javaClass.simpleName}"
            ))
        }
    }

    fun stop() {
        // Ответ, которого уже не будет: движок уходит, Dart-сторона
        // перестала ждать вместе с ним. Подписки пробы снимаются.
        pendingCheck = null
        cancelRun?.invoke(false)
        if (!receiverOn) return
        receiverOn = false
        try {
            activity.unregisterReceiver(timeReceiver)
        } catch (_: Throwable) {
        }
    }

    /** Экран диагностики закрыт: проба больше никому не нужна. */
    private fun cancelCheck() {
        val pending = pendingCheck
        pendingCheck = null
        pending?.success(mapOf<String, Any?>("ok" to false, "error" to "cancelled"))
        cancelRun?.invoke(true)
    }

    /** onConfigurationChanged приходит на любую смену конфигурации
     *  (поворот, плотность); строка — только когда сменился ночной режим. */
    fun onConfigurationChanged(config: Configuration) {
        val night = nightName(config.uiMode)
        if (night == lastNight) return
        lastNight = night
        send(mapOf<String, Any?>(
            "kind" to "uimode",
            "ui_night" to night,
            "ui_mgr_night" to uiMgrNight()
        ))
    }

    fun handle(method: String, result: MethodChannel.Result) {
        when (method) {
            "snapshot" -> result.success(snapshot())
            "checkLocation" -> checkLocation(result)
            "cancelCheck" -> {
                cancelCheck()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun send(event: Map<String, Any?>) {
        try {
            channel.invokeMethod("event", event)
        } catch (_: Throwable) {
        }
    }

    private fun nightName(uiMode: Int): String =
        when (uiMode and Configuration.UI_MODE_NIGHT_MASK) {
            Configuration.UI_MODE_NIGHT_YES -> "yes"
            Configuration.UI_MODE_NIGHT_NO -> "no"
            else -> "undef"
        }

    /** UiModeManager.nightMode: 0 auto, 1 no, 2 yes, 3 custom (API 30). */
    private fun uiMgrNight(): Int? = try {
        (activity.getSystemService(Context.UI_MODE_SERVICE) as? UiModeManager)
            ?.nightMode
    } catch (_: Throwable) {
        null
    }

    private fun globalInt(key: String): Int = try {
        Settings.Global.getInt(activity.contentResolver, key, -1)
    } catch (_: Throwable) {
        -2
    }

    private fun granted(perm: String): Boolean =
        Build.VERSION.SDK_INT < 23 ||
            activity.checkSelfPermission(perm) == PackageManager.PERMISSION_GRANTED

    private fun permName(perm: String): String =
        if (granted(perm)) "granted" else "denied"

    private fun locationManager(): LocationManager? = try {
        activity.getSystemService(Context.LOCATION_SERVICE) as? LocationManager
    } catch (_: Throwable) {
        null
    }

    /** Возраст и точность точки. Координаты не берутся. */
    private fun describe(l: Location): Map<String, Any?> = mapOf(
        "age_s" to
            (SystemClock.elapsedRealtimeNanos() - l.elapsedRealtimeNanos) /
            1_000_000_000L,
        "acc_m" to (if (l.hasAccuracy()) l.accuracy.toInt() else null)
    )

    private fun providerInfo(lm: LocationManager, p: String): Map<String, Any?> {
        val enabled: Boolean? = try {
            lm.isProviderEnabled(p)
        } catch (_: Throwable) {
            null
        }
        val last: Map<String, Any?> = try {
            val l = lm.getLastKnownLocation(p)
            if (l == null) mapOf("last" to "none") else mapOf("last" to "ok") + describe(l)
        } catch (_: SecurityException) {
            mapOf("last" to "no_perm")
        } catch (_: Throwable) {
            mapOf("last" to "error")
        }
        return mapOf("name" to p, "enabled" to enabled) + last
    }

    fun snapshot(): Map<String, Any?> {
        val m = LinkedHashMap<String, Any?>()
        m["sdk"] = Build.VERSION.SDK_INT
        m["ui_night"] = nightName(activity.resources.configuration.uiMode)
        m["ui_mgr_night"] = uiMgrNight()
        val tz = TimeZone.getDefault()
        val now = System.currentTimeMillis()
        m["tz_id"] = tz.id
        m["tz_off_min"] = tz.getOffset(now) / 60000
        m["tz_dst"] = tz.inDaylightTime(Date(now))
        m["auto_time"] = globalInt(Settings.Global.AUTO_TIME)
        m["auto_tz"] = globalInt(Settings.Global.AUTO_TIME_ZONE)
        m["coarse"] = permName(Manifest.permission.ACCESS_COARSE_LOCATION)
        m["fine"] = permName(Manifest.permission.ACCESS_FINE_LOCATION)
        val lm = locationManager()
        if (lm == null) {
            m["loc"] = "no_service"
            return m
        }
        if (Build.VERSION.SDK_INT >= 28) {
            m["loc_on"] = try {
                lm.isLocationEnabled
            } catch (_: Throwable) {
                null
            }
        }
        m["providers"] = try {
            lm.allProviders.map { p -> providerInfo(lm, p) }
        } catch (_: Throwable) {
            emptyList<Map<String, Any?>>()
        }
        return m
    }

    /**
     * Кнопка «Проверить местоположение». Без разрешения — один запрос
     * COARSE и FINE (+249); ответ системы приходит в [onPermissionResult]. С разрешением
     * — снимок и проба всех источников ([requestFixes]), до
     * [FIX_TIMEOUT_MS]. Ответ Dart-стороне ровно один в любом исходе.
     */
    private fun checkLocation(result: MethodChannel.Result) {
        if (cancelRun != null) {
            result.success(mapOf<String, Any?>("ok" to false, "error" to "busy"))
            return
        }
        val busy = pendingCheck
        if (busy != null) {
            if (SystemClock.elapsedRealtime() - pendingAt < PENDING_STALE_MS) {
                result.success(mapOf<String, Any?>("ok" to false, "error" to "busy"))
                return
            }
            pendingCheck = null
            busy.success(mapOf<String, Any?>("ok" to false, "error" to "no-result"))
        }
        // v0.2.50+249: COARSE и FINE одним запросом, как у темы (ThemeGeo,
        // вариант B владельца): кнопка зонда не должна закрепить одно
        // приблизительное разрешение раньше выбора «Автоматически».
        if (granted(Manifest.permission.ACCESS_COARSE_LOCATION) ||
            granted(Manifest.permission.ACCESS_FINE_LOCATION)
        ) {
            requestFixes(result, false)
            return
        }
        pendingCheck = result
        pendingAt = SystemClock.elapsedRealtime()
        try {
            ActivityCompat.requestPermissions(
                activity,
                arrayOf(
                    Manifest.permission.ACCESS_COARSE_LOCATION,
                    Manifest.permission.ACCESS_FINE_LOCATION
                ),
                REQ_COARSE
            )
        } catch (t: Throwable) {
            pendingCheck = null
            result.success(mapOf<String, Any?>(
                "ok" to false,
                "error" to "request failed: ${t.javaClass.simpleName}"
            ))
        }
    }

    /** Из MainActivity.onRequestPermissionsResult. true — код наш. */
    fun onPermissionResult(requestCode: Int, grantResults: IntArray): Boolean {
        if (requestCode != REQ_COARSE) return false
        val pending = pendingCheck ?: return true
        pendingCheck = null
        val ok = grantResults.any { it == PackageManager.PERMISSION_GRANTED }
        if (!ok) {
            pending.success(mapOf<String, Any?>(
                "ok" to true,
                "asked" to true,
                "granted" to false,
                "snapshot" to snapshot()
            ))
            return true
        }
        requestFixes(pending, true)
        return true
    }

    /** Скрытые ключи системы. Три разных исхода: значение, ключ не задан
     *  (null) и ошибка чтения — ошибка НЕ означает пустой список. */
    private fun secure(key: String): Map<String, Any?> = try {
        val v = Settings.Secure.getString(activity.contentResolver, key)
        if (v == null) mapOf("state" to "null") else mapOf("state" to "ok", "value" to v)
    } catch (t: Throwable) {
        mapOf("state" to "error", "value" to t.javaClass.simpleName)
    }

    /**
     * v0.2.51+250 — ПРОБА ИСТОЧНИКОВ (просьба Друга 3 от 22.12). Подписка
     * на gps, network, passive и fused НЕЗАВИСИМО от isProviderEnabled:
     * на голове BZ5 флаг false у всех, и надо узнать, приходит ли точка
     * при этом. По каждому источнику: флаг, исход подписки, первая точка
     * (через сколько секунд, возраст, точность), был ли вызов
     * onProviderDisabled. Ждём все источники до [FIX_TIMEOUT_MS]; раньше
     * — только если каждый уже дал точку или отказал в подписке.
     */
    private fun requestFixes(result: MethodChannel.Result, asked: Boolean) {
        val snap = snapshot()
        val sec = LinkedHashMap<String, Any?>()
        for ((name, key) in SECURE_KEYS) sec[name] = secure(key)
        // Контекст приложения — как у темы (ThemeGeo) и навигатора.
        val lm = try {
            activity.applicationContext
                .getSystemService(Context.LOCATION_SERVICE) as? LocationManager
        } catch (_: Throwable) {
            null
        }
        val wanted = listOf(
            LocationManager.GPS_PROVIDER,
            LocationManager.NETWORK_PROVIDER,
            LocationManager.PASSIVE_PROVIDER,
            "fused"
        )
        val rows = LinkedHashMap<String, LinkedHashMap<String, Any?>>()
        val listeners = LinkedHashMap<String, LocationListener>()
        val handler = Handler(Looper.getMainLooper())
        val started = SystemClock.elapsedRealtime()
        var answered = false
        fun release() {
            answered = true
            cancelRun = null
            handler.removeCallbacksAndMessages(null)
            for (l in listeners.values) {
                try {
                    lm?.removeUpdates(l)
                } catch (_: Throwable) {
                }
            }
        }
        fun complete() {
            if (answered) return
            release()
            result.success(mapOf<String, Any?>(
                "ok" to true,
                "asked" to asked,
                "granted" to true,
                "snapshot" to snap,
                "fixes" to rows.values.toList(),
                "sec" to sec
            ))
        }
        fun settled(): Boolean =
            rows.values.all { it["sub"] != "ok" || it["fix"] == "yes" }
        // Экран закрыт или движок уходит: подписки снять. Ответ — только
        // пока Dart-сторона жива.
        cancelRun = { reply ->
            if (!answered) {
                release()
                if (reply) {
                    result.success(mapOf<String, Any?>("ok" to false, "error" to "cancelled"))
                }
            }
        }
        for (p in wanted) {
            val row = LinkedHashMap<String, Any?>()
            rows[p] = row
            row["name"] = p
            row["en"] = try {
                lm?.isProviderEnabled(p)
            } catch (_: Throwable) {
                null
            }
            row["fix"] = "none"
            row["disabled_cb"] = false
            val present = try {
                lm?.allProviders?.contains(p)
            } catch (_: Throwable) {
                true
            }
            if (lm == null || present != true) {
                row["sub"] = if (lm == null) "no_service" else "absent"
                continue
            }
            val l = object : LocationListener {
                override fun onLocationChanged(location: Location) {
                    if (answered || row["fix"] == "yes") return
                    row["fix"] = "yes"
                    row["t_s"] = (SystemClock.elapsedRealtime() - started) / 1000L
                    row.putAll(describe(location))
                    try {
                        lm.removeUpdates(this)
                    } catch (_: Throwable) {
                    }
                    if (settled()) complete()
                }

                // До API 30 эти три метода абстрактные — без них
                // старый телефон упал бы на первом колбэке статуса.
                @Deprecated("Deprecated in Java")
                override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {
                }

                override fun onProviderEnabled(provider: String) {
                }

                override fun onProviderDisabled(provider: String) {
                    row["disabled_cb"] = true
                }
            }
            listeners[p] = l
            row["sub"] = try {
                lm.requestLocationUpdates(p, UPDATE_MS, 0f, l, Looper.getMainLooper())
                "ok"
            } catch (t: Throwable) {
                t.javaClass.simpleName
            }
        }
        if (settled()) {
            complete()
        } else {
            handler.postDelayed({ complete() }, FIX_TIMEOUT_MS)
        }
    }
}
