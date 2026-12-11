package android.content;

/** Only the two Android Context calls used by the unchanged production constructor. */
public abstract class Context {
    public Context getApplicationContext() { return this; }
    public abstract Object getSystemService(String name);
}
