import com.pocketagent.pocket_agent.FocusResourcePolicy;

public final class FocusResourcePolicyCheck {
    static void check(String name, boolean interactive, boolean locked, boolean saving,
                      int battery, int thermal, String mode, long interval, int expected) {
        var budget = FocusResourcePolicy.INSTANCE.evaluate(interactive, locked, saving, battery, thermal);
        if (!budget.getMode().equals(mode) || budget.getIntervalMs() != interval ||
                budget.getBlocked() != (interval == 0) ||
                (!mode.equals("standard") && budget.getReason().isBlank())) {
            throw new AssertionError(name + " unexpected policy " + budget);
        }
        int count = 0;
        long previous = 0;
        // A continuously available synthetic source for ten virtual minutes.
        for (long now = 1; now <= 600000; ++now) {
            if (!budget.due(now, previous)) continue;
            if (previous != 0 && now - previous < interval) throw new AssertionError("too fast");
            previous = now;
            ++count;
        }
        if (count != expected) throw new AssertionError(name + " got " + count);
        System.out.printf("%s policy=%s minIntervalMs=%d allowedFramesIn600VirtualSeconds=%d PASS%n",
                name, mode, interval, count);
    }
    public static void main(String[] args) {
        check("standard", true, false, false, 21, 1, "standard", 2200, 273);
        check("unknownCharge", true, false, false, Integer.MIN_VALUE, 0, "standard", 2200, 273);
        check("low", true, false, false, 20, 0, "saving", 5000, 120);
        check("systemSaver", true, false, true, 98, 0, "saving", 5000, 120);
        check("warm", true, false, true, 19, 2, "saving", 8500, 71);
        check("severe", true, false, false, 92, 3, "safe", 0, 0);
        check("critical", true, false, false, 92, 5, "safe", 0, 0);
        check("screenOff", false, false, false, 50, 0, "safe", 0, 0);
        check("locked", true, true, false, 50, 0, "safe", 0, 0);
    }
}
