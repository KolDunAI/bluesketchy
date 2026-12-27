package com.bluesketch.bluesketch

import android.os.Build
import android.util.DisplayMetrics
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    // Канал размера экрана для калибровки (BlueSketch 0.28).
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "bluesketch/display")
            .setMethodCallHandler { call, result ->
                if (call.method != "metrics") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val dm = DisplayMetrics()
                val display = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) this.display else @Suppress("DEPRECATION") windowManager.defaultDisplay
                @Suppress("DEPRECATION")
                display?.getRealMetrics(dm)
                result.success(
                    mapOf(
                        "xdpi" to dm.xdpi.toDouble(),
                        "ydpi" to dm.ydpi.toDouble(),
                        "displayId" to (display?.displayId ?: 0),
                        "widthPx" to dm.widthPixels,
                        "heightPx" to dm.heightPixels,
                    )
                )
            }
    }
}
