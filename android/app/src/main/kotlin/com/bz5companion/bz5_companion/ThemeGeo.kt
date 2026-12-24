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
import android.provider.Settings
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
 *   1. последняя известная точка источников (gps — только с FINE;
 *      network, passive, fused) — самая свежая; моложе [FRESH_MS] — ответ
 *      сразу;
 *   2. геолокация выключена владельцем целиком — ответ сразу (loc_off);
 *   3. иначе подписка requestLocationUpdates на те же источники, первая
 *      пришедшая точка завершает поиск, срок [FIX_TIMEOUT_MS]. Подписки
 *      снимаются в любом исходе: точка, срок, уход движка;
 *   4. точки нет — старая последняя известная, если есть; нет — none с
 *      причиной (no_service, loc_off, no_provider, sub_failed, timeout).
 * v0.2.51+250: включённость источника (isProviderEnabled) больше не
 * условие. На голове BZ5 она false у всех, и +249 запроса не делал вовсе;
 * навигатор подписывается без этой проверки и место получает. Флаг и
 * исход подписки каждого источника уходят в журнал (`prov`).
 * Координаты округляются до 0,1° ЗДЕСЬ, до передачи в Dart. В журнал
 * координаты не пишутся (Dart пишет источник, возраст, флаги и причину).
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
        private const val FIX_TIMEOUT_MS = 60_000L
        /** Частота точек, которую просит подписка; нужна одна. */
        private const val UPDATE_MS = 1_000L
        /** LocationManager.FUSED_PROVIDER — константа только с API 31. */
        private const val FUSED = "fused"
        /** Вопрос разрешения без ответа дольше этого брошен. */
        private const val PENDING_STALE_MS = 90_000L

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
    fun onPermissionResult(requestCode: Int, grantResults: IntArray) {
        if (requestCode != REQ_LOCATION || !asking) return
        asking = false
        if (anyLocationPermission()) {
            fetch()
        } else if (grantResults.isEmpty()) {
            // v0.2.55+254: пустой ответ — запрос отменён (в это время шёл
            // другой), владельца не спросили. Это не отказ.
            replyAll(mapOf<String, Any?>("status" to "no_perm", "reason" to "cancelled"))
        } else {
            replyAll(mapOf<String, Any?>("status" to "denied"))
        }
    }

    private fun round1(v: Double): Double = Math.round(v * 10.0) / 10.0

    private fun ageMs(l: Location): Long =
        (SystemClock.elapsedRealtimeNanos() - l.elapsedRealtimeNanos) / 1_000_000L

    /** Флаг включённости источника — ТОЛЬКО для журнала. На голове BZ5 он
     *  false у всех четырёх (экспорты 20.12 и 22.12), хотя навигатор место
     *  получает, поэтому решать по нему, подписываться ли, нельзя. */
    private fun enabledName(lm: LocationManager, p: String): String = try {
        lm.isProviderEnabled(p).toString()
    } catch (t: Throwable) {
        t.javaClass.simpleName
    }

    /** Геолокация выключена владельцем целиком: ждать нечего. Неизвестно
     *  (исключение) — считается включённой, поиск ограничен сроком. */
    private fun locationOff(lm: LocationManager): Boolean = try {
        if (Build.VERSION.SDK_INT >= 28) {
            !lm.isLocationEnabled
        } else {
            @Suppress("DEPRECATION")
            Settings.Secure.getInt(
                activity.contentResolver, Settings.Secure.LOCATION_MODE
            ) == Settings.Secure.LOCATION_MODE_OFF
        }
    } catch (_: Throwable) {
        false
    }

    /** [via]: last — последняя известная точка, fix — точка по подписке.
     *  [en] — флаг источника в момент запроса: в журнале сразу видно
     *  «флаг false, а точка пришла». */
    private fun answer(l: Location, src: String, via: String, en: String): Map<String, Any?> =
        mapOf(
            "status" to "ok",
            "src" to src,
            "via" to via,
            "en" to en,
            "lat" to round1(l.latitude),
            "lon" to round1(l.longitude),
            "age_s" to ageMs(l) / 1000L
        )

    private fun fetch() {
        // Контекст приложения, а не activity: место приписывается процессу,
        // а не экрану, как у навигатора.
        val lm = try {
            activity.applicationContext
                .getSystemService(Context.LOCATION_SERVICE) as? LocationManager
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
        val wanted = ArrayList<String>()
        if (fine) wanted.add(LocationManager.GPS_PROVIDER)
        wanted.add(LocationManager.NETWORK_PROVIDER)
        wanted.add(LocationManager.PASSIVE_PROVIDER)
        wanted.add(FUSED)
        // Чего на устройстве нет совсем, то не спрашиваем. Список не
        // прочитался — пробуем все: у каждого вызова свой catch.
        val providers = wanted.filter { p ->
            try {
                lm.allProviders.contains(p)
            } catch (_: Throwable) {
                true
            }
        }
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
        fun fallback(reason: String, prov: String?): Map<String, Any?> =
            (if (stale != null) {
                answer(stale, bestSrc, "last", enabledName(lm, bestSrc))
            } else {
                mapOf<String, Any?>("status" to "none", "reason" to reason)
            }) + mapOf<String, Any?>("prov" to prov)
        if (stale != null && ageMs(stale) < FRESH_MS) {
            replyAll(answer(stale, bestSrc, "last", enabledName(lm, bestSrc)))
            return
        }
        if (locationOff(lm)) {
            replyAll(fallback("loc_off", null))
            return
        }
        if (providers.isEmpty()) {
            replyAll(fallback("no_provider", null))
            return
        }
        fixing = true
        val handler = Handler(Looper.getMainLooper())
        val listeners = ArrayList<LocationListener>()
        // Источник → (en, sub): что было в момент подписки.
        val en = LinkedHashMap<String, String>()
        val sub = LinkedHashMap<String, String>()
        fun prov(): String =
            providers.joinToString(",") { p -> "$p:en=${en[p]}:sub=${sub[p]}" }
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
        for (p in providers) {
            en[p] = enabledName(lm, p)
            val l = object : LocationListener {
                override fun onLocationChanged(location: Location) {
                    finish(answer(location, p, "fix", en[p] ?: "-"))
                }

                // До API 30 эти три метода абстрактные.
                @Deprecated("Deprecated in Java")
                override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {
                }

                override fun onProviderEnabled(provider: String) {
                }

                // «Источник выключен» поиск не завершает: на голове это
                // может быть тот же неверный флаг. Поиск кончает срок.
                override fun onProviderDisabled(provider: String) {
                }
            }
            listeners.add(l)
            sub[p] = try {
                lm.requestLocationUpdates(p, UPDATE_MS, 0f, l, Looper.getMainLooper())
                "ok"
            } catch (t: Throwable) {
                t.javaClass.simpleName
            }
        }
        if (sub.values.none { it == "ok" }) {
            finish(fallback("sub_failed", prov()))
            return
        }
        handler.postDelayed({ finish(fallback("timeout", prov())) }, FIX_TIMEOUT_MS)
    }
}
