#!/usr/bin/env python3
"""Patch the freshly generated android/ host project for the app's features.

Runs after `flutter create` scaffolded android/. Everything here is host config
the app's own README asks for: permissions, notification receivers, the screen
sharing service, the activity flags, backup/cleartext hardening, and core
library desugaring (needed by flutter_local_notifications).
"""
import pathlib
import sys

MANIFEST = pathlib.Path('android/app/src/main/AndroidManifest.xml')

PERMISSIONS = [
    'INTERNET', 'RECORD_AUDIO', 'CAMERA', 'VIBRATE',
    'READ_CONTACTS', 'WRITE_CONTACTS',
    'POST_NOTIFICATIONS', 'SCHEDULE_EXACT_ALARM', 'USE_FULL_SCREEN_INTENT',
    'RECEIVE_BOOT_COMPLETED', 'FOREGROUND_SERVICE',
    'FOREGROUND_SERVICE_MEDIA_PROJECTION', 'FOREGROUND_SERVICE_MICROPHONE',
]

VIEW_INTENT = """        <intent><action android:name="android.intent.action.TTS_SERVICE"/></intent>
        <intent>
            <action android:name="android.intent.action.VIEW"/>
            <data android:scheme="https"/>
        </intent>
        <intent>
            <action android:name="android.intent.action.VIEW"/>
            <data android:scheme="google.navigation"/>
        </intent>
"""

QUERIES_BLOCK = """    <queries>
        <intent><action android:name="android.intent.action.TTS_SERVICE"/></intent>
        <intent>
            <action android:name="android.intent.action.VIEW"/>
            <data android:scheme="https"/>
        </intent>
        <intent>
            <action android:name="android.intent.action.VIEW"/>
            <data android:scheme="google.navigation"/>
        </intent>
    </queries>
"""

COMPONENTS = """        <receiver android:exported="false" android:name="com.dexterous.flutterlocalnotifications.ScheduledNotificationReceiver"/>
        <receiver android:exported="false" android:name="com.dexterous.flutterlocalnotifications.ScheduledNotificationBootReceiver">
            <intent-filter><action android:name="android.intent.action.BOOT_COMPLETED"/></intent-filter>
        </receiver>
        <service android:name=".ScreenService" android:exported="false" android:foregroundServiceType="mediaProjection|microphone"/>
"""


def main() -> int:
    xml = MANIFEST.read_text()

    missing = [p for p in PERMISSIONS if 'android.permission.' + p not in xml]
    if missing:
        block = ''.join('    <uses-permission android:name="android.permission.%s"/>\n' % p for p in missing)
        xml = xml.replace('<application', block + '    <application', 1)

    if 'android.intent.action.VIEW' not in xml:
        if '<queries>' in xml:
            xml = xml.replace('<queries>', '<queries>\n' + VIEW_INTENT, 1)
        else:
            xml = xml.replace('<application', QUERIES_BLOCK + '    <application', 1)

    if 'flutterlocalnotifications.ScheduledNotificationReceiver' not in xml:
        idx = xml.index('<application')
        end = xml.index('>', idx) + 1
        xml = xml[:end] + '\n' + COMPONENTS + xml[end:]

    if 'android:showWhenLocked' not in xml:
        marker = 'android:name=".MainActivity"'
        if marker not in xml:
            sys.exit('FAILED: no .MainActivity element to add the screen flags to')
        xml = xml.replace(
            marker,
            marker + '\n            android:showWhenLocked="true"\n            android:turnScreenOn="true"',
            1,
        )

    if 'android:allowBackup' not in xml:
        xml = xml.replace(
            '<application\n',
            '<application\n        android:allowBackup="false"\n        android:usesCleartextTraffic="false"\n',
            1,
        )

    MANIFEST.write_text(xml)
    print('manifest patched: %d permissions, view intent, receivers, service, activity flags, backup/cleartext' % len(PERMISSIONS))

    gradle = pathlib.Path('android/app/build.gradle.kts')
    if not gradle.exists():
        gradle = pathlib.Path('android/app/build.gradle')
    if not gradle.exists():
        sys.exit('FAILED: no app build.gradle to enable desugaring in')
    g = gradle.read_text()
    kts = gradle.suffix == '.kts'
    if 'isCoreLibraryDesugaringEnabled' not in g and 'coreLibraryDesugaringEnabled' not in g:
        if kts:
            g = g.replace('compileOptions {', 'compileOptions {\n        isCoreLibraryDesugaringEnabled = true', 1)
        else:
            g = g.replace('compileOptions {', 'compileOptions {\n        coreLibraryDesugaringEnabled true', 1)
    if 'coreLibraryDesugaring' not in g:
        dep = ('coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")' if kts
               else 'coreLibraryDesugaring "com.android.tools:desugar_jdk_libs:2.1.4"')
        if 'dependencies {' in g:
            g = g.replace('dependencies {', 'dependencies {\n    ' + dep, 1)
        else:
            g = g.rstrip() + '\n\ndependencies {\n    ' + dep + '\n}\n'
    gradle.write_text(g)
    if 'isCoreLibraryDesugaringEnabled' not in g and 'coreLibraryDesugaringEnabled' not in g:
        sys.exit('FAILED: could not enable core library desugaring')
    if 'coreLibraryDesugaring' not in g:
        sys.exit('FAILED: desugaring enabled but no desugar dependency')
    print('desugaring enabled for flutter_local_notifications')
    return 0


if __name__ == '__main__':
    sys.exit(main())
