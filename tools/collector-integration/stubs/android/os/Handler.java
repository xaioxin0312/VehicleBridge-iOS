package android.os;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.TimeUnit;
public final class Handler {
    private final Looper looper;
    private final List<Work> pending = new ArrayList<>();
    private final class Work implements Runnable {
        final Runnable action;
        volatile ScheduledFuture<?> future;
        Work(Runnable action) { this.action = action; }
        @Override public void run() {
            synchronized (pending) { pending.remove(this); }
            action.run();
        }
    }
    public Handler(Looper looper) { this.looper = looper; }
    public boolean post(Runnable action) { return postDelayed(action, 0); }
    public boolean postDelayed(Runnable action, long delay) {
        synchronized (pending) {
            Work work = new Work(action); pending.add(work);
            try { work.future = looper.executor.schedule(work, delay, TimeUnit.MILLISECONDS); return true; }
            catch (RejectedExecutionException error) { pending.remove(work); return false; }
        }
    }
    public void removeCallbacksAndMessages(Object token) {
        synchronized (pending) { for (Work work : pending) work.future.cancel(false); pending.clear(); }
    }
}
