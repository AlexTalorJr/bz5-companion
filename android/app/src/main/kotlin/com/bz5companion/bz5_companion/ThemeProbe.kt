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
        /** Ожидание одной точки от провайдера. */
        private const val FIX_TIMEOUT_MS = 30_000L
        /** Запрос разрешения без ответа дольше этого считается брошенным
         *  (диалог не показался), следующее нажатие начинает заново. */
        private const val PENDING_STALE_MS = 60_000L
    }

    /** Настенные минус монотонные часы. Разница двух значений — скачок
     *  настенного времени; монотонные часы скачков не делают. */
    private var wallMinusUptime = wallOffset()
    private var lastNight = nightName(activity.resources.configuration.uiMode)
    private var receiverOn = false
    private var pendingCheck: MethodChannel.Result? = null
    private var pendingAt = 0L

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
        if (!receiverOn) return
        receiverOn = false
        try {
            activity.unregisterReceiver(timeReceiver)
        } catch (_: Throwable) {
        }
        // Ответ, которого уже не будет: движок уходит, Dart-сторона
        // перестала ждать вместе с ним.
        pendingCheck = null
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
     * — снимок и по одной точке от `gps` и `network` (что включено), до
     * [FIX_TIMEOUT_MS]. Ответ Dart-стороне ровно один в любом исходе.
     */
    private fun checkLocation(result: MethodChannel.Result) {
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

    private fun requestFixes(result: MethodChannel.Result, asked: Boolean) {
        val snap = snapshot()
        val lm = locationManager()
        val fixes = LinkedHashMap<String, Map<String, Any?>>()
        val wanted = listOf(LocationManager.GPS_PROVIDER, LocationManager.NETWORK_PROVIDER)
        val targets: List<String> = if (lm == null) emptyList() else wanted.filter { p ->
            try {
                lm.allProviders.contains(p) && lm.isProviderEnabled(p)
            } catch (_: Throwable) {
                false
            }
        }
        for (p in wanted) {
            if (p !in targets) fixes[p] = mapOf("name" to p, "fix" to "disabled")
        }
        val handler = Handler(Looper.getMainLooper())
        val started = SystemClock.elapsedRealtime()
        val listeners = LinkedHashMap<String, LocationListener>()
        var answered = false
        fun complete() {
            if (answered) return
            answered = true
            handler.removeCallbacksAndMessages(null)
            for ((p, l) in listeners) {
                try {
                    lm?.removeUpdates(l)
                } catch (_: Throwable) {
                }
                if (!fixes.containsKey(p)) fixes[p] = mapOf("name" to p, "fix" to "timeout")
            }
            result.success(mapOf<String, Any?>(
                "ok" to true,
                "asked" to asked,
                "granted" to true,
                "snapshot" to snap,
                "fixes" to wanted.mapNotNull { fixes[it] }
            ))
        }
        if (lm != null) {
            for (p in targets) {
                val l = object : LocationListener {
                    override fun onLocationChanged(location: Location) {
                        if (fixes.containsKey(p)) return
                        fixes[p] = mapOf<String, Any?>(
                            "name" to p,
                            "fix" to "ok",
                            "after_ms" to (SystemClock.elapsedRealtime() - started)
                        ) + describe(location)
                        try {
                            lm.removeUpdates(this)
                        } catch (_: Throwable) {
                        }
                        if (targets.all { fixes.containsKey(it) }) complete()
                    }

                    // До API 30 эти три метода абстрактные — без них
                    // старый телефон упал бы на первом колбэке статуса.
                    @Deprecated("Deprecated in Java")
                    override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {
                    }

                    override fun onProviderEnabled(provider: String) {
                    }

                    override fun onProviderDisabled(provider: String) {
                    }
                }
                listeners[p] = l
                try {
                    @Suppress("DEPRECATION")
                    lm.requestSingleUpdate(p, l, Looper.getMainLooper())
                } catch (t: Throwable) {
                    fixes[p] = mapOf("name" to p, "fix" to "error ${t.javaClass.simpleName}")
                }
            }
        }
        if (targets.all { fixes.containsKey(it) }) {
            complete()
        } else {
            handler.postDelayed({ complete() }, FIX_TIMEOUT_MS)
        }
    }
}
