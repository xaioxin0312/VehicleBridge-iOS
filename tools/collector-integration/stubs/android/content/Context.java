package android.content;

import android.app.NotificationManager;
import android.os.Looper;

/** Host dependencies only; the production collector/worker and transports are not replaced. */
public class Context {
    public static final int MODE_PRIVATE = 0;
    public static final String NOTIFICATION_SERVICE = "notification";
    public static SharedPreferences testPreferences;
    public static Object testAutoService;
    public Context getApplicationContext() { return this; }
    public SharedPreferences getSharedPreferences(String name, int mode) { return testPreferences; }
    public Object getSystemService(String name) {
        return "auto".equals(name) ? testAutoService : new NotificationManager();
    }
    public Looper getMainLooper() { return Looper.MAIN; }
}
