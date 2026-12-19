# Android signing key

Phones only install a new GymMate APK over an old one when both are signed
with the same key. Make the key once, keep it safe, and give it to GitHub so
every build uses it.

## 1. Make the key (once, on your computer)

You need Java (it comes with Android Studio). In a terminal:

```sh
keytool -genkeypair -v -keystore gymmate-upload.jks -alias upload \
  -keyalg RSA -keysize 2048 -validity 10000
```

It asks for a password and your name; remember the password.

**Back up `gymmate-upload.jks` and the password somewhere safe** (a password
manager or a private drive). If they're lost, people have to uninstall the
app before they can install a new version. Never commit the file.

## 2. Turn it into text

- macOS / Linux: `base64 -i gymmate-upload.jks | tr -d '\n' > key.txt`
- Windows (PowerShell): `[Convert]::ToBase64String([IO.File]::ReadAllBytes("gymmate-upload.jks")) > key.txt`

## 3. Add four secrets on GitHub

Repository → Settings → Secrets and variables → Actions → **Secrets** → New repository secret:

| Name | Value |
| --- | --- |
| `ANDROID_KEYSTORE_BASE64` | everything in `key.txt` |
| `ANDROID_KEYSTORE_PASSWORD` | the password from step 1 |
| `ANDROID_KEY_ALIAS` | `upload` |
| `ANDROID_KEY_PASSWORD` | the same password (unless you set a different key password) |

Delete `key.txt` afterwards.

## 4. Build

Run the **Test APK** workflow as before. Its log no longer warns about a debug
key. The first APK signed with the new key can't update one signed with the
old debug key: uninstall the old app once, then every later build updates in
place.

For a local release build, put the same values in `android/key.properties`
(`storeFile`, `storePassword`, `keyAlias`, `keyPassword`); it's ignored by git.
