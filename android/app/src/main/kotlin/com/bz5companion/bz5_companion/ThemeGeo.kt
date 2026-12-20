package com.bz5companion.bz5_companion

import android.Manifest
import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.graphics.drawable.ColorDrawable
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.core.app.ActivityCompat
import io.flutter.plugin.common.MethodChannel

/**
 * v0.2.50+249 — КАНАЛ ТЕМЫ (`bz5/theme`): МЕСТОПОЛОЖЕНИЕ, СОБЫТИЯ ВРЕМЕНИ,
 * ФОН ОКНА.
 *
 * Собеседник один — ThemeService (lib/services/theme_service.dart). Зонд
 * (ThemeProbe) остаётся диагностикой и темой не управляет.
 *
 * Местоположение — ОДНА точка по запросу, без слежения и без фона:
 *   1. последняя известная точка провайдеров (gps — только с FINE;
 *      network, passive) — самая свежая; моложе [FRESH_MS] — ответ сразу;
 *   2. иначе одна точка от включённых gps (с FINE), network и passive
 *      (точка, которую получило другое приложение, например навигатор):
 *      requestSingleUpdate, первая пришедшая, ожидание до [FIX_TIMEOUT_MS];
 *   3. не пришла — старая последняя известная, если есть; нет — none с
 *      причиной (no_service, no_provider, timeout).
 * Координаты округляются до 0,1° ЗДЕСЬ, до передачи в Dart. В журнал
 * координаты не пишутся (Dart пишет источник, возраст и причину).
 *
 * Запросы, пришедшие, пока идёт вопрос разрешения или поиск точки, ждут
 * вместе с первым и получают тот же ответ: ни один ответ не теряется, а
 * второго диалога и второго поиска нет.
 *
 * Разрешение спрашивается только когда Dart просит `ask=true` — выбор
 * «Автоматически» или кнопка «Разрешить» в настройках. COARSE и FINE одним
 * запросом (решение владельца 20.12, вариант B): Android 12+ сам предлагает
 * «Точно / Приблизительно». Есть хотя бы одно из двух — не спрашиваем.
 *
 * Время: приёмник ACTION_TIME_CHANGED / TIMEZONE_CHANGED / DATE_CHANGED
 * живёт вместе с движком и шлёт Dart событие `time`.
 *
 * Фон окна: [paintWindow] — и до первого кадра (MainActivity.onCreate),
 * и при каждой смене темы (метод `window`): там, где окно не закрыто
 * FlutterView (смена размера, клавиатура), цвет совпадает с темой.
 */
