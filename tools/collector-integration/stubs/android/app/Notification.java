package android.app;
import android.content.Context;
public final class Notification {
    public static final class Builder {
        public Builder(Context context) { }
        public Builder(Context context, String channel) { }
        public Builder setContentTitle(String value) { return this; }
        public Builder setContentText(String value) { return this; }
        public Builder setSmallIcon(int value) { return this; }
        public Builder setOngoing(boolean value) { return this; }
        public Notification build() { return new Notification(); }
    }
}
