package android.app;
import android.content.Context;
import android.content.Intent;
import android.os.IBinder;
public class Service extends Context {
    public static final int START_STICKY = 1, START_NOT_STICKY = 2;
    public volatile boolean stopRequested;
    public void onCreate() { }
    public int onStartCommand(Intent intent, int flags, int startId) { return START_NOT_STICKY; }
    public void onDestroy() { }
    public IBinder onBind(Intent intent) { return null; }
    public void startForeground(int id, Notification notification) { }
    public void stopForeground(boolean remove) { }
    public void stopSelf(int startId) { stopRequested = true; }
}
