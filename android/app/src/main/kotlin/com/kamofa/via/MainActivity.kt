package com.kamofa.via

import com.kamofa.via_native.UploadService
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        Fcm.attach(this, flutterEngine)
    }

    // Finishing would end the upload.
    override fun popSystemNavigator(): Boolean = UploadService.isUploading(this) && moveTaskToBack(true)
}
