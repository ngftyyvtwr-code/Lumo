package com.pocketagent.pocket_agent

/** A pure, testable budget for both screenshot sources. Thermal values follow PowerManager. */
internal object FocusResourcePolicy {
    const val STANDARD_MS = 2_200L
    const val IDLE_MS = 5_000L
    data class Budget(val mode: String, val intervalMs: Long, val reason: String = "") {
        val blocked get() = intervalMs == 0L

        fun due(now: Long, previous: Long): Boolean =
            !blocked && (previous == 0L || now - previous >= intervalMs)
    }

    fun evaluate(interactive: Boolean, locked: Boolean, powerSave: Boolean,
                 battery: Int, thermal: Int): Budget = when {
        !interactive || locked -> Budget("safe", 0L, "屏幕已关闭或锁定，请解锁后手动继续")
        thermal >= 3 -> Budget("safe", 0L, "设备温度过高，请降温后手动继续")
        thermal == 2 -> Budget("saving", 8_500L, "设备温度升高")
        powerSave -> Budget("saving", 5_000L, "系统省电模式")
        battery in 0..20 -> Budget("saving", 5_000L, "电量偏低")
        else -> Budget("standard", STANDARD_MS)
    }
}
