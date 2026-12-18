# VAJRA

A small, root-first Android traffic-interception workbench for **your own test
devices**. It wraps Frida, objection, a transparent TLS relay, system-CA
installation, iptables redirects and app-specific anti-root / anti-pinning
hooks in one modern UI.

> ⚠️ **Legal / ethical use only.** Use this on devices and apps you own or have
> explicit permission to test. Intercepting banking traffic without written
> authorization is illegal in most jurisdictions. The authors accept no
> liability for misuse.

---

## What it does

- **Burp Suite interception for Flutter/Dart apps** that ignore Android's
  global HTTP proxy: a local transparent relay speaks `CONNECT` to Burp using
  the TLS SNI, and iptables redirects the selected app UIDs to it.
- **System CA installation** (system + APEX Conscrypt stores) using the Magisk
  global mount namespace, so `dart:io`/BoringSSL and Java/OkHttp both trust
  Burp while the test session is active.
- **Frida server + objection** management: download/run the matching
  `frida-server`, attach objection, run `android sslpinning disable`.
- **Pinning / root reconnaissance**: pulls the selected APKs and reports
  Java/OkHttp, network-security-config, Flutter and SPKI-pin indicators.
- **Per-app spawn hooks** for apps that check root at startup and exit:
  a Frida script is spawned with `frida -f` before the app's Java/Dart starts.
- **Workbench sidebar**: Intercept, Targets, Bypass, Recon, Tools, Log and
  Settings. Appearance can switch theme, UI font (Outfit/Manrope), accent
  colour, density, motion and UI scale. Press Start 2P is used only for the
  brand; Monofur is used for the terminal/log and technical metadata.
- **Recon and utility tools**: app info, exported components, deep links,
  permissions, signer cert, secrets, hosts/URIs, live sockets, logcat, pin/root
  scan, device root check, APK pull, Magisk DenyList status and Frida surface.
- **Automate flow** (`automation/VAJRA.flo`) for import/export on other
  devices.

## Requirements

- Rooted Android device with **Magisk** (`su`, `/debug_ramdisk/su`).
- **Termux** with the toolchain installed (the app invokes it):
  ```bash
  pkg install python python-pip frida frida-python openssl curl unzip tmux
  pip install --no-deps objection
  pip install click delegator-py flask litecli packaging prompt-toolkit \
      pygments requests semver setuptools tabulate
  ```
- **Burp Suite** listening on a LAN IP reachable by the phone.
- Build tools (already in Termux):
  `openjdk-17 aapt apksigner d8 zip zipalign`.

## Build the app

```bash
cd schizo
# downloads Android platform 36 android.jar on first run
bash build.sh
su -c 'pm install -r build/VAJRA.apk'
```

The signed APK is produced at `build/VAJRA.apk`. A prebuilt copy is kept in
`/sdcard/Download/VAJRA/VAJRA.apk` on the test device.

The app uses a **debug keystore** (`build/schizo.keystore`) and is not intended
for Play Store distribution.

## Use

1. Open **VAJRA**.
2. Set the Burp IP and port.
3. Select one or more target apps (list is loaded from the device).
4. Tap **Start interception**. The app:
   - stages `scripts/mitm.sh` to `/data/local/tmp/schizo/`,
   - starts/updates Frida server,
   - installs Burp's CA,
   - starts the transparent relay + iptables rules,
   - attaches objection, or spawns the app with a custom hook if configured.
5. Use the **Tools** and **Recon** buttons for one-off actions:
   - `Doctor`, `Burp test`, `Scan app`
   - `Frida` / `CA` / `SELinux` toggles (SELinux shows ENFORCING/PERMISSIVE)
   - `DenyList status`, `Frida detect`, `Deep links`, `Pull APK`
6. Open **Settings → Appearance** to change theme, font, accent, density,
   motion or UI scale. Tap **Stop & restore** to kill Frida/relay/objection,
   remove iptables rules and the Burp CA, and restore SELinux Enforcing.

### App-specific hooks

`scripts/mitm.sh` has an `APP_HOOKS` map:

```bash
declare -A APP_HOOKS=()
APP_HOOKS["com.f1soft.nepalmobilebanking"]="$HOME/nbl_bypass.js"
```

If a selected package is in `APP_HOOKS`, VAJRA starts it with:

```bash
frida -H 127.0.0.1:27042 -f <package> -l <script>
```

instead of attaching objection after launch. This is required for apps that
perform root/jailbreak checks during startup.

