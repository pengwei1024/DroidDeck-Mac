package com.apkfuns.droiddeck;

import android.content.Context;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.os.Looper;
import android.os.UserHandle;
import android.util.Base64;
import java.nio.charset.StandardCharsets;
import java.io.PrintWriter;
import java.io.OutputStreamWriter;

public final class AppLabels {
    private static Context getContext(int user) throws Exception {
        Class<?> clazz = Class.forName("android.app.ActivityThread");
        Object thread = clazz.getMethod("systemMain").invoke(null);
        Context context = (Context) clazz.getMethod("getSystemContext").invoke(thread);
        if (user != 0) {
            context = (Context) Context.class.getMethod("createContextAsUser", UserHandle.class, int.class)
                .invoke(context, UserHandle.class.getMethod("of", int.class).invoke(null, user), 0);
        }
        return context;
    }

    @SuppressWarnings("deprecation")
    public static void main(String[] args) {
        try {
            Looper.prepareMainLooper();
            int user = Integer.parseInt(args[0]);
            if (user < 0) throw new IllegalArgumentException();
            PackageManager pm = getContext(user).getPackageManager();
            PrintWriter out = new PrintWriter(new OutputStreamWriter(System.out, StandardCharsets.UTF_8));
            for (ApplicationInfo app : pm.getInstalledApplications(0)) {
                try {
                    CharSequence value = app.loadLabel(pm);
                    if (value == null || value.length() == 0 || value.length() > 1024) continue;
                    String data = Base64.encodeToString(value.toString().getBytes(StandardCharsets.UTF_8), Base64.NO_WRAP);
                    out.println(app.packageName + "\t" + data);
                } catch (RuntimeException ignored) {
                    // A missing, inaccessible or malformed resource should affect only this package.
                }
            }
            out.flush();
            System.exit(0);
        } catch (Exception e) {
            e.printStackTrace();
            System.exit(1);
        }
    }
}
