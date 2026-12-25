package com.uzakbaglanti.uzak_baglanti

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.graphics.Path
import android.graphics.Point
import android.hardware.display.DisplayManager
import android.os.Bundle
import android.os.SystemClock
import android.view.Display
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo

/**
 * Uzaktan dokunma ve yazma. Kullanıcı bunu Ayarlar > Erişilebilirlik'ten kendisi açar.
 * Komutlar yalnızca onaylanmış bir oturumdan gelir.
 */
class ControlService : AccessibilityService() {
    companion object {
        var instance: ControlService? = null
    }

    private var path: Path? = null
    private var pressedAt = 0L

    override fun onServiceConnected() {
        instance = this
    }

    override fun onDestroy() {
        instance = null
        super.onDestroy()
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {}

    override fun onInterrupt() {}

    @Suppress("DEPRECATION")
    private fun screenSize(): Point {
        val point = Point()
        getSystemService(DisplayManager::class.java).getDisplay(Display.DEFAULT_DISPLAY).getRealSize(point)
        return point
    }

    private fun pointOf(event: Map<String, Any?>): Pair<Float, Float> {
        val size = screenSize()
        val x = (event["x"] as Number).toFloat().coerceIn(0f, 1f) * (size.x - 1)
        val y = (event["y"] as Number).toFloat().coerceIn(0f, 1f) * (size.y - 1)
        return x to y
    }

    private fun gesture(path: Path, duration: Long) {
        val stroke = GestureDescription.StrokeDescription(path, 0, duration.coerceIn(1, 5000))
        dispatchGesture(GestureDescription.Builder().addStroke(stroke).build(), null, null)
    }

    fun handle(event: Map<String, Any?>) {
        when (event["k"]) {
            "down" -> {
                val (x, y) = pointOf(event)
                path = Path().apply { moveTo(x, y) }
                pressedAt = SystemClock.uptimeMillis()
            }
            "move" -> path?.let {
                val (x, y) = pointOf(event)
                it.lineTo(x, y)
            }
            "up" -> path?.let {
                // Sağ tık = uzun basma.
                val held = SystemClock.uptimeMillis() - pressedAt
                gesture(it, if ((event["b"] as Number).toInt() == 1) 700 else held)
                path = null
            }
            "scroll" -> {
                val size = screenSize()
                val down = (event["dy"] as Number).toFloat() > 0
                val x = size.x / 2f
                gesture(Path().apply {
                    moveTo(x, size.y * if (down) 0.7f else 0.3f)
                    lineTo(x, size.y * if (down) 0.3f else 0.7f)
                }, 200)
            }
            "global" -> performGlobalAction(
                when (event["a"]) {
                    "back" -> GLOBAL_ACTION_BACK
                    "home" -> GLOBAL_ACTION_HOME
                    else -> GLOBAL_ACTION_RECENTS
                }
            )
            "text" -> edit { it + event["s"] as String }
            "key" -> if (event["down"] == true) {
                when ((event["vk"] as Number).toInt()) {
                    0x08 -> edit { it.dropLast(1) }
                    0x0D -> edit { it + "\n" }
                    0x20 -> edit { "$it " }
                    0x1B -> performGlobalAction(GLOBAL_ACTION_BACK)
                }
            }
        }
    }

    /** Odaktaki yazı alanının sonunu değiştirir. */
    private fun edit(change: (String) -> String) {
        val node = rootInActiveWindow?.findFocus(AccessibilityNodeInfo.FOCUS_INPUT) ?: return
        if (node.isPassword) return // parola alanının içeriği okunamaz, bozmayalım
        val current = if (node.isShowingHintText) "" else node.text?.toString() ?: ""
        node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, Bundle().apply {
            putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, change(current))
        })
    }
}
