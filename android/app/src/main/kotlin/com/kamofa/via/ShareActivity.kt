package com.kamofa.via

import android.content.Intent
import android.widget.Toast
import com.kamofa.via_native.UploadService
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterActivityLaunchConfigs.BackgroundMode
import io.flutter.embedding.engine.FlutterEngine

/** Receives shares and shows the device picker (`shareMain` in Dart) over the sharing app. */
class ShareActivity : FlutterActivity() {
    override fun getDartEntrypointFunctionName(): String = "shareMain"

    override fun getBackgroundMode(): BackgroundMode = BackgroundMode.transparent

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        Fcm.attach(this, flutterEngine)
    }

    // Finishing would end the upload.
    override fun popSystemNavigator(): Boolean = UploadService.isUploading(this) && moveTaskToBack(true)

    // singleTask: a second share while the popup is open replaces the first one, unless that
    // would end its upload.
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (UploadService.isUploading(this)) {
            // Tapping the upload's notification ends up here too, without an action.
            if (intent.action != null) {
                Toast.makeText(this, "Still sending. Share again when it's done.", Toast.LENGTH_LONG).show()
            }
            return
        }
        setIntent(intent)
        recreate()
    }
}
