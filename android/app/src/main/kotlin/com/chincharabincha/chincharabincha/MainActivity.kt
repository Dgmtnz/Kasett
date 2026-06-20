package com.chincharabincha.chincharabincha

import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine

// AudioServiceActivity provides the shared FlutterEngine that audio_service
// caches so it can be reused by the MediaBrowserService.
class MainActivity : AudioServiceActivity() {
    private var ytDlpBridge: YtDlpBridge? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val bridge = YtDlpBridge(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        bridge.startEagerInit()
        ytDlpBridge = bridge
    }
}
