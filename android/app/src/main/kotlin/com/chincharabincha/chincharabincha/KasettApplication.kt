package com.chincharabincha.chincharabincha

import android.app.Application
import android.content.Context
import com.ryanheise.audioservice.AudioServicePlugin
import io.flutter.embedding.engine.FlutterEngine
import java.util.IdentityHashMap

/**
 * Ensures [YtDlpBridge] is attached at most once per [FlutterEngine] instance,
 * and clears the entry when the engine is destroyed so recreated engines
 * re-attach cleanly without retaining destroyed instances.
 */
object YtDlpBridgeRegistry {
    private val bridges = IdentityHashMap<FlutterEngine, YtDlpBridge>()

    @Synchronized
    fun attachIfNeeded(appContext: Context, engine: FlutterEngine): YtDlpBridge {
        bridges[engine]?.let { return it }

        val context = appContext.applicationContext ?: appContext
        val bridge = YtDlpBridge(context, engine.dartExecutor.binaryMessenger)
        bridge.startEagerInit()
        bridges[engine] = bridge

        engine.addEngineLifecycleListener(object : FlutterEngine.EngineLifecycleListener {
            override fun onPreEngineRestart() = Unit

            override fun onEngineWillDestroy() {
                synchronized(this@YtDlpBridgeRegistry) {
                    bridges.remove(engine)
                }
            }
        })

        return bridge
    }
}

/**
 * Pre-warms the shared audio_service [FlutterEngine] and attaches [YtDlpBridge]
 * on process start so headless entry points (such as Android Auto cold-starting
 * AudioService without MainActivity) have the yt-dlp channels registered.
 */
class KasettApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        val engine = AudioServicePlugin.getFlutterEngine(this)
        YtDlpBridgeRegistry.attachIfNeeded(applicationContext, engine)
    }
}
