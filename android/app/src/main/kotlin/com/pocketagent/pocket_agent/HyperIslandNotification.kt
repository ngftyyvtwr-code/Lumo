package com.pocketagent.pocket_agent

import android.app.Notification
import android.content.Context
import android.graphics.drawable.Icon
import android.os.Bundle
import org.json.JSONObject

/** Adds Xiaomi's documented HyperIsland extras to a native Android notification. */
internal object HyperIslandNotification {
    private const val APP_PICTURE = "miui.focus.pic_app"

    fun attach(
        context: Context,
        notification: Notification,
        frontTitle: String,
        title: String,
        content: String,
        islandTimeoutSeconds: Int,
    ) {
        if (!HyperIsland.enabled(context)) return
        val picInfo = JSONObject().put("type", 1).put("pic", APP_PICTURE)
        val textInfo = JSONObject()
            .put("frontTitle", frontTitle)
            .put("title", title)
            .put("content", content)
            .put("useHighLight", false)
        val bigIslandArea = JSONObject().put(
            "imageTextInfoLeft",
            JSONObject()
                .put("type", 1)
                .put("picInfo", picInfo)
                .put("textInfo", textInfo),
        )
        val island = JSONObject()
            .put("islandProperty", 1)
            .put("islandTimeout", islandTimeoutSeconds)
            .put("bigIslandArea", bigIslandArea)
            .put("smallIslandArea", JSONObject().put("picInfo", picInfo))
        val paramV2 = JSONObject()
            .put("protocol", 1)
            .put("business", "pocket_agent_task")
            .put("reopen", "reopen")
            .put("ticker", title.take(12))
            .put("islandFirstFloat", true)
            .put("enableFloat", false)
            .put("updatable", true)
            .put("timeout", 720)
            .put("filterWhenNoPermission", false)
            .put("param_island", island)
            .put(
                "baseInfo",
                JSONObject()
                    .put("title", "$frontTitle · $title")
                    .put("content", content)
                    .put("type", 2),
            )

        notification.extras.putString(
            "miui.focus.param",
            JSONObject().put("param_v2", paramV2).toString(),
        )
        notification.extras.putBundle(
            "miui.focus.pics",
            Bundle().apply {
                putParcelable(APP_PICTURE, Icon.createWithResource(context, R.drawable.ic_stat_pocket))
            },
        )
    }
}
