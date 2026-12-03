// SPDX-FileCopyrightText: 2019-2021 Vishesh Handa <me@vhanda.in>
//
// SPDX-License-Identifier: AGPL-3.0-or-later

package io.gitjournal.gitjournal;

import androidx.annotation.NonNull;

import android.appwidget.AppWidgetManager;
import android.content.ComponentName;
import android.os.Build;
import android.provider.Settings;
import android.util.Log;
import android.view.WindowManager;

import java.io.File;
import java.io.IOException;
import java.nio.charset.Charset;
import java.util.Map;

import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.plugin.common.MethodChannel.MethodCallHandler;
import io.flutter.plugin.common.MethodChannel.Result;
import io.flutter.plugins.GeneratedPluginRegistrant;

import io.flutter.embedding.android.FlutterActivity;
import io.flutter.embedding.engine.FlutterEngine;

public class MainActivity extends FlutterActivity {
    private static final String CHANNEL_NAME = "gitjournal.io/git";
    static MethodChannel channel;

    @Override
    public void configureFlutterEngine(@NonNull FlutterEngine flutterEngine) {
        GeneratedPluginRegistrant.registerWith(flutterEngine);
        channel = new MethodChannel(flutterEngine.getDartExecutor().getBinaryMessenger(), CHANNEL_NAME);
        channel.setMethodCallHandler(
                    (call, result) -> {
                        if ("requestPinRepoWidget".equals(call.method)) {
                            requestPinRepoWidget(result);
                        } else {
                            result.notImplemented();
                        }
                }
        );
    }

    private void requestPinRepoWidget(@NonNull Result result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            result.success(false);
            return;
        }

        try {
            AppWidgetManager appWidgetManager = AppWidgetManager.getInstance(this);
            if (appWidgetManager == null || !appWidgetManager.isRequestPinAppWidgetSupported()) {
                result.success(false);
                return;
            }

            ComponentName provider = new ComponentName(this, RepoWidgetProvider.class);
            result.success(appWidgetManager.requestPinAppWidget(provider, null, null));
        } catch (RuntimeException e) {
            result.error("WIDGET_PIN_FAILED", "Failed to request home screen widget", e.toString());
        }
    }

    @Override
    protected void onResume() {
        super.onResume();
    }
}
