package io.github.qalvinahmad.hub_diagnostics_demo

import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "hub_diagnostics_demo")
            .setMethodCallHandler { call, result ->
                // Posted, because Flutter catches exceptions thrown in here.
                val main = Handler(Looper.getMainLooper())
                when (call.method) {
                    "crash" -> main.post { throw IllegalStateException("Crash on purpose") }
                    "freeze" -> main.post { Thread.sleep(20_000) }
                    else -> return@setMethodCallHandler result.notImplemented()
                }
                result.success(null)
            }
    }
}
