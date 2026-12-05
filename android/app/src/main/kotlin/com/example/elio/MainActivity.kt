package com.example.elio

import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var companion: CompanionMediaBridge? = null
    private var mediaStoreTrash: MediaStoreTrashBridge? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        companion = CompanionMediaBridge(this, flutterEngine.dartExecutor.binaryMessenger)
        mediaStoreTrash = MediaStoreTrashBridge(this, flutterEngine.dartExecutor.binaryMessenger)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        companion?.onPermissions(requestCode)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        mediaStoreTrash?.onActivityResult(requestCode, resultCode, data)
    }

    override fun onDestroy() {
        companion?.close()
        mediaStoreTrash?.close()
        super.onDestroy()
    }
}
