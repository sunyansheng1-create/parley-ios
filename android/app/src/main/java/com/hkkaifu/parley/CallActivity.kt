package com.hkkaifu.parley

import android.app.KeyguardManager
import android.content.Context
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * The call screen. It is a separate activity because only an activity declared with showWhenLocked/turnScreenOn in the
 * manifest can be started by the notification's full-screen intent while the phone is locked and the screen is off.
 * (MainActivity must not have those flags: it would expose the whole chat list on the lock screen.)
 */
class CallActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= 27) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        } else {
            @Suppress("DEPRECATION")
            window.addFlags(
                WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON or
                    WindowManager.LayoutParams.FLAG_DISMISS_KEYGUARD
            )
        }
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        runCatching { getSystemService(KeyguardManager::class.java)?.requestDismissKeyguard(this, null) }

        Matrix.scope.launch { Matrix.resumeSync() }
        setContent {
            MaterialTheme(colorScheme = androidx.compose.material3.lightColorScheme(primary = Brand)) {
                val call by Calls.phase.collectAsState()
                // Close when the call is over. The process may have just been started by the push, so the call is
                // not registered yet when we appear: give it time before concluding that there is nothing to show.
                LaunchedEffect(call) {
                    if (call == CallPhase.Idle) {
                        var waited = 0
                        while (Calls.phase.value == CallPhase.Idle && waited < 200) { delay(100); waited++ }
                        if (Calls.phase.value == CallPhase.Idle) finishAndOpenApp()
                    }
                }
                if (call != CallPhase.Idle) CallScreen()
                else androidx.compose.foundation.layout.Box(
                    androidx.compose.ui.Modifier.fillMaxSize(),
                    contentAlignment = androidx.compose.ui.Alignment.Center,
                ) { androidx.compose.material3.Text("来电连接中…") }
            }
        }
    }

    override fun onStart() {
        super.onStart()
        Calls.appVisible = true
    }

    override fun onStop() {
        super.onStop()
        Calls.appVisible = false
    }

    /** Call over: leave the lock-screen task; if the phone is unlocked, show the app. */
    private fun finishAndOpenApp() {
        val locked = getSystemService(KeyguardManager::class.java)?.isKeyguardLocked == true
        if (!locked) {
            runCatching {
                startActivity(
                    android.content.Intent(this, MainActivity::class.java)
                        .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK or android.content.Intent.FLAG_ACTIVITY_SINGLE_TOP)
                )
            }
        }
        finish()
    }
}