### Included NBL BankSmart XP hook

`scripts/nbl_bypass.js` targets **com.f1soft.nepalmobilebanking**:

- Hooks `com.scottyab.rootbeer.RootBeerNative.checkForRoot` and RootBeer Java
  methods.
- Hooks the obfuscated `flutter_jailbreak_detection` plugin (`P8.a`) so its
  `onMethodCall` answers "not rooted" and never calls
  `finishAndRemoveTask`.
- Blocks `System.exit`, `Runtime.exit`, `Process.killProcess` and logs stack
  traces.
- Hooks `dev.hieucg.http_security_pinning.CertificateProbe.fetch` and returns
  the **real** `*.nepalbank.com.np` leaf/intermediate chain plus the Burp CA.
  The pin check sees the genuine SPKI pin, while the HTTP client trusts Burp's
  CA for the intercepted connection.

If Burp's CA is regenerated, update the `BURP_CA` base64 in the script.

## Automate flow

`automation/VAJRA.flo` is a LlamaLab Automate flow:

`Flow beginning -> Shell command superuser -> Toast show`

Import it in Automate (Flows -> Import), then edit the shell command block to
match your paths and defaults. It calls:

```bash
bash /data/data/com.termux/files/home/mitm.sh start
```

The flow is generated by `tools/make_flow.py` using the
[automate-flo](https://github.com/stevendejongnl/automate-flo) format library.
The shell block type is `1180` (`ShellCommandSuperuser`).

## Repository layout

```
schizo/
├── AndroidManifest.xml
├── src/com/schizo/mitm/MainActivity.java
├── assets/index.html          # WebView UI
├── assets/mitm.sh             # bundled setup script
├── scripts/mitm.sh            # source copy for Termux / edits
├── scripts/nbl_bypass.js      # NBL root + pinning hooks
├── scripts/root_bypass.js     # universal root hooks
├── assets/fonts/              # Outfit, Manrope, Monofur, Press Start 2P
├── automation/VAJRA.flo       # Automate flow
├── tools/make_flow.py         # flow generator
├── build.sh
└── README.md
```

## Publish to GitHub

The repository is already initialized locally:

```bash
cd schizo
git remote add origin git@github.com:<your-user>/vajra.git
git branch -M main
git push -u origin main
```

If you use HTTPS:

```bash
git remote add origin https://github.com/<your-user>/vajra.git
git push -u origin main
```

## App security

- The WebView loads **local assets only**; external navigation is blocked.
- The app has **no INTERNET permission**; all networking is done by the
  allow-listed Termux script.
- WebView debugging, file/content cross-access, mixed content and network
  loads are disabled.
- Host/port/package arguments are validated; shell actions are allow-listed.
- Burp CA and iptables rules are removed by Stop & restore.


## CI/CD and releases

Every push to `master` runs `.github/workflows/release.yml`:

1. Installs JDK 17 + Android platform 36 + build-tools 36.0.0.
2. Computes the next semantic version from tags and commits since the last tag.
3. Builds and signs `build/VAJRA-<tag>.apk` and `build/VAJRA.apk`.
4. Creates a GitHub Release with the tag, changelog and APK assets.

Version bump rules from commit messages since the previous tag:

- `feat: ...` or `feature:...` -> minor bump
- `feat!: ...`, `BREAKING CHANGE`, `#major` -> major bump
- anything else -> patch bump
- no previous tag -> `v1.0.0`

Release changelog is generated from the commit log between tags and included in
the release notes + `changelog.md` asset.

Signing uses the repository debug keystore `signing/schizo.keystore` by default
(passwords `schizo123`, alias `schizo`) so updates install over existing
builds. For a production key set repository secrets `SIGNING_KEYSTORE_BASE64`,
`KEYSTORE_PASSWORD`, `KEY_ALIAS`, `KEY_PASSWORD`; the workflow prefers those.

## Notes and limits

- SELinux is set to **Permissive** while Frida is attached. Restore it with
  the Toolkit button or `setenforce 1`.
- The transparent relay handles TCP/443. QUIC (UDP/443) is rejected for target
  app UIDs so TLS falls back to TCP.
- Certificate pinning that is enforced **inside native code** (custom BoringSSL
  patches, vendor SDKs) may need a version-specific hook. The included scanner
  reports the indicators; the NBL hook covers the F1soft/`http_security_pinning`
  case.
- A reboot clears the CA overlay and iptables rules. Re-run Start.