class ThemeGeo(
    private val activity: Activity,
    private val channel: MethodChannel
) {
    companion object {
        const val CHANNEL = "bz5/theme"
        /** Свой код запроса: 0x5A11 — хранилище, 0x5A12 — зонд. */
        const val REQ_LOCATION = 0x5A13
        private const val FRESH_MS = 24L * 3600L * 1000L
        private const val FIX_TIMEOUT_MS = 30_000L
        /** Вопрос разрешения без ответа дольше этого брошен. */
        private const val PENDING_STALE_MS = 60_000L

        /** Фон окна цветом поверхности темы (res/values/colors.xml). По
         *  имени ресурса, без класса R: пространство имён сборки задаёт
         *  `flutter create` в CI. Нет ресурса — фон не трогается. */
        fun paintWindow(activity: Activity, light: Boolean) {
            try {
                val name = if (light) "theme_window_light" else "theme_window_dark"
                val id = activity.resources.getIdentifier(name, "color", activity.packageName)
                if (id != 0) {
                    activity.window.setBackgroundDrawable(ColorDrawable(activity.getColor(id)))
                }
            } catch (_: Throwable) {
            }
        }
    }

    private var receiverOn = false
    /** Ждут ответа: все получат один и тот же. */
    private val waiters = ArrayList<MethodChannel.Result>()
    private var asking = false
    private var askingAt = 0L
    private var fixing = false
    /** Снять слушателей идущего поиска — движок уходит. */
    private var cancelFix: (() -> Unit)? = null

    private val timeReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            try {
                channel.invokeMethod(
                    "time",
                    mapOf<String, Any?>("action" to (intent.action ?: "-"))
                )
            } catch (_: Throwable) {
            }
        }
    }

    fun start() {
        if (receiverOn) return
        try {
            val f = IntentFilter()
            f.addAction(Intent.ACTION_TIME_CHANGED)
            f.addAction(Intent.ACTION_TIMEZONE_CHANGED)
            f.addAction(Intent.ACTION_DATE_CHANGED)
            activity.registerReceiver(timeReceiver, f)
            receiverOn = true
        } catch (_: Throwable) {
        }
    }

    fun stop() {
        if (receiverOn) {
            receiverOn = false
            try {
                activity.unregisterReceiver(timeReceiver)
            } catch (_: Throwable) {
            }
        }
        // Ответов не будет: Dart-сторона ушла вместе с движком.
        waiters.clear()
        asking = false
        cancelFix?.invoke()
        cancelFix = null
    }

    fun handle(method: String, args: Any?, result: MethodChannel.Result) {
        when (method) {
            "location" -> {
                val ask = (args as? Map<*, *>)?.get("ask") == true
                location(ask, result)
            }
            "window" -> {
                paintWindow(activity, (args as? Map<*, *>)?.get("light") == true)
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun granted(perm: String): Boolean =
        Build.VERSION.SDK_INT < 23 ||
            activity.checkSelfPermission(perm) == PackageManager.PERMISSION_GRANTED

    private fun anyLocationPermission(): Boolean =
        granted(Manifest.permission.ACCESS_COARSE_LOCATION) ||
            granted(Manifest.permission.ACCESS_FINE_LOCATION)

    private fun replyAll(out: Map<String, Any?>) {
        val w = ArrayList(waiters)
        waiters.clear()
        for (r in w) {
            try {
                r.success(out)
            } catch (_: Throwable) {
            }
        }
    }

    private fun location(ask: Boolean, result: MethodChannel.Result) {
        if (asking) {
            if (SystemClock.elapsedRealtime() - askingAt < PENDING_STALE_MS) {
                waiters.add(result)
                return
            }
            // Диалог не показался или ответа не было: ждущим — без
            // результата, этот запрос — заново.
            asking = false
            replyAll(mapOf<String, Any?>("status" to "none", "reason" to "no_result"))
        }
        if (fixing) {
            waiters.add(result)
            return
        }
        if (anyLocationPermission()) {
            waiters.add(result)
            fetch()
            return
        }
        if (!ask) {
            result.success(mapOf<String, Any?>("status" to "no_perm"))
            return
        }
        waiters.add(result)
        asking = true
        askingAt = SystemClock.elapsedRealtime()
        try {
            ActivityCompat.requestPermissions(
                activity,
                arrayOf(
                    Manifest.permission.ACCESS_COARSE_LOCATION,
                    Manifest.permission.ACCESS_FINE_LOCATION
                ),
                REQ_LOCATION
            )
        } catch (t: Throwable) {
            asking = false
            replyAll(mapOf<String, Any?>(
                "status" to "error",
                "reason" to "request_${t.javaClass.simpleName}"
            ))
        }
    }

    /** Из MainActivity.onRequestPermissionsResult. */
    fun onPermissionResult(requestCode: Int) {
        if (requestCode != REQ_LOCATION || !asking) return
        asking = false
        if (anyLocationPermission()) {
            fetch()
        } else {
            replyAll(mapOf<String, Any?>("status" to "denied"))
        }
    }

    private fun round1(v: Double): Double = Math.round(v * 10.0) / 10.0

    private fun ageMs(l: Location): Long =
        (SystemClock.elapsedRealtimeNanos() - l.elapsedRealtimeNanos) / 1_000_000L

    private fun answer(l: Location, src: String): Map<String, Any?> = mapOf(
        "status" to "ok",
        "src" to src,
        "lat" to round1(l.latitude),
        "lon" to round1(l.longitude),
        "age_s" to ageMs(l) / 1000L
    )

    private fun fetch() {
        val lm = try {
            activity.getSystemService(Context.LOCATION_SERVICE) as? LocationManager
        } catch (_: Throwable) {
            null
        }
        if (lm == null) {
            replyAll(mapOf<String, Any?>("status" to "none", "reason" to "no_service"))
            return
        }
        // С одним «Приблизительно» провайдер gps бросает SecurityException
        // — его не трогаем вовсе.
        val fine = granted(Manifest.permission.ACCESS_FINE_LOCATION)
        val providers = ArrayList<String>()
        if (fine) providers.add(LocationManager.GPS_PROVIDER)
        providers.add(LocationManager.NETWORK_PROVIDER)
        providers.add(LocationManager.PASSIVE_PROVIDER)
        var best: Location? = null
        var bestSrc = "none"
        for (p in providers) {
            val l = try {
                lm.getLastKnownLocation(p)
            } catch (_: Throwable) {
                null
            } ?: continue
            if (best == null || l.elapsedRealtimeNanos > best.elapsedRealtimeNanos) {
                best = l
                bestSrc = p
            }
        }
        val stale = best
        if (stale != null && ageMs(stale) < FRESH_MS) {
            replyAll(answer(stale, bestSrc))
            return
        }
        val targets = providers.filter { p ->
            try {
                lm.allProviders.contains(p) && lm.isProviderEnabled(p)
            } catch (_: Throwable) {
                false
            }
        }
        if (targets.isEmpty()) {
            replyAll(
                if (stale != null) answer(stale, bestSrc)
                else mapOf<String, Any?>("status" to "none", "reason" to "no_provider")
            )
            return
        }
        fixing = true
        val handler = Handler(Looper.getMainLooper())
        val listeners = ArrayList<LocationListener>()
        var done = false
        fun release() {
            done = true
            fixing = false
            cancelFix = null
            handler.removeCallbacksAndMessages(null)
            for (l in listeners) {
                try {
                    lm.removeUpdates(l)
                } catch (_: Throwable) {
                }
            }
        }
        fun finish(out: Map<String, Any?>) {
            if (done) return
            release()
            replyAll(out)
        }
        // Движок ушёл посреди поиска: слушатели снимаются, ответа нет.
        cancelFix = { if (!done) release() }
        for (p in targets) {
            val l = object : LocationListener {
                override fun onLocationChanged(location: Location) {
                    finish(answer(location, p))
                }

                // До API 30 эти три метода абстрактные.
                @Deprecated("Deprecated in Java")
                override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {
                }

                override fun onProviderEnabled(provider: String) {
                }

                override fun onProviderDisabled(provider: String) {
                }
            }
            listeners.add(l)
            try {
                @Suppress("DEPRECATION")
                lm.requestSingleUpdate(p, l, Looper.getMainLooper())
            } catch (_: Throwable) {
            }
        }
        handler.postDelayed({
            finish(
                if (stale != null) answer(stale, bestSrc)
                else mapOf<String, Any?>("status" to "none", "reason" to "timeout")
            )
        }, FIX_TIMEOUT_MS)
    }
}
