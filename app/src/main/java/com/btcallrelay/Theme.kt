package com.btcallrelay

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.graphics.drawable.ShapeDrawable
import android.graphics.drawable.shapes.OvalShape
import android.view.View
import android.widget.ImageView

/** One UI–style colours, light and dark. */
class Pal(ctx: Context) {
    val dark = Ui.isDark(ctx)
    val bg = if (dark) 0xFF000000.toInt() else 0xFFF3F3F5.toInt()
    val keypadBg = if (dark) 0xFF000000.toInt() else 0xFFFCFCFC.toInt()
    val card = if (dark) 0xFF1B1B1D.toInt() else 0xFFFFFFFF.toInt()
    val text = if (dark) 0xFFF4F4F4.toInt() else 0xFF0F0F0F.toInt()
    val sub = if (dark) 0xFF9C9C9F.toInt() else 0xFF767679.toInt()
    val divider = if (dark) 0xFF2B2B2E.toInt() else 0xFFE7E7EA.toInt()
    val navBg = if (dark) 0xFF232325.toInt() else 0xFFFFFFFF.toInt()
    val navSel = if (dark) 0xFF3A3A3D.toInt() else 0xFFE4E4E6.toInt()
    val roundBtn = if (dark) 0xFF2A2A2D.toInt() else 0xFFEDEDF0.toInt()
    val ripple = if (dark) 0x33FFFFFF else 0x22000000
    val green = 0xFF14A85B.toInt()
    val greenSwipe = 0xFF4BBE81.toInt()
    val blue = 0xFF33A0F0.toInt()
    val blueSwipe = 0xFF66B9F5.toInt()
    val red = 0xFFE5383B.toInt()
    val pasteA = if (dark) 0xFF1E2A3A.toInt() else 0xFFDDE9FF.toInt()
    val pasteB = if (dark) 0xFF183232.toInt() else 0xFFE3F8F4.toInt()

    /** Soft gradients for contact tiles and avatars, picked by name. */
    private val tiles = listOf(
        0xFF8FD694 to 0xFFA8E08F, 0xFF5FC9C6 to 0xFF7FD6C2, 0xFFF0907F to 0xFFF4A98E,
        0xFF5AB7E8 to 0xFF7CCFE0, 0xFFF08FB0 to 0xFFD58BD8, 0xFF9AA5F5 to 0xFFB7A0F0,
        0xFFFFB648 to 0xFFFFC56B, 0xFF8C9CE0 to 0xFF7E8FD6,
    )

    fun tile(key: String): Pair<Int, Int> =
        tiles[(key.lowercase().hashCode() and 0x7fffffff) % tiles.size].let { it.first.toInt() to it.second.toInt() }

    fun gradient(key: String, radius: Float) = GradientDrawable(GradientDrawable.Orientation.TL_BR,
        tile(key).let { intArrayOf(it.first, it.second) }).apply { cornerRadius = radius }

    fun rounded(color: Int, radius: Float) = GradientDrawable().apply { setColor(color); cornerRadius = radius }

    fun circle(color: Int) = GradientDrawable().apply { shape = GradientDrawable.OVAL; setColor(color) }

    /** Ripple clipped to [shape] (or borderless when null). */
    fun ripple(shape: android.graphics.drawable.Drawable?) =
        RippleDrawable(ColorStateList.valueOf(ripple), shape, shape ?: null)

    fun circleRipple() = RippleDrawable(ColorStateList.valueOf(ripple), null, ShapeDrawable(OvalShape()))
}

fun ImageView.tint(color: Int) { imageTintList = ColorStateList.valueOf(color) }

fun View.dp(v: Int) = (v * resources.displayMetrics.density).toInt()

/** Four slim rounded bars, like the ones in the status bar; bars without signal stay faint. */
class SignalBars(ctx: Context, private val pal: Pal, private val bars: Int) : View(ctx) {
    private val paint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG)
    private val u = resources.displayMetrics.density

    override fun onMeasure(w: Int, h: Int) = setMeasuredDimension((4 * 3 * u + 3 * 2.5f * u).toInt() + 1, (14 * u).toInt())

    override fun onDraw(c: android.graphics.Canvas) {
        for (i in 0 until 4) {
            paint.color = if (i < bars) pal.text else (pal.sub and 0xFFFFFF) or 0x55000000
            val x = i * 5.5f * u
            val tall = (5 + 3 * i) * u
            c.drawRoundRect(x, height - tall, x + 3 * u, height.toFloat(), 1.5f * u, 1.5f * u, paint)
        }
    }
}

/** Small battery outline filled to [level] percent. */
class BatteryIcon(ctx: Context, private val pal: Pal, private val level: Int, private val charging: Boolean) : View(ctx) {
    private val paint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG)
    private val u = resources.displayMetrics.density

    override fun onMeasure(w: Int, h: Int) = setMeasuredDimension((25 * u).toInt(), (12 * u).toInt())

    override fun onDraw(c: android.graphics.Canvas) {
        paint.style = android.graphics.Paint.Style.STROKE
        paint.strokeWidth = 1.2f * u
        paint.color = pal.sub
        c.drawRoundRect(0.6f * u, 0.6f * u, 21.4f * u, 11.4f * u, 3.5f * u, 3.5f * u, paint)
        paint.style = android.graphics.Paint.Style.FILL
        c.drawRoundRect(22.6f * u, 4 * u, 24.2f * u, 8 * u, 0.8f * u, 0.8f * u, paint)
        paint.color = when { charging -> pal.green; level <= 15 -> pal.red; else -> pal.text }
        c.drawRoundRect(2.4f * u, 2.4f * u, (2.4f + 17.2f * level.coerceIn(4, 100) / 100f) * u, 9.6f * u, 1.8f * u, 1.8f * u, paint)
    }
}

/** Fills [row] with the SIM phone's battery and the signal of each SIM; leaves it empty if unknown. */
fun fillPhoneStatus(row: android.widget.LinearLayout, pal: Pal, prefs: Prefs) {
    row.removeAllViews()
    fun add(label: String, icon: View, iconFirst: Boolean) {
        val text = android.widget.TextView(row.context).apply {
            text = label
            setTextColor(pal.text)
            setTextSize(android.util.TypedValue.COMPLEX_UNIT_SP, 15f)
        }
        val wrap = android.widget.LinearLayout.LayoutParams.WRAP_CONTENT
        (if (iconFirst) listOf(icon, text) else listOf(text, icon)).forEachIndexed { i, v ->
            row.addView(v, android.widget.LinearLayout.LayoutParams(wrap, wrap).apply {
                leftMargin = if (i == 1) row.dp(7) else if (row.childCount > 0) row.dp(22) else 0
            })
        }
    }
    if (RelayState.battery >= 0)
        add("${RelayState.battery}%", BatteryIcon(row.context, pal, RelayState.battery, RelayState.charging).apply {
            contentDescription = if (RelayState.charging) "Battery, charging" else "Battery"
        }, true)
    for ((slot, bars, _) in RelayState.signals)
        add(prefs.simName(slot), SignalBars(row.context, pal, bars).apply { contentDescription = "Signal $bars of 4" }, false)
}

fun initialOf(name: String): String =
    name.trim().firstOrNull { it.isLetterOrDigit() }?.uppercaseChar()?.toString() ?: "#"

