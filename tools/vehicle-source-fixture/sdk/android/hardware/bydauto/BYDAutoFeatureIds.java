package android.hardware.bydauto;

/** Runtime-only OEM SDK fixture. Numbers are deliberately synthetic, never production defaults. */
public final class BYDAutoFeatureIds {
    public static int STATISTIC_ELEC_PERCENTAGE = 0x01110001;
    public static int BODYWORK_WINDOW_LEFT_FRONT_PERCENT = 0x01110002;
    public static int INSTRUMENT_2IN1_LF_TYRE_TEMPERATURE = 0x01220001;
    public static int INSTRUMENT_2IN1_RF_TYRE_TEMPERATURE = 0x01220002;
    public static int INSTRUMENT_2IN1_LB_TYRE_TEMPERATURE = 0x01220003;
    public static int INSTRUMENT_2IN1_RB_TYRE_TEMPERATURE = 0x01220004;
    public static int INSTRUMENT_2IN1_LF_TYRE_PRESSURE = 0x01220005;
    public static int INSTRUMENT_2IN1_RF_TYRE_PRESSURE = 0x01220006;
    public static int INSTRUMENT_2IN1_LB_TYRE_PRESSURE = 0x01220007;
    public static int INSTRUMENT_2IN1_RB_TYRE_PRESSURE = 0x01220008;

    public static final class Ac {
        public static int AC_TEMP_INSIDE = 0x01330001;
        public static int AC_TEMP_OUT = 0x01330002;
    }
}
