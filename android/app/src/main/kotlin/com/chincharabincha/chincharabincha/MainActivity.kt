package com.chincharabincha.chincharabincha

import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine

// AudioServiceActivity provides the shared FlutterEngine that audio_service
// caches so it can be reused by the MediaBrowserService.
class MainActivity : AudioServiceActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        YtDlpBridgeRegistry.attachIfNeeded(applicationContext, flutterEngine)
    }
}
