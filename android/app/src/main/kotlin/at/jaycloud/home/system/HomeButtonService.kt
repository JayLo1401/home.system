package at.jaycloud.home.system

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.AccessibilityServiceInfo
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import android.view.KeyEvent
import android.view.ViewConfiguration
import android.view.accessibility.AccessibilityEvent

/**
 * Makes the Home key open Home System on devices that don't let another app
 * be the launcher - Fire TV (always Amazon's home screen) and Google TV
 * (always its own). An accessibility service sees that home screen come to
 * the front - by the Home key, leaving an app, or at boot - and starts Home
 * Media's launcher over it (MainActivity.EXTRA_SHOW_LAUNCHER).
 *
 * It only looks at which app is in front - no window content - and at the
 * Home and Guide keys (see [onKeyEvent]); all other keys pass untouched.
 * "Home-Taste öffnet Home System" in the settings switches the redirect off,
 * Einstellungen → Tasten der Fernbedienung → Guide-Taste the Guide key's.
 *
 * Switched on in the system's accessibility settings, over adb, or by the app
 * itself once WRITE_SECURE_SETTINGS was granted (see [enable]).
 */
class HomeButtonService : AccessibilityService() {

    private var homePackages = emptySet<String>()
    private var homeActivities = emptySet<String>()
    private val launcherActivities = mutableMapOf<String, Set<String>>()
    private var launcherShowsOtherScreen = false
    private var lastRedirectAt = 0L
    private val handler = Handler(Looper.getMainLooper())

    /** The last window change was the device's home screen (overlays and Home System aside). */
    private var homeInFront = false

    /**
     * A real Home press on the TCL Google TV starts its home screen a second time, a moment after
     * Home System came to the front (as the key comes up - adb's keys don't show it). That second
     * start falls into the redirect's debounce and the home screen stayed. So shortly after each
     * redirect: if the home screen is in front and Home System isn't, once more. Since the Home key
     * is caught (onKeyEvent) this is only the safety net. Not on Fire TV: a second start could
     * restart its 5 s delay there.
     */
    private var rechecksLeft = 0
    private val recheckHome = object : Runnable {
        override fun run() {
            if (homeInFront && !MainActivity.resumed && !launcherShowsOtherScreen && !deviceSettingsOpen &&
                redirectEnabled(this@HomeButtonService)
            ) {
                lastRedirectAt = SystemClock.elapsedRealtime()
                Log.i(TAG, "home screen came back -> Home System again")
                openHomeSystem()
            }
            if (--rechecksLeft > 0) handler.postDelayed(this, 700)
        }
    }

    private fun recheckSoon() {
        if (IS_FIRE_TV) return
        handler.removeCallbacks(recheckHome)
        rechecksLeft = 2
        handler.postDelayed(recheckHome, 500)
    }
    private var homeKeyDown = false
    private var homeLongPressed = false
    private val homeLongPress = Runnable {
        homeLongPressed = true
        onHomeLongPress()
    }

