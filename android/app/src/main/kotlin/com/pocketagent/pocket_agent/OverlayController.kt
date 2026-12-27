package com.pocketagent.pocket_agent

import android.content.Context
import android.provider.Settings

/** Compatibility entry points. Task UI is owned by the Android notification service. */
object OverlayController {
    fun canDraw(context: Context) = Settings.canDrawOverlays(context)
    fun hide(context: Context) = HyperIsland.cancel(context)
    fun showPreview(context: Context, mode: String) {
        Thread { HyperIsland.previewNative(context.applicationContext,mode) }.start()
    }
    fun showResult(context: Context,text:String,phase:String,title:String?) {
        HyperIsland.result(context.applicationContext,text,phase)
    }
}
