package android.os;
import java.util.concurrent.ScheduledThreadPoolExecutor;
public final class Looper {
    public static final Looper MAIN = new Looper("host-android-main");
    final ScheduledThreadPoolExecutor executor;
    Looper(String name) {
        executor = new ScheduledThreadPoolExecutor(1, task -> { Thread thread = new Thread(task, name); thread.setDaemon(true); return thread; });
        executor.setRemoveOnCancelPolicy(true);
        executor.setExecuteExistingDelayedTasksAfterShutdownPolicy(false);
    }
}