    /** The display came on (motion, power key, Home Assistant): away with the lock screen. */
    private val screenOn = object : android.content.BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (MotionService.running != null) unlockSoon()
        }
    }

    /** A run of swipes is going on ([unlockSoon]) - one at a time. */
    private var unlocking = false
    private var unlockTries = 0
    private var unlockSwiped = false
    private val unlockTry = Runnable { tryUnlock() }
    private val unlockGiveUp = Runnable { finishUnlock() }

    /**
     * Swipes the lock screen (without PIN) away - and again while it's still there, at most
     * [UNLOCK_TRIES] times. One swipe at a time, the next only [UNLOCK_SETTLE_MS] after the
     * last one ended: Fire OS reports a swiped-away lock screen as gone only 60-150 ms after
     * the swipe (more when the tablet is busy). A swipe into that gap (formerly every 200 ms)
     * hit the lock screen while it turned into the notification shade - the shade stayed open
     * over the Haussteuerung. A second call while a run is going (MotionService.wake, then the
     * display-on broadcast) leaves it be: a new swipe would cancel the one in flight.
     */
    fun unlockSoon() {
        if (unlocking) return
        unlocking = true
        unlockTries = 0
        unlockSwiped = false
        // Right after the display came on the lock screen doesn't take a swipe yet.
        handler.postDelayed(unlockTry, UNLOCK_FIRST_DELAY_MS)
        handler.postDelayed(unlockGiveUp, UNLOCK_MAX_MS)
    }

    private fun tryUnlock() {
        if (!unlocking) return
        val power = getSystemService(android.os.PowerManager::class.java)
        if (unlockTries >= UNLOCK_TRIES || power?.isInteractive != true || !keyguardSwipeable()) {
            finishUnlock()
            return
        }
        unlockTries++
        // The next try once this swipe is over (done, or cancelled by a real touch).
        val sent = swipeAwayLockScreen { handler.postDelayed(unlockTry, UNLOCK_SETTLE_MS) }
        if (sent) unlockSwiped = true else finishUnlock()
    }

    private fun finishUnlock() {
        handler.removeCallbacks(unlockTry)
        handler.removeCallbacks(unlockGiveUp)
        if (!unlocking) return
        unlocking = false
        if (!unlockSwiped) return
        val gone = !keyguardSwipeable()
        Log.i(TAG, "lock screen ${if (gone) "swiped away" else "still there"} after $unlockTries swipe(s)")
        // Should a swipe still have caught the lock screen as it went: away with the shade.
        if (gone) closeNotificationShade()
    }

    /** The notification shade closes (nothing happens when it isn't open). */
    private fun closeNotificationShade() {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                performGlobalAction(GLOBAL_ACTION_DISMISS_NOTIFICATION_SHADE)
            } else {
                @Suppress("DEPRECATION")
                sendBroadcast(Intent(Intent.ACTION_CLOSE_SYSTEM_DIALOGS))
            }
        } catch (e: Exception) {
            Log.w(TAG, "can't close the notification shade", e)
        }
    }

    override fun onServiceConnected() {
        // At boot the service can start the app's process before any screen.
        CrashGuard.install()
        super.onServiceConnected()
        instance = this
        val filter = android.content.IntentFilter(Intent.ACTION_SCREEN_ON)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(screenOn, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(screenOn, filter)
        }
        homePackages = findHomePackages()
        homeActivities = findHomeActivities()
        serviceInfo = serviceInfo.apply { flags = flags or AccessibilityServiceInfo.FLAG_REQUEST_FILTER_KEY_EVENTS }
        // Wanted (see ensureRunning) - until switched off in the settings (onUnbind).
        prefs(this).edit().putBoolean(KEY_WANTED, true).apply()
        Log.i(TAG, "connected, home screens: $homePackages")
        relaunchIfPending()
    }

    /** After an update: Home System starts again (see [markRelaunchAfterUpdate]). */
    private fun relaunchIfPending() {
        try {
            val p = prefs(this)
            val at = p.getLong(KEY_RELAUNCH_AT, 0L)
            if (at == 0L) return
            p.edit().remove(KEY_RELAUNCH_AT).apply()
            if (System.currentTimeMillis() - at > RELAUNCH_WINDOW_MS) return
            val launch = packageManager.getLaunchIntentForPackage(packageName) ?: return
            Log.i(TAG, "updated - Home System starts again")
            startActivity(launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        } catch (e: Exception) {
            Log.w(TAG, "can't start Home System after the update", e)
        }
    }

    /**
     * The Home key itself, caught before the system sees it: the device's own
     * home screen doesn't start at all and Home System opens right away.
     * Otherwise Google TV's home screen flashed up for a moment before Home
     * System came over it, and Fire TV, once it has seen Home, even holds
     * other apps back for 5 seconds. A long press opens what it opens on the
     * device (see [onHomeLongPress]). The Guide key: [onGuideKey]; every other
     * key is passed on untouched. (adb's injected keys don't come through
     * here - only the real remote's.)
     */
    override fun onKeyEvent(event: KeyEvent): Boolean = try {
        when (event.keyCode) {
            KeyEvent.KEYCODE_HOME -> onHomeKey(event)
            in GUIDE_KEYS -> onGuideKey(event)
            else -> false
        }
    } catch (e: Exception) {
        Log.w(TAG, "key ${event.keyCode}", e)
        false
    }

    /** Where the Guide key's press went - its repeats and its release go there too. */
    private var guideTarget = GuideTarget.PASS

    private enum class GuideTarget {
        /** The device does what it does with it (the TCL: its own TV app's guide). */
        PASS,

        /** Home System is in front: the key goes to it, as if the system had sent it. */
        APP,

        /** Another app is in front: Home System opens with TV's programme guide. */
        OPEN,

        /** Another app is in front: nothing happens. */
        BLOCK,
    }

    /**
     * The Guide key, caught before the system sees it: the TCL Google TV opens
     * its own TV app's programme guide with it, wherever one is - also over
     * Home System, which never got the key. Now Home System gets it while
     * it's in front (TV: its programme guide, elsewhere TV opens with it);
     * in another app it opens Home System's programme guide or does nothing
     * (Einstellungen → Tasten der Fernbedienung → Guide-Taste). Set to "the
     * device's" it passes untouched, as do adb's injected keys.
     */
    private fun onGuideKey(event: KeyEvent): Boolean {
        if (event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0) {
            val mode = guideKeyMode(this)
            guideTarget = when {
                mode == GUIDE_SYSTEM -> GuideTarget.PASS
                MainActivity.resumed -> GuideTarget.APP
                mode == GUIDE_BLOCK -> GuideTarget.BLOCK
                // TV switched off in Home System: other apps keep their Guide key.
                !guideTvEnabled(this) -> GuideTarget.PASS
                else -> GuideTarget.OPEN
            }
            Log.i(TAG, "guide key ${event.keyCode} -> $guideTarget")
        }
        when (guideTarget) {
            GuideTarget.PASS -> return false
            // As Android's own Guide key - Flutter knows that one (LogicalKeyboardKey.guide).
            GuideTarget.APP -> if (!MainActivity.deliverKey(asGuideKey(event))) Log.w(TAG, "guide key: Home System gone")
            GuideTarget.OPEN -> if (event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0) openGuide()
            GuideTarget.BLOCK -> Unit
        }
        return true
    }

    private fun asGuideKey(event: KeyEvent): KeyEvent =
        if (event.keyCode == KeyEvent.KEYCODE_GUIDE) {
            event
        } else {
            KeyEvent(
                event.downTime, event.eventTime, event.action, KeyEvent.KEYCODE_GUIDE, event.repeatCount,
                event.metaState, event.deviceId, event.scanCode, event.flags, event.source,
            )
        }

    /** Home System to the front with TV's programme guide (MainActivity.EXTRA_OPEN_GUIDE). */
    private fun openGuide() {
        try {
            startActivity(
                Intent(this, MainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)
                    .putExtra(MainActivity.EXTRA_OPEN_GUIDE, true),
            )
        } catch (e: Exception) {
            Log.w(TAG, "can't open the programme guide", e)
        }
    }

    private fun onHomeKey(event: KeyEvent): Boolean {
        if (!redirectEnabled(this)) return false
        when (event.action) {
            KeyEvent.ACTION_DOWN -> if (!homeKeyDown) {
                homeKeyDown = true
                homeLongPressed = false
                handler.postDelayed(homeLongPress, ViewConfiguration.getLongPressTimeout().toLong())
            } else if (event.repeatCount > 0 && !homeLongPressed) {
                // Synthetic long press (input keyevent --longpress).
                handler.removeCallbacks(homeLongPress)
                homeLongPress.run()
            }
            KeyEvent.ACTION_UP -> {
                handler.removeCallbacks(homeLongPress)
                if (homeKeyDown && !homeLongPressed) {
                    deviceSettingsOpen = false
                    lastRedirectAt = SystemClock.elapsedRealtime()
                    Log.i(TAG, "home key -> Home System")
                    openHomeSystem()
                }
                homeKeyDown = false
            }
        }
        return true
    }

    /**
     * What a long Home press opens on the device: Amazon's quick menu on Fire
     * TV, the side panel (dashboard: inputs, settings, profiles) on Google TV
     * - Android TV's system UI opens it for the notifications action. Failing
     * both, the device's home screen.
     */
    private fun onHomeLongPress() {
        try {
            if (IS_FIRE_TV) {
                Log.i(TAG, "home key long press -> quick menu")
                startActivity(Intent(ACTION_FIRE_TV_QUICK_MENU).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                return
            }
            Log.i(TAG, "home key long press -> side panel")
            if (performGlobalAction(GLOBAL_ACTION_NOTIFICATIONS)) return
        } catch (e: Exception) {
            Log.w(TAG, "no quick menu / side panel", e)
        }
        Log.i(TAG, "home key long press -> device home screen")
        lastRedirectAt = SystemClock.elapsedRealtime() + 3000 // let it stay
        performGlobalAction(GLOBAL_ACTION_HOME)
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent) {
        if (event.eventType != AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) return
        val pkg = event.packageName?.toString() ?: return
        if (pkg !in homePackages) {
            // Not Home System itself: it can show for a moment and the home screen come back
            // without a window change of its own (MainActivity.resumed tells instead).
            if (pkg != "android" && pkg != "com.android.systemui" && pkg != packageName) homeInFront = false
            // Some other app is in front: the device's settings, opened from
            // Home System, are left again.
            if (!pkg.contains("settings") && pkg != "android" && pkg != "com.android.systemui") {
                deviceSettingsOpen = false
            }
            return
        }
        if (deviceSettingsOpen || !redirectEnabled(this)) return
        // The launcher's own other screens are no home screen - on Fire TV
        // the settings are an activity of Amazon's launcher. Window changes
        // that aren't an activity (dialogs, views) count as the activity
        // that was last in front.
        val cls = event.className?.toString().orEmpty()
        if (cls in activitiesOf(pkg)) launcherShowsOtherScreen = cls !in homeActivities
        homeInFront = !launcherShowsOtherScreen
        if (launcherShowsOtherScreen) return
        val now = SystemClock.elapsedRealtime()
        // One home screen shows as several window changes - but if it's still in front a bit
        // later, Home System comes again (see recheckHome).
        if (now - lastRedirectAt < 1500) {
            recheckSoon()
            return
        }
        lastRedirectAt = now
        Log.i(TAG, "home screen ($pkg, ${event.className}) -> Home System")
        openHomeSystem()
        recheckSoon()
    }

    private fun openHomeSystem() {
        try {
            startActivity(
                Intent(this, MainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)
                    .putExtra(MainActivity.EXTRA_SHOW_LAUNCHER, true),
            )
        } catch (e: Exception) {
            Log.w(TAG, "can't start Home System", e)
        }
    }

    override fun onInterrupt() = Unit

    /** A lock screen without PIN/password is showing - one a swipe takes away. */
    private fun keyguardSwipeable(): Boolean {
        val keyguard = getSystemService(android.app.KeyguardManager::class.java) ?: return false
        return keyguard.isKeyguardLocked && !keyguard.isDeviceSecure
    }

    /**
     * The Haussteuerung: after the display came back on (MotionService.wake),
     * a lock screen without PIN/password is swiped up like with a finger -
     * a secure one stays. [ended] once the swipe is over. False if there was
     * none or it can't.
     */
    private fun swipeAwayLockScreen(ended: () -> Unit): Boolean {
        if (!keyguardSwipeable()) return false
        val metrics = resources.displayMetrics
        val x = metrics.widthPixels / 2f
        val path = android.graphics.Path().apply {
            moveTo(x, metrics.heightPixels * 0.92f)
            lineTo(x, metrics.heightPixels * 0.35f)
        }
        val gesture = android.accessibilityservice.GestureDescription.Builder()
            .addStroke(android.accessibilityservice.GestureDescription.StrokeDescription(path, 0, 120))
            .build()
        val callback = object : GestureResultCallback() {
            override fun onCompleted(gestureDescription: android.accessibilityservice.GestureDescription?) = ended()
            override fun onCancelled(gestureDescription: android.accessibilityservice.GestureDescription?) = ended()
        }
        return dispatchGesture(gesture, callback, handler)
    }

    /**
     * Android lets go of the service. Switched off in the accessibility settings (no longer
     * listed there): it stays off - ensureRunning leaves it be. Not when Home System switches
     * it off and on itself (restart). A force stop or an update kills the process first, this
     * isn't called then - and ensureRunning brings it back.
     */
    override fun onUnbind(intent: Intent?): Boolean {
        try {
            if (SystemClock.elapsedRealtime() > selfToggleUntil && !isEnabled(this)) {
                prefs(this).edit().putBoolean(KEY_WANTED, false).apply()
                Log.i(TAG, "switched off in the settings - stays off")
            }
        } catch (e: Exception) {
            Log.w(TAG, "onUnbind", e)
        }
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        try {
            unregisterReceiver(screenOn)
        } catch (_: Exception) {
        }
        handler.removeCallbacks(unlockTry)
        handler.removeCallbacks(unlockGiveUp)
        unlocking = false
        handler.removeCallbacks(recheckHome)
        if (instance === this) instance = null
        super.onDestroy()
    }

    private fun activitiesOf(pkg: String): Set<String> = launcherActivities.getOrPut(pkg) {
        try {
            packageManager.getPackageInfo(pkg, PackageManager.GET_ACTIVITIES).activities
                ?.map { it.name }?.toSet().orEmpty()
        } catch (e: Exception) {
            emptySet()
        }
    }

    /**
     * Every HOME activity, e.g. com.amazon.tv.launcher.ui.HomeActivity_vNext
     * - for an activity-alias also the activity behind it, the one whose
     * window shows up.
     */
    private fun findHomeActivities(): Set<String> =
        packageManager.queryIntentActivities(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME), 0)
            .flatMap { listOfNotNull(it.activityInfo.name, it.activityInfo.targetActivity) }.toSet()

    /**
     * The system's home screen: whatever the HOME intent resolves to, plus
     * the known stock launchers. Not every app with a HOME activity - the
     * TV settings and the setup wizard have one too (a boot fallback), and
     * opening the settings must not bounce back to Home System.
     */
    private fun findHomePackages(): Set<String> {
        val home = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME)
        val found = KNOWN_LAUNCHERS.toMutableSet()
        packageManager.resolveActivity(home, PackageManager.MATCH_DEFAULT_ONLY)?.activityInfo?.packageName?.let {
            if (it != "android" && !it.contains("settings") && !it.contains("setup")) found += it
        }
        found -= packageName
        return found
    }

    companion object {
        const val TAG = "HomeButtonService"

        /** The connected service - the Haussteuerung switches the display off through it (MotionService). */
        @Volatile
        var instance: HomeButtonService? = null
            private set

        /** Fire TV: Amazon's quick menu on a long Home press, no second redirect (see recheckHome). */
        private val IS_FIRE_TV = Build.MANUFACTURER.equals("Amazon", ignoreCase = true)
        private const val ACTION_FIRE_TV_QUICK_MENU = "com.amazon.device.settings.action.SHOW_HUD"

        /**
         * Swiping the lock screen away (unlockSoon): the first swipe this long after the display
         * came on (before, Fire OS ignored it), then after each swipe this long for the lock
         * screen to go, at most this many swipes, all of it given up after [UNLOCK_MAX_MS].
         */
        private const val UNLOCK_FIRST_DELAY_MS = 400L
        private const val UNLOCK_SETTLE_MS = 700L
        private const val UNLOCK_TRIES = 4
        private const val UNLOCK_MAX_MS = 6_000L

        /**
         * Home System opened the device's settings. On Fire TV they are a page
         * of Amazon's home screen (android.settings.SETTINGS lands in
         * HomeActivity_vNext) - not sent back to Home System until another app
         * comes to the front or Home is pressed.
         */
        @Volatile
        private var deviceSettingsOpen = false

        fun onDeviceSettingsOpened() {
            deviceSettingsOpen = true
        }
        private val KNOWN_LAUNCHERS = setOf(
            "com.amazon.tv.launcher", // Fire TV
            "com.google.android.apps.tv.launcherx", // Google TV
            "com.google.android.tvlauncher", // Android TV
            "com.google.android.leanbacklauncher", // older Android TV
            "com.mitv.tvhome.atv", // Xiaomi PatchWall
        )
        private const val PREFS = "home_media_launcher"
        private const val KEY_REDIRECT = "home_redirect"
        private const val KEY_WANTED = "service_wanted"

        /** Until then an unbind is Home System's own restart (see onUnbind). */
        @Volatile
        private var selfToggleUntil = 0L

        private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

        fun redirectEnabled(context: Context) = prefs(context).getBoolean(KEY_REDIRECT, true)

        private const val KEY_RELAUNCH_AT = "relaunch_after_update_at"
        private const val RELAUNCH_WINDOW_MS = 120_000L

        /**
         * Just updated (UpdateInstallReceiver): Home System is to come back. Android blocks the
         * receiver's own start (the app is in the background, the service isn't connected yet) -
         * the service starts it once it is ([relaunchIfPending]).
         */
        fun markRelaunchAfterUpdate(context: Context) {
            prefs(context).edit().putLong(KEY_RELAUNCH_AT, System.currentTimeMillis()).apply()
        }

        /** Home System is in front (MainActivity) - nothing left to bring back. */
        fun clearRelaunch(context: Context) {
            if (prefs(context).contains(KEY_RELAUNCH_AT)) prefs(context).edit().remove(KEY_RELAUNCH_AT).apply()
        }

        fun setRedirectEnabled(context: Context, enabled: Boolean) =
            prefs(context).edit().putBoolean(KEY_REDIRECT, enabled).apply()

        /**
         * The Guide key: Android's, and the TCL Google TV's own code for it (4001 -
         * TclPhoneWindowManagerEx starts its TV app's guide with it).
         */
        private val GUIDE_KEYS = setOf(KeyEvent.KEYCODE_GUIDE, 4001)

        /** The Guide key in other apps: Home System's programme guide (the default). */
        const val GUIDE_EPG = "epg"

        /** The Guide key in other apps: nothing happens (Home System still gets it). */
        const val GUIDE_BLOCK = "block"

        /** The Guide key isn't caught at all: the device's own (TCL: its TV app's guide). */
        const val GUIDE_SYSTEM = "system"

        private const val KEY_GUIDE = "guide_key"
        private const val KEY_GUIDE_TV = "guide_tv"

        fun guideKeyMode(context: Context): String =
            prefs(context).getString(KEY_GUIDE, null)?.takeIf { it in setOf(GUIDE_EPG, GUIDE_BLOCK, GUIDE_SYSTEM) } ?: GUIDE_EPG

        fun setGuideKeyMode(context: Context, mode: String) =
            prefs(context).edit().putString(KEY_GUIDE, mode).apply()

        /** TV is switched on in Home System (Dart keeps it up to date) - else other apps keep the Guide key. */
        fun guideTvEnabled(context: Context) = prefs(context).getBoolean(KEY_GUIDE_TV, true)

        fun setGuideTvEnabled(context: Context, enabled: Boolean) {
            if (guideTvEnabled(context) != enabled) prefs(context).edit().putBoolean(KEY_GUIDE_TV, enabled).apply()
        }

        fun canWriteSecureSettings(context: Context): Boolean =
            context.checkSelfPermission(android.Manifest.permission.WRITE_SECURE_SETTINGS) ==
                PackageManager.PERMISSION_GRANTED

        /**
         * Switches the service on by itself - only possible once
         * WRITE_SECURE_SETTINGS was granted over adb.
         */
        fun enable(context: Context): Boolean {
            if (!canWriteSecureSettings(context)) return false
            return try {
                val resolver = context.contentResolver
                val me = ComponentName(context, HomeButtonService::class.java).flattenToString()
                val services = otherServices(context) + me
                Settings.Secure.putString(resolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES, services.joinToString(":"))
                Settings.Secure.putInt(resolver, Settings.Secure.ACCESSIBILITY_ENABLED, 1)
                true
            } catch (e: Exception) {
                Log.w(TAG, "can't enable the service", e)
                false
            }
        }

        /** Connected and working right now (it runs in the app's process). */
        fun isRunning(): Boolean = instance != null

        /**
         * Switches the service off and on again: Android binds it anew. Needed
         * when it is still switched on in the settings but Android doesn't
         * run it - after the app's process died (crash, or killed for
         * memory) Android counts it as crashed and leaves it be; writing the
         * same setting again changes nothing.
         */
        fun restart(context: Context): Boolean {
            if (!canWriteSecureSettings(context)) return false
            return try {
                val resolver = context.contentResolver
                val me = ComponentName(context, HomeButtonService::class.java).flattenToString()
                val others = otherServices(context)
                selfToggleUntil = SystemClock.elapsedRealtime() + 5_000
                Settings.Secure.putString(resolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES, others.joinToString(":"))
                android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
                    try {
                        Settings.Secure.putString(
                            resolver,
                            Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES,
                            (others + me).joinToString(":"),
                        )
                        Settings.Secure.putInt(resolver, Settings.Secure.ACCESSIBILITY_ENABLED, 1)
                    } catch (e: Exception) {
                        Log.w(TAG, "can't switch the service back on", e)
                    }
                }, 700)
                true
            } catch (e: Exception) {
                Log.w(TAG, "can't restart the service", e)
                false
            }
        }

        /** On: switched on and not running - restart. Off: switch on. */
        private fun bringBack(context: Context): Boolean =
            if (isEnabled(context)) restart(context) else enable(context)

        private var checksPosted = false

        /**
         * Keeps the Home key working (each time the app's process starts - see
         * StartupHook - and each time the app opens or comes back):
         * - after an update or a force stop (by hand, or a TV's memory
         *   cleaner) Android drops the service from the settings - switched
         *   back on;
         * - after the app's process died Android leaves it switched on but
         *   doesn't run it - restarted.
         * A service the user switched off in the settings stays off (onUnbind).
         */
        fun ensureRunning(context: Context) {
            val app = context.applicationContext
            if (checksPosted) return
            checksPosted = true
            val main = android.os.Handler(android.os.Looper.getMainLooper())
            // Give Android a moment to bind it by itself first.
            for (delay in longArrayOf(4_000L, 15_000L, 40_000L)) {
                main.postDelayed({
                    try {
                        if (isRunning() || !canWriteSecureSettings(app)) return@postDelayed
                        if (!prefs(app).getBoolean(KEY_WANTED, false)) return@postDelayed
                        val how = if (isEnabled(app)) {
                            "on but not running - restarting it"
                        } else {
                            "dropped by Android (update or force stop) - switching it back on"
                        }
                        Log.i(TAG, "$how: ${bringBack(app)}")
                    } catch (e: Exception) {
                        Log.w(TAG, "ensureRunning", e)
                    }
                }, delay)
            }
            main.postDelayed({ checksPosted = false }, 41_000L)
        }

        private fun enabledServices(context: Context): List<String> =
            Settings.Secure.getString(context.contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES)
                .orEmpty().split(':').filter { it.isNotBlank() }

        /** This service's entry, in the long or the short form (".HomeButtonService"). */
        private fun isMe(context: Context, entry: String): Boolean =
            ComponentName.unflattenFromString(entry.trim()) == ComponentName(context, HomeButtonService::class.java)

        /** The other accessibility services - never dropped when the setting is written. */
        private fun otherServices(context: Context): List<String> =
            enabledServices(context).filter { !isMe(context, it) }

        fun isEnabled(context: Context): Boolean = enabledServices(context).any { isMe(context, it) }
    }
}
